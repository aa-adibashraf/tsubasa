//! Memory (tsubasa_memory.mm): off until it's turned on, then the pages that were read are kept,
//! with a picture each, for this Windows account on this PC only. It says what's new on a page
//! since the last time, and where a feed was left; Rewind (rewind.rs) goes back through it. The
//! page's side is the Mac's memory.js; the store is tsubasa-core's, on a thread of its own.

use std::collections::HashMap;
use std::sync::mpsc::{Receiver, Sender, channel};

use serde_json::{Value, json};
use tsubasa_core::memory::Memory;
use windows::Win32::Foundation::{HWND, LPARAM, POINT, WPARAM};
use windows::Win32::Graphics::Gdi::ClientToScreen;
use windows::Win32::UI::WindowsAndMessaging::{GA_ROOT, GetAncestor, IsIconic, IsWindowVisible, PostMessageW, WindowFromPoint};

use crate::core::*;
use crate::cards::host_of;
use crate::extras::{Pixels, is_web};
use crate::gfx::C;
use crate::settings::{Control, Group, Row, button, group, row};
use crate::sys;
use crate::ui::{self, Ask};
use crate::win::State;

const LIBRARY: &str = include_str!("../../../host/memory/memory.js");
const STORE: &str = "Tsubasa Memory.sqlite";
const KEY: &str = "Tsubasa Memory.key";

/// A look at the pages on the screen.
const EVERY: f32 = 1.5;
/// Looks before a page is remembered (it has been read a little).
const READ_AT: u32 = 3;
/// Looks between a page's later pictures.
const AGAIN_EVERY: u32 = 20;
/// How wide a page's picture is.
const PICTURE_W: u32 = 600;
const DAYS: [i64; 4] = [7, 30, 90, 365];

/// The colour of what's new, and of Rewind's needle.
pub const AMBER: C = C(1.0, 0.78, 0.35, 1.0);

/// Answers from the store's thread wait.
pub const WM_MEMORY: u32 = windows::Win32::UI::WindowsAndMessaging::WM_APP + 10;

type Said = Box<dyn FnOnce(&mut State, Value)>;
type Pictured = Box<dyn FnOnce(&mut State, Option<Pixels>)>;

