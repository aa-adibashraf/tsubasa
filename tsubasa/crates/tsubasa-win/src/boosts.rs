//! Boosts: the person's own changes to sites, seen only in their Tsubasa (tsubasa_boosts.mm; the
//! design is docs/boosts-design.md). A boost keeps what it's for beside its code, and checks that
//! say whether it still works, so an agent can make it and repair it when the site changes.
//!
//! Kinds: `style` (CSS), `zap` (elements hidden, picked by hand or by selector), `script`
//! (JavaScript run when the page is ready) and `action` (JavaScript an agent runs on request).
//! Where: a site, a path on it (`github.com/*/pulls`), a kind of page (`kind:recipe`) or `*`.
//!
//! The browser runs a page's script as it commits (`page_script`); one that doesn't ask for it has
//! it run once the page has loaded. Kept in `Boosts.json`, the same file the Mac keeps.

use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use serde_json::{Map, Value, json};

use crate::cards::host_of;
use crate::core::*;
use crate::extras::is_web;
use crate::gfx::{Align, C, Font, R};
use crate::prefs::write_whole;
use crate::settings::{Control, Group, Row, button, group, row};
use crate::ui::{self, Act, Ask, Item, act};
use crate::win::State;

const RUNTIME: &str = include_str!("boost_runtime.js");
const ZAPPER: &str = include_str!("boost_zapper.js");
const KINDS: [&str; 5] = ["recipe", "article", "product", "video", "discussion"];
/// What a version of a boost is made of.
const PARTS: [&str; 8] = ["css", "js", "checks", "scope", "intent", "name", "kind", "sensitive"];

pub type Boost = Map<String, Value>;
/// What a command came to.
pub type Said = Rc<dyn Fn(&mut State, Result<String, String>)>;

#[derive(Default)]
pub struct Boosts {
    path: Option<std::path::PathBuf>,
    pub all: Vec<Boost>,
    next: u64,
    /// What each page said of itself: applied, kind, ms, errors.
    state: HashMap<u64, Value>,
    /// A page's loads, to drop checks that come back late.
    epoch: HashMap<u64, u64>,
    /// Pages showing the original.
    peek: HashSet<u64>,
    pub editor: Option<Editor>,
}

/// Writing one by hand.
#[derive(Clone, Default)]
pub struct Editor {
    id: Option<String>,
    tab: u64,
    url: String,
    script: bool,
    /// An action keeps being one.
    action: bool,
    sensitive: bool,
    said: String,
    wrong: bool,
}

pub fn now() -> f64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0) }

fn text<'a>(b: &'a Boost, k: &str) -> &'a str { b.get(k).and_then(Value::as_str).unwrap_or("") }
fn yes(b: &Boost, k: &str) -> bool { b.get(k).and_then(Value::as_bool).unwrap_or(false) }
fn list<'a>(b: &'a Boost, k: &str) -> &'a [Value] { b.get(k).and_then(Value::as_array).map(|v| v.as_slice()).unwrap_or(&[]) }
fn quoted(s: &str) -> String { Value::from(s).to_string() }

pub fn short(s: &str, n: usize) -> String {
    let s = s.replace('\n', " ");
    if s.chars().count() > n { s.chars().take(n - 1).chain(Some('\u{2026}')).collect() } else { s }
}

/// `*` is any run of characters; case doesn't matter.
fn glob(pattern: &[u8], s: &[u8]) -> bool {
    match pattern.first() {
        None => s.is_empty(),
        Some(b'*') => (0..=s.len()).any(|i| glob(&pattern[1..], &s[i..])),
        Some(c) => s.first().is_some_and(|x| x.eq_ignore_ascii_case(c)) && glob(&pattern[1..], &s[1..]),
    }
}

/// A path pattern over path and query: `/watch` also means `/watch?v=...`, and what's under it.
fn path_matches(pattern: &str, path: &str) -> bool {
    let p = pattern.as_bytes();
    if glob(p, path.as_bytes()) {
        return true;
    }
    !pattern.ends_with('*') && path.char_indices().any(|(i, c)| matches!(c, '?' | '#' | '/') && glob(p, &path.as_bytes()[..i]))
}

/// Whether a scope (not a kind: the page judges those) covers a page.
pub fn covers(scope: &str, url: &str) -> bool {
    if scope == "*" {
        return is_web(url);
    }
    if scope.starts_with("kind:") {
        return false;
    }
    let (site, path) = scope.split_once('/').map_or((scope, None), |(s, p)| (s, Some(format!("/{p}"))));
    let site = site.to_lowercase();
    let site = site.strip_prefix("www.").unwrap_or(&site);
    let host = host_of(url);
    if host.is_empty() || (host != site && !host.ends_with(&format!(".{site}"))) {
        return false;
    }
    let Some(path) = path.filter(|p| p != "/*" && p != "/") else { return true };
    let after = url.split_once("://").map_or("", |x| x.1);
    let here = after.find(['/', '?']).map_or("/", |i| &after[i..]);
    path_matches(&path, here.split('#').next().unwrap_or("/"))
}

pub fn scope_problem(scope: &str) -> Option<String> {
    if scope.is_empty() {
        return Some("a scope: a site (youtube.com), a path on it (github.com/*/pulls), kind:recipe|article|product|video|discussion, or *".into());
    }
    if scope == "*" {
        return None;
    }
    if let Some(k) = scope.strip_prefix("kind:") {
        return (!KINDS.contains(&k)).then(|| format!("no such kind of page: {k} ({})", KINDS.join(" ")));
    }
    if scope.contains("://") {
        return Some("a scope is a site without https:// (youtube.com, github.com/*/pulls)".into());
    }
    let site = scope.split('/').next().unwrap_or("");
    (!site.contains('.') && site != "localhost").then(|| format!("\u{201C}{site}\u{201D} isn\u{2019}t a site"))
}

fn css_for_zaps(zaps: &[Value]) -> String { zaps.iter().filter_map(Value::as_str).map(|s| format!("{s} {{ display: none !important; }}\n")).collect() }

/// What a boost may do, in words.
pub fn permissions(b: &Boost) -> &'static str {
    match text(b, "kind") {
        "style" | "zap" => "changes how the page looks",
        "action" => "runs on the page when an agent asks",
        _ if yes(b, "sensitive") => "runs code on the page, sign-in pages too",
        _ => "runs code on the page (not on sign-in pages)",
    }
}

/// A boost as the page's script takes it.
fn for_page(b: &Boost, any_page: bool) -> Value {
    let checks: Vec<&str> = list(b, "checks").iter().map(|c| c["js"].as_str().unwrap_or("false")).collect();
    let kind = if any_page { "" } else { text(b, "scope").strip_prefix("kind:").unwrap_or("") };
    json!({
        "id": text(b, "id"), "css": text(b, "css"), "js": if text(b, "kind") == "script" { text(b, "js") } else { "" },
        "kind": kind, "checks": checks, "sensitive": yes(b, "sensitive"),
    })
}

fn runtime(list: &[Value]) -> String { RUNTIME.replacen("LIST", &Value::from(list).to_string(), 1) }

