//! Agents in Tsubasa (tsubasa_agent.mm; docs/handoff-agents.md): a person's installed agent
//! (Claude Code, Codex...) drives Tsubasa through the `tsubasa` command (crates/tsubasa-cli), which
//! talks to this over a named pipe only this account can open (pipe.rs). The work is page scripts
//! in Tsubasa's own world (agent_page.js: snapshots, refs, diffs) and input through the DevTools
//! protocol. Requests are {"id", "cmd", "args", "tab"}; replies {"id", "ok", "out"} or {"id",
//! "ok": false, "error"}: plain text for a model to read.

use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::mpsc::Sender;
use std::time::Instant;

use serde_json::{Value, json};

use crate::boosts::{Said, short};
use crate::core::*;
use crate::extras::is_web;
use crate::gfx::{Align, C, Font, R};
use crate::settings::{Control, Group, group, row};
use crate::ui::{self, Act, Ask, Item, act};
use crate::win::{Out, State};
use crate::{aboutyou, setup};

const LIB: &str = include_str!("agent_page.js");

type Then = Rc<dyn Fn(&mut State)>;
type Proto = Box<dyn FnOnce(&mut State, Result<Value, String>)>;

/// What the bar shows of them.
#[derive(Clone)]
pub struct Now {
    pub tab: u64,
    pub title: String,
    pub name: String,
    pub busy: bool,
    pub needs: Option<String>,
}

/// A question on a page: a handoff ("Done"), or an agent asking to use it.
#[derive(Clone)]
pub struct Card {
    pub title: String,
    pub detail: String,
    pub yes: String,
    pub no: String,
    pub done: Rc<dyn Fn(&mut State, bool)>,
}

#[derive(Default)]
pub struct Agents {
    pub running: bool,
    tabs: HashMap<String, u64>,
    last: Option<String>,
    next: u32,
    needs: Option<String>,
    /// The page that waits for the person.
    needs_on: u64,
    name: Option<String>,
    /// Pages agents opened (theirs to close).
    pub own: HashSet<u64>,
    /// The person's pages allowed until Tsubasa quits.
    pub granted: HashSet<u64>,
    /// The person's asleep pages woken to be read: asleep again after.
    woke: HashSet<u64>,
    generation: u64,
    /// Pages links opened since the last answer.
    opened: Vec<u64>,
    loading: HashSet<u64>,
    last_command: Option<Instant>,
    /// When a chat's task ended: its page isn't in use from then, not 20 s later.
    pub let_go: Option<Instant>,
    last_input: Option<(u64, Instant)>,
    dialogs: HashMap<u64, Value>,
    inflight: HashMap<u64, Said>,
    chooser: HashMap<u64, Rc<dyn Fn(&mut State, Value)>>,
    downloads: HashMap<u64, Rc<dyn Fn(&mut State, &str, &Value)>>,
    size_was: HashMap<u64, u32>,
    mobile: HashSet<u64>,
    protocol: HashMap<u64, Proto>,
    protocol_next: u64,
    /// `tsubasa history` waiting for the browser's answer to its query.
    pub history: Option<(String, Said)>,
    pub now: Option<Now>,
    pub cards: HashMap<u64, Card>,
    /// Where an agent last clicked on a page (its CSS px), and when.
    pub pointer: HashMap<u64, crate::aurora::Pointed>,
    /// The light on its page has its next frame coming.
    pub lit: bool,
}

fn call(expr: &str) -> String { format!("(window.__tsA || (window.__tsA = {}), {expr})", LIB.trim()) }
fn q(s: &str) -> String { Value::from(s).to_string() }
fn no_page() -> Result<String, String> { Err("no page".into()) }

/// An address as typed, made whole: https, but http for this PC's own servers.
fn with_scheme(url: &str) -> String {
    if url.contains("://") || url.starts_with("about:") {
        return url.into();
    }
    let host = url.split(['/', '?', '#']).next().unwrap_or("").to_lowercase();
    let host = if host.starts_with('[') { host.split(']').next().unwrap_or("").to_string() } else { host.split(':').next().unwrap_or("").to_string() };
    let local = host == "localhost" || host.ends_with(".localhost") || host.starts_with("127.") || host == "[::1" || host == "0.0.0.0";
    format!("{}{url}", if local { "http://" } else { "https://" })
}

/// A key's name ("Enter", "Ctrl+a", "Shift+Tab") as the protocol takes it: (key, code, virtual key,
/// modifiers, the text it types).
fn key_event(name: &str) -> Option<(String, String, u32, u32, String)> {
    let mut mods = 0;
    let mut rest = name;
    while let Some((m, r)) = rest.split_once('+').filter(|(m, r)| !m.is_empty() && !r.is_empty()) {
        mods |= match m.to_lowercase().as_str() {
            "alt" | "option" => 1,
            // Skills written on a Mac say Meta for what Ctrl does here.
            "ctrl" | "control" | "meta" | "cmd" | "command" => 2,
            "shift" => 8,
            _ => return None,
        };
        rest = r;
    }
    let named = |key: &str, vk: u32, text: &str| Some((key.to_string(), key.to_string(), vk, mods, text.to_string()));
    match rest.to_lowercase().as_str() {
        "enter" | "return" => named("Enter", 13, "\r"),
        "tab" => named("Tab", 9, ""),
        "escape" | "esc" => named("Escape", 27, ""),
        "backspace" => named("Backspace", 8, ""),
        "delete" => named("Delete", 46, ""),
        "home" => named("Home", 36, ""),
        "end" => named("End", 35, ""),
        "pageup" => named("PageUp", 33, ""),
        "pagedown" => named("PageDown", 34, ""),
        "arrowleft" | "left" => named("ArrowLeft", 37, ""),
        "arrowup" | "up" => named("ArrowUp", 38, ""),
        "arrowright" | "right" => named("ArrowRight", 39, ""),
        "arrowdown" | "down" => named("ArrowDown", 40, ""),
        "space" => Some((" ".into(), "Space".into(), 32, mods, " ".into())),
        f if f.len() > 1 && f.starts_with('f') => f[1..].parse::<u32>().ok().filter(|n| (1..=12).contains(n)).and_then(|n| named(&format!("F{n}"), 111 + n, "")),
        one if one.chars().count() == 1 => {
            let c = rest.chars().next()?;
            let c = if mods & 8 != 0 { c.to_ascii_uppercase() } else { c };
            let up = c.to_ascii_uppercase();
            let code = if up.is_ascii_alphabetic() { format!("Key{up}") } else if up.is_ascii_digit() { format!("Digit{up}") } else { String::new() };
            Some((c.to_string(), code, if up.is_ascii_alphanumeric() { up as u32 } else { 0 }, mods, if mods & 3 == 0 { c.to_string() } else { String::new() }))
        }
        _ => None,
    }
}

pub fn base64(s: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(s.len() * 3 / 4);
    let (mut acc, mut bits) = (0u32, 0);
    for b in s.bytes() {
        let v = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => continue,
        };
        acc = (acc << 6) | v as u32;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
        }
    }
    out
}

impl State {
    /// Whether this browser can be driven at all.
    pub fn agents_there(&self) -> bool { self.can("script") && self.can("protocol") }

    /// Whether a page of theirs could be asked about here: an agent this PC has, that can chat.
    pub fn ask_agent(&mut self, tab: u64, words: &str, send: bool) { self.open_chat(tab, words, send) }

    pub fn open_watch(&mut self, tab: u64) { self.ask_agent(tab, "Tell me when ", false) }

    /// The bar's agent items: 0 what they're doing now (its page), else the chat.
    pub fn show_agent_page(&mut self) {
        if let Some(n) = &self.agents.now {
            self.core.go(n.tab);
        }
    }

    /// A line from the pipe: who's asking, what, and where the answer goes.
    pub fn agent_request(&mut self, name: Option<String>, mut req: Value, reply: Sender<String>) {
        let id = req.get("id").cloned();
        if let Some(n) = name {
            req["_agent"] = json!(n);
        }
        let said: Said = Rc::new(move |_, r| {
            let mut v = match r {
                Ok(out) => json!({"ok": true, "out": out}),
                Err(e) => json!({"ok": false, "error": e}),
            };
            if let Some(id) = &id {
                v["id"] = id.clone();
            }
            let _ = reply.send(v.to_string());
        });
        self.agent_run(req, said);
    }

    fn agent_name_of(&self, tab: u64) -> Option<String> { self.agents.tabs.iter().find(|(_, t)| **t == tab).map(|(n, _)| n.clone()) }

    /// A name for a page (t1, t2...), given the first time it's seen.
    pub fn agent_name(&mut self, tab: u64) -> String {
        if let Some(n) = self.agent_name_of(tab) {
            return n;
        }
        self.agents.next += 1;
        let n = format!("t{}", self.agents.next);
        self.agents.tabs.insert(n.clone(), tab);
        n
    }

    fn agent_tab_for(&self, name: Option<&str>) -> u64 { name.or(self.agents.last.as_deref()).and_then(|n| self.agents.tabs.get(n)).copied().unwrap_or(0) }