enum Job {
    Call(&'static str, Value, Option<Pixels>, u64),
    Picture(i64, u64),
}

enum Back {
    Answer(u64, Value),
    Picture(u64, Option<Pixels>),
}

/// A page on the screen, since it opened at its address.
#[derive(Default)]
struct Seen {
    id: u64,
    url: String,
    since: f64,
    looks: u32,
    /// A script is out.
    busy: bool,
    /// Not to be remembered.
    skip: bool,
    visit: i64,
    /// When it was last left, the time before this (0: never here).
    before: f64,
    news: u32,
    compared: bool,
    told: bool,
    told_feed: bool,
}

#[derive(Default)]
pub struct Keeper {
    jobs: Option<Sender<Job>>,
    back: Option<Receiver<Back>>,
    answers: HashMap<u64, Said>,
    pictures: HashMap<u64, Pictured>,
    next: u64,
    pages: HashMap<u64, Seen>,
    pub never: Vec<String>,
    /// The strip as last remembered, and as it was at the last look (kept once it stays so).
    strip: String,
    strip_now: String,
    pruned: f64,
    /// Which starting of it this is: a timer of the one before stops.
    turn: u64,
}

// --- What isn't remembered ---

/// An address's host, without "www.", and its path.
fn host_and_path(url: &str) -> (String, String) {
    let rest = url.split_once("://").map_or(url, |x| x.1);
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    (host_of(url), rest[end..].split(['?', '#']).next().unwrap_or("").to_string())
}

/// A bank or a payment service, by its name.
fn money(host: &str) -> bool {
    const NAMES: [&str; 23] = [
        "paypal", "wise", "revolut", "monzo", "chase", "citi", "wellsfargo", "hsbc", "barclays", "natwest", "lloyds", "santander", "bkash", "nagad", "venmo", "coinbase", "binance", "kraken",
        "fidelity", "schwab", "vanguard", "robinhood", "",
    ];
    if ["bank", "banco", "banque", "creditunion"].iter().any(|w| host.contains(w)) {
        return true;
    }
    let labels: Vec<&str> = host.split('.').collect();
    labels.iter().take(labels.len().saturating_sub(1)).any(|l| !l.is_empty() && NAMES.contains(l))
}

/// A page to sign in, pay or confirm on, by its address (memory.js's M.sensitive has the same
/// words, and looks for the fields too).
fn sign_in(url: &str) -> bool {
    const WORDS: [&str; 17] = [
        "login", "log-in", "signin", "sign-in", "signup", "sign-up", "oauth", "oauth2", "authorize", "2fa", "otp", "password", "passwd", "checkout", "payment", "payments", "billing",
    ];
    let (host, path) = host_and_path(url);
    if ["accounts.", "login.", "auth."].iter().any(|p| host.starts_with(p)) {
        return true;
    }
    let path = path.to_ascii_lowercase();
    let edge = |c: Option<char>| c.is_none_or(|c| matches!(c, '/' | '.' | '_' | '-'));
    WORDS.iter().any(|w| path.match_indices(w).any(|(i, _)| edge(path[..i].chars().next_back()) && edge(path[i + w.len()..].chars().next())))
}

fn on_site(host: &str, site: &str) -> bool { !site.is_empty() && (host == site || host.strip_suffix(site).is_some_and(|h| h.ends_with('.'))) }

// --- The store's key and thread ---

/// The key: 32 random bytes, kept in a file only this Windows account on this PC can open (DPAPI).
fn key_in(folder: &std::path::Path) -> Option<[u8; 32]> {
    let file = folder.join(KEY);
    match std::fs::read(&file) {
        Ok(locked) => sys::lock_to_account(&locked, true)?.try_into().ok(),
        // A store whose key went can't be read: not a new key over it.
        Err(e) if e.kind() == std::io::ErrorKind::NotFound && !folder.join(STORE).exists() => {
            let new = sys::random_bytes(32)?;
            crate::prefs::write_whole(&file, &sys::lock_to_account(&new, false)?).then_some(())?;
            new.try_into().ok()
        }
        Err(_) => None,
    }
}

fn run(mut store: Memory, jobs: Receiver<Job>, back: Sender<Back>, hwnd: isize) {
    for job in jobs {
        let answer = match job {
            Job::Call(op, args, picture, id) => {
                let small = picture.and_then(|(px, w, h)| sys::encode_image(&px, w, h, PICTURE_W, Some(0.5)));
                Back::Answer(id, store.call(op, &args, small.as_deref()).unwrap_or(Value::Null))
            }
            Job::Picture(visit, id) => Back::Picture(id, store.picture(visit).and_then(|b| sys::decode_bytes_bgra(&b, 2000))),
        };
        if back.send(answer).is_err() {
            return;
        }
        unsafe {
            let _ = PostMessageW(Some(HWND(hwnd as *mut _)), WM_MEMORY, WPARAM(0), LPARAM(0));
        }
    }
}

impl State {
    /// The setting. TSUBASA_MEMORY=1 or 0: tests, instead of the person's.
    fn memory_wanted(&self) -> bool {
        match std::env::var("TSUBASA_MEMORY") {
            Ok(v) => v != "0",
            Err(_) => self.prefs.on("memory.on", false),
        }
    }
    /// This browser can keep one: pages can be read and pictured, and it isn't a private window.
    pub fn memory_there(&self) -> bool { self.can("script") && self.can("snapshot") && !self.ev.private }
    pub fn memory_on(&self) -> bool { self.mem.jobs.is_some() }
    fn memory_days(&self) -> i64 { self.prefs.int("memory.days", 90).max(1) }

    /// The profile's folder and what the browser can do are known.
    pub fn memory_ready(&mut self) {
        if self.memory_there() && self.memory_wanted() {
            self.memory_start();
        }
    }