impl Boosts {
    pub fn open(folder: Option<std::path::PathBuf>) -> Boosts {
        let path = folder.map(|f| f.join("Boosts.json"));
        let read = path.as_ref().and_then(|p| std::fs::read(p).ok()).and_then(|b| serde_json::from_slice::<Value>(&b).ok()).unwrap_or(Value::Null);
        let all = read["boosts"].as_array().map(|a| a.iter().filter(|b| b["id"].is_string()).filter_map(|b| b.as_object().cloned()).collect()).unwrap_or_default();
        Boosts { path, all, next: read["next"].as_u64().unwrap_or(1).max(1), ..Boosts::default() }
    }
    fn save(&self) {
        if let Some(p) = &self.path {
            write_whole(p, &serde_json::to_vec_pretty(&json!({"boosts": self.all, "next": self.next})).unwrap_or_default());
        }
    }
    pub fn find(&self, id: &str) -> Option<&Boost> { self.all.iter().find(|b| !id.is_empty() && (text(b, "id") == id || text(b, "action") == id)) }
    fn find_mut(&mut self, id: &str) -> Option<&mut Boost> { self.all.iter_mut().find(|b| !id.is_empty() && (text(b, "id") == id || text(b, "action") == id)) }
    fn new_id(&mut self) -> String {
        self.next += 1;
        format!("b{}", self.next - 1)
    }
    /// The ones that may run on a page: on, and covering it (or a kind, judged in the page).
    fn for_url(&self, url: &str) -> Vec<&Boost> {
        if !is_web(url) {
            return vec![];
        }
        self.all.iter().filter(|b| yes(b, "on") && text(b, "kind") != "action").filter(|b| text(b, "scope").starts_with("kind:") || covers(text(b, "scope"), url)).collect()
    }
    /// The script a page gets as it commits.
    pub fn page_script(&self, url: &str) -> Option<String> {
        let list: Vec<Value> = self.for_url(url).into_iter().map(|b| for_page(b, false)).collect();
        (!list.is_empty()).then(|| runtime(&list))
    }
    fn line(&self, b: &Boost) -> String {
        let name = if text(b, "kind") == "action" { format!("{} (action {})", text(b, "name"), text(b, "action")) } else { text(b, "name").into() };
        format!(
            "{} [{}{}] {} \u{B7} {} \u{B7} {name}: {}",
            text(b, "id"),
            if yes(b, "on") { "on" } else { "off" },
            if text(b, "status") == "broken" { " BROKEN" } else { "" },
            text(b, "kind"),
            text(b, "scope"),
            short(text(b, "intent"), 90)
        )
    }
    fn show(&self, b: &Boost) -> String {
        let mut s = format!("{}\nwhat it's for: {}\nmay: {}\n", self.line(b), text(b, "intent"), permissions(b));
        if text(b, "status") == "broken" {
            s += &format!("broken on {}: failing {}\n", b["broken"]["url"].as_str().unwrap_or(""), failing(b));
        }
        let zaps: Vec<&str> = list(b, "zaps").iter().filter_map(Value::as_str).collect();
        if !zaps.is_empty() {
            s += &format!("hides: {}\n", zaps.join(" , "));
        }
        if !text(b, "css").is_empty() && text(b, "kind") != "zap" {
            s += &format!("css:\n{}\n", text(b, "css"));
        }
        if !text(b, "js").is_empty() {
            s += &format!("js:\n{}\n", text(b, "js"));
        }
        for c in list(b, "checks") {
            s += &format!("check \u{201C}{}\u{201D}: {}\n", c["what"].as_str().unwrap_or(""), c["js"].as_str().unwrap_or(""));
        }
        s + &format!("versions kept: {}", list(b, "versions").len())
    }
    fn list_for(&self, url: Option<&str>) -> String {
        let here: Option<Vec<&str>> = url.map(|u| self.for_url(u).iter().map(|b| text(b, "id")).collect());
        let lines: Vec<String> = self
            .all
            .iter()
            .filter(|b| here.as_ref().is_none_or(|h| h.contains(&text(b, "id")) || (text(b, "kind") == "action" && covers(text(b, "scope"), url.unwrap_or("")))))
            .map(|b| self.line(b))
            .collect();
        match (lines.is_empty(), url) {
            (true, Some(_)) => "no boosts for this page".into(),
            (true, None) => "no boosts yet".into(),
            _ => lines.join("\n"),
        }
    }
    /// How a page's grip shows them: (how many, whether one is broken, whether the original shows).
    pub fn on_tab(&self, tab: u64) -> Option<(usize, bool, bool)> {
        let applied = self.state.get(&tab)?["applied"].as_array()?;
        let broken = applied.iter().filter_map(Value::as_str).any(|id| self.find(id).is_some_and(|b| text(b, "status") == "broken"));
        (!applied.is_empty()).then(|| (applied.len(), broken, self.peek.contains(&tab)))
    }
    pub fn forget(&mut self, tab: u64) {
        self.state.remove(&tab);
        self.epoch.remove(&tab);
        self.peek.remove(&tab);
    }
    /// A file to share: no versions, no state.
    fn export(&self) -> Vec<u8> {
        let out: Vec<Value> = self
            .all
            .iter()
            .map(|b| {
                let keep = ["name", "intent", "scope", "kind", "css", "js", "zaps", "checks", "action", "sensitive"];
                Value::Object(b.iter().filter(|(k, _)| keep.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect())
            })
            .collect();
        serde_json::to_vec_pretty(&json!({"tsubasaBoosts": 1, "boosts": out})).unwrap_or_default()
    }
}

/// The boosts in a shared file (None: it isn't one).
fn read_file(bytes: &[u8]) -> Option<Vec<Boost>> {
    let v: Value = serde_json::from_slice(bytes).ok()?;
    let ok = |b: &&Boost| !text(b, "name").is_empty() && scope_problem(text(b, "scope")).is_none() && ["style", "zap", "script", "action"].contains(&text(b, "kind"));
    Some(v["boosts"].as_array()?.iter().filter_map(Value::as_object).filter(ok).cloned().collect())
}

fn failing(b: &Boost) -> String {
    b.get("broken").and_then(|x| x["failed"].as_array()).map(|a| a.iter().filter_map(Value::as_str).collect::<Vec<_>>().join("; ")).filter(|s| !s.is_empty()).unwrap_or_else(|| "its checks".into())
}

/// The version before a change, kept for Undo (the last 10).
fn keep_version(b: &mut Boost, by: &str) {
    let mut v: Boost = PARTS.iter().filter_map(|k| b.get(*k).map(|x| (k.to_string(), x.clone()))).collect();
    v.insert("at".into(), json!(now()));
    v.insert("by".into(), json!(by));
    let mut vs = list(b, "versions").to_vec();
    vs.push(Value::Object(v));
    let over = vs.len().saturating_sub(10);
    vs.drain(..over);
    b.insert("versions".into(), json!(vs));
}

/// Changed: whatever was wrong with it is to be seen again.
fn afresh(b: &mut Boost, status: &str) {
    b.insert("status".into(), json!(status));
    b.remove("fails");
    b.remove("broken");
    b.insert("changed".into(), json!(now()));
}

impl State {
    fn boosts_saved(&mut self) {
        self.boosts.save();
        self.apply_boosts();
    }

    /// The boosts as they are now, into every open page (a script boost turned off stays until the
    /// page loads again).
    pub fn apply_boosts(&mut self) {
        for p in self.core.pages(true) {
            if !is_web(&p.url) || p.has(PAGE_ASLEEP) {
                continue;
            }
            let had = self.boosts.on_tab(p.id).is_some();
            let js = match self.boosts.page_script(&p.url) {
                Some(js) => js,
                None if had => runtime(&[]),
                None => continue,
            };
            self.script(p.id, &js, |_, _| {});
            if self.boosts.peek.contains(&p.id) {
                self.script(p.id, "__tsb.setPeek(true)", |_, _| {});
            }
            self.boost_state(p.id);
        }
    }