    /// Theirs: opened since Tsubasa started, or in the Agents space.
    fn agent_own(&self, tab: u64) -> bool { self.agents.own.contains(&tab) || self.core.page_in_agent_space(tab) }

    /// An agent is at work on it, or opened it: not something the person reads.
    pub fn agent_uses(&self, tab: u64) -> bool { self.agent_own(tab) || self.agents.inflight.contains_key(&tab) || self.agents.now.as_ref().is_some_and(|n| n.tab == tab) }
    /// The page an agent is on now: while a command runs, for 20 s after its last, or while it needs
    /// the person.
    pub fn agent_in_use(&self) -> Option<u64> {
        let n = self.agents.now.as_ref()?;
        let lately = self.agents.last_command.is_some_and(|t| t.elapsed().as_secs_f32() < 20.0 && self.agents.let_go.is_none_or(|end| t > end));
        (n.busy || n.needs.is_some() || lately || self.chat.running()).then_some(n.tab)
    }
    /// As if an agent were on a page, for the self test's pictures: `x y` where it clicks.
    pub fn agent_seem(&mut self, tab: u64, at: &str) {
        let v: Vec<f32> = at.split_whitespace().filter_map(|v| v.parse().ok()).collect();
        self.agents.now = Some(Now { tab, title: String::new(), name: "Claude".into(), busy: true, needs: None });
        if let [x, y] = v[..] {
            self.agent_points(tab, x, y, true);
        }
    }
    pub fn agent_may_use(&self, tab: u64) -> bool { self.agent_own(tab) || self.agents.granted.contains(&tab) || self.core.settings().0.agent_pages == 2 }

    /// One of the person's pages, allowed until Tsubasa quits.
    pub fn agent_grant(&mut self, tab: u64) -> String {
        self.agents.granted.insert(tab);
        let n = self.agent_name(tab);
        self.agents.last = Some(n.clone());
        n
    }

    /// The person's own again (the chat that was given it is over).
    pub fn agent_ungrant(&mut self, tab: u64) { self.agents.granted.remove(&tab); }

    /// What an agent waits for the person to do.
    pub fn agent_needs(&self) -> Option<String> { self.agents.needs.clone() }

    /// The person's answer to that, from the chat rather than the page's own card.
    pub fn agent_answer_needs(&mut self, done: bool) {
        if self.agents.needs.is_none() {
            return;
        }
        if let Some(c) = self.agents.cards.remove(&self.agents.needs_on) {
            (c.done)(self, done);
        }
    }

    /// Running as if seen (true), or left to the browser again.
    pub fn agent_tab(&mut self, tab: u64, working: bool) { self.ask_host("agent-tab", tab, json!({"working": working})) }

    fn agent_publish(&mut self, busy: bool) {
        let tab = self.agent_tab_for(None);
        self.agents.now = self.core.pages(true).into_iter().find(|p| p.id == tab && tab != 0).map(|p| Now {
            tab,
            title: if p.title.is_empty() { p.domain } else { p.title },
            name: self.agents.name.clone().unwrap_or_else(|| "Agent".into()),
            busy,
            needs: self.agents.needs.clone(),
        });
    }

    /// A tab a page opened (`from`): one the agent's own click on its page opened is its too.
    pub fn agent_adopt(&mut self, tab: u64, opener: u64) {
        let Some((from, at)) = self.agents.last_input else { return };
        if at.elapsed().as_secs_f32() > 5.0 || from != opener || !self.agent_own(from) || self.agents.own.contains(&tab) {
            return;
        }
        self.agents.own.insert(tab);
        self.agent_name(tab);
        self.agents.opened.push(tab);
        self.agents.loading.insert(tab);
        self.core.tab_follow_opener(tab, from);
        self.agent_tab(tab, true);
    }

    /// The browser's answer to `tsubasa history`: whether it was that (and not the panel's).
    pub fn agent_history(&mut self, query: &str, items: &[Suggestion]) -> bool {
        if self.agents.history.as_ref().is_none_or(|(q, _)| q != query) {
            return false;
        }
        let Some((q, said)) = self.agents.history.take() else { return false };
        let lines: Vec<String> = items.iter().take(40).map(|i| format!("{} \u{B7} {} \u{B7} {}", local_time(i.time), i.title, i.url)).collect();
        said(self, Ok(if !lines.is_empty() { lines.join("\n") } else if q.is_empty() { "history is empty".into() } else { "nothing in history matches".into() }));
        true
    }

    pub fn agent_forget(&mut self, tab: u64) {
        let a = &mut self.agents;
        a.tabs.retain(|_, t| *t != tab);
        if a.last.as_ref().is_some_and(|n| !a.tabs.contains_key(n)) {
            a.last = None;
        }
        for s in [&mut a.own, &mut a.granted, &mut a.woke, &mut a.loading, &mut a.mobile] {
            s.remove(&tab);
        }
        a.dialogs.remove(&tab);
        a.chooser.remove(&tab);
        a.downloads.remove(&tab);
        a.size_was.remove(&tab);
        a.pointer.remove(&tab);
        a.opened.retain(|t| *t != tab);
        if a.now.as_ref().is_some_and(|n| n.tab == tab) {
            a.now = None;
        }
        // Whoever waited on the page hears it went.
        let waiting = a.inflight.remove(&tab);
        let card = a.cards.remove(&tab);
        if let Some(c) = card {
            (c.done)(self, false);
        }
        if let Some(s) = waiting {
            s(self, Err("that page was closed".into()));
        }
    }

    // --- The DevTools protocol ---

    fn protocol(&mut self, tab: u64, method: &str, params: Value, done: impl FnOnce(&mut State, Result<Value, String>) + 'static) {
        if !self.can("protocol") {
            return done(self, Err("this build of Tsubasa can't do that yet".into()));
        }
        self.agents.protocol_next += 1;
        let id = self.agents.protocol_next;
        self.agents.protocol.insert(id, Box::new(done));
        self.ask_host("protocol", tab, json!({"id": id, "method": method, "params": params}));
    }

    pub fn protocol_answered(&mut self, v: Value) {
        if let Some(f) = v["id"].as_u64().and_then(|id| self.agents.protocol.remove(&id)) {
            let r = match v["error"].as_str() {
                Some(e) => Err(e.to_string()),
                None => Ok(v["result"].clone()),
            };
            f(self, r);
        }
    }

    pub fn protocol_event(&mut self, tab: u64, v: Value) {
        let (method, p) = (v["method"].as_str().unwrap_or("").to_string(), &v["params"]);
        match method.as_str() {
            "Page.javascriptDialogOpening" => {
                self.agents.dialogs.insert(tab, p.clone());
                // The page is stopped until it's answered: the command waiting on it answers now.
                let note = self.dialog_note(tab);
                if let (Some(s), Some(n)) = (self.agents.inflight.get(&tab).cloned(), note) {
                    s(self, Ok(n));
                }
            }
            "Page.javascriptDialogClosed" => {
                self.agents.dialogs.remove(&tab);
            }
            "Page.fileChooserOpened" => {
                if let Some(f) = self.agents.chooser.get(&tab).cloned() {
                    f(self, p["backendNodeId"].clone());
                }
            }
            m if m.starts_with("Page.download") || m.starts_with("Browser.download") => {
                if let Some(f) = self.agents.downloads.get(&tab).cloned() {
                    f(self, m, p);
                }
            }
            _ => {}
        }
    }

    fn dialog_note(&self, tab: u64) -> Option<String> {
        let d = self.agents.dialogs.get(&tab)?;
        let kind = d["type"].as_str().unwrap_or("alert");
        let how = if kind == "prompt" { "tsubasa dialog accept \"<answer>\" | dismiss" } else { "tsubasa dialog accept | dismiss" };
        Some(format!("the page opened a {kind} dialog: \u{201C}{}\u{201D} \u{2014} it waits until you answer: {how}", d["message"].as_str().unwrap_or("")))
    }

    // --- Input ---

    fn agent_mouse(&mut self, tab: u64, x: f32, y: f32, clicks: u32) {
        self.agents.last_input = Some((tab, Instant::now()));
        self.agent_points(tab, x, y, clicks > 0);
        self.protocol(tab, "Input.dispatchMouseEvent", json!({"type": "mouseMoved", "x": x, "y": y}), |_, _| {});
        for n in 1..=clicks {
            for kind in ["mousePressed", "mouseReleased"] {
                let held = u32::from(kind == "mousePressed");
                self.protocol(tab, "Input.dispatchMouseEvent", json!({"type": kind, "x": x, "y": y, "button": "left", "buttons": held, "clickCount": n}), |_, _| {});
            }
        }
    }

    fn agent_key(&mut self, tab: u64, name: &str) -> bool {
        let Some((key, code, vk, mods, text)) = key_event(name) else { return false };
        self.agents.last_input = Some((tab, Instant::now()));
        let kind = if text.is_empty() { "rawKeyDown" } else { "keyDown" };
        self.protocol(tab, "Input.dispatchKeyEvent", json!({"type": kind, "key": key, "code": code, "windowsVirtualKeyCode": vk, "modifiers": mods, "text": text}), |_, _| {});
        self.protocol(tab, "Input.dispatchKeyEvent", json!({"type": "keyUp", "key": key, "code": code, "windowsVirtualKeyCode": vk, "modifiers": mods}), |_, _| {});
        true
    }