    fn memory_start(&mut self) -> bool {
        if self.memory_on() {
            return true;
        }
        let Some(folder) = self.prefs.folder().filter(|_| self.memory_there()) else { return false };
        let _ = std::fs::create_dir_all(&folder);
        let Some(store) = key_in(&folder).and_then(|k| Memory::open(&folder.join(STORE).to_string_lossy(), &k).ok()) else { return false };
        let (jobs, theirs) = channel();
        let (answers, back) = channel();
        let hwnd = self.hwnd.0 as isize;
        if std::thread::Builder::new().name("tsubasa-memory".into()).spawn(move || run(store, theirs, answers, hwnd)).is_err() {
            return false;
        }
        (self.mem.jobs, self.mem.back) = (Some(jobs), Some(back));
        self.mem.turn += 1;
        self.mem.pruned = 0.0;
        self.memory_ask("never", Value::Null, |st, list| st.mem.never = names(&list));
        let turn = self.mem.turn;
        self.after(EVERY, move |st| st.memory_look(turn));
        true
    }

    /// Off: what's in the pages goes, and what was kept stays until it's forgotten.
    fn memory_stop(&mut self) {
        for tab in std::mem::take(&mut self.mem.pages).into_keys() {
            self.script(tab, "globalThis.__tsubasaMemory?.stop()", |_, _| {});
        }
        let k = std::mem::take(&mut self.mem);
        self.mem.turn = k.turn + 1;
        // (Its answers won't come now.)
        for (_, f) in k.answers {
            f(self, Value::Null);
        }
        for (_, f) in k.pictures {
            f(self, None);
        }
    }

    /// Turned on or off: false when it couldn't be.
    pub fn set_memory(&mut self, on: bool) -> bool {
        if !on {
            self.memory_stop();
        } else if !self.memory_start() {
            return false;
        }
        self.prefs.set("memory.on", on);
        true
    }

    fn memory_again(&mut self) {
        if self.memory_on() {
            self.memory_stop();
            self.memory_start();
        }
    }

    pub fn memory_ask(&mut self, op: &'static str, args: Value, done: impl FnOnce(&mut State, Value) + 'static) { self.memory_put(op, args, None, Box::new(done)) }

    fn memory_put(&mut self, op: &'static str, args: Value, picture: Option<Pixels>, done: Said) {
        self.mem.next += 1;
        let id = self.mem.next;
        if self.mem.jobs.as_ref().is_some_and(|j| j.send(Job::Call(op, args, picture, id)).is_ok()) {
            self.mem.answers.insert(id, done);
        } else {
            done(self, Value::Null);
        }
    }

    /// A visit's picture.
    pub fn memory_picture(&mut self, visit: i64, done: impl FnOnce(&mut State, Option<Pixels>) + 'static) {
        self.mem.next += 1;
        let id = self.mem.next;
        if visit != 0 && self.mem.jobs.as_ref().is_some_and(|j| j.send(Job::Picture(visit, id)).is_ok()) {
            self.mem.pictures.insert(id, Box::new(done));
        } else {
            done(self, None);
        }
    }

    /// What the store's thread has answered.
    pub fn memory_said(&mut self) {
        while let Some(b) = self.mem.back.as_ref().and_then(|r| r.try_recv().ok()) {
            match b {
                Back::Answer(id, v) => {
                    if let Some(f) = self.mem.answers.remove(&id) {
                        f(self, v);
                    }
                }
                Back::Picture(id, p) => {
                    if let Some(f) = self.mem.pictures.remove(&id) {
                        f(self, p);
                    }
                }
            }
        }
    }

    fn memory_skips(&self, url: &str) -> bool {
        let host = host_of(url);
        !is_web(url) || host.is_empty() || money(&host) || sign_in(url) || self.mem.never.iter().any(|s| on_site(&host, s))
    }

    /// Whether a page's address can be remembered: Some(true) yes, Some(false) the person said
    /// never, None Tsubasa won't.
    pub fn memory_site(&self, url: &str) -> Option<bool> {
        let host = host_of(url);
        (is_web(url) && !host.is_empty() && !money(&host)).then(|| !self.mem.never.iter().any(|s| on_site(&host, s)))
    }