    fn boost_state(&mut self, tab: u64) {
        self.script(tab, "globalThis.__tsb && __tsb.state ? __tsb.state() : null", move |st, v| {
            if v.is_object() {
                st.boosts.state.insert(tab, v);
            } else {
                st.boosts.state.remove(&tab);
            }
        });
    }

    /// A page has loaded, or shows another address: its boosts looked at once it has settled.
    pub fn boosts_loaded(&mut self, tab: u64, fresh: bool) {
        let url = self.url_of(tab);
        if fresh {
            self.boosts.peek.remove(&tab);
        }
        if !is_web(&url) {
            self.boosts.state.remove(&tab);
            return;
        }
        if !self.can("page-script") {
            if let Some(js) = self.boosts.page_script(&url) {
                self.script(tab, &js, |_, _| {});
            }
        }
        let e = self.boosts.epoch.entry(tab).or_insert(0);
        *e += 1;
        let epoch = *e;
        if self.boosts.for_url(&url).is_empty() {
            self.boosts.state.remove(&tab);
            return;
        }
        self.after(1.5, move |st| {
            if st.boosts.epoch.get(&tab) == Some(&epoch) {
                st.boost_state(tab);
                st.boost_check(tab, epoch, true);
            }
        });
    }

    /// A page's checks: failing ones are tried again a few seconds later (pages that fill in
    /// late); still failing, it counts.
    fn boost_check(&mut self, tab: u64, epoch: u64, again: bool) {
        self.script(tab, "globalThis.__tsb && __tsb.check ? __tsb.check() : null", move |st, v| {
            let Some(results) = v.as_object().filter(|_| st.boosts.epoch.get(&tab) == Some(&epoch)) else { return };
            let failed = results.values().any(|r| r.as_array().is_some_and(|a| a.iter().any(|x| x != true)));
            if failed && again {
                st.after(4.0, move |st| {
                    if st.boosts.epoch.get(&tab) == Some(&epoch) {
                        st.boost_check(tab, epoch, false);
                    }
                });
                return;
            }
            let url = st.url_of(tab);
            st.boosts_checked(results, &url);
        });
    }

    /// Two loads failing in a row: broken.
    fn boosts_checked(&mut self, results: &Map<String, Value>, url: &str) {
        let mut dirty = false;
        let mut broke = None;
        for (id, r) in results {
            let Some(b) = self.boosts.find_mut(id) else { continue };
            let r = r.as_array().cloned().unwrap_or_default();
            let failed: Vec<String> = list(b, "checks").iter().zip(&r).filter(|(_, r)| **r != true).map(|(c, _)| c["what"].as_str().unwrap_or("a check").to_string()).collect();
            b.insert("checked".into(), json!(now()));
            let fails = b.get("fails").and_then(Value::as_u64).unwrap_or(0);
            if failed.is_empty() {
                dirty |= text(b, "status") == "broken" || fails > 0;
                b.insert("status".into(), json!("ok"));
                b.remove("fails");
                b.remove("broken");
                continue;
            }
            dirty = true;
            b.insert("fails".into(), json!(fails + 1));
            if fails + 1 >= 2 && text(b, "status") != "broken" {
                b.insert("status".into(), json!("broken"));
                b.insert("broken".into(), json!({"url": url, "at": now(), "failed": failed}));
                broke = Some(text(b, "name").to_string());
            }
        }
        if dirty {
            self.boosts.save();
        }
        if let Some(name) = broke {
            self.toast(&format!("Boost broke: {}", short(&name, 30)));
        }
    }

    // --- Changing them ---

    pub fn boost_on(&mut self, id: &str, on: bool) {
        if let Some(b) = self.boosts.find_mut(id).filter(|b| yes(b, "on") != on) {
            b.insert("on".into(), json!(on));
            self.boosts_saved();
        }
    }

    pub fn boost_remove(&mut self, id: &str) -> bool {
        let n = self.boosts.all.len();
        self.boosts.all.retain(|b| text(b, "id") != id && (id.is_empty() || text(b, "action") != id));
        if self.boosts.all.len() == n {
            return false;
        }
        self.boosts_saved();
        true
    }

    pub fn boost_undo(&mut self, id: &str) -> bool {
        let Some(b) = self.boosts.find_mut(id) else { return false };
        let mut vs = list(b, "versions").to_vec();
        let Some(v) = vs.pop() else { return false };
        for k in PARTS {
            match v.get(k) {
                Some(x) => b.insert(k.into(), x.clone()),
                None => b.remove(k),
            };
        }
        b.insert("versions".into(), json!(vs));
        afresh(b, "new");
        self.boosts_saved();
        true
    }

    // --- Hide elements ---

    /// The person points at what to hide in the page (boost_zapper.js); what they picked is asked
    /// for until they're done.
    pub fn boost_zap(&mut self, tab: u64) {
        let url = self.url_of(tab);
        if !is_web(&url) {
            return;
        }
        self.core.focus(tab);
        self.out.push_back(crate::win::Out::Activate(tab, true));
        self.script(tab, ZAPPER, move |st, v| {
            if v == "zapping" {
                st.poll_zap(tab, 0);
            }
        });
    }

    fn poll_zap(&mut self, tab: u64, tries: u32) {
        self.after(0.3, move |st| {
            st.script(tab, "globalThis.__tsb && __tsb.zap ? __tsb.zap : null", move |st, v| {
                // The page went (closed, or another loaded): nothing kept.
                if !v.is_object() {
                    return;
                }
                if v["done"] != true {
                    if tries < 3000 {
                        st.poll_zap(tab, tries + 1);
                    }
                } else if v["keep"] == true {
                    let picked = v["selectors"].as_array().cloned().unwrap_or_default();
                    st.zapped(tab, picked);
                }
            });
        });
    }

    fn zapped(&mut self, tab: u64, picked: Vec<Value>) {
        let site = host_of(&self.url_of(tab));
        if picked.is_empty() || site.is_empty() {
            return;
        }
        // One per site: new picks join it (a new version).
        let at = self.boosts.all.iter().position(|b| text(b, "kind") == "zap" && text(b, "scope") == site && text(b, "made") == "you");
        let i = match at {
            Some(i) => {
                keep_version(&mut self.boosts.all[i], "you");
                i
            }
            None => {
                let id = self.boosts.new_id();
                let b = json!({"id": id, "name": format!("Hidden on {site}"), "scope": site, "kind": "zap", "on": true, "made": "you", "created": now()});
                self.boosts.all.push(b.as_object().cloned().unwrap_or_default());
                self.boosts.all.len() - 1
            }
        };
        let b = &mut self.boosts.all[i];
        let mut zaps = list(b, "zaps").to_vec();
        for s in picked {
            if !zaps.contains(&s) {
                zaps.push(s);
            }
        }
        b.insert("css".into(), json!(css_for_zaps(&zaps)));
        b.insert("intent".into(), json!(format!("Hide {} thing{} on {site} (picked by hand)", zaps.len(), if zaps.len() == 1 { "" } else { "s" })));
        // Still working: at least one of them is still on the site's pages.
        let any: Vec<String> = zaps.iter().map(|s| format!("d.querySelector({s})")).collect();
        b.insert("checks".into(), json!([{"what": "what it hides is still on the page", "js": any.join(" || ")}]));
        b.insert("zaps".into(), json!(zaps));
        afresh(b, "new");
        // The picker's own sheet gives way to the boost's.
        self.script(
            tab,
            "(() => { const B = globalThis.__tsb; if (B && B.zapSheet) { document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== B.zapSheet); B.zapSheet = null; } })()",
            |_, _| {},
        );
        self.boosts_saved();
        self.toast(&format!("Hidden on {site}"));
    }