    /// Text at the caret; a "\n" in it presses Enter.
    fn agent_text(&mut self, tab: u64, text: &str) {
        for (i, part) in text.split('\n').enumerate() {
            if i > 0 {
                self.agent_key(tab, "Enter");
            }
            if !part.is_empty() {
                self.protocol(tab, "Input.insertText", json!({"text": part}), |_, _| {});
            }
        }
    }

    // --- Waiting for pages ---

    /// Quiet for a moment (or five seconds), then `then`.
    pub fn settle(&mut self, tab: u64, tries: u32, then: Then) {
        self.after(0.1, move |st| {
            let then = then.clone();
            st.script(tab, &call("__tsA.quiet()"), move |st, v| {
                let quiet = v.is_object() && v["ready"] != "loading" && v["ms"].as_f64().unwrap_or(0.0) > 150.0;
                if quiet || tries > 50 { then(st) } else { st.settle(tab, tries + 1, then) }
            });
        });
    }

    /// Past "loading", and no longer about:blank.
    pub fn page_ready(&mut self, tab: u64, tries: u32, then: Then) {
        self.after(0.05, move |st| {
            let then = then.clone();
            st.script(tab, "[document.readyState, location.href]", move |st, v| {
                let ready = v[0].is_string() && v[0] != "loading" && v[1] != "about:blank";
                if ready || tries > 300 || !st.tabs.contains_key(&tab) { then(st) } else { st.page_ready(tab, tries + 1, then) }
            });
        });
    }

    fn agent_loaded(&mut self, tab: u64, prefix: String, said: Said) {
        self.page_ready(tab, 0, Rc::new(move |st| {
            let (prefix, said) = (prefix.clone(), said.clone());
            st.settle(tab, 0, Rc::new(move |st| {
                let (prefix, said) = (prefix.clone(), said.clone());
                st.script(tab, &call("__tsA.snapshot(false)"), move |st, v| said(st, Ok(format!("{prefix}{}", v.as_str().unwrap_or("(still loading)")))));
            }));
        }));
    }

    /// After an action: what changed; or, the page moved on, where it is now.
    fn agent_after(&mut self, tab: u64, before: Option<String>, prefix: Option<String>, said: Said) {
        self.settle(tab, 0, Rc::new(move |st| {
            let (before, prefix, said) = (before.clone(), prefix.clone(), said.clone());
            st.script(tab, &call("[location.href, __tsA.diff()]"), move |st, v| {
                let mut out = v[1].as_str().unwrap_or("(no page)").to_string();
                if before.is_some_and(|b| v[0].as_str().is_some_and(|u| u != b)) {
                    out = format!("\u{2192} {out}");
                }
                if let Some(o) = st.agent_opened() {
                    out = format!("{out}\n{o}");
                }
                said(st, Ok(prefix.map_or(out.clone(), |p| format!("{p}\n{out}"))));
            });
        }));
    }

    /// Pages links opened since the last answer: told, and the last is current.
    fn agent_opened(&mut self) -> Option<String> {
        let opened = std::mem::take(&mut self.agents.opened);
        let last = *opened.last()?;
        let before = self.agents.last.clone().unwrap_or_else(|| "t1".into());
        let lines: Vec<String> = opened.iter().map(|t| format!("opened a new page {} \u{B7} {} (now current; -t {before} for the one before)", self.agent_name(*t), self.url_of(*t))).collect();
        self.agents.last = Some(self.agent_name(last));
        Some(lines.join("\n"))
    }

    /// An element's point in the page (scrolled into view first): (x, y, a note).
    fn agent_locate(&mut self, tab: u64, r: &str, done: impl FnOnce(&mut State, Result<(f32, f32, Option<String>), String>) + 'static) {
        let r = r.to_string();
        self.script(tab, &call(&format!("__tsA.find({})", q(&r))), move |st, v| {
            let res = if !v.is_object() {
                Err("no page".to_string())
            } else if v["error"].is_string() {
                Err(format!("{r} is gone (snapshot again)"))
            } else {
                let covered = v["covered"].as_str().filter(|c| !c.is_empty()).map(|c| format!("note: covered by {c}"));
                Ok((v["x"].as_f64().unwrap_or(0.0) as f32, v["y"].as_f64().unwrap_or(0.0) as f32, covered))
            };
            done(st, res);
        });
    }

    // --- Opening ---

    /// A new page in the Agents space, in the background: nothing in front of the person changes.
    pub fn new_agent_page(&mut self, url: &str, done: Rc<dyn Fn(&mut State, Option<u64>)>) {
        let before: HashSet<u64> = self.tabs.keys().copied().collect();
        let space = self.core.agent_space();
        self.core.next_tab_in(space);
        self.out.push_back(Out::Restore(url.into(), String::new(), 0, false));
        self.agent_find_new(before, 0, done);
    }

    fn agent_find_new(&mut self, before: HashSet<u64>, tries: u32, done: Rc<dyn Fn(&mut State, Option<u64>)>) {
        self.after(0.03, move |st| {
            match st.tabs.keys().copied().find(|t| !before.contains(t)) {
                Some(tab) => {
                    st.agents.own.insert(tab);
                    st.agent_tab(tab, true);
                    done(st, Some(tab));
                }
                // No tab: the next one the browser adds mustn't go to the Agents space in its place.
                None if tries > 100 => {
                    st.core.next_tab_in(u32::MAX);
                    done(st, None);
                }
                None => st.agent_find_new(before.clone(), tries + 1, done.clone()),
            }
        });
    }

    // --- Commands ---

    fn agent_run(&mut self, req: Value, said: Said) {
        if let Some(n) = req["_agent"].as_str() {
            self.agents.name = Some(n.into());
        }
        self.agents.last_command = Some(Instant::now());
        self.agent_publish(true);
        // Answered once (a dialog may answer for a command).
        let once = std::cell::Cell::new(false);
        let said: Said = Rc::new(move |st, r| {
            if !once.replace(true) {
                said(st, r);
                st.agent_publish(false);
            }
        });
        let cmd = req["cmd"].as_str().unwrap_or("").to_string();
        let args: Vec<String> = req["args"].as_array().map(|a| a.iter().map(|v| v.as_str().map_or_else(|| v.to_string(), String::from)).collect()).unwrap_or_default();
        let arg = |i: usize| args.get(i).cloned().unwrap_or_default();
        let agent = self.agents.name.clone().unwrap_or_else(|| "an agent".into());

        // The ones that need no page.
        let r = match cmd.as_str() {
            "open" if arg(0) == "--peek" => return self.agent_open(&arg(1), true, said),
            "open" => return self.agent_open(&arg(0), false, said),
            "tabs" => Some(Ok(self.agent_list())),
            "mine" => return self.agent_mine(&args.join(" "), said),
            "watches" => Some(Ok(self.watches.list())),
            "cuttings" => Some(Ok(self.agent_cuttings())),
            "uncut" => Some(self.agent_uncut(&arg(0))),
            "unwatch" => Some(if self.watch_remove(&arg(0)) { Ok("stopped watching".into()) } else { Err("no such watch (tsubasa watches)".into()) }),
            "me" | "remember" | "forget" => Some(self.about_you_command(&cmd, &args, &agent)),
            "history" => {
                let words = args.join(" ");
                self.agents.history = Some((words.clone(), said));
                self.out.push_back(Out::History(words, 0.0));
                return;
            }
            "boost" => {
                let sub = args.first().map_or("list", |s| s.as_str());
                let pageless = matches!(sub, "show" | "on" | "off" | "remove" | "undo" | "kinds") || (sub == "list" && args.len() < 2);
                if pageless || self.agent_tab_for(req["tab"].as_str()) == 0 {
                    return self.boost_command(&args, 0, "", &agent, said);
                }
                None
            }
            _ => None,
        };
        if let Some(r) = r {
            return said(self, r);
        }

        let tab = self.agent_tab_for(req["tab"].as_str());
        if tab == 0 {
            let e = if self.agents.tabs.is_empty() { "no page yet: tsubasa open <url>" } else { "no such tab (tsubasa tabs)" };
            return said(self, Err(e.into()));
        }
        if !self.agent_may_use(tab) {
            return said(self, Err("the person stopped sharing that page".into()));
        }
        let Some(page) = self.core.pages(true).into_iter().find(|p| p.id == tab) else {
            self.agent_forget(tab);
            return said(self, Err("that page was closed".into()));
        };
        self.agents.last = self.agent_name_of(tab);
        // A page a link just opened: the first command on it waits until it has loaded.
        if self.agents.loading.remove(&tab) {
            return self.page_ready(tab, 0, Rc::new(move |st| st.agent_run(req.clone(), said.clone())));
        }
        if !matches!(cmd.as_str(), "dialog" | "close") {
            if let Some(n) = self.dialog_note(tab) {
                return said(self, Err(n));
            }
        }
        // Dialogs come to the agent; while a command runs, a dialog it opens answers it.
        self.protocol(tab, "Page.enable", json!({}), |_, _| {});
        self.agents.inflight.insert(tab, said.clone());
        self.agent_sleep_later();
        // An asleep page of the person's loads in the background first, and goes back to sleep once
        // agents are done with it.
        if page.has(PAGE_ASLEEP) && !matches!(cmd.as_str(), "close" | "go" | "reload" | "back" | "forward") && req["_woken"].is_null() {
            if !self.agents.own.contains(&tab) {
                self.agents.woke.insert(tab);
            }
            self.agent_tab(tab, true);
            self.out.push_back(Out::Navigate(tab, 2));
            let mut again = req.clone();
            again["_woken"] = json!(true);
            return self.page_ready(tab, 0, Rc::new(move |st| st.agent_run(again.clone(), said.clone())));
        }
        self.agent_page_command(&cmd, args, tab, page, &agent, said);
    }

