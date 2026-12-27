//! Page watches: "tell me when this is back in stock" (tsubasa_watches.mm). A rule (a JavaScript
//! expression over the page's document that gives the text or number to watch) and a condition;
//! from then on Tsubasa checks it itself: the page fetched and parsed from a page of the same site
//! (cheap), or loaded in the background when the site fills in with JavaScript. When the condition
//! holds, a notification; when the rule finds nothing any more, it says it can't tell.
//!
//! Checks run while Tsubasa is open: one at a time, each every 30 minutes or so (jittered, slower
//! after a quiet day). Kept in `Watches.json`, the same file the Mac keeps.

use std::rc::Rc;

use serde_json::{Map, Value, json};

use crate::boosts::{now, short};
use crate::cards::host_of;
use crate::core::*;
use crate::prefs::write_whole;
use crate::ui::Item;
use crate::win::State;

pub type Watch = Map<String, Value>;
/// What a rule gave: its value, or what went wrong.
pub type Got = Rc<dyn Fn(&mut State, Result<String, String>)>;

#[derive(Default)]
pub struct Watches {
    path: Option<std::path::PathBuf>,
    pub all: Vec<Watch>,
    checking: bool,
    ticking: bool,
}

fn text<'a>(w: &'a Watch, k: &str) -> &'a str { w.get(k).and_then(Value::as_str).unwrap_or("") }
fn num(w: &Watch, k: &str) -> f64 { w.get(k).and_then(Value::as_f64).unwrap_or(0.0) }
fn testing() -> bool { std::env::var_os("TSUBASA_TEST_WATCH").is_some() }

/// "30m", "2h", "45" (minutes), "1d" in seconds; 0 when it isn't a duration.
fn seconds(s: &str) -> f64 {
    let s = s.trim().to_lowercase();
    let s = s.strip_prefix("every ").unwrap_or(&s).trim();
    let digits: String = s.chars().take_while(|c| c.is_ascii_digit() || *c == '.').collect();
    let n: f64 = digits.parse().unwrap_or(0.0);
    n * match s.chars().last() {
        Some('s') => 1.0,
        Some('h') => 3600.0,
        Some('d') => 86400.0,
        _ => 60.0,
    }
}

/// The first number in a value ("$4,999.00" is 4999, "1.299,00 EUR" 1299).
fn number_in(s: &str) -> Option<f64> {
    let from = s.find(|c: char| c.is_ascii_digit())?;
    let raw: String = s[from..].chars().take_while(|c| c.is_ascii_digit() || ",. ".contains(*c)).filter(|c| *c != ' ').collect();
    // The last separator followed by one or two digits is the decimal one; the rest group thousands.
    let (whole, frac) = match raw.rfind(['.', ',']) {
        Some(i) if (1..=2).contains(&(raw.len() - i - 1)) => (&raw[..i], &raw[i + 1..]),
        _ => (raw.as_str(), "0"),
    };
    let whole: String = whole.chars().filter(|c| c.is_ascii_digit()).collect();
    format!("{whole}.{frac}").parse().ok()
}

fn fold(s: &str) -> String { s.trim().to_lowercase() }

/// The condition's word and its operand: "is In stock" is ("is", "In stock").
fn verb(when: &str) -> (String, String) {
    let (v, rest) = when.trim().split_once(' ').unwrap_or((when.trim(), ""));
    let rest = rest.trim();
    let quoted = rest.chars().count() >= 2 && rest.starts_with(['"', '\'', '\u{201C}']);
    let rest = if quoted { rest.chars().skip(1).take(rest.chars().count() - 2).collect() } else { rest.to_string() };
    (v.to_lowercase(), rest)
}

fn holds(when: &str, value: &str, baseline: &str) -> bool {
    let (v, o) = verb(when);
    let (value_, o_) = (fold(value), fold(&o));
    match v.as_str() {
        // No model on this PC to judge with: any change counts.
        "changes" | "judge" => value_ != fold(baseline),
        "is" => value_ == o_,
        "isnt" => value_ != o_,
        "contains" => value_.contains(&o_),
        "lacks" => !value_.contains(&o_),
        "below" => number_in(value).zip(number_in(&o)).is_some_and(|(a, b)| a < b),
        "above" => number_in(value).zip(number_in(&o)).is_some_and(|(a, b)| a > b),
        _ => false,
    }
}