    /// How much on a page is new since it was last read.
    pub fn news(&self, tab: u64) -> u32 { self.mem.pages.get(&tab).map_or(0, |p| p.news) }

    // --- Each look ---

    fn memory_look(&mut self, turn: u64) {
        if turn != self.mem.turn || !self.memory_on() {
            return;
        }
        self.after(EVERY, move |st| st.memory_look(turn));
        // TSUBASA_TEST_OFFSCREEN: tests, whose window others may cover.
        let test = std::env::var_os("TSUBASA_TEST_OFFSCREEN").is_some();
        if !test && unsafe { !IsWindowVisible(self.hwnd).as_bool() || IsIconic(self.hwnd).as_bool() } {
            return;
        }
        let now = sys::now();
        if now - self.mem.pruned > 6.0 * 3600.0 {
            self.mem.pruned = now;
            let before = now - self.memory_days() as f64 * 86400.0;
            self.memory_ask("prune", json!({"before": before}), |_, _| {});
        }
        let pages = self.core.pages(false);
        let space = self.spaces.iter().find(|s| s.current).map(|s| s.name.clone()).unwrap_or_default();
        if pages.iter().any(|p| self.core.page_in_agent_space(p.id)) {
            return;
        }
        for p in &pages {
            if !p.has(PAGE_VISIBLE) || p.has(PAGE_ASLEEP) || p.has(PAGE_CLOSING) || p.loading >= 0.0 || self.agent_uses(p.id) || !(test || self.uncovered(p)) {
                continue;
            }
            self.memory_look_at(p.id, &p.url, p.has(PAGE_FOCUSED), &space, now);
        }
        self.mem.pages.retain(|id, _| pages.iter().any(|p| p.id == *id));
        self.remember_strip(&pages, &space, now);
    }

    /// Whether the middle of a page's part of the window is seen, not under another app's.
    fn uncovered(&self, p: &Page) -> bool {
        let Some(r) = self.page_frame(p) else { return false };
        let (l, right) = (r.x.max(0.0), r.right().min(self.w));
        if right - l < 40.0 {
            return false;
        }
        let mut at = POINT { x: self.px((l + right) / 2.0), y: self.px(r.cy()) };
        unsafe {
            let _ = ClientToScreen(self.hwnd, &mut at);
            GetAncestor(WindowFromPoint(at), GA_ROOT) == self.hwnd
        }
    }

    /// The strip, when it changed and stayed so for a look: the pages around the one in front.
    fn remember_strip(&mut self, pages: &[Page], space: &str, now: f64) {
        let mut all: Vec<Value> = vec![];
        let mut front = 0;
        for p in pages {
            if p.has(PAGE_CLOSING) || p.has(PAGE_PEEK) || p.has(PAGE_MINI) || p.has(PAGE_FOLDED) || !is_web(&p.url) {
                continue;
            }
            let focus = p.has(PAGE_FOCUSED);
            if focus {
                front = all.len();
            }
            let w = (f64::from((p.rect.w / self.w.max(1.0)).clamp(0.2, 1.0)) * 100.0).round() / 100.0;
            all.push(if self.mem.pages.get(&p.id).is_some_and(|s| s.skip) || self.memory_skips(&p.url) {
                json!({"hidden": true, "w": w, "focus": focus})
            } else {
                json!({"url": p.url, "title": p.title, "w": w, "focus": focus})
            });
        }
        if all.is_empty() {
            return;
        }
        let from = front.saturating_sub(6);
        let near: Vec<Value> = all.into_iter().skip(from).take(13).collect();
        // A title counting ("(3) Inbox") isn't another strip.
        let sign = near.iter().fold(space.to_string(), |s, p| format!("{s}|{} {} {}", p["url"].as_str().unwrap_or("-"), p["w"], p["focus"]));
        let settled = sign == self.mem.strip_now;
        self.mem.strip_now = sign.clone();
        if settled && sign != self.mem.strip {
            self.mem.strip = sign;
            self.memory_ask("moment", json!({"at": now, "space": space, "pages": near}), |_, _| {});
        }
    }

