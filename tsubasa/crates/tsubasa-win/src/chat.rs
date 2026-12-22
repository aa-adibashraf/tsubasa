//! Ctrl+T's Ask an agent (tsubasa_agent_chat.mm): a chat in the command panel's place. The person's
//! own coding agent (Claude Code, on their own sign-in) runs in the background with only what
//! Settings > Agents allows, driving the browser through `tsubasa`.
//!
//!  - The question takes pages (their icons under it): Ctrl+L's page is already in it; @ finds any
//!    other, and asks right there before a page that isn't shared goes in. Backspace in an empty
//!    question takes the last one out.
//!  - The answer is drawn Markdown. The agent's steps stay folded away (a "6 steps" line opens
//!    them; Show steps in the footer keeps them open).
//!  - Once the agent is on a page the chat gets out of the way; its capsule in the bar says what
//!    it's doing, turns orange when it needs the person and shows Done; a click opens it again.
//!  - Follow-ups go to the same conversation (resumed); each names its pages again, so the agent
//!    never guesses which of the person's pages is meant.

use std::collections::HashSet;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::rc::Rc;
use std::sync::mpsc::{Receiver, channel};
use std::time::Instant;

use serde_json::{Value, json};
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::boosts::{now, short};
use crate::core::*;
use crate::gfx::{Align, C, Font, R};
use crate::md::{self, Doc};
use crate::ui::{self, act};
use crate::watches::{Watches, ago};
use crate::win::State;

/// The agent said something (lines wait in the chat's queue).
pub const WM_CHAT: u32 = WM_APP + 8;

const RADIUS: f32 = 34.0;
const FOOTER: f32 = 34.0;
const FIELD: &str = "chat/field";
const NAME: &str = "Claude";
const VIOLET: C = C(0.68, 0.58, 1.0, 1.0);
const ORANGE: C = C(1.0, 0.64, 0.24, 1.0);
const NO_WINDOW: u32 = 0x0800_0000;

// --- What the agent is doing, in words ---

fn unquote(s: &str) -> &str {
    let s = s.trim();
    for q in ['\'', '"'] {
        if s.len() >= 2 && s.starts_with(q) && s.ends_with(q) {
            return &s[1..s.len() - 1];
        }
    }
    s
}

fn host(url: &str) -> String {
    let u = unquote(url);
    let h = u.split_once("://").map_or(u, |(_, r)| r).split(['/', '?', '#']).next().unwrap_or(u);
    h.strip_prefix("www.").unwrap_or(h).to_string()
}

/// One `tsubasa` command ("click e12", "-t t3 open https://...") as a person would say it.
fn command_words(command: &str) -> String {
    let mut w: Vec<&str> = command.split_whitespace().collect();
    // Flags (-t t3, --json) aren't the verb.
    while w.first().is_some_and(|x| x.starts_with('-')) {
        w.remove(0);
        if w.len() > 1 && !w[0].starts_with('-') {
            w.remove(0);
        }
    }
    let Some(verb) = w.first().map(|v| v.to_lowercase()) else { return "Working".into() };
    let rest = w[1..].join(" ");
    let plain = match verb.as_str() {
        "open" | "go" => return if rest.is_empty() { "Opening a page".into() } else { format!("Opening {}", host(w[1])) },
        "press" => return if rest.is_empty() { "Pressing a key".into() } else { format!("Pressing {}", unquote(&rest)) },
        "run" => {
            let parts: Vec<&str> = unquote(&rest).split(';').filter(|p| !p.trim().is_empty()).collect();
            let Some(first) = parts.first() else { return "Working".into() };
            let first = command_words(first);
            return if parts.len() > 1 { format!("{first}, then {} more", parts.len() - 1) } else { first };
        }
        "snapshot" => "Reading the page",
        "click" => "Clicking",
        "dblclick" => "Double-clicking",
        "hover" => "Pointing",
        "fill" => "Filling in a field",
        "type" => "Typing",
        "select" => "Choosing an option",
        "scroll" => "Scrolling",
        "text" => "Reading",
        "eval" => "Running a script on the page",
        "back" => "Going back",
        "forward" => "Going forward",
        "reload" => "Reloading",
        "shot" | "screenshot" => "Looking at the page",
        "tabs" => "Looking at the pages it may use",
        "close" => "Closing its page",
        "handoff" => "Waiting for you",
        "mine" => "Asking for your page",
        "wait" => "Waiting for the page",
        "show" => "Showing you its page",
        _ => {
            let mut c = verb.chars();
            return format!("{}{}\u{2026}", c.next().map(|c| c.to_uppercase().to_string()).unwrap_or_default(), c.as_str());
        }
    };
    plain.into()
}

/// A tool's call from the stream: the command it runs, if it's `tsubasa`.
fn browser_command(b: &Value) -> Option<&str> { b["input"]["command"].as_str().map(str::trim).and_then(|c| c.strip_prefix("tsubasa ")) }

fn step_words(b: &Value) -> String {
    if let Some(c) = browser_command(b) {
        return command_words(c);
    }
    if b["input"]["command"].is_string() {
        return "Running a command".into();
    }
    match b["name"].as_str().unwrap_or("") {
        "Read" => "Reading a file".into(),
        "Grep" | "Glob" => "Looking through files".into(),
        "Write" | "Edit" => "Changing a file".into(),
        "" => "Working".into(),
        n => n.into(),
    }
}

/// Whether a step is the agent on a page (the chat gets out of the way then).
fn on_a_page(b: &Value) -> bool { browser_command(b).is_some_and(|c| !["tabs", "skill", "mine", "--help", "help"].iter().any(|q| c.starts_with(q))) }

// --- The conversation ---

/// A page in a question, as it was then.
#[derive(Clone)]
struct Chip {
    tab: u64,
    title: String,
    url: String,
    letter: String,
    rgb: Rgb,
}

struct Item {
    step: bool,
    text: String,
    id: String,
    failed: Option<String>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum How {
    Running,
    Done,
    Stopped,
    Error,
}

struct Turn {
    q: String,
    pages: Vec<Chip>,
    items: Vec<Item>,
    how: How,
    note: String,
    seconds: f64,
    expanded: bool,
    started: Instant,
    /// The answer laid out: for which text (its length: it only grows) and width.
    doc: Option<(usize, u32, Rc<Doc>)>,
}

impl Turn {
    fn new(q: &str, pages: Vec<Chip>) -> Turn {
        Turn { q: q.into(), pages, items: vec![], how: How::Running, note: String::new(), seconds: 0.0, expanded: false, started: Instant::now(), doc: None }
    }
    fn steps(&self) -> usize { self.items.iter().filter(|i| i.step).count() }
    /// What it said after its last step (all of it if it took none).
    fn answer(&self) -> String {
        let from = self.items.iter().rposition(|i| i.step).map_or(0, |i| i + 1);
        self.items[from..].iter().map(|i| i.text.as_str()).collect::<Vec<_>>().join("\n\n")
    }
}

/// A saved chat, as the list shows it.
#[derive(Clone)]
struct Listed {
    file: PathBuf,
    id: String,
    title: String,
    updated: f64,
    turns: usize,
    site: Option<Chip>,
}

enum Said {
    Line(String),
    /// It ended: how, and the last of what it complained about.
    End(bool, String),
}

/// An answer's card over the capsule.
struct Note {
    title: String,
    body: String,
    orange: bool,
    at: Instant,
}

#[derive(Default)]
pub struct Chat {
    pub shown: bool,
    minimized: bool,
    unseen: bool,
    turns: Vec<Turn>,
    /// The question's pages, and every one given in this chat (granted while it runs).
    chips: Vec<Chip>,
    given: Vec<u64>,
    allowed: HashSet<u64>,
    /// Those granted only for the run: the person's again after it.
    lent: Vec<u64>,
    show_steps: bool,
    last: Option<Instant>,
    session: Option<String>,
    id: Option<String>,
    cwd: Option<PathBuf>,
    run: Option<(u32, Receiver<Said>)>,
    stopping: bool,
    step: Option<String>,
    moved_aside: bool,
    note: Option<Note>,
    copied: Option<(usize, Instant)>,
    /// The picker: where its @ is, the pages, the one chosen, one waiting for a yes.
    picks: Option<(usize, Vec<Page>)>,
    pick: usize,
    asking: bool,
    /// The list of chats instead of the conversation.
    listing: bool,
    list: Vec<Listed>,
    sel: usize,
    draft: String,
    /// How tall it all is, and the part of it in view.
    doc_h: f32,
    body_h: f32,
    /// The end comes into view once it's known how tall it is.
    to_end: bool,
    opened: bool,
}

impl Chat {
    pub fn running(&self) -> bool { self.run.is_some() }
}

/// Claude Code on this PC: its program, and what comes before its arguments. (npm's own `claude` is
/// a batch file, which can't be given a page's worth of text: the script it runs, by Node.)
fn claude() -> Option<(PathBuf, Vec<String>)> {
    if let Some(p) = std::env::var_os("TSUBASA_AGENT_CLAUDE") {
        let p = PathBuf::from(p);
        return p.is_file().then_some((p, vec![]));
    }
    let env = |k: &str| std::env::var_os(k).map(PathBuf::from);
    let mut at: Vec<PathBuf> = vec![];
    at.extend(env("USERPROFILE").map(|h| h.join(".local\\bin")));
    at.extend(env("LOCALAPPDATA").map(|h| h.join("Programs\\claude")));
    at.extend(env("LOCALAPPDATA").map(|h| h.join("Microsoft\\WinGet\\Links")));
    at.extend(env("APPDATA").map(|h| h.join("npm")));
    let path = std::env::var_os("PATH").unwrap_or_default();
    at.extend(std::env::split_paths(&path));
    for d in &at {
        let exe = d.join("claude.exe");
        if exe.is_file() {
            return Some((exe, vec![]));
        }
        let pkg = d.join("node_modules\\@anthropic-ai\\claude-code");
        let exe = pkg.join("bin\\claude.exe");
        if exe.is_file() {
            return Some((exe, vec![]));
        }
        let js = pkg.join("cli.js");
        if js.is_file() {
            let node = std::iter::once(d.clone()).chain(std::env::split_paths(&path)).map(|d| d.join("node.exe")).find(|n| n.is_file())?;
            return Some((node, vec![js.to_string_lossy().into_owned()]));
        }
    }
    None
}

/// How to use the browser, from the command itself.
fn skill(cli: &Path) -> String {
    use std::os::windows::process::CommandExt;
    Command::new(cli).arg("skill").creation_flags(NO_WINDOW).output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default()
}

fn ask_text() -> String { format!("Ask {NAME}\u{2026}   @ adds a page") }

impl State {
    // --- Showing, hiding, getting out of the way ---