    /// The page as its site made it, or boosted again.
    pub fn boost_peek(&mut self, tab: u64) {
        let on = !self.boosts.peek.remove(&tab);
        if on {
            self.boosts.peek.insert(tab);
        }
        self.script(tab, &format!("globalThis.__tsb && __tsb.setPeek ? __tsb.setPeek({on}) : null"), move |st, _| st.boost_state(tab));
    }

    // --- Trying one on a page ---

    /// Applied with the page's other boosts, its checks run a moment later. `done` gets what's
    /// wrong (None: it works) and what the page said.
    fn try_boost(&mut self, tab: u64, url: &str, boost: &Boost, done: Rc<dyn Fn(&mut State, Option<String>, Value)>) {
        const BUSY: &str = "the page didn't answer (it may be busy or have navigated): try again";
        let id = text(boost, "id").to_string();
        let try_id = format!("try-{}", if id.is_empty() { "new" } else { &id });
        let mut b = boost.clone();
        b.insert("id".into(), json!(try_id));
        // One being edited doesn't also run as it was.
        let mut all: Vec<Value> = self.boosts.for_url(url).into_iter().filter(|x| text(x, "id") != id).map(|x| for_page(x, false)).collect();
        all.push(for_page(&b, true));
        let js = runtime(&all);
        // Its code must at least compile.
        let mut compile = String::from("(() => { const bad = [];");
        match text(&b, "kind") {
            "script" => compile += &format!(" try {{ new Function('d', {}); }} catch (e) {{ bad.push('js: ' + e.message); }}", quoted(text(&b, "js"))),
            // Actions may await.
            "action" => {
                compile += &format!(
                    " try {{ new (Object.getPrototypeOf(async function () {{}}).constructor)('d', 'args', {}); }} catch (e) {{ bad.push('js: ' + e.message); }}",
                    quoted(text(&b, "js"))
                )
            }
            _ => {}
        }
        for c in list(&b, "checks") {
            let (js, what) = (quoted(c["js"].as_str().unwrap_or("")), quoted(c["what"].as_str().unwrap_or("")));
            compile += &format!(" try {{ new Function('d', 'return (' + {js} + ');'); }} catch (e) {{ bad.push('check \u{201C}' + {what} + '\u{201D}: ' + e.message); }}");
        }
        if !text(&b, "css").is_empty() {
            compile += &format!(" try {{ new CSSStyleSheet().replaceSync({}); }} catch (e) {{ bad.push('css: ' + e.message); }}", quoted(text(&b, "css")));
        }
        compile += " return bad.join('\\n'); })()";
        self.script(tab, &compile, move |st, bad| {
            // It always answers a string: none means the page is busy or gone.
            match bad.as_str() {
                None => return done(st, Some(BUSY.into()), Value::Null),
                Some("") => {}
                Some(bad) => return done(st, Some(bad.into()), Value::Null),
            }
            if text(&b, "kind") == "action" {
                return done(st, None, Value::Null); // runs only when asked
            }
            st.script(tab, &js, move |st, _| {
                st.after(0.8, move |st| {
                    let (b, done, try_id) = (b.clone(), done.clone(), try_id.clone());
                    st.script(tab, "({check: __tsb.check(), state: __tsb.state()})", move |st, v| {
                        if !v.is_object() {
                            return done(st, Some(BUSY.into()), Value::Null);
                        }
                        let state = v["state"].clone();
                        if let Some(e) = state["errors"][&try_id].as_str() {
                            return done(st, Some(format!("it failed on the page: {e}")), state.clone());
                        }
                        let r = v["check"][&try_id].as_array().cloned().unwrap_or_default();
                        let failed: Vec<&str> = list(&b, "checks").iter().zip(&r).filter(|(_, r)| **r != true).filter_map(|(c, _)| c["what"].as_str()).collect();
                        let problem = (!failed.is_empty()).then(|| format!("applied, but its checks fail here: {} (fix the boost or the check)", failed.join("; ")));
                        done(st, problem, state)
                    });
                });
            });
        });
    }

    /// Keeps a boost that was made or edited; its id.
    fn keep_boost(&mut self, b: Boost, by: &str, status: &str) -> String {
        let id = text(&b, "id").to_string();
        if let Some(kept) = self.boosts.find_mut(&id) {
            keep_version(kept, by);
            let versions = kept.remove("versions");
            // What it no longer has goes (a hidden-elements boost edited into plain CSS).
            for k in ["css", "js", "zaps"] {
                kept.remove(k);
            }
            kept.extend(b);
            kept.extend(versions.map(|v| ("versions".to_string(), v)));
            afresh(kept, status);
            self.boosts_saved();
            return id;
        }
        let mut b = b;
        let id = self.boosts.new_id();
        b.insert("id".into(), json!(id));
        b.insert("made".into(), json!(by));
        b.insert("created".into(), json!(now()));
        afresh(&mut b, status);
        self.boosts.all.push(b);
        self.boosts_saved();
        id
    }

    // --- The agent's commands (`tsubasa boost ...`) ---

    /// Page-less ones answer at once; the rest use the page `tab`, at `url`.
    pub fn boost_command(&mut self, args: &[String], tab: u64, url: &str, agent: &str, said: Said) {
        const NONE: &str = "no such boost (tsubasa boost list)";
        let sub = args.first().map_or("list", |s| s.as_str());
        let id = args.get(1).cloned().unwrap_or_default();
        let there = self.boosts.find(&id).is_some();
        let r = match sub {
            "list" if args.len() < 2 => Ok(self.boosts.list_for(None)),
            "show" => self.boosts.find(&id).map(|b| self.boosts.show(b)).ok_or(NONE.to_string()),
            "on" | "off" | "remove" | "undo" if !there => Err(NONE.into()),
            "on" | "off" => {
                self.boost_on(&id, sub == "on");
                Ok(format!("{id} is {sub}"))
            }
            "remove" => {
                self.boost_remove(&id);
                Ok(format!("removed {id}"))
            }
            "undo" => {
                if self.boost_undo(&id) {
                    Ok(format!("{id} is back to its version before\n{}", self.boosts.find(&id).map(|b| self.boosts.line(b)).unwrap_or_default()))
                } else {
                    Err("no earlier version kept".into())
                }
            }
            "kinds" => Ok(format!("kinds of page (kind:<name> as a scope): {}. Judged from the page's schema.org data (JSON-LD, microdata) and og:type.", KINDS.join(" "))),
            _ if tab == 0 || !is_web(url) => Err("that needs a web page: tsubasa open <url> first (or -t <page>)".into()),
            "list" => Ok(self.boosts.list_for(Some(url))),
            "actions" => {
                let lines: Vec<String> = self
                    .boosts
                    .all
                    .iter()
                    .filter(|b| text(b, "kind") == "action" && yes(b, "on") && covers(text(b, "scope"), url))
                    .map(|b| format!("{}: {}", text(b, "action"), if text(b, "intent").is_empty() { text(b, "name") } else { text(b, "intent") }))
                    .collect();
                Ok(if lines.is_empty() { "no actions for this page".into() } else { lines.join("\n") })
            }
            "act" => return self.boost_act(&args[1..], tab, url, said),
            "check" => {
                let Some(b) = self.boosts.find(&id).cloned() else { return said(self, Err(NONE.into())) };
                return self.try_boost(tab, url, &b, Rc::new(move |st, p, _| said(st, p.map_or_else(|| Ok(format!("{id} works on this page: its checks pass")), Err))));
            }
            "add" | "edit" | "try" => match self.boost_from(sub, &args[1..], url) {
                Ok(b) => return self.boost_make(sub == "edit", sub == "try", b, tab, url, agent, said),
                Err(e) => Err(e),
            },
            _ => Err("boost list [here] | show <id> | add \"<name>\" <scope> --intent \"<their words>\" [--css \u{2026}] [--zap <selector>]\u{2026} [--js \u{2026}] \
                      [--check \"<what>\" '<js over d>']\u{2026} [--sensitive] | edit <id> [same flags] | try [same flags] | check <id> | on|off|remove|undo <id> | \
                      actions | act <name> [args\u{2026}] | kinds"
                .into()),
        };
        said(self, r)
    }