pub fn problem(when: &str, every: &str) -> Option<String> {
    let (v, o) = verb(when);
    if !["changes", "is", "isnt", "contains", "lacks", "below", "above", "judge"].contains(&v.as_str()) {
        return Some(format!("unknown condition \u{201C}{when}\u{201D}: changes, is <text>, isnt <text>, contains <text>, lacks <text>, below <n>, above <n>, judge"));
    }
    if matches!(v.as_str(), "below" | "above") && number_in(&o).is_none() {
        return Some("below/above need a number".into());
    }
    if matches!(v.as_str(), "is" | "isnt" | "contains" | "lacks") && o.is_empty() {
        return Some(format!("{v} needs the text to compare"));
    }
    (!every.is_empty() && seconds(every) <= 0.0).then(|| "every: a duration like 30m, 2h, 1d".into())
}

pub fn ago(t: f64) -> String {
    let s = now() - t;
    if s < 90.0 {
        "just now".into()
    } else if s < 3600.0 {
        format!("{} min ago", (s / 60.0) as u32)
    } else if s < 86400.0 {
        format!("{} h ago", (s / 3600.0) as u32)
    } else {
        format!("{} d ago", (s / 86400.0) as u32)
    }
}

fn every(s: f64) -> String {
    if s >= 86400.0 && s % 86400.0 == 0.0 {
        format!("{}d", s / 86400.0)
    } else if s >= 3600.0 && s % 3600.0 == 0.0 {
        format!("{}h", s / 3600.0)
    } else {
        format!("{}m", (s / 60.0).round())
    }
}

/// A number from 0 to 1, different each time (jitter, ids: nothing that must not be guessed).
fn chance() -> f64 {
    let n = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.subsec_nanos()).unwrap_or(0);
    (crate::ui::key(&n.to_string()) % 10_000) as f64 / 10_000.0
}

/// A rule run on a document: its value as text, or why it failed.
pub fn rule_script(rule: &str, doc: &str) -> String {
    format!(
        "(() => {{ try {{ const d = {doc}; const v = ({rule}); return {{v: v == null ? '' : String(v).replace(/\\s+/g, ' ').trim().slice(0, 2000)}}; }} \
         catch (e) {{ return {{e: String(e && e.message || e)}}; }} }})()"
    )
}

fn got(v: &Value) -> Result<String, String> {
    match v["e"].as_str() {
        Some(e) => Err(e.into()),
        None => v["v"].as_str().map(String::from).ok_or("no page".into()),
    }
}

impl Watches {
    pub fn open(folder: Option<std::path::PathBuf>) -> Watches {
        let path = folder.map(|f| f.join("Watches.json"));
        let all = path.as_ref().and_then(|p| std::fs::read(p).ok()).and_then(|b| serde_json::from_slice::<Vec<Watch>>(&b).ok()).unwrap_or_default();
        Watches { path, all, ..Watches::default() }
    }
    fn save(&self) {
        if let Some(p) = &self.path {
            write_whole(p, &serde_json::to_vec_pretty(&self.all).unwrap_or_default());
        }
    }
    fn find(&mut self, id: &str) -> Option<&mut Watch> { self.all.iter_mut().find(|w| text(w, "id") == id) }
    pub fn list(&self) -> String {
        if self.all.is_empty() {
            return "no watches".into();
        }
        let line = |w: &Watch| {
            let checked = if num(w, "checked") > 0.0 { format!(" \u{B7} checked {}", ago(num(w, "checked"))) } else { String::new() };
            format!("{} {} \u{B7} {} \u{B7} when {} \u{B7} {} \u{B7} \u{201C}{}\u{201D}{checked}", text(w, "id"), text(w, "what"), text(w, "url"), text(w, "when"), text(w, "state"), short(text(w, "now"), 120))
        };
        self.all.iter().map(line).collect::<Vec<_>>().join("\n")
    }
    /// What a watch says of itself in the lists.
    pub fn status(w: &Watch) -> String {
        match text(w, "state") {
            "fired" => format!("Happened {} \u{B7} now \u{201C}{}\u{201D}", ago(num(w, "fired")), short(text(w, "now"), 120)),
            "broken" => "Can\u{2019}t tell any more: the page changed".into(),
            _ => {
                let when = if num(w, "checked") > 0.0 { format!("checked {}", ago(num(w, "checked"))) } else { "first check soon".into() };
                format!("Says \u{201C}{}\u{201D} \u{B7} {when}", short(text(w, "now"), 120))
            }
        }
    }
}