    /// The page `id` is still the same one, at the same address, on the screen.
    fn seen(&mut self, tab: u64, id: u64) -> Option<&mut Seen> { self.mem.pages.get_mut(&tab).filter(|s| s.id == id) }

    fn memory_look_at(&mut self, tab: u64, url: &str, focused: bool, space: &str, now: f64) {
        if self.mem.pages.get(&tab).is_none_or(|s| s.url != url) {
            self.mem.next += 1;
            let s = Seen { id: self.mem.next, url: url.into(), since: now, skip: self.memory_skips(url), ..Seen::default() };
            self.mem.pages.insert(tab, s);
        }
        let Some(s) = self.mem.pages.get_mut(&tab).filter(|s| !s.skip && !s.busy) else { return };
        s.busy = true;
        let id = s.id;
        let feed = if self.prefs.on("memory.feeds", true) { "M.feed()" } else { "null" };
        let ask = format!(
            "(() => {{ const M = globalThis.__tsubasaMemory; if (!M) return 'need'; if (document.readyState === 'loading') return 'wait'; return {{ sensitive: M.sensitive(), feed: {feed}, left: M.left() }}; }})()"
        );
        let space = space.to_string();
        self.script(tab, &ask.clone(), move |st, r| {
            if r != "need" {
                return st.memory_page(tab, id, r, focused, &space);
            }
            st.script(tab, &format!("{LIBRARY}\n;{ask}"), move |st, r| st.memory_page(tab, id, r, focused, &space));
        });
    }

    fn memory_page(&mut self, tab: u64, id: u64, said: Value, focused: bool, space: &str) {
        let Some(s) = self.seen(tab, id) else { return };
        s.busy = false;
        if !said.is_object() {
            return;
        }
        if said["sensitive"] == true {
            (s.skip, s.news) = (true, 0);
            let visit = std::mem::take(&mut s.visit);
            self.script(tab, "globalThis.__tsubasaMemory?.stop()", |_, _| {});
            // Begun before the field showed (a sign-in that opens over the page): it goes.
            if visit != 0 {
                self.memory_ask("forget", json!({"visit": visit}), |_, _| {});
            }
            return;
        }
        s.looks += 1;
        let (look, since, compared, url) = (s.looks, s.since, s.compared, s.url.clone());

        // What's new since the last time: at first, and again a few times (pages go on drawing).
        if self.prefs.on("memory.changes", true) {
            if look == 1 {
                self.memory_ask("before", json!({"url": url, "at": since}), move |st, was| {
                    if !was.is_object() {
                        return;
                    }
                    if let Some(s) = st.seen(tab, id) {
                        s.before = was["last"].as_f64().unwrap_or(0.0);
                        st.memory_compare(tab, id, was["marks"].clone());
                    }
                });
            } else if compared && look <= 6 {
                self.memory_compare(tab, id, Value::Null);
            } else if let Some(s) = self.seen(tab, id) {
                s.news = said["left"].as_f64().unwrap_or(0.0) as u32;
            }
        }
        self.memory_feed(tab, id, &said["feed"], since);

        // Remembering it: once it has been on the screen a few seconds, then now and then.
        if look == READ_AT || look > READ_AT && focused && (look - READ_AT) % AGAIN_EVERY == 0 {
            let space = space.to_string();
            self.script(tab, "globalThis.__tsubasaMemory?.read()", move |st, mut r| {
                let Some(s) = st.seen(tab, id).filter(|s| !s.skip && r.is_object()) else { return };
                (r["url"], r["space"], r["at"]) = (json!(s.url), json!(space), json!(sys::now()));
                st.page_pixels(tab, PICTURE_W, move |st, picture| {
                    // Gone, or not to be remembered after all, while it was made.
                    let Some(s) = st.seen(tab, id).filter(|s| !s.skip) else { return };
                    if s.visit != 0 {
                        r["id"] = json!(s.visit);
                    }
                    st.memory_put("visit", r, picture, Box::new(move |st, kept| {
                        if let Some(s) = st.seen(tab, id) {
                            s.visit = kept["id"].as_i64().unwrap_or(0);
                        }
                    }));
                });
            });
        }
    }