    /// The chat with a page already in it (Ctrl+L's, a watch's, a boost's) and some words; `send`
    /// asks at once.
    pub fn open_chat(&mut self, tab: u64, words: &str, send: bool) {
        if !self.agents_there() {
            return self.toast("Agents need a browser Tsubasa can drive");
        }
        self.chat_fresh_if_stale();
        if self.chat.listing {
            self.chat_leave_list();
        }
        if tab != 0 && !self.chat.running() {
            // Asking from a page is the person's yes for this chat.
            if let Some(c) = self.chat_page(tab) {
                self.chat.allowed.insert(tab);
                self.chat_give(c);
            }
        }
        if !words.is_empty() && !self.chat.running() {
            self.ui.set_text(FIELD, words);
        }
        self.chat_show();
        if send && !self.chat.running() {
            self.chat_send();
        }
    }

    /// The core's ways in: 19 ask, 20 the same with the page in front, 21 the list of chats.
    pub fn open_agents(&mut self, what: u32) {
        match what {
            20 => {
                let tab = self.focused_id().unwrap_or(0);
                self.open_chat(tab, "", false)
            }
            21 => {
                self.open_chat(0, "", false);
                self.chat_list();
            }
            _ => self.open_chat(0, "", false),
        }
    }

    fn chat_show(&mut self) {
        self.close_pop();
        self.close_settings();
        self.core.panel_close();
        self.overview = false;
        self.chat.shown = true;
        self.chat.minimized = false;
        self.chat.unseen = false;
        self.chat.note = None;
        self.chat_to_end();
        self.chat.opened = true;
        self.ui_focus(ui::key(FIELD));
    }

    /// Esc, a click outside, or the agent on a page: out of the way while it works, else closed.
    pub fn chat_dismiss(&mut self) {
        if self.chat.picks.is_some() {
            self.chat_close_picker();
            return;
        }
        self.chat.minimized = self.chat.running();
        self.chat.shown = false;
        self.ui_blur();
        if let Some(id) = self.focused_id() {
            self.out.push_back(crate::win::Out::Activate(id, false));
        }
    }

    fn chat_fresh_if_stale(&mut self) {
        if !self.chat.running() && self.chat.last.is_some_and(|t| t.elapsed().as_secs() > 15 * 60) {
            self.chat_new();
        }
    }

    pub fn chat_new(&mut self) {
        if self.chat.running() {
            return;
        }
        let was = std::mem::take(&mut self.chat);
        self.chat = Chat { shown: was.shown, show_steps: was.show_steps, ..Chat::default() };
        self.ui.set_text(FIELD, "");
    }

    /// The end of the conversation in view.
    fn chat_to_end(&mut self) { self.chat.to_end = true; }

    // --- Pages in the question ---

    fn chat_pages(&self) -> Vec<Page> {
        let web = |u: &str| !u.is_empty() && !u.starts_with("chrome") && !u.starts_with("about:");
        self.core.pages(true).into_iter().filter(|p| web(&p.url) && !p.has(PAGE_CLOSING)).collect()
    }

    fn chat_page(&self, tab: u64) -> Option<Chip> { self.chat_pages().iter().find(|p| p.id == tab).map(chip) }

    fn chat_give(&mut self, c: Chip) {
        if !self.chat.given.contains(&c.tab) {
            self.chat.given.push(c.tab);
        }
        if !self.chat.chips.iter().any(|x| x.tab == c.tab) {
            self.chat.chips.push(c);
        }
    }

    /// The person's question changed: is there an @ to find a page for?
    fn chat_typed(&mut self) {
        if self.chat.listing {
            self.chat.sel = 0;
            return;
        }
        if self.chat.asking {
            return;
        }
        let f = self.ui.fields.entry(ui::key(FIELD)).or_default();
        let caret = f.caret.min(f.chars.len());
        // The @ before the caret, at the start or after a space, with no newline between.
        let mut at = None;
        for i in (0..caret).rev().take(40) {
            match f.chars[i] {
                '\n' => break,
                '@' => {
                    at = (i == 0 || f.chars[i - 1].is_whitespace()).then_some(i);
                    break;
                }
                _ => {}
            }
        }
        let Some(at) = at else { return self.chat_close_picker() };
        let q: String = f.chars[at + 1..caret].iter().collect::<String>().to_lowercase();
        let spaces = self.core.spaces();
        let mut all = self.chat_pages();
        // The page in front first, then the rest, the agents' own last.
        all.sort_by_key(|p| if p.has(PAGE_FOCUSED) { 0 } else { 1 + u8::from(self.core.page_in_agent_space(p.id)) });
        all.retain(|p| {
            !self.chat.chips.iter().any(|c| c.tab == p.id)
                && (q.is_empty() || p.title.to_lowercase().contains(&q) || p.domain.to_lowercase().contains(&q) || spaces.get(p.space as usize).is_some_and(|s| s.name.to_lowercase().starts_with(&q)))
        });
        all.truncate(7);
        // A space typed after a word nothing matches: it was an @ in the text, not a page.
        if all.is_empty() && q.contains(' ') {
            return self.chat_close_picker();
        }
        let same = self.chat.picks.as_ref().is_some_and(|(_, p)| p.iter().map(|p| p.id).eq(all.iter().map(|p| p.id)));
        if !same {
            self.chat.pick = 0;
        }
        self.chat.picks = Some((at, all));
    }

    fn chat_close_picker(&mut self) {
        self.chat.asking = false;
        self.chat.picks = None;
    }

    /// Whether a page may go in without asking.
    fn chat_may_use(&self, tab: u64) -> bool { self.chat.allowed.contains(&tab) || self.agent_may_use(tab) }

    fn chat_choose(&mut self, i: usize) {
        self.chat.pick = i;
        let Some(p) = self.chat.picks.as_ref().and_then(|(_, all)| all.get(i)).cloned() else { return self.chat_close_picker() };
        if self.chat_may_use(p.id) { self.chat_add(&p) } else { self.chat.asking = true }
    }

    /// The chosen page goes in, in place of what found it.
    fn chat_add(&mut self, p: &Page) {
        if let Some((at, _)) = self.chat.picks.take() {
            let f = self.ui.fields.entry(ui::key(FIELD)).or_default();
            let caret = f.caret.min(f.chars.len());
            let text: String = f.chars[..at].iter().chain(&f.chars[caret..]).collect();
            f.set(&text, false);
            f.place(at, false);
        }
        self.chat.asking = false;
        self.chat_give(chip(p));
    }

    /// The yes asked for a page that isn't shared: 1 for this chat, 2 shared from now on, 0 no.
    fn chat_answer(&mut self, answer: u32) {
        self.chat.asking = false;
        let Some(p) = self.chat.picks.as_ref().and_then(|(_, all)| all.get(self.chat.pick)).cloned() else { return };
        if answer == 0 {
            return;
        }
        self.chat.allowed.insert(p.id);
        if answer == 2 {
            self.agent_grant(p.id);
        }
        self.chat_add(&p);
    }

    // --- Asking ---

    fn chat_send(&mut self) {
        let q = self.ui.text(FIELD).trim().to_string();
        if q.is_empty() || self.chat.running() {
            return;
        }
        self.ui.set_text(FIELD, "");
        let chips = std::mem::take(&mut self.chat.chips);
        self.chat_run(q, chips);
    }