/// When the next check is due: its interval, give or take 15 %, longer after quiet days (4x at most).
fn schedule(w: &mut Watch) {
    let mut every = num(w, "every");
    let quiet = now() - num(w, "changed");
    if quiet > 86400.0 {
        every *= (1.0 + (quiet / 86400.0).floor()).min(4.0);
    }
    if testing() {
        every = every.min(8.0);
    }
    w.insert("next".into(), json!(now() + every * (0.85 + 0.3 * chance())));
}

impl State {
    pub fn watches_ready(&mut self) {
        self.watches = Watches::open(self.prefs.folder());
        if !self.watches.all.is_empty() {
            self.watch_tick();
        }
    }

    /// A minute's tick, only while there's something to watch.
    fn watch_tick(&mut self) {
        if self.watches.ticking {
            return;
        }
        self.watches.ticking = true;
        self.after(if testing() { 2.0 } else { 60.0 }, |st| {
            st.watches.ticking = false;
            if st.watches.all.iter().any(|w| text(w, "state") == "watching") {
                st.watch_due();
                st.watch_tick();
            }
        });
    }

    fn watch_due(&mut self) {
        if self.watches.checking || !self.can("script") {
            return;
        }
        let due = self.watches.all.iter().filter(|w| text(w, "state") == "watching" && num(w, "next") <= now()).min_by(|a, b| num(a, "next").total_cmp(&num(b, "next")));
        let Some(w) = due else { return };
        let (id, url, rule, mode) = (text(w, "id").to_string(), text(w, "url").to_string(), text(w, "rule").to_string(), text(w, "mode").to_string());
        self.watches.checking = true;
        self.watch_check(&url, &rule, &mode, Rc::new(move |st, r| {
            st.watches.checking = false;
            st.watch_checked(&id, r);
        }));
    }

    fn watch_checked(&mut self, id: &str, r: Result<String, String>) {
        let Some(w) = self.watches.find(id).filter(|w| text(w, "state") == "watching") else { return };
        w.insert("checked".into(), json!(now()));
        w.insert("checks".into(), json!(num(w, "checks") as u64 + 1));
        let r = r.and_then(|v| if v.is_empty() { Err("the rule found nothing".into()) } else { Ok(v) });
        let (what, url) = (text(w, "what").to_string(), text(w, "url").to_string());
        match r {
            Err(e) => {
                let misses = num(w, "misses") as u32;
                // The fetched page may not have it (it fills in with JavaScript, or a sign-in page
                // came back): the page itself next time; three misses in a row and it's broken.
                if text(w, "mode") == "fetch" && misses == 0 {
                    w.insert("mode".into(), json!("page"));
                }
                w.insert("misses".into(), json!(misses + 1));
                w.insert("error".into(), json!(e));
                if misses + 1 >= 3 {
                    w.insert("state".into(), json!("broken"));
                    let site = host_of(&url);
                    self.notify(&format!("Can\u{2019}t tell any more: {what}"), &format!("{site} changed, and Tsubasa can\u{2019}t find what it was watching. Ask an agent to watch it again."), &url);
                } else {
                    schedule(w);
                }
            }
            Ok(value) => {
                w.insert("misses".into(), json!(0));
                w.remove("error");
                let before = if text(w, "now").is_empty() { text(w, "value") } else { text(w, "now") };
                if fold(&value) != fold(before) {
                    w.insert("changed".into(), json!(now()));
                }
                w.insert("now".into(), json!(value));
                if holds(text(w, "when"), &value, text(w, "value")) {
                    w.insert("state".into(), json!("fired"));
                    w.insert("fired".into(), json!(now()));
                    let title = if text(w, "title").is_empty() { host_of(&url) } else { text(w, "title").to_string() };
                    self.notify(&what, &format!("{title} now says \u{201C}{}\u{201D}", short(&value, 120)), &url);
                } else {
                    schedule(w);
                }
            }
        }
        self.watches.save();
    }