    /// A feed: what was seen of it is kept, and what it has is looked up.
    fn memory_feed(&mut self, tab: u64, id: u64, feed: &Value, since: f64) {
        let Some(name) = feed["feed"].as_str().filter(|n| !n.is_empty()) else { return };
        if let Some(ask) = feed["ask"].as_array().filter(|a| !a.is_empty()).cloned() {
            self.memory_ask("feed", json!({"feed": name, "items": ask}), move |st, had| {
                let Some(when) = had["seen"].as_array().filter(|w| w.len() == ask.len()) else { return };
                // Not what was seen since the page opened: that's this time.
                let before: Vec<f64> = when.iter().map(|t| t.as_f64().unwrap_or(0.0)).map(|t| if t < since { t } else { 0.0 }).collect();
                let last = before.iter().fold(0.0f64, |a, b| a.max(*b));
                let label = if last > 0.0 { sys::when(last) } else { String::new() };
                st.script(tab, &format!("globalThis.__tsubasaMemory?.known({}, {}, {})", json!(ask), json!(before), json!(label)), move |st, told| {
                    // All of it was there the last time. (Not on a page only just reloaded.)
                    let Some(s) = st.seen(tab, id).filter(|s| !s.told_feed && told == "none") else { return };
                    s.told_feed = true;
                    if since - last > 600.0 {
                        st.note(tab, '\u{E73E}', &format!("Nothing new since {label}"));
                    }
                });
            });
        }
        if feed["seen"].as_array().is_some_and(|a| !a.is_empty()) {
            self.memory_ask("seen", json!({"feed": name, "items": feed["seen"], "at": sys::now()}), |_, _| {});
        }
    }

    fn memory_compare(&mut self, tab: u64, id: u64, marks: Value) {
        self.script(tab, &format!("globalThis.__tsubasaMemory?.compare({marks})"), move |st, r| {
            let Some(s) = st.seen(tab, id).filter(|_| r.is_object()) else { return };
            s.compared = true;
            s.news = r["new"].as_f64().unwrap_or(0.0) as u32;
            // Said once, and not for a page only just reloaded.
            if s.news > 0 && !s.told && s.since - s.before > 120.0 {
                s.told = true;
                let text = format!("{} new since {}", s.news, sys::when(s.before));
                st.note(tab, '\u{E945}', &text);
            }
        });
    }

    /// Goes to the next thing that's new on a page.
    pub fn memory_next(&mut self, tab: u64) {
        self.script(tab, "globalThis.__tsubasaMemory?.next()", move |st, r| {
            if r["of"].as_f64().unwrap_or(0.0) < 1.0 {
                st.note(tab, '\u{E73E}', "Nothing new on this page");
            }
        });
    }

    // --- Forgetting ---

    pub fn memory_forget(&mut self, what: Value) {
        // What's open is remembered afresh: a visit that went mustn't be gone on with.
        for s in self.mem.pages.values_mut() {
            s.visit = 0;
        }
        self.mem.strip.clear();
        self.memory_ask("forget", what, |_, _| {});
    }

    /// Never remember a site (what's kept of it goes too), or do again.
    pub fn memory_never(&mut self, site: &str, add: bool) {
        let site = site.to_string();
        self.memory_ask("never", json!({if add { "add" } else { "remove" }: site}), move |st, list| {
            st.mem.never = names(&list);
            let tabs: Vec<u64> = st.mem.pages.iter().filter(|(_, s)| on_site(&host_of(&s.url), &site)).map(|(t, _)| *t).collect();
            for tab in tabs {
                st.script(tab, "globalThis.__tsubasaMemory?.stop()", |_, _| {});
                st.mem.pages.remove(&tab);
            }
            if add {
                st.memory_forget(json!({"site": site}));
            }
        });
    }

    // --- Settings › Memory ---