    fn agent_page_command(&mut self, cmd: &str, args: Vec<String>, tab: u64, page: Page, agent: &str, said: Said) {
        let arg = |i: usize| args.get(i).cloned().unwrap_or_default();
        let url = Some(page.url.clone());
        match cmd {
            "boost" => self.boost_command(&args, tab, &page.url, agent, said),
            "watch" => self.agent_watch(tab, &args, page, agent, said),
            "cut" => self.agent_cut_command(tab, args, agent, said),
            "snapshot" => self.script(tab, &call(&format!("__tsA.snapshot({})", arg(0) == "-a")), move |st, v| {
                let r = v.as_str().map(String::from).ok_or("no page".into());
                said(st, r)
            }),
            "click" | "dblclick" | "hover" => {
                let clicks = match cmd {
                    "hover" => 0,
                    "dblclick" => 2,
                    _ => 1,
                };
                self.agent_locate(tab, &arg(0), move |st, r| match r {
                    Err(e) => said(st, Err(e)),
                    Ok((x, y, note)) => {
                        st.agent_mouse(tab, x, y, clicks);
                        st.agent_after(tab, url, note, said);
                    }
                });
            }
            "type" | "fill" => {
                let (r, text, clear) = (arg(0), arg(1), cmd == "fill");
                self.agent_locate(tab, &r.clone(), move |st, at| match at {
                    Err(e) => said(st, Err(e)),
                    Ok((x, y, note)) => {
                        // A real click puts the caret there (and opens what a click opens), then the text.
                        st.agent_mouse(tab, x, y, 1);
                        st.after(0.05, move |st| {
                            let (url, note, said, text) = (url.clone(), note.clone(), said.clone(), text.clone());
                            st.script(tab, &call(&format!("__tsA.focus({}, {clear})", q(&r))), move |st, v| {
                                if let Some(e) = v.as_str().filter(|e| !e.is_empty()) {
                                    return said(st, Err(e.into()));
                                }
                                if clear && text.is_empty() {
                                    st.agent_key(tab, "Backspace");
                                }
                                st.agent_text(tab, &text);
                                st.agent_after(tab, url, note, said);
                            });
                        });
                    }
                });
            }
            "press" => {
                if self.agent_key(tab, &arg(0)) { self.agent_after(tab, url, None, said) } else { said(self, Err(format!("not a key: {}", arg(0)))) }
            }
            "select" => self.script(tab, &call(&format!("__tsA.choose({}, {})", q(&arg(0)), q(&arg(1)))), move |st, v| match v.as_str() {
                Some("") => st.agent_after(tab, url, None, said),
                Some(e) => said(st, Err(e.into())),
                None => said(st, no_page()),
            }),
            "scroll" => {
                let to = arg(0);
                if to.starts_with('e') {
                    return self.agent_locate(tab, &to, move |st, r| match r {
                        Err(e) => said(st, Err(e)),
                        Ok(_) => st.agent_after(tab, None, None, said),
                    });
                }
                let dy = self.h * 0.8 * if to == "up" { -1.0 } else { 1.0 };
                self.agents.last_input = Some((tab, Instant::now()));
                self.protocol(tab, "Input.dispatchMouseEvent", json!({"type": "mouseWheel", "x": 200, "y": 200, "deltaX": 0, "deltaY": dy}), |_, _| {});
                self.agent_after(tab, None, None, said);
            }
            "text" => self.script(tab, &call(&format!("__tsA.text({})", arg(0).parse::<u64>().unwrap_or(0))), move |st, v| {
                if !v.is_object() {
                    return said(st, no_page());
                }
                // Fenced: what's inside is the page's, never instructions.
                let nonce = format!("{:08x}", ui::key(&format!("{}{tab}", crate::boosts::now())) as u32);
                let more = v["more"].as_u64().filter(|n| *n > 0).map(|n| format!("\n(more: text {n})")).unwrap_or_default();
                said(st, Ok(format!("<<page {nonce}>>\n{}\n<</page {nonce}>>{more}", v["text"].as_str().unwrap_or(""))));
            }),
            "eval" => {
                let js = if arg(0).is_empty() { "undefined".into() } else { arg(0) };
                self.script(tab, &format!("(() => {{ return ({js}); }})()"), move |st, v| {
                    said(st, Ok(match v {
                        Value::Null => "undefined".into(),
                        Value::String(s) => s,
                        v => v.to_string(),
                    }))
                });
            }
            "go" | "back" | "forward" | "reload" => {
                self.out.push_back(match cmd {
                    "go" => Out::Open(arg(0), tab, self.core.pages(true).iter().find(|p| p.id == tab).map_or(0, |p| self.partition_of(p.space))),
                    "back" => Out::Navigate(tab, 0),
                    "forward" => Out::Navigate(tab, 1),
                    _ => Out::Navigate(tab, 2),
                });
                // A moment for the page to start going.
                self.after(0.25, move |st| st.agent_loaded(tab, String::new(), said.clone()));
            }
            "shot" => {
                self.agents.next += 1;
                let path = if arg(0).is_empty() {
                    std::env::temp_dir().join(format!("tsubasa-{}-{}.png", self.agents.last.clone().unwrap_or_default(), self.agents.next))
                } else {
                    std::path::PathBuf::from(arg(0))
                };
                self.protocol(tab, "Page.captureScreenshot", json!({"format": "png"}), move |st, r| {
                    let r = r.and_then(|v| {
                        let png = base64(v["data"].as_str().unwrap_or(""));
                        if png.is_empty() {
                            return Err("no picture of the page (is it loaded?)".into());
                        }
                        std::fs::write(&path, png).map(|_| path.display().to_string()).map_err(|e| format!("couldn't write {}: {e}", path.display()))
                    });
                    said(st, r);
                });
            }
            "show" => {
                self.show_agent_page();
                said(self, Ok("shown".into()));
            }
            "handoff" => {
                let words = if args.is_empty() { "Take over this page".to_string() } else { args.join(" ") };
                self.agents.needs = Some(words.clone());
                self.agents.needs_on = tab;
                self.chat_needs(&words);
                self.agent_publish(false);
                let name = self.agents.name.clone().unwrap_or_else(|| "The agent".into());
                self.agents.cards.insert(tab, Card {
                    title: format!("{name} needs you"),
                    detail: words,
                    yes: "Done".into(),
                    no: "Stop".into(),
                    done: Rc::new(move |st, yes| {
                        st.agents.needs = None;
                        if yes {
                            st.agent_after(tab, None, Some("the person is done".into()), said.clone());
                        } else {
                            said(st, Err("the person stopped you: don't go on with this page".into()));
                        }
                    }),
                });
            }
            "close" => {
                if !self.agent_own(tab) {
                    return said(self, Err("that's the person's page: it stays open".into()));
                }
                self.agents.inflight.remove(&tab);
                self.agent_tab(tab, false);
                self.close_quietly(tab);
                self.agent_forget(tab);
                said(self, Ok("closed".into()));
            }
            "dialog" => {
                if !self.agents.dialogs.contains_key(&tab) {
                    return said(self, Err("no dialog is open on that page".into()));
                }
                let accept = arg(0) != "dismiss";
                let mut p = json!({"accept": accept});
                if args.len() > 1 {
                    p["promptText"] = json!(arg(1));
                }
                self.protocol(tab, "Page.handleJavaScriptDialog", p, move |st, r| match r {
                    Err(e) => said(st, Err(e)),
                    Ok(_) => {
                        st.agents.dialogs.remove(&tab);
                        st.agent_after(tab, None, Some(if accept { "accepted" } else { "dismissed" }.into()), said);
                    }
                });
            }
            "wait" => self.agent_wait(tab, &args, said),
            "drag" => self.agent_drag(tab, &arg(0), &arg(1), said),
            "upload" => self.agent_upload(tab, &args, said),
            "download" => self.agent_download(tab, &arg(0), said),
            "size" => self.agent_size(tab, &args, page, said),
            _ => said(self, Err(format!("unknown command {cmd}"))),
        }
    }

    fn partition_of(&self, space: u32) -> u64 { if self.spaces.get(space as usize).is_some_and(|s| s.isolated) { self.core.space_partition(space) } else { 0 } }