    /// A boost from a command's words and flags.
    fn boost_from(&self, sub: &str, args: &[String], url: &str) -> Result<Boost, String> {
        let mut words: Vec<&String> = vec![];
        let mut f = Boost::new();
        let (mut checks, mut zaps) = (vec![], vec![]);
        let mut i = 0;
        while i < args.len() {
            let a = &args[i];
            let next = args.get(i + 1);
            match a.strip_prefix("--") {
                None => words.push(a),
                Some("sensitive") => {
                    f.insert("sensitive".into(), json!(true));
                }
                Some("check") => {
                    let (Some(what), Some(js)) = (next, args.get(i + 2)) else {
                        return Err("--check \"<what it means>\" '<js expression over d, true while the boost works>'".into());
                    };
                    checks.push(json!({"what": what, "js": js}));
                    i += 2;
                }
                Some(k) => {
                    let v = next.ok_or(format!("{a} needs a value"))?;
                    match k {
                        "zap" => zaps.push(json!(v)),
                        // Long code in pieces, added to what's there.
                        "more-css" | "more-js" => {
                            let had = text(&f, k).to_string();
                            f.insert(k.into(), json!(format!("{had}{v}\n")));
                        }
                        "css" | "js" | "intent" | "name" | "scope" | "kind" | "action" => {
                            f.insert(k.into(), json!(v));
                        }
                        _ => return Err(format!("no such flag: {a}")),
                    }
                    i += 1;
                }
            }
            i += 1;
        }
        let mut b;
        if sub == "edit" {
            b = words.first().and_then(|id| self.boosts.find(id)).cloned().ok_or("edit <id> [flags]: no such boost (tsubasa boost list)")?;
            if let Some(name) = words.get(1) {
                b.insert("name".into(), json!(name));
            }
        } else {
            b = json!({"id": "new", "on": true}).as_object().cloned().unwrap_or_default();
            for (k, v) in ["name", "scope"].iter().zip(&words) {
                b.insert(k.to_string(), json!(v));
            }
        }
        for (k, v) in f {
            if let Some(k) = k.strip_prefix("more-") {
                let had = text(&b, k).to_string();
                let gap = if had.is_empty() { "" } else { "\n" };
                b.insert(k.into(), json!(format!("{had}{gap}{}", v.as_str().unwrap_or(""))));
            } else {
                b.insert(k, v);
            }
        }
        if !checks.is_empty() {
            b.insert("checks".into(), json!(checks));
        }
        if !zaps.is_empty() {
            let mut all = if sub == "edit" { list(&b, "zaps").to_vec() } else { vec![] };
            all.extend(zaps);
            all.dedup();
            b.insert("zaps".into(), json!(all));
        }
        if text(&b, "scope") == "here" {
            b.insert("scope".into(), json!(host_of(url)));
        }
        if text(&b, "kind").is_empty() {
            let k = if !text(&b, "action").is_empty() {
                "action"
            } else if !text(&b, "js").is_empty() {
                "script"
            } else if !list(&b, "zaps").is_empty() && text(&b, "css").is_empty() {
                "zap"
            } else {
                "style"
            };
            b.insert("kind".into(), json!(k));
        }
        let kind = text(&b, "kind").to_string();
        match kind.as_str() {
            "zap" if list(&b, "zaps").is_empty() => return Err("a zap boost needs --zap '<selector>' (one per thing to hide)".into()),
            "zap" => {
                let css = css_for_zaps(list(&b, "zaps"));
                b.insert("css".into(), json!(css));
            }
            "style" if text(&b, "css").is_empty() => return Err("a style boost needs --css".into()),
            "script" | "action" if text(&b, "js").is_empty() => return Err("it needs --js".into()),
            "style" | "script" | "action" => {}
            _ => return Err("--kind style|zap|script|action".into()),
        }
        if kind == "action" {
            let name = text(&b, "action");
            let plain = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit();
            if !(2..=49).contains(&name.len()) || !name.starts_with(plain) || !name.chars().all(|c| plain(c) || "_.-".contains(c)) {
                return Err("an action needs --action <name> (like github.approve: lowercase, dots)".into());
            }
            if self.boosts.all.iter().any(|x| text(x, "action") == name && text(x, "id") != text(&b, "id")) {
                return Err("there's an action by that name already".into());
            }
        }
        if sub != "try" {
            if text(&b, "name").is_empty() {
                return Err("add \"<name>\" <scope> \u{2026}: a short name the person will see".into());
            }
            if text(&b, "intent").is_empty() {
                return Err("--intent \"<what it's for, in the person's words>\": it's what a repair works from".into());
            }
            if let Some(p) = scope_problem(text(&b, "scope")) {
                return Err(p);
            }
            if kind != "action" && list(&b, "checks").is_empty() {
                return Err("at least one --check \"<what>\" '<js expression over d, true while the boost works>' (say what it does, \
                            not that the code ran: e.g. !d.querySelector('ytd-reel-shelf-renderer')?.checkVisibility())"
                    .into());
            }
            if !text(&b, "scope").starts_with("kind:") && !covers(text(&b, "scope"), url) {
                return Err(format!("try it on a page it's for: this one ({}) isn't covered by {}", host_of(url), text(&b, "scope")));
            }
        }
        Ok(b)
    }

    #[allow(clippy::too_many_arguments)]
    fn boost_make(&mut self, edit: bool, trying: bool, b: Boost, tab: u64, url: &str, agent: &str, said: Said) {
        let agent = agent.to_string();
        let kept = b.clone();
        self.try_boost(tab, url, &b, Rc::new(move |st, problem, state| {
            if let Some(p) = problem {
                return said(st, Err(p));
            }
            let cost = state["ms"][format!("try-{}", text(&kept, "id"))].as_f64().map(|ms| format!(" ({ms:.1} ms)")).unwrap_or_default();
            if trying {
                return said(st, Ok(format!("applied to this page only{cost}; checks pass. Look with `snap`/`shot`; `boost add` keeps it.")));
            }
            let id = st.keep_boost(kept.clone(), &agent, "ok");
            let open = st.core.pages(true).iter().filter(|p| covers(text(&kept, "scope"), &p.url)).count();
            let where_ = if text(&kept, "kind") == "action" {
                "Agents run it with `tsubasa boost act`.".to_string()
            } else if open > 0 {
                format!("Applied to {open} open page{}.", if open == 1 { "" } else { "s" })
            } else {
                String::new()
            };
            said(st, Ok(format!(
                "{} {id}{cost}: checks pass. {where_} The person sees it in the page's menu \u{203A} Boosts and Settings \u{203A} Boosts{}.",
                if edit { "updated" } else { "kept" },
                if edit { "; `boost undo` goes back" } else { "" }
            )))
        }));
    }