    pub fn memory_settings(&mut self) -> Vec<Group> {
        let on = self.memory_on();
        let remember = row(
            "Remember what I read",
            "The text and a picture of the pages on your screen, so you can go back to them (Ctrl+Alt+Y). Only on this PC, encrypted with a key only your Windows account can use. Left out: private windows, pages with a password or card field, sign-in and payment pages, and banks Tsubasa recognises by name.",
            Control::Switch(on, self.memory_there(), std::rc::Rc::new(|st, to| {
                if !st.set_memory(to) {
                    st.toast("What\u{2019}s remembered here can\u{2019}t be opened by this Windows account");
                }
            })),
        )
        .words("memory rewind remember history read record privacy recall time");
        let mut groups = vec![group("", vec![remember])];
        if !on {
            return groups;
        }
        let pref = |st: &State, key: &'static str| Control::Switch(st.prefs.on(key, true), true, std::rc::Rc::new(move |st: &mut State, to| {
            st.prefs.set(key, to);
            st.memory_again();
        }));
        let days = DAYS.iter().position(|d| *d == self.memory_days()).unwrap_or(2);
        groups.push(group("What it does", vec![
            row("Rewind", "Your pages as they were: hold Ctrl+Alt and scroll, or press Ctrl+Alt+Y. Type there to search what you read.", button("Open", |st| {
                st.close_settings();
                st.toggle_rewind();
            }))
            .words("memory rewind time back search"),
            row("Show what changed", "Back on a page, what\u{2019}s new since you were last there glows, and the page\u{2019}s grip says how much. Not in feeds, where new posts are the point.", pref(self, "memory.changes"))
                .words("memory changes new highlight changed since diff"),
            row("Mark where a feed ends", "A line above the first post you\u{2019}ve already seen: below it, there\u{2019}s nothing new.", pref(self, "memory.feeds")).words("memory feed end seen caught up line infinite scroll"),
            row("Keep for", "", Control::Choice(["A week", "A month", "3 months", "A year"].map(String::from).to_vec(), days, std::rc::Rc::new(|st, i| {
                st.prefs.set("memory.days", DAYS[i]);
                st.memory_ask("prune", json!({"before": sys::now() - DAYS[i] as f64 * 86400.0}), |_, _| {});
            })))
            .words("memory keep days week month year how long"),
        ]));
        let mut sites: Vec<Row> = self
            .mem
            .never
            .iter()
            .map(|site| {
                let s = site.clone();
                row(site.clone(), "", button("Remember Again", move |st| st.memory_never(&s, false))).words("memory never site")
            })
            .collect();
        sites.push(
            row("Never remember a site", "What\u{2019}s kept of it is forgotten too. Also in the card under a page\u{2019}s grip.", Control::Own(220.0, std::rc::Rc::new(|st, r| {
                let add: ui::Act = std::rc::Rc::new(|st| {
                    let text = st.ui.text("memory/never");
                    let text = text.trim();
                    let host = if text.contains("://") { host_of(text) } else { host_of(&format!("https://{text}")) };
                    if host.contains('.') && !host.contains(' ') {
                        st.ui.set_text("memory/never", "");
                        st.memory_never(&host, true);
                    } else if !text.is_empty() {
                        st.toast("That isn\u{2019}t a site\u{2019}s address");
                    }
                });
                let ready = !st.ui.text("memory/never").trim().is_empty();
                ui::edit(st, crate::gfx::R::new(r.x, r.y, 158.0, 28.0), "memory/never", None, "example.com", 12.5, None, None);
                ui::button(st, crate::gfx::R::new(r.right() - 54.0, r.y, 54.0, 28.0), "memory/never/add", "Add", ready, add);
            })))
            .words("memory never forget site exclude add"),
        );
        groups.push(group("Never remembered", sites));
        groups.push(group("Forget", vec![row("What\u{2019}s remembered", "The last hour, today, or all of it.", Control::Own(270.0, std::rc::Rc::new(|st, r| {
            let mut x = r.right();
            for (name, label, what) in [("all", "Everything\u{2026}", "everything Tsubasa remembers"), ("today", "Today", "today"), ("hour", "Last Hour", "the last hour")] {
                let w = ui::button_w(st, label);
                x -= w;
                ui::button(st, crate::gfx::R::new(x, r.y, w, 28.0), &format!("memory/forget/{name}"), label, true, std::rc::Rc::new(move |st| {
                    st.ask(Ask {
                        title: format!("Forget {what}?"),
                        detail: "It can\u{2019}t be brought back. Your browsing history isn\u{2019}t touched.".into(),
                        yes: "Forget".into(),
                        danger: true,
                        act: std::rc::Rc::new(move |st| {
                            let now = sys::now();
                            st.memory_forget(match name {
                                "hour" => json!({"since": now - 3600.0}),
                                "today" => {
                                    let t = sys::local(now);
                                    json!({"since": now - f64::from(t.wHour) * 3600.0 - f64::from(t.wMinute) * 60.0 - f64::from(t.wSecond) - 1.0})
                                }
                                _ => json!({}),
                            });
                        }),
                        ..Default::default()
                    });
                }));
                x -= 8.0;
            }
        })))
        .words("memory forget delete clear erase everything hour today")]));
        groups
    }
}