    /// For a question when agents may use every page: the space the person is in, its pages (named
    /// for the agent), and the other spaces.
    fn chat_where(&mut self) -> String {
        let spaces = self.core.spaces();
        let pages = self.chat_pages();
        let (mut here, mut others, mut current) = (vec![], vec![], String::new());
        for (i, s) in spaces.iter().enumerate() {
            let its: Vec<&Page> = pages.iter().filter(|p| p.space as usize == i).collect();
            if s.current {
                current = s.name.clone();
                for p in its.iter().take(80) {
                    let n = self.agent_name(p.id);
                    here.push(format!("{n} \u{201C}{}\u{201D} {}{}", p.title, p.url, if p.has(PAGE_FOCUSED) { " (in front)" } else { "" }));
                }
            } else if !its.is_empty() {
                others.push(format!("\u{201C}{}\u{201D} ({} pages)", s.name, its.len()));
            }
        }
        let mut out = format!("[The person is in their space \u{201C}{current}\u{201D}");
        out += &if here.is_empty() { ", which has no pages".into() } else { format!(", with these pages: {}", here.join("; ")) };
        if !others.is_empty() {
            out += &format!(". Their other spaces: {} (`tsubasa tabs` lists every page)", others.join(", "));
        }
        out + ".]\n\n"
    }

    fn chat_run(&mut self, q: String, chips: Vec<Chip>) {
        self.chat.turns.push(Turn::new(&q, chips.clone()));
        self.chat.last = Some(Instant::now());
        self.chat.moved_aside = false;
        self.chat.stopping = false;
        self.chat.step = None;
        self.chat_to_end();
        let fail = |st: &mut State, note: &str| {
            if let Some(t) = st.chat.turns.last_mut() {
                (t.how, t.note) = (How::Error, note.into());
            }
        };
        let Some((program, first)) = claude() else {
            return fail(self, "Claude Code isn\u{2019}t installed on this PC: Tsubasa runs it on your own sign-in. Install it, then ask again.");
        };
        let Some(cli) = crate::setup::cli() else { return fail(self, "This copy of Tsubasa has no `tsubasa` command for the agent.") };
        let s = self.core.settings().0;
        // This question's pages, named for the agent (t3), and every page of the chat, granted while
        // it runs (follow-ups may mean them).
        for tab in self.chat.given.clone() {
            if !self.agent_may_use(tab) {
                self.chat.lent.push(tab);
            }
            self.agent_grant(tab);
        }
        let named: Vec<String> = chips.iter().map(|c| format!("{} \u{201C}{}\u{201D} {}", self.agent_name(c.tab), c.title, c.url)).collect();
        let every = s.agent_pages == 2;
        let mut prompt = String::new();
        if every {
            // All their pages are the agent's to read (their setting): where they are, so "this
            // space" and "my tabs" mean something.
            prompt += &self.chat_where();
            if !named.is_empty() {
                prompt += &format!("[This message is about: {}.]\n\n", named.join("; "));
            }
        } else if !named.is_empty() {
            prompt += &format!("[Pages for this message, the person's own, open in Tsubasa: {}. Work in them with `-t <name>`; don't use any other of their pages.]\n\n", named.join("; "));
        } else {
            prompt += "[No page given with this message: if it needs the web, open your own pages with `tsubasa open`.]\n\n";
        }
        prompt += &q;

        let mut context = String::from(
            "You're working in Tsubasa, the person's web browser, through the `tsubasa` command (how to use it is below). \
             They asked in Tsubasa's chat: they see your final answer, rendered as Markdown, and not your commands unless they \
             open them, so end with a short answer: what you did or found. ",
        );
        context += if every {
            "The person lets agents use every one of their pages (their setting): each message says which space they're in \
             and its pages by name (t1, t2\u{2026}), and `tsubasa tabs` lists every space's. A message with pages attached is about \
             those; otherwise use the pages it means (\"this space\", \"my tabs\": the space they're in; \"all my tabs\": \
             every space but Agents). To go through many pages, read each with `tsubasa text -t <name>` (several at once \
             with `tsubasa run`), not snapshots. Asleep pages wake in the background when you read them. Only read the \
             person's pages unless they ask you to act on one; never close them. New pages you open go to the Agents space. "
        } else {
            "Each message says which of their pages to use, by \
             name (t1, t2\u{2026}): use exactly those, never another of their tabs (not one from earlier in the chat unless this \
             message names it, and not one you find with `tsubasa tabs`). New pages you open go to the Agents space. "
        };
        if s.agent_reach < 2 {
            context += "Run only `tsubasa` commands: one per call, or several at once with `tsubasa run 'cmd; cmd'`. \
                        No shell loops, pipes, `&&`, redirects or other programs: they're refused. ";
        }
        match s.agent_reach {
            0 => context += "You can only use the browser here: no files. ",
            1 => context += "You can use the browser and read files (not change them). ",
            _ => {}
        }
        context += "\n\n";
        context += &skill(&cli);

        // Where it works: home, as in a terminal, only when it may do everything; else a folder of
        // its own. A chat carried on runs where it began (Claude Code finds a conversation by its
        // folder).
        let home = std::env::var_os("USERPROFILE").map(PathBuf::from);
        let own = self.prefs.folder().map(|f| f.join("Agent"));
        let mut cwd = if s.agent_reach >= 2 { home.or(own) } else { own.or(home) }.unwrap_or_else(std::env::temp_dir);
        if let (Some(c), Some(_)) = (&self.chat.cwd, &self.chat.session) {
            if c.is_dir() {
                cwd = c.clone();
            }
        }
        let _ = std::fs::create_dir_all(&cwd);

        let mut cmd = Command::new(program);
        cmd.args(first).args(["-p", "--output-format", "stream-json", "--verbose", "--append-system-prompt", &context]);
        if let Some(s) = &self.chat.session {
            cmd.args(["--resume", s]);
        }
        match s.agent_reach {
            // The browser and nothing else: one tool (Bash), only `tsubasa` allowed, no other MCP servers.
            0 => cmd.args(["--tools", "Bash", "--allowedTools", "Bash(tsubasa:*)", "--permission-mode", "dontAsk", "--strict-mcp-config"]),
            1 => cmd.args(["--tools", "Bash,Read,Glob,Grep", "--allowedTools", "Bash(tsubasa:*)", "Read", "Glob", "Grep", "--permission-mode", "dontAsk", "--strict-mcp-config"]),
            // Everything, as the person chose (and was told what it means).
            _ => cmd.args(["--permission-mode", "bypassPermissions"]),
        };
        let mut paths: Vec<PathBuf> = cli.parent().map(|p| vec![p.to_path_buf()]).unwrap_or_default();
        paths.extend(std::env::split_paths(&std::env::var_os("PATH").unwrap_or_default()));
        if let Ok(p) = std::env::join_paths(paths) {
            cmd.env("PATH", p);
        }
        cmd.env("TSUBASA_AGENT_SOCKET", crate::pipe::name()).current_dir(&cwd);
        match start(cmd, prompt, self.hwnd) {
            Ok(run) => {
                self.chat.run = Some(run);
                self.chat.cwd = Some(cwd);
                self.chat_save();
            }
            Err(e) => {
                self.chat_give_back();
                fail(self, &format!("Claude Code didn\u{2019}t start: {e}"));
            }
        }
    }

    /// The agent's lines, from its queue.
    pub fn chat_said(&mut self) {
        loop {
            let Some(said) = self.chat.run.as_ref().and_then(|(_, rx)| rx.try_recv().ok()) else { return };
            match said {
                Said::Line(l) => {
                    if let Ok(e) = serde_json::from_str::<Value>(&l) {
                        self.chat_event(&e);
                    }
                }
                Said::End(ok, why) => return self.chat_ended(ok, &why),
            }
        }
    }

    fn chat_event(&mut self, e: &Value) {
        if let Some(s) = e["session_id"].as_str() {
            self.chat.session = Some(s.into());
        }
        let at_end = self.chat_at_end();
        let Some(turn) = self.chat.turns.last_mut() else { return };
        let blocks = || e["message"]["content"].as_array().into_iter().flatten();
        let mut aside = false;
        match e["type"].as_str().unwrap_or("") {
            "assistant" => {
                for b in blocks() {
                    match b["type"].as_str() {
                        Some("text") if b["text"].as_str().is_some_and(|t| !t.is_empty()) => turn.items.push(Item { step: false, text: b["text"].as_str().unwrap_or("").into(), id: String::new(), failed: None }),
                        Some("tool_use") => {
                            let cmd = browser_command(b).or(b["input"]["command"].as_str()).or(b["name"].as_str()).unwrap_or("");
                            turn.items.push(Item { step: true, text: short(cmd, 200), id: b["id"].as_str().unwrap_or("").into(), failed: None });
                            self.chat.step = Some(step_words(b));
                            aside |= on_a_page(b);
                        }
                        _ => {}
                    }
                }
            }
            "user" => {
                for b in blocks().filter(|b| b["is_error"].as_bool() == Some(true)) {
                    // A refused or failed step: noted quietly on the step, not shouted.
                    let words = b["content"].as_str().map(str::to_string).unwrap_or_else(|| b["content"].as_array().into_iter().flatten().filter_map(|c| c["text"].as_str()).collect::<Vec<_>>().join(" "));
                    let line = words.lines().next().unwrap_or("").trim().to_string();
                    for it in turn.items.iter_mut().filter(|i| i.step && Some(i.id.as_str()) == b["tool_use_id"].as_str()) {
                        it.failed = Some(if line.is_empty() { "it didn\u{2019}t say why".into() } else { line.clone() });
                    }
                }
            }
            "result" => {
                if e["is_error"].as_bool() == Some(true) {
                    turn.how = How::Error;
                    turn.note = e["result"].as_str().filter(|r| !r.is_empty()).unwrap_or("Claude Code stopped with an error.").into();
                }
                if let Some(ms) = e["duration_ms"].as_f64() {
                    turn.seconds = ms / 1000.0;
                }
            }
            _ => {}
        }
        if at_end {
            self.chat_to_end();
        }
        // On a page now: the chat gets out of the way (once a turn; Esc or the capsule do it after).
        if aside && !self.chat.moved_aside && self.chat.shown {
            self.chat.moved_aside = true;
            self.chat_close_picker();
            self.chat_dismiss();
        }
    }