    fn boost_act(&mut self, args: &[String], tab: u64, url: &str, said: Said) {
        let b = args.first().and_then(|n| self.boosts.find(n)).filter(|b| text(b, "kind") == "action").cloned();
        let Some(b) = b else { return said(self, Err("no such action here (tsubasa boost actions)".into())) };
        if !yes(&b, "on") {
            return said(self, Err("that action is turned off (the person's Settings \u{203A} Boosts)".into()));
        }
        if !covers(text(&b, "scope"), url) {
            return said(self, Err(format!("that action is for {}, not this page", text(&b, "scope"))));
        }
        // It may be async and the browser's runner doesn't wait: its answer lands in a global.
        let key = format!("a{}", ui::key(&format!("{}{}", now(), text(&b, "id"))));
        let js = format!(
            "(() => {{ const B = globalThis.__tsb || (globalThis.__tsb = {{ran: {{}}, peek: false}}); B.acts = B.acts || {{}}; B.acts['{key}'] = null; \
             (async () => {{ try {{ const r = await (new Function('d', 'args', 'return (async () => {{' + {} + '}})()'))(document, {}); \
             return r === undefined ? 'done' : (typeof r === 'string' ? r : JSON.stringify(r)); }} catch (e) {{ return 'error: ' + e.message; }} }})()\
             .then(v => {{ B.acts['{key}'] = String(v); }}); return 1; }})()",
            quoted(text(&b, "js")),
            json!(args.get(1..).unwrap_or(&[]))
        );
        self.script(tab, &js, |_, _| {});
        self.poll_action(tab, key, 0, said);
    }

    fn poll_action(&mut self, tab: u64, key: String, tries: u32, said: Said) {
        self.after(0.2, move |st| {
            let (said, key) = (said.clone(), key.clone());
            st.script(tab, &format!("globalThis.__tsb && __tsb.acts ? __tsb.acts['{key}'] : null"), move |st, v| match v.as_str() {
                Some(v) => said(st, v.strip_prefix("error: ").map_or_else(|| Ok(v.to_string()), |e| Err(e.to_string()))),
                None if tries >= 100 => said(st, Err("the action didn't finish in 20 s".into())),
                None => st.poll_action(tab, key, tries + 1, said),
            });
        });
    }

    // --- The page's Boosts menu ---

    pub fn boost_items(&mut self, p: &Page) -> Vec<Item> {
        if !self.can("script") {
            return vec![];
        }
        let tab = p.id;
        let state = self.boosts.state.get(&tab).cloned().unwrap_or_default();
        let applied: Vec<&str> = state["applied"].as_array().map(|a| a.iter().filter_map(Value::as_str).collect()).unwrap_or_default();
        let kind = state["kind"].as_str().map(|k| format!("kind:{k}")).unwrap_or_default();
        let here: Vec<Boost> = self
            .boosts
            .all
            .iter()
            .filter(|b| text(b, "kind") != "action")
            .filter(|b| covers(text(b, "scope"), &p.url) || (!kind.is_empty() && text(b, "scope") == kind) || applied.contains(&text(b, "id")))
            .cloned()
            .collect();
        let agents = self.agents_there();
        let mut m = vec![];
        for b in &here {
            let id = text(b, "id").to_string();
            let (on, broken) = (yes(b, "on"), text(b, "status") == "broken");
            let i = id.clone();
            let name = text(b, "name");
            m.push(Item::new(if broken { format!("{name} \u{2014} broken") } else { name.to_string() }, move |st| st.boost_on(&i, !on)).checked(on));
            if broken && agents {
                let ask = format!(
                    "Repair my boost {id} (\u{201C}{name}\u{201D}) on this page. What it's for: {}. It stopped working here (failing: {}). \
                     Read it with `tsubasa boost show {id}`, look at the page as it is now, then fix it with `tsubasa boost edit {id} \u{2026}` \
                     (keep what it's for; update the checks if the page changed how they should look).",
                    text(b, "intent"),
                    failing(b)
                );
                m.push(Item::new(format!("    Repair \u{201C}{}\u{201D}\u{2026}", short(name, 30)), move |st| st.ask_agent(tab, &ask, true)));
            }
        }
        if !here.is_empty() {
            m.push(Item::line());
        }
        if agents {
            m.push(Item::new("Boost this page\u{2026}", move |st| st.ask_agent(tab, "Boost this page: ", false)));
        }
        m.push(Item::new("Hide elements\u{2026}", move |st| st.boost_zap(tab)));
        m.push(Item::new("Write a boost\u{2026}", move |st| st.boost_edit(tab, None)));
        if !here.is_empty() {
            let edits = here
                .iter()
                .map(|b| {
                    let id = text(b, "id").to_string();
                    Item::new(format!("{}\u{2026}", text(b, "name")), move |st| st.boost_edit(tab, Some(&id)))
                })
                .collect();
            m.push(Item::sub("Edit a boost", edits));
        }
        if !applied.is_empty() {
            let peek = self.boosts.peek.contains(&tab);
            m.push(Item::new(if peek { "Show boosted" } else { "Show original" }, move |st| st.boost_peek(tab)));
        }
        m.push(Item::new("All boosts\u{2026}", |st| st.open_settings("Boosts")));
        m
    }

    // --- Settings > Boosts ---