fn names(v: &Value) -> Vec<String> { v.as_array().map(|a| a.iter().filter_map(|s| s.as_str().map(String::from)).collect()).unwrap_or_default() }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn banks_and_sign_ins_are_left_out() {
        for h in ["paypal.com", "secure.chase.com", "mybank.example", "bancosol.example", "uk.wise.com"] {
            assert!(money(h), "{h}");
        }
        for h in ["otherwise.com", "example.chase", "purchase.com", "cities.org", "news.ycombinator.com", ""] {
            assert!(!money(h), "{h}");
        }
        for u in ["https://a.com/login", "https://a.com/en/sign-in/x", "https://a.com/v1/oauth2?x=1", "https://accounts.google.com/", "https://shop.com/checkout/2", "https://a.com/user_password.html"] {
            assert!(sign_in(u), "{u}");
        }
        for u in ["https://a.com/blogging", "https://a.com/designing", "https://a.com/?next=/login", "https://a.com/authorized", "https://a.com/logins"] {
            assert!(!sign_in(u), "{u}");
        }
    }

    #[test]
    fn addresses_are_taken_apart() {
        assert_eq!(host_and_path("https://www.Example.com:8080/a/b?c#d"), ("example.com".into(), "/a/b".into()));
        assert_eq!(host_and_path("http://me@site.org"), ("site.org".into(), String::new()));
        assert!(on_site("news.example.com", "example.com") && on_site("example.com", "example.com") && !on_site("notexample.com", "example.com"));
    }

    #[test]
    fn the_key_is_kept_and_a_store_without_one_is_left_alone() {
        let dir = std::env::temp_dir().join(format!("tsubasa-key-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let k = key_in(&dir).unwrap();
        assert_eq!(key_in(&dir), Some(k));
        assert!(!std::fs::read(dir.join(KEY)).unwrap().windows(32).any(|w| w == k));
        std::fs::write(dir.join(STORE), b"x").unwrap();
        std::fs::remove_file(dir.join(KEY)).unwrap();
        assert_eq!(key_in(&dir), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_picture_is_encoded_and_read_back() {
        let px: Vec<u8> = (0..64 * 40).flat_map(|i| [(i % 64) as u8 * 4, 90, 200, 255]).collect();
        let png = sys::encode_image(&px, 64, 40, 4000, None).unwrap();
        assert_eq!(sys::decode_bytes_bgra(&png, 4000).unwrap(), (px.clone(), 64, 40));
        let jpeg = sys::encode_image(&px, 64, 40, 32, Some(0.5)).unwrap();
        assert!(jpeg.starts_with(&[0xff, 0xd8]));
        let (_, w, h) = sys::decode_bytes_bgra(&jpeg, 4000).unwrap();
        assert_eq!((w, h), (32, 20));
    }
}