    fn chat_at_end(&self) -> bool {
        // The scroll is held to its end as it's drawn: near it is at it.
        self.ui.scroll.get(&ui::key("chat/body")).copied().unwrap_or(0.0) >= self.chat.doc_h - self.chat.body_h - 24.0
    }

    fn chat_ended(&mut self, ok: bool, why: &str) {
        self.chat.run = None;
        self.chat.step = None;
        self.chat.last = Some(Instant::now());
        let stopping = std::mem::take(&mut self.chat.stopping);
        let shown = self.chat.shown;
        self.chat.unseen = !shown;
        if let Some(t) = self.chat.turns.last_mut() {
            if t.how == How::Running {
                t.how = if stopping { How::Stopped } else if ok || !t.answer().is_empty() { How::Done } else { How::Error };
                if t.how == How::Error {
                    t.note = if why.is_empty() { "Claude Code stopped with an error.".into() } else { short(why, 300) };
                }
            }
            if t.seconds == 0.0 {
                t.seconds = t.started.elapsed().as_secs_f64();
            }
            if !shown {
                let answer = t.answer();
                let title = match t.how {
                    How::Done => format!("{NAME} is done"),
                    How::Stopped => format!("{NAME} stopped"),
                    _ => format!("{NAME} couldn\u{2019}t finish"),
                };
                let body = if answer.is_empty() { t.note.clone() } else { md::plain(&answer) };
                self.chat_note(&title, &body, false);
            }
        }
        self.chat_give_back();
        self.chat_save();
    }

    /// The chat's pages go back to the person (those they shared stay shared).
    fn chat_give_back(&mut self) {
        for tab in std::mem::take(&mut self.chat.lent) {
            self.agent_ungrant(tab);
        }
    }

    pub fn chat_stop(&mut self) {
        use std::os::windows::process::CommandExt;
        let Some((pid, _)) = &self.chat.run else { return };
        // It and what it runs.
        let _ = Command::new("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).creation_flags(NO_WINDOW).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
        self.chat.stopping = true;
        self.agent_answer_needs(false);
    }

    /// The agent waits for the person (a handoff): said over the capsule when the chat is away.
    pub fn chat_needs(&mut self, words: &str) {
        if self.chat.running() && !self.chat.shown {
            self.chat_note(&format!("{NAME} needs you"), words, true);
        }
    }

    fn chat_note(&mut self, title: &str, body: &str, orange: bool) {
        self.chat.note = Some(Note { title: title.into(), body: short(body, 220), orange, at: Instant::now() });
        // In another app: Windows says it.
        if !self.ui.hold && unsafe { GetForegroundWindow() } != self.hwnd {
            self.notify(title, &short(body, 200), "");
        }
    }

    // --- Saved chats and their list ---

    fn chat_folder(&self) -> Option<PathBuf> { self.prefs.folder().map(|f| f.join("Agent chats")) }

    fn chat_save(&mut self) {
        let (Some(dir), false) = (self.chat_folder(), self.chat.turns.is_empty()) else { return };
        let id = self.chat.id.get_or_insert_with(|| format!("{:x}", (now() * 1000.0) as u64)).clone();
        let chips = |p: &[Chip]| p.iter().map(|c| json!({"tab": c.tab, "title": c.title, "url": c.url, "letter": c.letter, "rgb": [c.rgb.r, c.rgb.g, c.rgb.b]})).collect::<Vec<_>>();
        let turns: Vec<Value> = self
            .chat
            .turns
            .iter()
            .map(|t| {
                let items: Vec<Value> = t.items.iter().map(|i| json!({"step": i.step, "text": i.text, "failed": i.failed})).collect();
                json!({"q": t.q, "pages": chips(&t.pages), "items": items, "seconds": t.seconds, "note": t.note,
                       "how": match t.how { How::Done => "done", How::Error => "error", _ => "stopped" }})
            })
            .collect();
        let v = json!({"title": self.chat.turns[0].q, "updated": now(), "session": self.chat.session, "cwd": self.chat.cwd, "turns": turns});
        crate::prefs::write_whole(&dir.join(format!("{id}.json")), &serde_json::to_vec(&v).unwrap_or_default());
    }

    fn chat_list(&mut self) {
        if self.chat.listing {
            return;
        }
        self.chat_close_picker();
        self.chat.listing = true;
        self.chat.draft = self.ui.text(FIELD);
        self.ui.set_text(FIELD, "");
        self.chat.sel = 0;
        self.ui.scroll.insert(ui::key("chat/body"), 0.0);
        let files = self.chat_folder().and_then(|d| std::fs::read_dir(d).ok());
        let mut all: Vec<Listed> = files
            .into_iter()
            .flatten()
            .filter_map(|e| {
                let file = e.ok()?.path();
                if file.extension()? != "json" {
                    return None;
                }
                let v: Value = serde_json::from_slice(&std::fs::read(&file).ok()?).ok()?;
                let turns = v["turns"].as_array()?;
                Some(Listed {
                    id: file.file_stem()?.to_string_lossy().into_owned(),
                    title: v["title"].as_str()?.split_whitespace().collect::<Vec<_>>().join(" "),
                    updated: v["updated"].as_f64().unwrap_or(0.0),
                    turns: turns.len(),
                    site: turns.iter().flat_map(|t| read_chips(&t["pages"])).next(),
                    file,
                })
            })
            .collect();
        all.sort_by(|a, b| b.updated.total_cmp(&a.updated));
        all.truncate(200);
        self.chat.list = all;
    }

    fn chat_leave_list(&mut self) {
        self.chat.listing = false;
        let draft = std::mem::take(&mut self.chat.draft);
        self.ui.set_text(FIELD, &draft);
        self.chat_to_end();
    }

    fn chat_listed(&self) -> Vec<Listed> {
        let q = self.ui.text(FIELD).trim().to_lowercase();
        self.chat.list.iter().filter(|c| q.is_empty() || c.title.to_lowercase().contains(&q)).cloned().collect()
    }

    /// A chat from the list: the conversation as it was, ready to carry on.
    fn chat_open_saved(&mut self, c: &Listed) {
        if self.chat.id.as_ref() == Some(&c.id) {
            return self.chat_leave_list();
        }
        if self.chat.running() {
            return self.toast("The agent is still working in this chat");
        }
        let Some(v) = std::fs::read(&c.file).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()) else { return self.toast("That chat couldn\u{2019}t be read") };
        self.chat_new();
        let turns = v["turns"].as_array().into_iter().flatten().map(|t| {
            let mut turn = Turn::new(t["q"].as_str().unwrap_or(""), read_chips(&t["pages"]));
            turn.how = match t["how"].as_str() {
                Some("done") => How::Done,
                Some("error") => How::Error,
                _ => How::Stopped,
            };
            turn.seconds = t["seconds"].as_f64().unwrap_or(0.0);
            turn.note = t["note"].as_str().unwrap_or("").into();
            turn.items = t["items"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|i| Item { step: i["step"].as_bool() == Some(true), text: i["text"].as_str().unwrap_or("").into(), id: String::new(), failed: i["failed"].as_str().map(str::to_string) })
                .collect();
            turn
        });
        self.chat.turns = turns.collect();
        self.chat.session = v["session"].as_str().map(str::to_string);
        self.chat.cwd = v["cwd"].as_str().map(PathBuf::from);
        self.chat.id = Some(c.id.clone());
        self.chat_to_end();
    }

    // --- Keys ---

    /// A key while the chat is up: true when it's the chat's (the field gets the rest).
    pub fn chat_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool, alt: bool) -> bool {
        let empty = self.ui.text(FIELD).is_empty();
        let listed = if self.chat.listing { self.chat_listed().len() } else { 0 };
        match v {
            VK_ESCAPE if self.chat.asking => self.chat.asking = false,
            VK_ESCAPE if self.chat.listing => self.chat_leave_list(),
            VK_ESCAPE => self.chat_dismiss(),
            VK_OEM_PERIOD if ctrl => self.chat_stop(),
            VK_N if ctrl && !shift && !self.chat.running() => self.chat_new(),
            VK_OEM_4 if ctrl && self.chat.listing => self.chat_leave_list(),
            VK_OEM_4 if ctrl => self.chat_list(),
            VK_RETURN if self.chat.asking => self.chat_answer(1),
            _ if self.chat.asking => {}
            VK_UP | VK_DOWN if self.chat.listing => {
                let d = if v == VK_DOWN { 1 } else { listed.max(1) - 1 };
                self.chat.sel = (self.chat.sel + d) % listed.max(1);
                // The chosen one in view.
                let at = 54.0 * self.chat.sel as f32;
                let s = self.ui.scroll.entry(ui::key("chat/body")).or_insert(0.0);
                *s = s.clamp((at - 300.0).max(0.0), at + 60.0);
            }
            VK_RETURN if self.chat.listing => {
                if let Some(c) = self.chat_listed().get(self.chat.sel).cloned() {
                    self.chat_open_saved(&c);
                }
            }
            VK_UP | VK_DOWN if self.chat.picks.as_ref().is_some_and(|(_, p)| !p.is_empty()) => {
                let n = self.chat.picks.as_ref().map_or(1, |(_, p)| p.len());
                self.chat.pick = (self.chat.pick + if v == VK_DOWN { 1 } else { n - 1 }) % n;
            }
            VK_RETURN | VK_TAB if self.chat.picks.is_some() => self.chat_choose(self.chat.pick),
            VK_RETURN if !shift => self.chat_send(),
            VK_BACK if empty && !self.chat.chips.is_empty() => {
                self.chat.chips.pop();
            }
            VK_CONTROL | VK_SHIFT | VK_MENU => {}
            _ if alt || (ctrl && !matches!(v, VK_A | VK_C | VK_V | VK_X | VK_Z | VK_BACK | VK_DELETE | VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN | VK_HOME | VK_END | VK_RETURN)) => {
                // Anything else of Tsubasa's (Ctrl+T, Ctrl+L...): the chat steps aside first.
                self.chat_close_picker();
                self.chat_dismiss();
                return false;
            }
            _ => {
                // Typing goes to the question, wherever the click left the keyboard.
                self.ui_focus(ui::key(FIELD));
                self.ui_key(v, ctrl, shift);
                self.chat_typed();
            }
        }
        true
    }