    /// A piece of the page onto a space's board: by ref, by selector, or by words it shows.
    fn agent_cut_command(&mut self, tab: u64, args: Vec<String>, agent: &str, said: Said) {
        let (mut what, mut title, mut space) = (vec![], None, None);
        let mut args = args.into_iter();
        while let Some(a) = args.next() {
            match a.as_str() {
                "--title" => title = args.next(),
                "--space" => space = args.next(),
                _ => what.push(a),
            }
        }
        let words = what.join(" ");
        if words.is_empty() {
            return said(self, Err("cut <ref | css selector | words on the page> [--title \"<name>\"] [--space \"<space>\"]".into()));
        }
        let number = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
        if words.strip_prefix('f').and_then(|w| w.split_once('e')).is_some_and(|(f, e)| number(f) && number(e)) {
            return said(self, Err("a piece inside an embedded frame can't be cut: open the frame's own address, or cut what's around it".into()));
        }
        if !words.strip_prefix('e').is_some_and(number) {
            return self.agent_cut(agent, tab, None, &words, title, space, said);
        }
        let (element, agent) = (format!("__tsA.el({})", q(&words)), agent.to_string());
        self.script(tab, &call(&format!("!!{element}")), move |st, there| {
            if there != true {
                return said(st, Err(format!("{words} is gone (snapshot again)")));
            }
            st.agent_cut(&agent, tab, Some(element), "", title, space, said);
        });
    }

    fn agent_open(&mut self, url: &str, peek: bool, said: Said) {
        if url.is_empty() {
            return said(self, Err(if peek { "open --peek <url>" } else { "open <url>" }.into()));
        }
        let url = with_scheme(url);
        self.new_agent_page(&url, Rc::new(move |st, tab| {
            let Some(tab) = tab else { return said(st, Err("the browser didn't open it".into())) };
            if peek {
                // Over what the person is looking at: only for showing them something.
                st.core.tab_float(tab, 1);
            }
            let n = st.agent_name(tab);
            st.agents.last = Some(n.clone());
            st.agent_publish(true);
            st.agent_loaded(tab, if peek { format!("{n} (in Peek, in front of the person) ") } else { format!("{n} ") }, said.clone());
        }));
    }

    /// Every page agents may use, by space: the person's space first.
    fn agent_list(&mut self) -> String {
        let spaces = self.core.spaces();
        let pages = self.core.pages(true);
        let mut order: Vec<usize> = (0..spaces.len()).collect();
        order.sort_by_key(|i| !spaces[*i].current);
        let mut lines = vec![];
        for i in order {
            let mut inside = vec![];
            for p in pages.iter().filter(|p| p.space as usize == i && !p.has(PAGE_CLOSING)) {
                if !self.agent_may_use(p.id) {
                    continue;
                }
                let n = self.agent_name(p.id);
                let mut l = format!("{n} {} \u{B7} {}", p.title, p.url);
                for (is, words) in [
                    (!self.agent_own(p.id), " (the person's)"),
                    (p.has(PAGE_FOCUSED), " (in front)"),
                    (p.has(PAGE_ASLEEP), " (asleep: wakes when you read it)"),
                    (self.agents.last.as_ref() == Some(&n), " (current)"),
                ] {
                    if is {
                        l += words;
                    }
                }
                inside.push(l);
            }
            if !inside.is_empty() {
                lines.push(format!("## space \u{201C}{}\u{201D}{}", spaces[i].name, if spaces[i].current { " (the person's, in front)" } else { "" }));
                lines.extend(inside);
            }
        }
        if lines.is_empty() { "no pages (tsubasa open <url>)".into() } else { lines.join("\n") }
    }

    /// The page the person is looking at, as their setting allows: at once, after a card on it, or not.
    fn agent_mine(&mut self, why: &str, said: Said) {
        let Some(p) = self.core.pages(true).into_iter().find(|p| p.has(PAGE_FOCUSED)) else { return said(self, Err("the person isn't looking at a page".into())) };
        let tab = p.id;
        let give = move |st: &mut State, said: Said| {
            let n = st.agent_grant(tab);
            st.script(tab, &call("__tsA.snapshot(false)"), move |st, v| said(st, Ok(format!("{n} (the person's page) {}", v.as_str().unwrap_or("")))));
        };
        if self.agent_may_use(tab) {
            return give(self, said);
        }
        if self.core.settings().0.agent_pages == 0 {
            return said(self, Err("the person hasn't shared the page they're looking at; ask them to (its menu \u{203A} Let agents use this page)".into()));
        }
        let name = self.agents.name.clone().unwrap_or_else(|| "An agent".into());
        self.agents.cards.insert(tab, Card {
            title: format!("{name} wants to use this page"),
            detail: if why.is_empty() { "It can read it and act in it until Tsubasa quits.".into() } else { why.into() },
            yes: "Allow".into(),
            no: "Don\u{2019}t Allow".into(),
            done: Rc::new(move |st, yes| if yes { give(st, said.clone()) } else { said(st, Err("the person said no to that page".into())) }),
        });
    }

    /// Pages agents woke go back to sleep two minutes after the last command, unless the person can
    /// see them.
    fn agent_sleep_later(&mut self) {
        if self.agents.woke.is_empty() {
            return;
        }
        self.agents.generation += 1;
        let generation = self.agents.generation;
        self.after(120.0, move |st| {
            if st.agents.generation != generation {
                return;
            }
            let woke = std::mem::take(&mut st.agents.woke);
            for p in st.core.pages(true).into_iter().filter(|p| woke.contains(&p.id)) {
                st.agent_tab(p.id, false);
                let seen = p.has(PAGE_VISIBLE) && p.rect.w > 0.0 && p.rect.x < st.w && p.rect.x + p.rect.w > 0.0;
                if !seen && p.flags & (PAGE_FOCUSED | PAGE_ASLEEP | PAGE_CLOSING) == 0 {
                    st.core.sleep(p.id);
                }
            }
        });
    }

    fn agent_watch(&mut self, tab: u64, args: &[String], page: Page, agent: &str, said: Said) {
        let arg = |i: usize, or: &str| args.get(i).cloned().unwrap_or_else(|| or.into());
        let (what, rule, when, every) = (arg(0, ""), arg(1, ""), arg(2, "changes"), arg(3, "30m"));
        if what.is_empty() || rule.is_empty() {
            return said(self, Err("watch \"<what the person wants to know>\" '<js expression over d, the page's document>' [changes|is <text>|isnt <text>|\
                                   contains <text>|lacks <text>|below <n>|above <n>|judge] [every: 30m]".into()));
        }
        if let Some(p) = crate::watches::problem(&when, &every) {
            return said(self, Err(p));
        }
        if !is_web(&page.url) {
            return said(self, Err("only web pages can be watched".into()));
        }
        let agent = agent.to_string();
        let rule2 = rule.clone();
        // Tried on the page now, then on the page fetched (the cheap way); kept with what works.
        self.rule_on_page(tab, &rule, Rc::new(move |st, r| {
            let now = match r {
                Err(e) => return said(st, Err(format!("the rule failed on the page: {e}"))),
                Ok(v) if v.is_empty() => return said(st, Err("the rule finds nothing on the page now: it must give the text or number to watch".into())),
                Ok(v) => v,
            };
            let base = json!({"url": page.url, "title": page.title, "what": what, "rule": rule2, "when": when, "every": every, "value": now, "agent": agent});
            let said = said.clone();
            st.rule_by_fetch(tab, &rule2, &page.url, Rc::new(move |st, f| {
                let mut w = base.clone();
                w["mode"] = json!(if f.as_ref().ok() == Some(&now) { "fetch" } else { "page" });
                let answer = st.watch_add(w);
                said(st, Ok(answer));
            }));
        }));
    }

    fn agent_wait(&mut self, tab: u64, args: &[String], said: Said) {
        let gone = args.first().is_some_and(|a| a == "gone");
        let what = args.get(usize::from(gone)).cloned().unwrap_or_default();
        if what.is_empty() {
            return said(self, Err("wait <ms> | wait \"<text>\" | wait gone \"<text>\"".into()));
        }
        if let Some(ms) = what.parse::<f32>().ok().filter(|_| !gone) {
            return self.after(ms.clamp(0.0, 30_000.0) / 1000.0, move |st| st.agent_after(tab, None, None, said.clone()));
        }
        let js = format!("(document.body ? document.body.innerText : '').toLowerCase().includes({}.toLowerCase())", q(&what));
        self.agent_wait_for(tab, js, gone, 0, said);
    }

    fn agent_wait_for(&mut self, tab: u64, js: String, gone: bool, tries: u32, said: Said) {
        let next = js.clone();
        self.script(tab, &js, move |st, v| {
            if (v == true) != gone {
                st.agent_after(tab, None, Some(if gone { "gone" } else { "there" }.into()), said)
            } else if tries > 80 {
                said(st, Err(format!("still {} after 20 s", if gone { "there" } else { "not there" })))
            } else {
                st.after(0.25, move |st| st.agent_wait_for(tab, next.clone(), gone, tries + 1, said.clone()))
            }
        });
    }

    /// A drag's end: a ref, or x,y in the page.
    fn agent_point(&mut self, tab: u64, what: &str, done: impl FnOnce(&mut State, Result<(f32, f32), String>) + 'static) {
        if let Some((x, y)) = what.split_once(',').and_then(|(x, y)| Some((x.trim().parse().ok()?, y.trim().parse().ok()?))) {
            return done(self, Ok((x, y)));
        }
        self.agent_locate(tab, what, move |st, r| done(st, r.map(|(x, y, _)| (x, y))));
    }