    pub fn boosts_page(&mut self) -> Vec<Group> {
        let mut rows: Vec<Row> = vec![];
        for b in &self.boosts.all {
            let id = text(b, "id").to_string();
            let scope = match text(b, "scope") {
                "*" => "every page".to_string(),
                s => s.strip_prefix("kind:").map_or_else(|| s.to_string(), |k| format!("any {k} page")),
            };
            let made = match text(b, "made") {
                "you" => "made by you".to_string(),
                "imported" => "imported".into(),
                "" => "made by an agent".into(),
                m => format!("made by {m}"),
            };
            let kind = match text(b, "kind") {
                "style" => "Style",
                "zap" => "Hidden elements",
                "script" => "Script",
                _ => "Action for agents",
            };
            let mut detail = format!("{}\n{kind} \u{B7} {scope} \u{B7} {} \u{B7} {made}", text(b, "intent"), permissions(b));
            if text(b, "status") == "broken" {
                detail += &format!("\nStopped working on {}: open it and use the page\u{2019}s menu \u{203A} Boosts \u{203A} Repair.", host_of(b["broken"]["url"].as_str().unwrap_or("")));
            }
            let (on, versions) = (yes(b, "on"), !list(b, "versions").is_empty());
            let w = 58.0 + if versions { 62.0 } else { 0.0 } + 30.0 + ui::SWITCH_W;
            rows.push(row(text(b, "name"), detail, Control::Own(w, Rc::new(move |st, r| {
                let name = |what: &str| format!("boost/{id}/{what}");
                let i = [id.clone(), id.clone(), id.clone(), id.clone()];
                let [a, u, d, s] = i;
                let mut x = r.x;
                ui::button(st, R::new(x, r.y, 52.0, r.h), &name("edit"), "Edit\u{2026}", true, Rc::new(move |st| st.boost_edit(0, Some(&a))));
                x += 58.0;
                if versions {
                    ui::button(st, R::new(x, r.y, 56.0, r.h), &name("undo"), "Undo", true, Rc::new(move |st| {
                        st.boost_undo(&u);
                    }));
                    x += 62.0;
                }
                let h = ui::icon_button(st, R::new(x, r.y + 2.0, 24.0, 24.0), &name("x"), '\u{E74D}', 12.0, C::white(0.6), Rc::new(move |st| {
                    st.boost_remove(&d);
                }));
                ui::tip(st, h, "Delete this boost");
                x += 30.0;
                ui::switch(st, R::new(x, r.y + 4.0, ui::SWITCH_W, ui::SWITCH_H), &name("on"), on, true, Rc::new(move |st, v| st.boost_on(&s, v)));
            }))));
        }
        if rows.is_empty() {
            rows.push(row("No boosts yet", "On a page, its menu \u{203A} Boosts: \u{201C}Hide elements\u{2026}\u{201D} lets you click what to hide.", Control::None));
        }
        rows.push(row(
            "Write a boost",
            "Your own CSS or JavaScript for a site. On a page, its menu \u{203A} Boosts \u{203A} Write a boost\u{2026} can try it there first.",
            button("New\u{2026}", |st| st.boost_edit(0, None)),
        ));
        vec![
            group("Your boosts", rows),
            group("Share", vec![
                row("Export boosts\u{2026}", "All of them, as a file to keep or give someone.", button("Export\u{2026}", |st| {
                    st.save_file("Tsubasa Boosts.json", "*.json", |st, p| {
                        let ok = std::fs::write(p, st.boosts.export()).is_ok();
                        st.toast(if ok { "Boosts exported" } else { "Couldn\u{2019}t write that file" });
                    })
                })),
                row("Import boosts\u{2026}", "Shows what each one does first. Ones that run code come in turned off.", button("Import\u{2026}", |st| {
                    st.choose_file("Boosts", "*.json", |st, p| st.boosts_import_ask(&std::fs::read(p).unwrap_or_default()))
                })),
            ]),
            group("", vec![row(
                "How boosts work",
                "A boost keeps your words beside its code, and checks that say whether it still works. When a site changes and a check fails, the page\u{2019}s wand turns red and Repair asks an agent to fix it from your words. Boosts run by themselves: no agent, no tokens.",
                Control::None,
            )]),
        ]
    }

    /// What's in a file, each with what it may do, before keeping any.
    pub fn boosts_import_ask(&mut self, bytes: &[u8]) {
        let found = read_file(bytes).unwrap_or_default();
        if found.is_empty() {
            self.toast("No boosts in that file");
            return;
        }
        let mut detail: String = found.iter().take(12).map(|b| format!("\u{2022} {} ({}): {}\n   {}\n", text(b, "name"), text(b, "scope"), text(b, "intent"), permissions(b))).collect();
        if found.len() > 12 {
            detail += &format!("\u{2026} and {} more\n", found.len() - 12);
        }
        if found.iter().any(|b| matches!(text(b, "kind"), "script" | "action")) {
            detail += "\nOnes that run code come in turned off: read them in Settings \u{203A} Boosts, then turn them on.";
        }
        let title = if found.len() == 1 { "Import 1 boost?".into() } else { format!("Import {} boosts?", found.len()) };
        self.ask(Ask { title, detail, yes: "Import".into(), danger: false, act: Rc::new(move |st| st.boosts_import(&found)), no: None, ..Default::default() });
    }

    fn boosts_import(&mut self, found: &[Boost]) {
        for b in found {
            let mut b = b.clone();
            b.insert("id".into(), json!(self.boosts.new_id()));
            b.insert("on".into(), json!(matches!(text(&b, "kind"), "style" | "zap")));
            b.insert("made".into(), json!("imported"));
            b.insert("created".into(), json!(now()));
            b.remove("versions");
            if !list(&b, "zaps").is_empty() {
                let css = css_for_zaps(list(&b, "zaps"));
                b.insert("css".into(), json!(css));
            }
            afresh(&mut b, "new");
            self.boosts.all.push(b);
        }
        self.boosts_saved();
    }

    // --- Writing one ---

    pub fn boost_edit(&mut self, tab: u64, id: Option<&str>) {
        let url = if tab != 0 { self.url_of(tab) } else { String::new() };
        let b = id.and_then(|i| self.boosts.find(i)).cloned();
        let site = if is_web(&url) { host_of(&url) } else { String::new() };
        let get = |k: &str| b.as_ref().map(|b| text(b, k).to_string()).unwrap_or_default();
        let kind = get("kind");
        let script = kind == "script" || kind == "action";
        self.ui_blur();
        self.ui.set_text("boost/name", &get("name"));
        self.ui.set_text("boost/scope", &if b.is_some() { get("scope") } else { site });
        self.ui.set_text("boost/for", &get("intent"));
        self.ui.set_text("boost/code", &if script { get("js") } else { get("css") });
        self.boosts.editor =
            Some(Editor { id: id.map(String::from), tab, url, script, action: kind == "action", sensitive: b.as_ref().is_some_and(|b| yes(b, "sensitive")), ..Editor::default() });
        self.after(0.05, |st| st.ui_focus(ui::key("boost/name")));
    }

    /// What's in the fields, as a boost; None (and what's missing said) when it isn't one yet.
    fn edited_boost(&mut self) -> Option<Boost> {
        let e = self.boosts.editor.clone()?;
        let field = |k: &str| self.ui.text(k).trim().to_string();
        let (name, scope, intent, code) = (field("boost/name"), field("boost/scope"), field("boost/for"), self.ui.text("boost/code"));
        let problem = if name.is_empty() {
            Some("Give it a name.".to_string())
        } else {
            scope_problem(&scope).or_else(|| code.trim().is_empty().then(|| "Write some code.".into()))
        };
        if let Some(p) = problem {
            self.editor_says(&p, true);
            return None;
        }
        let mut b = e.id.as_ref().and_then(|i| self.boosts.find(i)).cloned().unwrap_or_else(|| json!({"id": "new", "on": true}).as_object().cloned().unwrap_or_default());
        b.insert("intent".into(), json!(if intent.is_empty() { &name } else { &intent }));
        b.insert("name".into(), json!(name));
        b.insert("scope".into(), json!(scope));
        for k in ["css", "js", "zaps"] {
            b.remove(k);
        }
        // Hidden elements edited by hand become plain CSS.
        b.insert("kind".into(), json!(if e.action { "action" } else if e.script { "script" } else { "style" }));
        b.insert(if e.script { "js" } else { "css" }.into(), json!(code));
        b.insert("sensitive".into(), json!(e.script && e.sensitive));
        Some(b)
    }

    fn editor_says(&mut self, what: &str, wrong: bool) {
        if let Some(e) = &mut self.boosts.editor {
            (e.said, e.wrong) = (what.into(), wrong);
        }
    }

    fn editor_try(&mut self, save: bool) {
        let Some(b) = self.edited_boost() else { return };
        let Some(e) = self.boosts.editor.clone() else { return };
        if !is_web(&e.url) {
            if save {
                self.editor_keep(b);
            }
            return;
        }
        self.editor_says(if save { "Checking\u{2026}" } else { "Trying\u{2026}" }, false);
        let kept = b.clone();
        self.try_boost(e.tab, &e.url, &b, Rc::new(move |st, problem, _| {
            // Closed meanwhile?
            if st.boosts.editor.is_none() {
                return;
            }
            match problem {
                Some(p) if !save || !p.starts_with("applied, but") => st.editor_says(&p, true),
                _ if save => st.editor_keep(kept.clone()),
                _ => st.editor_says("Applied to this page. Save keeps it.", false),
            }
        }));
    }