    /// A character for the question.
    pub fn chat_char(&mut self, s: &str) {
        self.ui_focus(ui::key(FIELD));
        self.ui_char(s);
        self.chat_typed();
    }

    /// What the self test looks at.
    pub fn chat_state(&self) -> Value {
        json!({"shown": self.chat.shown, "running": self.chat.running(), "minimized": self.chat.minimized, "turns": self.chat.turns.len(), "listing": self.chat.listing, "listed": self.chat.list.len(),
               "chips": self.chat.chips.iter().map(|c| c.title.clone()).collect::<Vec<_>>(), "picks": self.chat.picks.as_ref().map(|(_, p)| p.len()), "asking": self.chat.asking, "note": self.chat.note.as_ref().map(|n| n.title.clone()),
               "last": self.chat.turns.last().map(|t| json!({"how": format!("{:?}", t.how), "answer": t.answer(), "steps": t.steps(), "note": t.note})), "session": self.chat.session})
    }

    /// Alt+Shift+Space, from any app: the command panel.
    pub fn anywhere(&mut self) {
        unsafe {
            if IsIconic(self.hwnd).as_bool() {
                let _ = ShowWindow(self.hwnd, SW_RESTORE);
            }
            let _ = SetForegroundWindow(self.hwnd);
        }
        self.core.panel_open_anywhere(self.prefs.on("anywhere.browser", false));
    }
}

fn chip(p: &Page) -> Chip { Chip { tab: p.id, title: short(if p.title.is_empty() { &p.domain } else { &p.title }, 40), url: p.url.clone(), letter: p.fav_letter.clone(), rgb: p.fav_rgb } }

fn read_chips(v: &Value) -> Vec<Chip> {
    let f = |v: &Value| v.as_f64().unwrap_or(0.4) as f32;
    v.as_array()
        .into_iter()
        .flatten()
        .map(|c| Chip {
            tab: c["tab"].as_u64().unwrap_or(0),
            title: c["title"].as_str().unwrap_or("").into(),
            url: c["url"].as_str().unwrap_or("").into(),
            letter: c["letter"].as_str().unwrap_or("?").into(),
            rgb: Rgb { r: f(&c["rgb"][0]), g: f(&c["rgb"][1]), b: f(&c["rgb"][2]) },
        })
        .collect()
}

/// Runs it with the question on its standard input; its lines come through the queue, a WM_CHAT
/// posted for each.
fn start(mut cmd: Command, prompt: String, hwnd: HWND) -> std::io::Result<(u32, Receiver<Said>)> {
    use std::os::windows::process::CommandExt;
    let mut child = cmd.creation_flags(NO_WINDOW).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
    let pid = child.id();
    let (tx, rx) = channel();
    let window = hwnd.0 as isize;
    let (mut into, out, mut err) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
    std::thread::Builder::new().name("tsubasa-chat-ask".into()).spawn(move || {
        if let Some(i) = &mut into {
            let _ = i.write_all(prompt.as_bytes());
        }
    })?;
    let why = std::thread::Builder::new().name("tsubasa-chat-why".into()).spawn(move || {
        let mut s = vec![];
        if let Some(e) = &mut err {
            let _ = e.read_to_end(&mut s);
        }
        String::from_utf8_lossy(&s).lines().map(str::trim).rfind(|l| !l.is_empty()).unwrap_or("").to_string()
    })?;
    std::thread::Builder::new().name("tsubasa-chat".into()).spawn(move || {
        let tell = |s: Said| {
            let sent = tx.send(s).is_ok();
            unsafe {
                let _ = PostMessageW(Some(HWND(window as *mut _)), WM_CHAT, WPARAM(0), LPARAM(0));
            }
            sent
        };
        if let Some(o) = out {
            let mut lines = BufReader::new(o);
            let mut b = vec![];
            while lines.read_until(b'\n', &mut b).is_ok_and(|n| n > 0) {
                if !tell(Said::Line(String::from_utf8_lossy(&b).trim().to_string())) {
                    break;
                }
                b.clear();
            }
        }
        let ok = child.wait().is_ok_and(|s| s.success());
        tell(Said::End(ok, why.join().unwrap_or_default()));
    })?;
    Ok((pid, rx))
}

// --- Drawing ---

/// A page's icon and title on a light plate: its width; drawn when `at` says where.
fn draw_chip(st: &State, c: &Chip, at: Option<(f32, f32)>, more: f32) -> f32 {
    let tw = st.g.text_w(&c.title, Font::Medium, 12.0).min(200.0);
    let w = tw + 36.0 + more;
    if let Some((x, y)) = at {
        let r = R::new(x, y, w, 24.0);
        st.g.round(r, 8.0, C::white(0.1));
        icon(st, c, R::new(x + 6.0, y + 4.0, 16.0, 16.0));
        st.g.text(&c.title, R::new(x + 27.0, y, tw + 2.0, 24.0), Font::Medium, 12.0, C::white(0.88), Align::Left);
    }
    w
}

fn icon(st: &State, c: &Chip, r: R) {
    let fav = st.tabs.get(&c.tab).and_then(|t| t.favicon.clone());
    crate::draw::fav_tile(st, r, &c.letter, c.rgb, fav.as_ref(), 1.0);
}

/// A button of the chat's own: its width, drawn at (x, y).
fn button(st: &mut State, x: f32, y: f32, name: &str, title: &str, keys: &str, fill: C, f: impl Fn(&mut State) + 'static) -> f32 {
    let tw = st.g.text_w(title, Font::Semi, 12.5);
    let kw = if keys.is_empty() { 0.0 } else { st.g.text_w(keys, Font::Medium, 11.5) + 6.0 };
    let r = R::new(x, y, tw + kw + 24.0, 28.0);
    let h = act(st, r, name, f);
    st.g.round(r, 9.0, if ui::hover(st, h) { fill.a(fill.3 + 0.1) } else { fill });
    st.g.text(title, R::new(x + 12.0, y, tw + 2.0, 28.0), Font::Semi, 12.5, C::white(0.96), Align::Left);
    if kw > 0.0 {
        st.g.text(keys, R::new(x + 18.0 + tw, y, kw, 28.0), Font::Medium, 11.5, C::white(0.5), Align::Left);
    }
    r.w
}