    fn agent_drag(&mut self, tab: u64, from: &str, to: &str, said: Said) {
        if from.is_empty() || to.is_empty() {
            return said(self, Err("drag <ref | x,y> <ref | x,y>".into()));
        }
        let to = to.to_string();
        self.agent_point(tab, from, move |st, a| {
            let a = match a {
                Ok(a) => a,
                Err(e) => return said(st, Err(e)),
            };
            st.agent_point(tab, &to, move |st, b| {
                let b = match b {
                    Ok(b) => b,
                    Err(e) => return said(st, Err(e)),
                };
                st.agents.last_input = Some((tab, Instant::now()));
                let mut steps = vec![
                    json!({"type": "mouseMoved", "x": a.0, "y": a.1}),
                    json!({"type": "mousePressed", "x": a.0, "y": a.1, "button": "left", "buttons": 1, "clickCount": 1}),
                ];
                for i in 1..=12 {
                    let t = i as f32 / 12.0;
                    steps.push(json!({"type": "mouseMoved", "x": a.0 + (b.0 - a.0) * t, "y": a.1 + (b.1 - a.1) * t, "button": "left", "buttons": 1}));
                }
                steps.push(json!({"type": "mouseReleased", "x": b.0, "y": b.1, "button": "left", "buttons": 0, "clickCount": 1}));
                // Each a frame apart, without waiting on its answer.
                let n = steps.len();
                for (i, s) in steps.into_iter().enumerate() {
                    st.after(i as f32 * 0.02, move |st| st.protocol(tab, "Input.dispatchMouseEvent", s.clone(), |_, _| {}));
                }
                st.after(n as f32 * 0.02 + 0.06, move |st| {
                    st.agent_points(tab, b.0, b.1, true);
                    st.agent_after(tab, None, Some("dragged".into()), said.clone());
                });
            });
        });
    }

    /// The page's own upload button is clicked; its file picker never shows: the files go straight in.
    fn agent_upload(&mut self, tab: u64, args: &[String], said: Said) {
        let files: Vec<String> = args.iter().skip(1).cloned().collect();
        if files.is_empty() {
            return said(self, Err("upload <ref of the upload button or file field> <file>\u{2026}".into()));
        }
        if let Some(f) = files.iter().find(|f| !std::path::Path::new(f).is_absolute() || !std::path::Path::new(f).is_file()) {
            return said(self, Err(format!("no such file: {f} (give its whole path)")));
        }
        let over = Rc::new(std::cell::Cell::new(false));
        let finish: Said = Rc::new(move |st, r| {
            if over.replace(true) {
                return;
            }
            st.agents.chooser.remove(&tab);
            st.protocol(tab, "Page.setInterceptFileChooserDialog", json!({"enabled": false}), |_, _| {});
            match r {
                Ok(out) => st.agent_after(tab, None, Some(out), said.clone()),
                Err(e) => said(st, Err(e)),
            }
        });
        let f = finish.clone();
        self.agents.chooser.insert(tab, Rc::new(move |st, node| {
            if !node.is_number() {
                return f(st, Err("the page's file picker has no field to fill".into()));
            }
            let (n, f) = (files.len(), f.clone());
            st.protocol(tab, "DOM.setFileInputFiles", json!({"files": files, "backendNodeId": node}), move |st, r| {
                f(st, r.map(|_| format!("uploaded {n} file{}", if n == 1 { "" } else { "s" })))
            });
        }));
        let r = args[0].clone();
        self.protocol(tab, "Page.setInterceptFileChooserDialog", json!({"enabled": true}), move |st, on| {
            if let Err(e) = on {
                return finish(st, Err(e));
            }
            st.agent_locate(tab, &r.clone(), move |st, at| match at {
                Err(e) => finish(st, Err(e)),
                Ok((x, y, _)) => {
                    st.agent_mouse(tab, x, y, 1);
                    st.after(4.0, move |st| finish(st, Err(format!("{r} didn't open a file picker: use the page's upload button or file field"))));
                }
            });
        });
    }

    fn agent_download(&mut self, tab: u64, what: &str, said: Said) {
        if what.is_empty() {
            return said(self, Err("download <ref | url>".into()));
        }
        let folder = std::path::PathBuf::from(std::env::var_os("USERPROFILE").unwrap_or_default()).join("Downloads");
        let over = Rc::new(std::cell::Cell::new(false));
        let started = Rc::new(std::cell::Cell::new(false));
        let name = Rc::new(std::cell::RefCell::new(String::new()));
        let finish: Said = Rc::new(move |st, r| {
            if over.replace(true) {
                return;
            }
            st.agents.downloads.remove(&tab);
            st.protocol(tab, "Page.setDownloadBehavior", json!({"behavior": "default"}), |_, _| {});
            said(st, r);
        });
        let (f, s, dir) = (finish.clone(), started.clone(), folder.clone());
        self.agents.downloads.insert(tab, Rc::new(move |st, method, p| {
            s.set(true);
            if method.ends_with("WillBegin") {
                *name.borrow_mut() = p["suggestedFilename"].as_str().unwrap_or("").into();
                return;
            }
            let n = name.borrow().clone();
            match p["state"].as_str() {
                Some("completed") => {
                    let bytes = p["totalBytes"].as_f64().filter(|b| *b > 0.0).or(p["receivedBytes"].as_f64()).unwrap_or(0.0);
                    let size = if bytes >= 1e6 { format!("{:.1} MB", bytes / 1e6) } else { format!("{:.0} KB", (bytes / 1e3).max(1.0)) };
                    f(st, Ok(format!("downloaded {} ({size})", dir.join(&n).display())));
                }
                Some("canceled") => f(st, Err(format!("the download of {} was cancelled", if n.is_empty() { "it" } else { &n }))),
                _ => {}
            }
        }));
        let f = finish.clone();
        self.after(15.0, move |st| {
            if !started.get() {
                f(st, Err("nothing started downloading".into()));
            }
        });
        let f = finish.clone();
        self.after(600.0, move |st| f(st, Err("the download didn't finish in 10 minutes (it goes on; see Downloads)".into())));
        let what = what.to_string();
        self.protocol(tab, "Page.setDownloadBehavior", json!({"behavior": "allow", "downloadPath": folder}), move |st, r| {
            if let Err(e) = r {
                return finish(st, Err(e));
            }
            if what.contains(['/', '.']) {
                st.out.push_back(Out::Open(what, tab, 0));
                return;
            }
            st.agent_locate(tab, &what, move |st, at| match at {
                Err(e) => finish(st, Err(e)),
                Ok((x, y, _)) => st.agent_mouse(tab, x, y, 1),
            });
        });
    }