    fn editor_keep(&mut self, b: Boost) {
        let status = if list(&b, "checks").is_empty() { "ok" } else { "new" };
        self.keep_boost(b, "you", status);
        self.editor_close();
    }

    pub fn editor_close(&mut self) {
        self.ui_blur();
        self.boosts.editor = None;
    }
}

/// The editor: over everything, like a sheet.
pub fn draw_editor(st: &mut State) {
    let Some(e) = st.boosts.editor.clone() else { return };
    let full = R::new(0.0, 0.0, st.w, st.h);
    st.g.fill(full, C::black(0.35));
    act(st, full, "boost/out", |_| {});
    let (w, h) = (580.0f32.min(st.w - 40.0), 560.0f32.min(st.h - 40.0));
    let c = R::new(((st.w - w) / 2.0).round(), ((st.h - h) / 2.0).round(), w, h);
    ui::card(st, c, 20.0);
    let p = 20.0;
    st.g.text(if e.id.is_some() { "Edit boost" } else { "Write a boost" }, R::new(c.x + p, c.y + 16.0, w - 2.0 * p, 24.0), Font::Semi, 17.0, C::WHITE, Align::Left);
    st.g.text("Your own CSS or JavaScript for a site, kept and applied on every visit. Seen only in your Tsubasa.", R::new(c.x + p, c.y + 42.0, w - 2.0 * p, 18.0), Font::Ui, 12.0, C::white(0.55), Align::Left);
    let mut y = c.y + 74.0;
    let (fx, fw) = (c.x + p + 80.0, w - 2.0 * p - 80.0);
    let label = |st: &State, t: &str, y: f32| st.g.text(t, R::new(c.x + p, y, 78.0, 28.0), Font::Medium, 12.0, C::white(0.55), Align::Left);
    label(st, "Name", y);
    ui::edit(st, R::new(fx, y, fw, 28.0), "boost/name", None, "Name, e.g. Wider YouTube", 13.0, None, None);
    y += 38.0;
    label(st, "Where", y);
    ui::edit(st, R::new(fx, y, fw, 28.0), "boost/scope", None, "youtube.com \u{B7} github.com/*/pulls \u{B7} kind:recipe \u{B7} *", 13.0, None, None);
    y += 38.0;
    label(st, "Kind", y);
    let kinds = ["CSS: how the page looks", "JavaScript: runs on the page"].map(String::from);
    let kw = ui::choice_w(st, &kinds).min(fw);
    ui::choice(st, R::new(fx, y, kw, 28.0), "boost/kind", &kinds, usize::from(e.script), Rc::new(|st, i| {
        if let Some(e) = st.boosts.editor.as_mut().filter(|e| !e.action) {
            e.script = i == 1;
        }
    }));
    y += 38.0;
    label(st, "What for", y);
    ui::edit(st, R::new(fx, y, fw, 28.0), "boost/for", None, "What it\u{2019}s for (optional; lets an agent repair it later)", 13.0, None, None);
    y += 40.0;
    let foot = c.bottom() - p - 30.0;
    let below = 30.0 + if e.script { 28.0 } else { 0.0 };
    ui::area(st, R::new(c.x + p, y, w - 2.0 * p, foot - below - y), "boost/code", if e.script { "document.body.classList.add('mine')" } else { ".sidebar { display: none }" }, Font::Mono, 12.5, true, None);
    y = foot - below + 6.0;
    if e.script {
        ui::switch(st, R::new(c.x + p, y + 2.0, ui::SWITCH_W, ui::SWITCH_H), "boost/sensitive", e.sensitive, true, Rc::new(|st, v| {
            if let Some(e) = &mut st.boosts.editor {
                e.sensitive = v;
            }
        }));
        st.g.text("Also on sign-in and payment pages", R::new(c.x + p + 44.0, y, 300.0, 24.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
        y += 28.0;
    }
    st.g.text(&short(&e.said, 140), R::new(c.x + p, y, w - 2.0 * p, 18.0), Font::Ui, 12.0, if e.wrong { C(1.0, 0.45, 0.4, 1.0) } else { C::white(0.6) }, Align::Left);
    let save: Act = Rc::new(|st| st.editor_try(true));
    ui::primary(st, R::new(c.right() - p - 84.0, foot, 84.0, 30.0), "boost/save", "Save", false, save);
    ui::button(st, R::new(c.right() - p - 176.0, foot, 84.0, 30.0), "boost/cancel", "Cancel", true, Rc::new(|st| st.editor_close()));
    if e.tab != 0 {
        ui::button(st, R::new(c.x + p, foot, 110.0, 30.0), "boost/try", "Try on Page", true, Rc::new(|st| st.editor_try(false)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scopes_cover_their_pages() {
        assert!(covers("youtube.com", "https://www.youtube.com/watch?v=1"));
        assert!(covers("youtube.com", "https://m.youtube.com/"));
        assert!(!covers("youtube.com", "https://notyoutube.com/"));
        assert!(covers("github.com/*/pulls", "https://github.com/a/b/pulls"));
        assert!(covers("github.com/*/pulls", "https://github.com/a/b/pulls?q=x"));
        assert!(!covers("github.com/*/pulls", "https://github.com/a/b/issues"));
        assert!(covers("youtube.com/watch", "https://youtube.com/watch?v=1#t"));
        assert!(!covers("youtube.com/watch", "https://youtube.com/watchlist"));
        assert!(covers("*", "http://a.example/") && !covers("*", "chrome://settings"));
        assert!(!covers("kind:recipe", "https://a.example/"));
        assert!(scope_problem("kind:poem").is_some() && scope_problem("https://a.example").is_some() && scope_problem("nowhere").is_some());
        assert!(scope_problem("localhost/app").is_none() && scope_problem("a.example").is_none());
    }

    #[test]
    fn a_page_gets_the_boosts_that_are_on_for_it() {
        let mut bs = Boosts::default();
        let mk = |id: &str, scope: &str, on: bool| json!({"id": id, "name": id, "scope": scope, "kind": "style", "css": "a{}", "on": on}).as_object().cloned().unwrap();
        bs.all = vec![mk("b1", "a.example", true), mk("b2", "a.example", false), mk("b3", "kind:recipe", true), mk("b4", "b.example", true)];
        let js = bs.page_script("https://a.example/x").unwrap();
        assert!(js.contains("\"b1\"") && !js.contains("\"b2\"") && js.contains("\"b3\"") && !js.contains("\"b4\"") && !js.contains("LIST"));
        assert!(bs.page_script("chrome://version").is_none());
    }

    #[test]
    fn shared_files_come_in_without_what_they_cannot_be() {
        let good = json!({"tsubasaBoosts": 1, "boosts": [{"name": "A", "scope": "a.example", "kind": "style", "css": ""}, {"name": "B", "scope": "https://b", "kind": "style"}, {"name": "C", "scope": "*", "kind": "other"}]});
        assert_eq!(read_file(good.to_string().as_bytes()).unwrap().len(), 1);
        assert!(read_file(b"{}").is_none() && read_file(b"nonsense").is_none());
    }
}