pub fn draw(st: &mut State) {
    note(st);
    if !st.chat.shown {
        return;
    }
    let full = R::new(0.0, 0.0, st.w, st.h);
    act(st, full, "chat/out", |st| st.chat_dismiss());
    let reach = (st.w * st.w + st.h * st.h).sqrt() * 0.62;
    st.g.radial(full, st.w / 2.0, st.h * 0.25, reach, reach, &[(0.0, C::black(0.18)), (0.6, C::black(0.36)), (1.0, C::black(0.5))]);
    let w = (st.w - 24.0).min(840.0);
    let top = (st.h * 0.13).min(116.0);
    // The question: as tall as it is, five lines at most, its pages under it.
    let fw = w - 48.0 - 16.0;
    let fh = ui::area_h(st, FIELD, fw, Font::Ui, 19.0).min(5.0 * 26.0 + 16.0);
    let chips = if st.chat.listing { vec![] } else { st.chat.chips.clone() };
    let row = (fh + 20.0).max(62.0) + if chips.is_empty() { 0.0 } else { 30.0 };
    let max_body = (st.h - top - 24.0 - row - 1.0 - FOOTER).max(120.0);
    let mut body = st.chat.doc_h.max(if st.chat.turns.is_empty() { 96.0 } else { 120.0 }).min(max_body);
    let picker_h = st.chat.picks.as_ref().map(|(_, p)| if p.is_empty() { 46.0 } else { 10.0 + p.len() as f32 * 46.0 + if st.chat.asking { 68.0 } else { 0.0 } });
    if let Some(h) = picker_h {
        body = body.max((h + 20.0).min(max_body));
    }
    let c = R::new(((st.w - w) / 2.0).round(), top.round(), w, row + 1.0 + body + FOOTER);
    for i in 1..=10 {
        let f = i as f32 * 3.0;
        st.g.round(R::new(c.x - f, c.y - f + f * 0.5, c.w + 2.0 * f, c.h + 2.0 * f), RADIUS + f, C::black(0.026));
    }
    st.g.round_vgrad(c, RADIUS, &[(0.0, C(0.075, 0.075, 0.085, 1.0)), (0.6, C(0.09, 0.09, 0.1, 1.0)), (1.0, C(0.13, 0.13, 0.145, 1.0))]);
    st.g.stroke_round(c.inset(0.5, 0.5), RADIUS - 0.5, C::white(0.12), 1.0);
    st.hits.push((c, crate::win::Hit::PopBody));

    st.g.star(c.x + 35.0, c.y + 31.0, 22.0, VIOLET, 0.0);
    let text_h = (fh + 20.0).max(62.0);
    let placeholder = if st.chat.listing { "Search your agent chats and watches\u{2026}".to_string() } else { ask_text() };
    ui::area(st, R::new(c.x + 48.0, c.y + (text_h - fh) / 2.0, fw, fh), FIELD, &placeholder, Font::Ui, 19.0, false, Some(Rc::new(|st: &mut State, _| st.chat_send())));
    let mut x = c.x + 58.0;
    for p in &chips {
        let pw = draw_chip(st, p, None, 18.0);
        if x + pw > c.right() - 24.0 {
            st.g.text(&format!("+{}", chips.len()), R::new(x, c.y + text_h - 8.0, 40.0, 24.0), Font::Medium, 12.0, C::white(0.5), Align::Left);
            break;
        }
        draw_chip(st, p, Some((x, c.y + text_h - 8.0)), 18.0);
        let tab = p.tab;
        ui::icon_button(st, R::new(x + pw - 21.0, c.y + text_h - 5.0, 18.0, 18.0), &format!("chat/chip/{tab}"), '\u{E711}', 8.0, C::white(0.5), Rc::new(move |st| st.chat.chips.retain(|c| c.tab != tab)));
        x += pw + 6.0;
    }
    st.g.fill(R::new(c.x + 20.0, c.y + row, w - 40.0, 1.0), C::white(0.08));

    let part = R::new(c.x, c.y + row + 1.0, w, body);
    if picker_h.is_some() {
        picker(st, R::new(c.x + 14.0, part.y + 6.0, w - 28.0, picker_h.unwrap_or(0.0)));
    } else {
        let mut tall = 0.0;
        ui::scroll(st, part, "chat/body", |st, y| {
            let end = if st.chat.listing { list(st, c, y) } else { conversation(st, c, y, part) };
            tall = end - y;
            end
        });
        st.chat.doc_h = tall;
        st.chat.body_h = part.h;
        if std::mem::take(&mut st.chat.to_end) {
            let (k, end) = (ui::key("chat/body"), (tall - part.h).max(0.0));
            st.ui.scroll.insert(k, end);
            // (Opened again: it's there at once, not on its way.)
            if std::mem::take(&mut st.chat.opened) {
                st.eases.insert(k, end);
            }
            st.drew_moving = true;
        }
    }
    footer(st, R::new(c.x, c.bottom() - FOOTER, w, FOOTER));
}

fn footer(st: &mut State, r: R) {
    let running = st.chat.running();
    let hints: &[(&[&str], &str)] = if st.chat.listing {
        &[(&["\u{2191}", "\u{2193}"], "choose"), (&["\u{21B5}"], "open"), (&["Esc"], "back")]
    } else {
        &[(&["@"], "add a page"), (&["Shift", "\u{21B5}"], "new line"), (&["Esc"], if running { "keep working in the background" } else { "close" })]
    };
    // Right: Stop (while it works), Show steps, All chats, New chat.
    let mut right = r.right() - 16.0;
    let mut place = |st: &mut State, name: &str, title: &str, glyph: char, on: bool, f: fn(&mut State)| {
        let tw = st.g.text_w(title, Font::Medium, 11.5);
        let b = R::new(right - tw - 35.0, r.y + 5.0, tw + 35.0, 24.0);
        let h = act(st, b, name, f);
        let ink = C::white(if on { 0.85 } else { 0.5 });
        if on || ui::hover(st, h) {
            st.g.round(b, 8.0, C::white(0.1));
        }
        st.g.icon(glyph, R::new(b.x + 8.0, b.y, 14.0, 24.0), 11.0, ink);
        st.g.text(title, R::new(b.x + 26.0, b.y, tw + 2.0, 24.0), Font::Medium, 11.5, ink, Align::Left);
        right = b.x - 6.0;
    };
    if !running && (st.chat.listing || !st.chat.turns.is_empty()) {
        place(st, "chat/new", "New chat", '\u{E70F}', false, |st| st.chat_new());
    }
    if !st.chat.listing {
        place(st, "chat/all", "All chats", '\u{E8F2}', false, |st| st.chat_list());
        let on = st.chat.show_steps;
        place(st, "chat/steps", "Show steps", if on { '\u{E73E}' } else { '\u{E8FD}' }, on, |st| st.chat.show_steps = !st.chat.show_steps);
        if running {
            place(st, "chat/stop", "Stop", '\u{E71A}', false, |st| st.chat_stop());
        }
    }
    let mut x = r.x + 22.0;
    for (keys, words) in hints {
        let keys: Vec<String> = keys.iter().map(|k| k.to_string()).collect();
        let kw: f32 = keys.iter().map(|k| (st.g.text_w(k, Font::Ui, 11.0) + 10.0).max(16.0) + 4.0).sum();
        let ww = st.g.text_w(words, Font::Ui, 11.0);
        if x + kw + ww + 12.0 > right {
            break;
        }
        crate::draw::keycaps(st, &keys, x + kw - 4.0, r.cy(), 16.0, 0.8);
        st.g.text(words, R::new(x + kw + 1.0, r.y, ww + 2.0, r.h), Font::Ui, 11.0, C::white(0.36), Align::Left);
        x += kw + ww + 17.0;
    }
}

fn picker(st: &mut State, r: R) {
    let Some((_, all)) = st.chat.picks.clone() else { return };
    st.g.round(r, 18.0, C(0.075, 0.075, 0.08, 1.0));
    st.g.stroke_round(r.inset(0.25, 0.25), 18.0, C::white(0.1), 0.5);
    if all.is_empty() {
        st.g.text("No open page matches", R::new(r.x + 16.0, r.y, r.w - 32.0, r.h), Font::Ui, 13.0, C::white(0.45), Align::Left);
        return;
    }
    let spaces = st.core.spaces();
    let mut y = r.y + 6.0;
    for (i, p) in all.iter().enumerate() {
        let asking = st.chat.asking && i == st.chat.pick;
        let row = R::new(r.x + 6.0, y, r.w - 12.0, if asking { 112.0 } else { 44.0 });
        let mut on = false;
        if !asking {
            let h = act(st, row, &format!("chat/pick/{i}"), move |st| st.chat_choose(i));
            on = ui::hover(st, h);
        }
        if i == st.chat.pick {
            st.g.round(row, 12.0, C::white(if asking { 0.07 } else { 0.11 }));
        } else if on {
            st.g.round(row, 12.0, C::white(0.08));
        }
        icon(st, &chip(p), R::new(row.x + 12.0, row.y + 12.0, 20.0, 20.0));
        let may = st.chat_may_use(p.id);
        let right = row.right() - 12.0 - if may { 0.0 } else { 92.0 };
        let place = format!("{} \u{B7} {}", p.domain, spaces.get(p.space as usize).map_or("\u{2014}", |s| s.name.as_str()));
        let sw = st.g.text_w(&place, Font::Ui, 12.0).min(260.0);
        let title = if p.title.is_empty() { &p.domain } else { &p.title };
        let tw = st.g.text_w(title, Font::Medium, 13.5).min(right - row.x - 42.0 - sw - 12.0).max(40.0);
        st.g.text(title, R::new(row.x + 42.0, row.y, tw + 1.0, 44.0), Font::Medium, 13.5, C::white(0.94), Align::Left);
        st.g.text(&place, R::new(row.x + 52.0 + tw, row.y + 1.0, sw + 1.0, 44.0), Font::Ui, 12.0, C::white(0.42), Align::Left);
        if !may {
            st.g.icon('\u{E72E}', R::new(right + 6.0, row.y, 14.0, 44.0), 10.0, C::white(0.4));
            st.g.text("Not shared", R::new(right + 24.0, row.y, 72.0, 44.0), Font::Ui, 11.5, C::white(0.4), Align::Left);
        }
        if asking {
            st.g.text(&format!("Let {NAME} use this page? It reads it and acts on it as you, signed in. You\u{2019}ll see it work and can stop it."), R::new(row.x + 42.0, row.y + 40.0, row.w - 58.0, 18.0), Font::Ui, 12.5, C::white(0.72), Align::Left);
            let (mut x, y) = (row.x + 42.0, row.y + 66.0);
            x += button(st, x, y, "chat/allow", "Allow in this chat", "\u{21B5}", VIOLET.a(0.5), |st| st.chat_answer(1)) + 8.0;
            x += button(st, x, y, "chat/share", "Always share it", "", C::white(0.1), |st| st.chat_answer(2)) + 8.0;
            button(st, x, y, "chat/not", "Not this one", "Esc", C::white(0.1), |st| st.chat_answer(0));
        }
        y += row.h + 2.0;
    }
}