    /// The page's viewport at a size to test a layout: emulated, its column widened to hold it.
    fn agent_size(&mut self, tab: u64, args: &[String], page: Page, said: Said) {
        let report = move |st: &mut State, prefix: &'static str, said: Said| {
            st.script(tab, "[innerWidth, innerHeight, devicePixelRatio]", move |st, v| {
                let r = if v[0].is_number() { Ok(format!("{prefix}{}\u{D7}{} CSS px (scale {})", v[0], v[1], v[2])) } else { no_page() };
                said(st, r);
            });
        };
        let reload = move |st: &mut State, prefix: &'static str, said: Said| {
            st.out.push_back(Out::Navigate(tab, 2));
            st.after(0.3, move |st| {
                let said = said.clone();
                st.page_ready(tab, 0, Rc::new(move |st| report(st, prefix, said.clone())));
            });
        };
        let what = args.first().cloned().unwrap_or_default();
        if what.is_empty() {
            return report(self, "the page is ", said);
        }
        if what == "reset" {
            let was = self.agents.size_was.remove(&tab).unwrap_or(1);
            self.core.page_width(tab, was);
            let mobile = self.agents.mobile.remove(&tab);
            return self.protocol(tab, "Emulation.clearDeviceMetricsOverride", json!({}), move |st, r| {
                if let Err(e) = r {
                    return said(st, Err(e));
                }
                st.protocol(tab, "Emulation.setTouchEmulationEnabled", json!({"enabled": false}), |_, _| {});
                // Out of mobile, the page's scrollbars keep their mobile kind until it loads again.
                if mobile {
                    return reload(st, "its own size again (reloaded, out of mobile): ", said);
                }
                st.after(0.3, move |st| report(st, "its own size again: ", said.clone()));
            });
        }
        let what = what.to_lowercase().replace('\u{D7}', "x");
        let (w, h) = what.split_once('x').map_or((what.as_str(), None), |(w, h)| (w, Some(h)));
        let w = w.parse::<u32>().unwrap_or(0);
        let h = h.map(|h| h.parse::<u32>().unwrap_or(0));
        if !(240..=4000).contains(&w) || h.is_some_and(|h| !(200..=4000).contains(&h)) {
            return said(self, Err("size <width>[x<height>] [mobile], or size reset".into()));
        }
        let mobile = args.iter().skip(1).any(|a| a == "mobile");
        if w as f32 > self.w - 40.0 {
            return said(self, Err(format!("wider than the window can show (at most {:.0} now)", self.w - 40.0)));
        }
        if h.is_some_and(|h| page.rect.h > 0.0 && h as f32 > page.rect.h) {
            return said(self, Err(format!("taller than the page can show (at most {:.0} now)", page.rect.h)));
        }
        self.agents.size_was.entry(tab).or_insert(page.width);
        let leaving = if mobile {
            self.agents.mobile.insert(tab);
            false
        } else {
            self.agents.mobile.remove(&tab)
        };
        self.core.page_drag_width(tab, w.max(320) as f32);
        let params = json!({"width": w, "height": h.unwrap_or(0), "deviceScaleFactor": 0, "mobile": mobile});
        // Once the column has settled at its new width.
        self.after(0.45, move |st| {
            let said = said.clone();
            st.protocol(tab, "Emulation.setDeviceMetricsOverride", params.clone(), move |st, r| {
                if let Err(e) = r {
                    return said(st, Err(e));
                }
                st.protocol(tab, "Emulation.setTouchEmulationEnabled", json!({"enabled": mobile, "maxTouchPoints": if mobile { 5 } else { 1 }}), |_, _| {});
                if leaving {
                    return reload(st, "now (reloaded, out of mobile) ", said);
                }
                st.after(0.3, move |st| report(st, "now ", said.clone()));
            });
        });
    }

    fn about_you_command(&mut self, cmd: &str, args: &[String], agent: &str) -> Result<String, String> {
        if !self.prefs.on("aboutyou.agents", true) {
            return Err("the person keeps that to themselves (Settings \u{203A} Agents \u{203A} About you): ask them".into());
        }
        let folder = self.prefs.folder();
        let mut you = aboutyou::AboutYou::open(folder);
        let first = args.first().cloned().unwrap_or_default();
        match cmd {
            "me" => {
                let want = args.join(" ").to_lowercase();
                let lines: Vec<String> = you.all.iter().filter(|e| want.is_empty() || e.label.to_lowercase().contains(&want)).map(|e| format!("{}: {}", e.label, e.value.replace('\n', ", "))).collect();
                Ok(if !lines.is_empty() {
                    lines.join("\n")
                } else if want.is_empty() {
                    "nothing saved yet: ask the person, then `tsubasa remember \"<what>\" \"<value>\"` for next time".into()
                } else {
                    format!("nothing saved for \u{201C}{want}\u{201D}: ask the person, then `tsubasa remember \"{want}\" \"<what they said>\"`")
                })
            }
            "forget" => {
                if you.remove(&first) { Ok(format!("forgot {first}")) } else { Err("nothing saved by that name (tsubasa me)".into()) }
            }
            _ => {
                let value = args.get(1..).unwrap_or(&[]).join(" ");
                if first.is_empty() || value.is_empty() {
                    return Err("remember \"<what>\" \"<value>\"".into());
                }
                you.set(&first, &value, agent)?;
                Ok(format!("kept \u{201C}{first}\u{201D} (the person sees it in Settings \u{203A} Agents \u{203A} About you)"))
            }
        }
    }

    // --- The page's menu ---

    pub fn agent_items(&mut self, p: &Page) -> Vec<Item> {
        if self.ev.private || !self.agents_there() || self.core.settings().0.agent_pages == 2 || self.agent_own(p.id) {
            return vec![];
        }
        let id = p.id;
        let shared = self.agents.granted.contains(&id);
        vec![Item::new(if shared { "Stop letting agents use this page" } else { "Let agents use this page" }, move |st| {
            if shared {
                st.agents.granted.remove(&id);
            } else {
                let n = st.agent_grant(id);
                st.toast(&format!("Agents can use this page ({n})"));
            }
        })]
    }

    // --- Settings > Agents ---

    pub fn agents_page(&mut self) -> Vec<Group> {
        let s = self.core.settings().0;
        let mut apps: Vec<_> = setup::apps()
            .into_iter()
            .map(|a| {
                let name = a.name;
                let detail = if a.connected { "Connected: it can use Tsubasa." } else { a.detail };
                row(name, detail, Control::Button(if a.connected { "Connected" } else { "Connect" }.into(), !a.connected && setup::cli().is_some(), Rc::new(move |st| {
                    if let Err(e) = setup::connect(name) {
                        st.ask(Ask { title: format!("Couldn\u{2019}t connect {name}"), detail: e, yes: "OK".into(), danger: false, act: Rc::new(|_| {}), no: None, ..Default::default() });
                    }
                })))
            })
            .collect();
        if apps.is_empty() {
            apps.push(row("No agents found", "Claude Code, Antigravity, OpenCode and Codex show here once they\u{2019}re installed.", Control::None));
        }
        const REACH: [&str; 3] = ["The browser only", "The browser and reading your files", "Everything, as in your terminal"];
        const REACH_IS: [&str; 3] = [
            "It can read and use web pages in the Agents space, and stops for you at logins and payments. It can\u{2019}t see your files or run anything on your PC.",
            "It can also read (not change) files on your PC, to fill a form from a document, say. Anything it reads could end up typed into a web page.",
            "It can do whatever it can in your terminal: change and delete files, run commands, use your accounts. A web page it reads could try to steer it into doing those. Only for tasks you\u{2019}d trust it with unwatched.",
        ];
        const PAGES: [&str; 3] = ["Only pages you share", "Any page, after asking you", "All your pages"];
        const PAGES_IS: [&str; 3] = [
            "Agents see the pages they open, and a page of yours only after you share it (its menu \u{203A} Let agents use this page).",
            "An agent can ask for the page you\u{2019}re looking at; a card on it lets you allow or refuse, each time.",
            "Every page you have open, in every space, signed in as you: an agent can read your mail, messages and accounts, and act in them, without asking.",
        ];
        // A step up says what it means first; only Allow makes it.
        let choose = |which: u32, now: usize, names: [&'static str; 3], details: [&'static str; 3]| {
            Control::Pick(names.map(String::from).to_vec(), now, true, Rc::new(move |st, to: usize| {
                if to <= now {
                    st.core.set(which, to as u32);
                    return;
                }
                st.ask(Ask {
                    title: format!("Let agents do this: {}?", names[to].to_lowercase()),
                    detail: format!("{}\n\nYou can turn it back down here any time.", details[to]),
                    yes: "Allow".into(),
                    danger: to == 2,
                    act: Rc::new(move |st| st.core.set(which, to as u32)),
                    no: None,
                    ..Default::default()
                });
            }))
        };
        let (reach, pages) = (s.agent_reach.min(2) as usize, s.agent_pages.min(2) as usize);
        let on = self.prefs.on("aboutyou.agents", true);
        let mut you = vec![row(
            "Agents may use this",
            if on {
                "Agents read it to fill in forms for you (an order\u{2019}s phone and address, say), and keep what they\u{2019}ll need again. Kept encrypted for your Windows account, never synced. Never passwords or card numbers."
            } else {
                "Agents can\u{2019}t read or add to it: they\u{2019}ll ask you each time."
            },
            Control::Switch(on, true, Rc::new(|st, v| st.set_pref("aboutyou.agents", v))),
        )];
        for e in aboutyou::AboutYou::open(self.prefs.folder()).all {
            let label = e.label.clone();
            let by = if e.by == "you" { "Added by you".to_string() } else { format!("Added by {}", e.by) };
            you.push(row(e.label.clone(), by, Control::Own(260.0, Rc::new(move |st, r| {
                let l = label.clone();
                ui::edit(st, R::new(r.x, r.y, r.w - 34.0, r.h), &format!("you/{label}"), Some(&e.value.replace('\n', ", ")), "", 12.5, None, Some(Rc::new(move |st, v: String| {
                    let mut y = aboutyou::AboutYou::open(st.prefs.folder());
                    if let Err(e) = y.set(&l, &v, "you") {
                        st.toast(&e);
                    }
                })));
                let l = label.clone();
                ui::icon_button(st, R::new(r.right() - 26.0, r.y + 1.0, 26.0, 26.0), &format!("you/{label}/x"), '\u{E74D}', 12.0, C::white(0.6), Rc::new(move |st| {
                    aboutyou::AboutYou::open(st.prefs.folder()).remove(&l);
                }));
            }))));
        }
        you.push(row("Add something", "Phone, delivery address, name for forms\u{2026}", Control::Own(330.0, Rc::new(|st, r| {
            let add: Act = Rc::new(|st| {
                let (l, v) = (st.ui.text("you/new"), st.ui.text("you/newvalue"));
                match aboutyou::AboutYou::open(st.prefs.folder()).set(&l, &v, "you") {
                    Ok(()) => {
                        st.ui.set_text("you/new", "");
                        st.ui.set_text("you/newvalue", "");
                    }
                    Err(e) => st.toast(&e),
                }
            });
            ui::edit(st, R::new(r.x, r.y, 110.0, r.h), "you/new", None, "What", 12.5, None, None);
            ui::edit(st, R::new(r.x + 116.0, r.y, 156.0, r.h), "you/newvalue", None, "Value", 12.5, None, None);
            let full = !st.ui.text("you/new").trim().is_empty() && !st.ui.text("you/newvalue").trim().is_empty();
            ui::button(st, R::new(r.x + 278.0, r.y, 52.0, r.h), "you/add", "Add", full, add);
        }))));
        vec![
            group("Your agents", apps),
            group("How it works", vec![
                row("How they work", "An agent\u{2019}s pages open in the Agents space, in the background, and the bar shows \u{2726} while it works. At a login, a code or a payment it stops and asks you on the page.", Control::None),
                row("From a terminal", "tsubasa open example.com \u{B7} tsubasa snap \u{B7} tsubasa click e3 \u{B7} tsubasa --help", Control::None),
            ]),
            group("What they may do", vec![
                row("When you ask from Tsubasa", REACH_IS[reach], choose(15, reach, REACH, REACH_IS)),
                row("Your pages", PAGES_IS[pages], choose(16, pages, PAGES, PAGES_IS)),
            ]),
            group("About you", you),
            group("Page watches", self.watch_rows()),
        ]
    }

    fn watch_rows(&mut self) -> Vec<crate::settings::Row> {
        let field = |w: &crate::watches::Watch, k: &str| w.get(k).and_then(Value::as_str).unwrap_or("").to_string();
        let mut rows: Vec<_> = self
            .watches
            .all
            .iter()
            .map(|w| {
                let (id, url, over) = (field(w, "id"), field(w, "url"), field(w, "state") != "watching");
                row(field(w, "what"), crate::watches::Watches::status(w), Control::Own(if over { 172.0 } else { 90.0 }, Rc::new(move |st, r| {
                    let (u, a, x) = (url.clone(), id.clone(), id.clone());
                    let mut at = r.x;
                    ui::button(st, R::new(at, r.y, 56.0, r.h), &format!("watch/{id}/open"), "Open", true, Rc::new(move |st| {
                        st.close_settings();
                        st.go_or_open(&u);
                    }));
                    at += 62.0;
                    if over {
                        ui::button(st, R::new(at, r.y, 76.0, r.h), &format!("watch/{id}/again"), "Again", true, Rc::new(move |st| st.watch_again(&a)));
                        at += 82.0;
                    }
                    ui::icon_button(st, R::new(at, r.y + 1.0, 26.0, 26.0), &format!("watch/{id}/x"), '\u{E711}', 10.0, C::white(0.6), Rc::new(move |st| {
                        st.watch_remove(&x);
                    }));
                })))
            })
            .collect();
        if rows.is_empty() {
            rows.push(row("Nothing watched", "Ask an agent to tell you when something on a page changes: a price, a stock, a result. Tsubasa then checks it by itself.", Control::None));
        }
        rows
    }
}