    /// Kept: what to tell the agent.
    pub fn watch_add(&mut self, v: Value) -> String {
        let mut w = v.as_object().cloned().unwrap_or_default();
        // One per page and rule: a new one replaces it.
        self.watches.all.retain(|o| text(o, "url") != text(&w, "url") || text(o, "rule") != text(&w, "rule"));
        let mut n = 1 + (chance() * 998.0) as u32;
        while self.watches.all.iter().any(|o| text(o, "id") == format!("w{n}")) {
            n += 1;
        }
        let id = format!("w{n}");
        let secs = seconds(text(&w, "every"));
        w.insert("id".into(), json!(id));
        w.insert("every".into(), json!(if secs > 0.0 { secs.max(300.0) } else { 1800.0 }));
        w.insert("state".into(), json!("watching"));
        w.insert("made".into(), json!(now()));
        w.insert("changed".into(), json!(now()));
        w.insert("now".into(), w.get("value").cloned().unwrap_or_default());
        schedule(&mut w);
        let how = if text(&w, "mode") == "fetch" { "by fetching the page (cheap: no page opens)" } else { "by loading the page in the background (it fills in with JavaScript)" };
        let judge = verb(text(&w, "when")).0 == "judge";
        let answer = format!(
            "watching ({id}): it says \u{201C}{}\u{201D} now; Tsubasa checks every {} {how} and tells the person when it {}. No agent is needed from here.{}",
            short(text(&w, "value"), 120),
            every(num(&w, "every")),
            if judge { "changes" } else { text(&w, "when") },
            if judge { " There is no on-device model on Windows, so any change will count." } else { "" }
        );
        self.watches.all.push(w);
        self.watches.save();
        self.watch_tick();
        answer
    }

    pub fn watch_remove(&mut self, id: &str) -> bool {
        let n = self.watches.all.len();
        self.watches.all.retain(|w| text(w, "id") != id);
        if self.watches.all.len() == n {
            return false;
        }
        self.watches.save();
        true
    }

    /// From what it says now: "changes" means a change from here.
    pub fn watch_again(&mut self, id: &str) {
        let Some(w) = self.watches.find(id) else { return };
        if !text(w, "now").is_empty() {
            w.insert("value".into(), json!(text(w, "now")));
        }
        w.insert("state".into(), json!("watching"));
        w.insert("misses".into(), json!(0));
        w.insert("changed".into(), json!(now()));
        w.remove("fired");
        schedule(w);
        self.watches.save();
        self.watch_tick();
    }

    /// The page an address is on, if it's open (not an agent's), else a new one.
    pub fn go_or_open(&mut self, url: &str) {
        let there = self.core.pages(true).iter().find(|p| p.url == url && !self.core.page_in_agent_space(p.id)).map(|p| p.id);
        match there {
            Some(id) => self.core.go(id),
            None => self.core.open_text(url),
        }
    }

    // --- Checks (tsubasa_agent.mm's) ---

    pub fn rule_on_page(&mut self, tab: u64, rule: &str, done: Got) { self.script(tab, &rule_script(rule, "document"), move |st, v| done(st, got(&v))) }

    /// The rule on `url` fetched from `tab` (the same site: the person's cookies go with it), parsed
    /// but not run. Scripts here don't wait for promises: the answer is left in Tsubasa's own world
    /// and read back.
    pub fn rule_by_fetch(&mut self, tab: u64, rule: &str, url: &str, done: Got) {
        let key = format!("__tsW{}", crate::ui::key(&format!("{url}{}", now())));
        let js = format!(
            "(() => {{ window.{key} = null; fetch({}, {{credentials: 'include', cache: 'no-store'}})\
             .then(r => r.ok ? r.text() : Promise.reject(new Error('the site answered ' + r.status)))\
             .then(html => {{ const parsed = new DOMParser().parseFromString(html, 'text/html'); window.{key} = {}; }})\
             .catch(e => {{ window.{key} = {{e: String(e && e.message || e)}}; }}); return 1; }})()",
            Value::from(url),
            rule_script(rule, "parsed")
        );
        self.script(tab, &js, move |st, v| {
            if v.is_null() {
                return done(st, Err("no page".into()));
            }
            st.poll_fetch(tab, key, 0, done);
        });
    }

    fn poll_fetch(&mut self, tab: u64, key: String, tries: u32, done: Got) {
        self.after(0.1, move |st| {
            let (key, done) = (key.clone(), done.clone());
            st.script(tab, &format!("window.{key}"), move |st, v| {
                if !v.is_object() && tries < 150 {
                    return st.poll_fetch(tab, key, tries + 1, done);
                }
                st.script(tab, &format!("delete window.{key}"), |_, _| {});
                done(st, if v.is_object() { got(&v) } else { Err("the site didn't answer".into()) });
            });
        });
    }