/// Text over as many lines as it needs, from (x, y): its height.
fn words(st: &State, t: &str, x: f32, y: f32, w: f32, font: Font, size: f32, c: C) -> f32 {
    let h = st.g.wrap_h(t, w, font, size);
    st.g.text_wrap(t, R::new(x, y, w, h + 2.0), font, size, c);
    h
}

fn conversation(st: &mut State, c: R, top: f32, part: R) -> f32 {
    let (x, tw) = (c.x + 28.0, c.w - 56.0);
    let mut y = top + 18.0;
    if st.chat.turns.is_empty() {
        let reach = match st.core.settings().0.agent_reach {
            0 => "It can use the browser only",
            1 => "It can use the browser and read your files",
            _ => "It has full access to this PC",
        };
        let intro = if claude().is_some() {
            format!("{NAME} works in Tsubasa for you, on the pages you give it: type @ to add one. It stops for you at sign-ins and payments. {reach} (Settings \u{203A} Agents).")
        } else {
            "Tsubasa runs Claude Code on your own sign-in, and it isn\u{2019}t installed on this PC. Install it to ask an agent here.".to_string()
        };
        return y + words(st, &intro, x, y, tw, Font::Ui, 13.0, C::white(0.46)) + 18.0;
    }
    let needs = st.agent_needs();
    let count = st.chat.turns.len();
    for ti in 0..count {
        let last = ti + 1 == count;
        // The question: a bubble on the right, its pages in it.
        let (q, pages, how, steps, expanded, seconds, note) = {
            let t = &st.chat.turns[ti];
            (t.q.clone(), t.pages.clone(), t.how, t.steps(), t.expanded, t.seconds, t.note.clone())
        };
        let max = c.w * 0.72;
        let qw = q.lines().map(|l| st.g.text_w(l, Font::Ui, 14.5)).fold(0.0, f32::max).ceil().min(max) + 1.0;
        let qh = st.g.wrap_h(&q, qw, Font::Ui, 14.5);
        let mut cw = 0.0;
        let mut kept = vec![];
        for p in &pages {
            let w = draw_chip(st, p, None, 0.0);
            if cw + w > max {
                break;
            }
            cw += w + 6.0;
            kept.push(p.clone());
        }
        let bw = qw.max(cw - 6.0) + 28.0;
        let extra = if kept.is_empty() { 0.0 } else { 31.0 };
        let b = R::new(c.right() - 28.0 - bw, y, bw, qh + 18.0 + extra);
        st.g.round(b, (b.h / 2.0).min(18.0), C::white(0.09));
        let mut cx = b.x + 14.0;
        for p in &kept {
            cx += draw_chip(st, p, Some((cx, b.y + 10.0)), 0.0) + 6.0;
        }
        words(st, &q, b.x + 14.0, b.y + 9.0 + extra, qw, Font::Ui, 14.5, C::white(0.94));
        y = b.bottom() + 14.0;

        // Its steps, folded, and what it's doing now.
        let running = how == How::Running && last;
        let open = st.chat.show_steps || expanded;
        if steps > 0 || running {
            let n = format!("{steps} step{}", if steps == 1 { "" } else { "s" });
            let mut say = if !running { n.clone() } else if needs.is_some() { "Waiting for you".into() } else { st.chat.step.clone().unwrap_or_else(|| "Thinking".into()) };
            if running && steps > 0 {
                say = format!("{say}  \u{B7}  {n}");
            }
            let lw = st.g.text_w(&say, Font::Ui, 12.5).min(tw - 60.0);
            let r = R::new(x - 8.0, y, lw + 35.0 + if steps > 0 { 18.0 } else { 0.0 }, 26.0);
            if steps > 0 {
                let h = act(st, r, &format!("chat/fold/{ti}"), move |st| {
                    if let Some(t) = st.chat.turns.get_mut(ti) {
                        t.expanded = !t.expanded;
                    }
                });
                if ui::hover(st, h) {
                    st.g.round(r, 8.0, C::white(0.07));
                }
                st.g.icon(if open { '\u{E70D}' } else { '\u{E76C}' }, R::new(r.right() - 20.0, y, 12.0, 26.0), 8.0, C::white(0.4));
            }
            let turn = if running { st.started.elapsed().as_secs_f32() * std::f32::consts::PI / 1.6 } else { 0.0 };
            st.drew_moving |= running;
            st.g.star(r.x + 14.5, r.cy(), 13.0, VIOLET.a(if running { 1.0 } else { 0.7 }), turn);
            st.g.text(&say, R::new(r.x + 27.0, y, lw + 2.0, 26.0), Font::Ui, 12.5, C::white(if running { 0.78 } else { 0.48 }), Align::Left);
            y += 30.0;
            if open && steps > 0 {
                let t = &st.chat.turns[ti];
                let end = t.items.iter().rposition(|i| i.step).unwrap_or(0);
                let mut lines = vec![];
                for i in &t.items[..=end] {
                    lines.push(if i.step { (format!("\u{203A} {}", i.text), Font::Mono, 11.5, VIOLET.a(0.8)) } else { (i.text.clone(), Font::Ui, 12.5, C::white(0.5)) });
                    if let Some(f) = &i.failed {
                        lines.push((format!("didn\u{2019}t work: {f}"), Font::Ui, 11.5, C::white(0.38)));
                    }
                }
                let iw = tw - 20.0;
                let h: f32 = lines.iter().map(|(t, f, s, _)| st.g.wrap_h(t, iw, *f, *s) + 3.0).sum::<f32>() + 17.0;
                st.g.round(R::new(x, y, tw, h), 12.0, C::white(0.045));
                let mut ly = y + 10.0;
                for (t, f, s, ink) in &lines {
                    ly += words(st, t, x + 10.0, ly, iw, *f, *s, *ink) + 3.0;
                }
                y += h + 12.0;
            }
        }
        // The person is needed: a card with the agent's words and the answers.
        if let (Some(w), true) = (&needs, running) {
            let r = R::new(x, y, tw, 92.0);
            st.g.round(r, 16.0, ORANGE.a(0.13));
            st.g.stroke_round(r.inset(0.4, 0.4), 16.0, ORANGE.a(0.4), 0.75);
            st.g.text(&format!("{NAME} needs you"), R::new(x + 16.0, y + 11.0, tw - 32.0, 20.0), Font::Semi, 13.5, ORANGE, Align::Left);
            st.g.text(w, R::new(x + 16.0, y + 31.0, tw - 32.0, 20.0), Font::Ui, 13.0, C::white(0.85), Align::Left);
            let bw = button(st, x + 16.0, y + 56.0, "chat/done", "Done, go on", "", ORANGE.a(0.45), |st| st.agent_answer_needs(true));
            button(st, x + 24.0 + bw, y + 56.0, "chat/halt", "Stop the agent", "", C::white(0.1), |st| st.chat_stop());
            y += 106.0;
        }
        let answer = st.chat.turns[ti].answer();
        if !answer.is_empty() {
            let key = (answer.len(), tw as u32);
            let doc = match &st.chat.turns[ti].doc {
                Some((n, w, d)) if (*n, *w) == key => d.clone(),
                _ => {
                    let d = Rc::new(Doc::new(&st.g, &answer, tw, 14.5));
                    st.chat.turns[ti].doc = Some((key.0, key.1, d.clone()));
                    d
                }
            };
            for (i, (r, to)) in doc.draw(&st.g, x, y, part.y, part.bottom()).into_iter().enumerate() {
                if !to.contains("://") {
                    continue;
                }
                let h = act(st, r, &format!("chat/link/{ti}/{i}"), move |st| {
                    st.chat_dismiss();
                    st.go_or_open(&to);
                });
                if ui::hover(st, h) {
                    st.g.fill(R::new(r.x, r.bottom() - 2.0, r.w, 1.0), C(0.55, 0.72, 1.0, 0.8));
                }
            }
            y += doc.h + 10.0;
        }
        // A copy button after a finished answer (its Markdown), then a quiet line: how it ended.
        let end = match how {
            How::Error => note,
            How::Stopped => "Stopped".into(),
            How::Done if seconds > 0.0 => format!("Done in {seconds:.0} s"),
            _ => String::new(),
        };
        let mut nx = x;
        if !answer.is_empty() && !running {
            let done = st.chat.copied.is_some_and(|(i, t)| i == ti && t.elapsed().as_secs_f32() < 1.4);
            let h = ui::icon_button(st, R::new(x - 5.0, y - 3.0, 24.0, 22.0), &format!("chat/copy/{ti}"), if done { '\u{E73E}' } else { '\u{E8C8}' }, 11.0, if done { VIOLET } else { C::white(0.42) }, Rc::new(move |st| {
                if crate::sys::set_clipboard_text(st.hwnd, &answer) {
                    st.chat.copied = Some((ti, Instant::now()));
                }
            }));
            ui::tip(st, h, "Copy the answer");
            nx = x + 25.0;
        }
        if !end.is_empty() {
            if how == How::Error {
                st.g.icon('\u{E783}', R::new(nx, y - 1.0, 14.0, 18.0), 12.0, C::white(0.4));
                nx += 18.0;
            }
            y += words(st, &end, nx, y, x + tw - nx, Font::Ui, 12.0, C::white(0.38)).max(16.0) + 8.0;
        } else if nx > x {
            y += 24.0;
        }
        y += 14.0;
    }
    y
}