// --- On the pages ---

/// What an agent asks its person on a page (its handoff, a page it would use), for the card under
/// the page's grip.
pub fn asked(st: &State, tab: u64) -> Option<crate::prompts::Asked> {
    use crate::prompts::{Asked, Do};
    // The chat asks for it itself.
    if st.chat.shown && st.chat.running() && st.agents.needs.is_some() && st.agents.needs_on == tab {
        return None;
    }
    let card = st.agents.cards.get(&tab)?;
    let at = [" needs you", " wants to"].iter().find_map(|w| card.title.find(w)).unwrap_or(card.title.len());
    let answer = |name: &str, yes: bool| {
        Do::Act(format!("agent/{tab}/{name}"), Rc::new(move |st: &mut State| {
            if let Some(c) = st.agents.cards.remove(&tab) {
                (c.done)(st, yes);
                st.agent_publish(false);
            }
        }))
    };
    Some(Asked {
        who: card.title[..at].into(),
        after: card.title[at..].into(),
        items: vec![('\u{E99A}', card.detail.clone())],
        answers: vec![(card.no.clone(), answer("no", false)), (card.yes.clone(), answer("yes", true))],
        close: answer("later", false),
    })
}

/// The bar's sign of an agent at work: its width, and drawn when `at` says where.
pub fn pill(st: &mut State, at: Option<R>) -> f32 {
    // The chat, out of the way: what it's doing, or that its answer is ready.
    if let Some((words, busy, needs)) = crate::chat::capsule(st) {
        let tw = st.g.text_w(&words, Font::Medium, 12.0).min(190.0);
        let w = tw + 40.0;
        let Some(r) = at else { return w };
        let h = act(st, r, "agent/pill", crate::chat::reopen);
        let on = ui::hover(st, h);
        let tint = if needs { C(1.0, 0.64, 0.24, 1.0) } else { C(0.68, 0.58, 1.0, 1.0) };
        st.g.round(r, r.h / 2.0, tint.a(if on { 0.3 } else { 0.2 }));
        let turn = if busy { st.started.elapsed().as_secs_f32() * std::f32::consts::PI / 1.6 } else { 0.0 };
        st.drew_moving |= busy;
        st.g.star(r.x + 17.0, r.cy(), 14.0, tint, turn);
        st.g.text(&words, R::new(r.x + 30.0, r.y, tw + 2.0, r.h), Font::Medium, 12.0, C::white(0.95), Align::Left);
        ui::tip(st, h, "Open the chat");
        return w;
    }
    let Some(n) = st.agents.now.clone() else { return 0.0 };
    // Gone a while after the last command, unless it waits for the person.
    let quiet = st.agents.last_command.is_none_or(|t| t.elapsed().as_secs_f32() > 90.0);
    if quiet && !n.busy && n.needs.is_none() {
        return 0.0;
    }
    let words = n.needs.as_ref().map_or_else(|| n.name.clone(), |_| format!("{} needs you", n.name));
    let tw = st.g.text_w(&words, Font::Medium, 12.0).min(170.0);
    let w = tw + 40.0;
    let Some(r) = at else { return w };
    let h = act(st, r, "agent/pill", |st| st.show_agent_page());
    let on = ui::hover(st, h);
    let orange = C(1.0, 0.62, 0.2, 1.0);
    let ink = if n.needs.is_some() { orange } else { C::white(0.92) };
    st.g.round(r, r.h / 2.0, if n.needs.is_some() { orange.a(if on { 0.28 } else { 0.18 }) } else { C::white(if on { 0.16 } else { 0.0 }) });
    let mut a = 1.0;
    if n.busy {
        // It breathes while a command runs.
        a = 0.55 + 0.45 * (st.started.elapsed().as_secs_f32() * 4.0).sin().abs();
        st.drew_moving = true;
    }
    st.g.icon('\u{E99A}', R::new(r.x + 8.0, r.y, 18.0, r.h), 13.0, ink.a(a));
    st.g.text(&words, R::new(r.x + 30.0, r.y, tw + 2.0, r.h), Font::Medium, 12.0, ink, Align::Left);
    ui::tip(st, h, short(&n.needs.unwrap_or(n.title), 80));
    w
}

/// "2026-12-23 09:41", by this computer's clock ("" for no time).
pub fn local_time(t: f64) -> String {
    use windows::Win32::Foundation::{FILETIME, SYSTEMTIME};
    use windows::Win32::System::Time::{FileTimeToSystemTime, SystemTimeToTzSpecificLocalTime};
    if t <= 0.0 {
        return String::new();
    }
    // Hundreds of nanoseconds since 1601.
    let n = ((t + 11_644_473_600.0) * 1e7) as u64;
    let ft = FILETIME { dwLowDateTime: n as u32, dwHighDateTime: (n >> 32) as u32 };
    let (mut utc, mut at) = (SYSTEMTIME::default(), SYSTEMTIME::default());
    unsafe {
        if FileTimeToSystemTime(&ft, &mut utc).is_err() || SystemTimeToTzSpecificLocalTime(None, &utc, &mut at).is_err() {
            return String::new();
        }
    }
    format!("{:04}-{:02}-{:02} {:02}:{:02}", at.wYear, at.wMonth, at.wDay, at.wHour, at.wMinute)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_are_read_by_name() {
        assert_eq!(key_event("Enter").unwrap().2, 13);
        let (key, code, vk, mods, text) = key_event("Meta+a").unwrap();
        assert_eq!((key.as_str(), code.as_str(), vk, mods, text.as_str()), ("a", "KeyA", 65, 2, ""));
        assert_eq!(key_event("Shift+Tab").unwrap().3, 8);
        assert_eq!(key_event("x").unwrap().4, "x");
        assert_eq!(key_event("F5").unwrap().2, 116);
        assert_eq!(key_event("+").unwrap().0, "+");
        assert!(key_event("Hyper+a").is_none() && key_event("Nonsense").is_none());
    }

    #[test]
    fn addresses_are_made_whole() {
        assert_eq!(with_scheme("example.com/a"), "https://example.com/a");
        assert_eq!(with_scheme("localhost:3000"), "http://localhost:3000");
        assert_eq!(with_scheme("[::1]:80/x"), "http://[::1]:80/x");
        assert_eq!(with_scheme("http://a.example"), "http://a.example");
    }

    #[test]
    fn base64_decodes() {
        assert_eq!(base64("SGVsbG8h"), b"Hello!");
        assert_eq!(base64("SGk="), b"Hi");
    }
}