    /// One check, out of sight. "fetch": from a page of the site already open, else a tiny page of
    /// the site (its robots.txt) opened, used and closed. "page": the page itself loaded in the
    /// background, read, closed.
    fn watch_check(&mut self, url: &str, rule: &str, mode: &str, done: Got) {
        let site = |u: &str| u.split_once("://").map(|(s, r)| format!("{s}://{}", r.split(['/', '?', '#']).next().unwrap_or(""))).unwrap_or_default();
        let origin = site(url);
        let (url, rule) = (url.to_string(), rule.to_string());
        let close = move |st: &mut State, tab: u64| {
            st.agent_tab(tab, false);
            st.agents.own.remove(&tab);
            st.close_quietly(tab);
        };
        if mode == "fetch" {
            let open = self.core.pages(true).iter().find(|p| !p.has(PAGE_ASLEEP) && !p.has(PAGE_CLOSING) && site(&p.url) == origin).map(|p| p.id);
            if let Some(tab) = open {
                return self.rule_by_fetch(tab, &rule, &url, done);
            }
            return self.new_agent_page(&format!("{origin}/robots.txt"), Rc::new(move |st, tab| {
                let Some(tab) = tab else { return done(st, Err("the browser didn't open a page".into())) };
                let (url, rule, done) = (url.clone(), rule.clone(), done.clone());
                st.page_ready(tab, 0, Rc::new(move |st| {
                    let done = done.clone();
                    st.rule_by_fetch(tab, &rule, &url, Rc::new(move |st, r| {
                        close(st, tab);
                        done(st, r);
                    }));
                }));
            }));
        }
        self.new_agent_page(&url, Rc::new(move |st, tab| {
            let Some(tab) = tab else { return done(st, Err("the browser didn't open the page".into())) };
            let (rule, done) = (rule.clone(), done.clone());
            st.page_ready(tab, 0, Rc::new(move |st| {
                let (rule, done) = (rule.clone(), done.clone());
                st.settle(tab, 0, Rc::new(move |st| {
                    let done = done.clone();
                    st.rule_on_page(tab, &rule, Rc::new(move |st, r| {
                        close(st, tab);
                        done(st, r);
                    }));
                }));
            }));
        }));
    }

    // --- The page's menu ---

    /// A watch on this address: whether it has happened yet.
    pub fn watch_on(&self, url: &str) -> Option<bool> {
        if !url.starts_with("http") {
            return None;
        }
        fn plain(u: &str) -> &str { u.split('#').next().unwrap_or("").trim_end_matches('/') }
        let on = self.watches.all.iter().filter(|w| plain(text(w, "url")) == plain(url));
        on.map(|w| text(w, "state")).filter(|s| matches!(*s, "fired" | "watching")).map(|s| s == "fired").reduce(|a, b| a || b)
    }

    pub fn watch_items(&mut self, p: &Page) -> Vec<Item> {
        let mut m = vec![];
        let tab = p.id;
        if self.can("script") && !self.ev.private {
            m.push(Item::new("Watch this page\u{2026}", move |st| st.open_watch(tab)));
        }
        for w in self.watches.all.iter().filter(|w| text(w, "url") == p.url) {
            let id = text(w, "id").to_string();
            m.push(Item::new(format!("Stop watching: {}", short(text(w, "what"), 40)), move |st| {
                st.watch_remove(&id);
                st.toast("Stopped watching");
            }));
        }
        m
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_and_durations_are_read_as_people_write_them() {
        assert_eq!(number_in("$4,999.00"), Some(4999.0));
        assert_eq!(number_in("now 1.299,50 EUR"), Some(1299.5));
        assert_eq!(number_in("12 left"), Some(12.0));
        assert_eq!(number_in("none"), None);
        assert_eq!((seconds("30m"), seconds("every 2h"), seconds("45"), seconds("1d"), seconds("soon")), (1800.0, 7200.0, 2700.0, 86400.0, 0.0));
    }

    #[test]
    fn conditions_hold_when_they_should() {
        assert!(holds("changes", "In stock", "Sold out") && !holds("changes", " sold OUT", "Sold out"));
        assert!(holds("is \"In stock\"", "in stock", "") && holds("isnt Sold out", "In stock", "") && !holds("lacks sold", "Sold out", ""));
        assert!(holds("below 50", "$49.99", "") && !holds("below 50", "$50.00", "") && holds("above 3", "4 left", ""));
        assert!(problem("sometimes", "").is_some() && problem("below cheap", "").is_some() && problem("is", "").is_some());
        assert!(problem("changes", "30m").is_none() && problem("changes", "soon").is_some());
    }
}