fn list(st: &mut State, c: R, top: f32) -> f32 {
    let (x, w) = (c.x + 14.0, c.w - 28.0);
    let mut y = top + 12.0;
    // Page watches first: what each waits for, what the page says, and its state.
    let q = st.ui.text(FIELD).trim().to_lowercase();
    let watches: Vec<_> = st.watches.all.iter().filter(|w| q.is_empty() || w.get("what").and_then(Value::as_str).is_some_and(|t| t.to_lowercase().contains(&q))).cloned().collect();
    if !watches.is_empty() {
        st.g.text("Watching", R::new(x + 14.0, y, w, 22.0), Font::Semi, 11.5, C::white(0.42), Align::Left);
        y += 26.0;
        for v in &watches {
            let of = |k: &str| v.get(k).and_then(Value::as_str).unwrap_or("").to_string();
            let (id, url, fired) = (of("id"), of("url"), of("state") == "fired");
            let r = R::new(x, y, w, 52.0);
            let h = act(st, r, &format!("chat/watch/{id}"), move |st| {
                st.chat_dismiss();
                st.go_or_open(&url);
            });
            if ui::hover(st, h) {
                st.g.round(r, 13.0, C::white(0.07));
            }
            st.g.icon('\u{E7B3}', R::new(x + 14.0, y, 18.0, 52.0), 15.0, if fired { C(0.45, 0.85, 0.55, 1.0) } else { VIOLET });
            let right = w - 60.0 - if fired { 92.0 } else { 0.0 };
            st.g.text(&of("what"), R::new(x + 42.0, y + 8.0, right - 24.0, 19.0), Font::Medium, 13.5, C::white(0.94), Align::Left);
            st.g.text(&Watches::status(v), R::new(x + 42.0, y + 27.0, right - 24.0, 17.0), Font::Ui, 12.0, C::white(0.42), Align::Left);
            if fired {
                let id = id.clone();
                button(st, r.right() - 134.0, y + 12.0, &format!("chat/watch/{id}/again"), "Watch again", "", C::white(0.1), move |st| st.watch_again(&id));
            }
            ui::icon_button(st, R::new(r.right() - 36.0, y + 13.0, 26.0, 26.0), &format!("chat/watch/{id}/x"), '\u{E711}', 9.5, C::white(0.55), Rc::new(move |st| {
                st.watch_remove(&id);
            }));
            y += 54.0;
        }
        st.g.text("Chats", R::new(x + 14.0, y + 6.0, w, 22.0), Font::Semi, 11.5, C::white(0.42), Align::Left);
        y += 32.0;
    }
    let all = st.chat_listed();
    if all.is_empty() {
        let t = if st.chat.list.is_empty() { "No chats yet. Ask an agent from Ctrl+T or Ctrl+L." } else { "No chat matches." };
        return y + words(st, t, x + 14.0, y + 6.0, w - 28.0, Font::Ui, 13.0, C::white(0.42)) + 24.0;
    }
    st.chat.sel = st.chat.sel.min(all.len() - 1);
    let running = st.chat.running();
    for (i, l) in all.iter().enumerate() {
        let here = st.chat.id.as_ref() == Some(&l.id);
        let r = R::new(x, y, w, 52.0);
        let a = if running && !here { 0.45 } else { 1.0 };
        let one = l.clone();
        let h = act(st, r, &format!("chat/open/{}", l.id), move |st| st.chat_open_saved(&one));
        if i == st.chat.sel {
            st.g.round(r, 13.0, C::white(0.11));
        } else if ui::hover(st, h) {
            st.g.round(r, 13.0, C::white(0.07));
        }
        match &l.site {
            Some(s) => icon(st, s, R::new(x + 12.0, y + 16.0, 20.0, 20.0)),
            None => st.g.star(x + 22.0, y + 26.0, 15.0, VIOLET.a(a), 0.0),
        }
        let when = if here && running { "Working\u{2026}".to_string() } else { ago(l.updated) };
        let ww = st.g.text_w(&when, Font::Ui, 12.0);
        st.g.text(&l.title, R::new(x + 42.0, y + 8.0, w - 42.0 - ww - 30.0, 19.0), Font::Medium, 13.5, C::white(0.94 * a), Align::Left);
        st.g.text(&when, R::new(r.right() - 16.0 - ww, y + 9.0, ww + 1.0, 17.0), Font::Ui, 12.0, if here && running { VIOLET } else { C::white(0.4 * a) }, Align::Left);
        let sub = format!("In Tsubasa \u{B7} {} message{}", l.turns, if l.turns == 1 { "" } else { "s" });
        st.g.text(&sub, R::new(x + 42.0, y + 27.0, w - 60.0, 17.0), Font::Ui, 12.0, C::white(0.42 * a), Align::Left);
        y += 54.0;
    }
    y + 8.0
}

/// What the capsule says while the chat is out of the way: its words, whether the agent works now,
/// whether it needs the person.
pub fn capsule(st: &State) -> Option<(String, bool, bool)> {
    let c = &st.chat;
    if c.shown || !c.minimized && !c.unseen {
        return None;
    }
    if c.running() {
        return Some(if st.agent_needs().is_some() { (format!("{NAME} needs you"), false, true) } else { (c.step.clone().unwrap_or_else(|| "Thinking".into()), true, false) });
    }
    c.unseen.then(|| {
        let t = match c.turns.last().map(|t| t.how) {
            Some(How::Stopped) => "Stopped",
            Some(How::Error) => "Couldn\u{2019}t finish",
            _ => "Answer ready",
        };
        (t.into(), false, false)
    })
}

/// The capsule was clicked: the chat again.
pub fn reopen(st: &mut State) { st.chat_show() }

/// The answer is ready, or the agent needs the person: a card by the capsule for a while.
fn note(st: &mut State) {
    let Some(n) = &st.chat.note else { return };
    let t = n.at.elapsed().as_secs_f32();
    if t > if n.orange { 14.0 } else { 7.0 } || st.chat.shown {
        st.chat.note = None;
        return;
    }
    st.drew_moving = true;
    let (title, body, tint) = (n.title.clone(), n.body.clone(), if n.orange { ORANGE } else { VIOLET });
    let Some(at) = st.hits.iter().find(|(_, h)| *h == crate::win::Hit::Act(ui::key("agent/pill"))).map(|(r, _)| *r) else { return };
    let w = 330.0f32.min(st.w - 24.0);
    let bh = st.g.wrap_h(&body, w - 58.0, Font::Ui, 12.5).min(52.0);
    let h = 44.0 + bh + if bh > 0.0 { 8.0 } else { 0.0 };
    let up = at.y > st.h / 2.0;
    // It grows out of the capsule.
    let s = 1.0 - (-t * 14.0).exp();
    let y = if up { at.y - 12.0 - h + (1.0 - s) * 14.0 } else { at.bottom() + 12.0 - (1.0 - s) * 14.0 };
    let r = R::new(at.x.min(st.w - w - 12.0).max(12.0), y.round(), w, h);
    st.over_pages.push(r);
    ui::card(st, r, 18.0);
    let hit = act(st, r, "chat/note", |st| st.chat_show());
    if ui::hover(st, hit) {
        st.g.round(r, 18.0, C::white(0.04));
    }
    st.g.star(r.x + 24.0, r.y + 22.0, 16.0, tint, 0.0);
    st.g.text(&title, R::new(r.x + 42.0, r.y + 11.0, w - 76.0, 22.0), Font::Semi, 13.5, C::white(0.96), Align::Left);
    st.g.clip(R::new(r.x, r.y, r.w, r.h - 8.0));
    st.g.text_wrap(&body, R::new(r.x + 42.0, r.y + 36.0, w - 58.0, bh + 2.0), Font::Ui, 12.5, C::white(0.66));
    st.g.unclip();
    ui::icon_button(st, R::new(r.right() - 32.0, r.y + 11.0, 22.0, 22.0), "chat/note/x", '\u{E711}', 8.5, C::white(0.5), Rc::new(|st| st.chat.note = None));
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn steps_read_as_words() {
        assert_eq!(command_words("-t t3 open https://www.example.com/a?b"), "Opening example.com");
        assert_eq!(command_words("run 'click e1; type hi; press Enter'"), "Clicking, then 2 more");
        assert_eq!(command_words("press \"Ctrl+A\""), "Pressing Ctrl+A");
        assert_eq!((command_words(""), command_words("dance")), ("Working".into(), "Dance\u{2026}".into()));
        let b = json!({"name": "Bash", "input": {"command": "tsubasa snapshot"}});
        assert!(step_words(&b) == "Reading the page" && on_a_page(&b) && !on_a_page(&json!({"input": {"command": "tsubasa tabs"}})));
        assert_eq!(step_words(&json!({"name": "Bash", "input": {"command": "dir"}})), "Running a command");
    }

    #[test]
    fn the_answer_is_what_follows_the_last_step() {
        let mut t = Turn::new("q", vec![]);
        let mut say = |step, text: &str| t.items.push(Item { step, text: text.into(), id: String::new(), failed: None });
        say(false, "Let me look");
        say(true, "snapshot");
        say(false, "It says hi");
        say(false, "Bye");
        assert_eq!((t.answer().as_str(), t.steps()), ("It says hi\n\nBye", 1));
    }
}
