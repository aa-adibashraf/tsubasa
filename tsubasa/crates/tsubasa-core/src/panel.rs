//! The command panel (⌘T, and ⌘L on the focused page): what it searches, how results rank, and
//! what choosing one does. Ranked like the prototype (`design/prototype-v2.html`, `results`).
//! History and Chrome's own suggestions arrive from the host (M3.2); until then the panel
//! searches pages, pinned sites and commands, does sums, and hands typed text to Chrome to open.

use crate::model::{Model, PageId, PageState};

/// A pinned site: global, in the panel's top row, ⌘1–9. The person sets them up (⌘T's row: add,
/// edit, remove, reorder); stored with the settings.
#[derive(Clone, Debug, PartialEq)]
pub struct Pin {
    pub name: String,
    pub url: String,
    pub rgb: [f32; 3],
}

pub const MAX_PINS: usize = 9;

impl Pin {
    pub fn new(name: &str, url: &str) -> Pin {
        let url = url.trim().to_string();
        let name = if name.trim().is_empty() { site_name(&url) } else { name.trim().to_string() };
        Pin { rgb: pin_colour(&url), name, url }
    }
}

/// A site's name from its address: "github.com" → "GitHub"-ish ("Github").
pub fn site_name(url: &str) -> String {
    let host = url.split("://").nth(1).unwrap_or(url).split('/').next().unwrap_or(url);
    let host = host.strip_prefix("www.").unwrap_or(host);
    let label = host.split('.').next().unwrap_or(host);
    let mut c = label.chars();
    match c.next() {
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
        None => "Site".into(),
    }
}

/// A colour of its own for a site (its letter tile, before its icon arrives).
pub fn pin_colour(url: &str) -> [f32; 3] {
    let host = url.split("://").nth(1).unwrap_or(url).split('/').next().unwrap_or(url);
    let mut h: u32 = 2166136261;
    for b in host.bytes() {
        h = (h ^ u32::from(b)).wrapping_mul(16777619);
    }
    let hue = (h % 360) as f32;
    crate::theme::hsl(hue, 0.55, 0.48)
}

/// The pinned sites a new profile starts with.
pub fn default_pins() -> Vec<Pin> {
    [("Gmail", "https://mail.google.com"), ("YouTube", "https://www.youtube.com"), ("GitHub", "https://github.com"), ("Claude", "https://claude.ai")]
        .iter()
        .map(|(n, u)| Pin::new(n, u))
        .collect()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Scope {
    All,
    Pages,
    Commands,
    History,
    Bookmarks,
}

impl Scope {
    pub const ALL: [Scope; 5] = [Scope::All, Scope::Pages, Scope::Commands, Scope::History, Scope::Bookmarks];
    pub fn label(self) -> &'static str {
        match self {
            Scope::All => "All",
            Scope::Pages => "Pages",
            Scope::Commands => "Commands",
            Scope::History => "History",
            Scope::Bookmarks => "Bookmarks",
        }
    }
}

/// A command: a name to search and what it does. Its shortcut is in `keymap`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Cmd {
    NewPage,
    ClosePage,
    ReopenPage,
    SleepPage,
    Wider,
    Narrower,
    CollapseFolder,
    Back,
    Forward,
    Reload,
    NextSpace,
    PreviousSpace,
    Spaces,
    Memory,
    PinPage,
    Overview,
    MiniWindow,
    RecentPages,
    Downloads,
    Extensions,
    Settings,
    Archive,
    NewSpace,
    History,
    FillPassword,
    Passwords,
    MoveTo,
    CopyCleanLink,
    AskAgent,
    AgentChats,
    PageWatches,
    PictureInPicture,
    Clear,
    Bookmark,
    Bookmarks,
    Reader,
    Print,
    PrivateWindow,
    Rewind,
    NextChange,
    CutOut,
    Board,
    PageFiles,
    Tour,
}

pub struct CmdInfo {
    pub cmd: Cmd,
    pub name: &'static str,
    pub about: &'static str,
}

pub const COMMANDS: &[CmdInfo] = &[
    CmdInfo { cmd: Cmd::NewPage, name: "New page", about: "Opens a new page to the right of the focused one." },
    CmdInfo { cmd: Cmd::ClosePage, name: "Close page", about: "Closes the focused page; the strip closes the gap." },
    CmdInfo { cmd: Cmd::ReopenPage, name: "Reopen closed page", about: "Brings back what you closed last, where it was: again for the one before." },
    CmdInfo { cmd: Cmd::SleepPage, name: "Sleep page", about: "Frees the page’s memory and keeps a snapshot. It wakes when you focus it." },
    CmdInfo { cmd: Cmd::Wider, name: "Make page wider", about: "Steps through ⅓, ½, ⅔ and full width." },
    CmdInfo { cmd: Cmd::Narrower, name: "Make page narrower", about: "Steps through ⅓, ½, ⅔ and full width." },
    CmdInfo { cmd: Cmd::CollapseFolder, name: "Collapse folder", about: "Folds the focused page’s folder to a column of icons." },
    CmdInfo { cmd: Cmd::Back, name: "Back", about: "The focused page goes back." },
    CmdInfo { cmd: Cmd::Forward, name: "Forward", about: "The focused page goes forward." },
    CmdInfo { cmd: Cmd::Reload, name: "Reload page", about: "Loads the focused page again." },
    CmdInfo { cmd: Cmd::NextSpace, name: "Next space", about: "Slides to the space below." },
    CmdInfo { cmd: Cmd::PreviousSpace, name: "Previous space", about: "Slides to the space above." },
    CmdInfo { cmd: Cmd::Spaces, name: "Spaces", about: "Every space, with its pages; switch or make a new one." },
    CmdInfo { cmd: Cmd::Memory, name: "Memory", about: "What each space and page uses, and putting idle pages to sleep." },
    CmdInfo { cmd: Cmd::PinPage, name: "Pin page", about: "Pinned pages sit at the start of the strip and stay when you relaunch." },
    CmdInfo { cmd: Cmd::Overview, name: "Overview", about: "Zooms out to show every page in this space. Click one to go there." },
    CmdInfo { cmd: Cmd::MiniWindow, name: "Open mini window", about: "A small floating window for a quick look. Links from other apps open here." },
    CmdInfo { cmd: Cmd::RecentPages, name: "Recent pages", about: "Hold ⌃ and tap ⇥ to step through pages by when you last used them." },
    CmdInfo { cmd: Cmd::Downloads, name: "Downloads", about: "What’s coming down, what’s waiting and everything that has landed. Paste links there to get them." },
    CmdInfo { cmd: Cmd::PageFiles, name: "Get files from this page", about: "Every file, picture, film and song the page links to or shows: pick the ones you want." },
    CmdInfo { cmd: Cmd::Extensions, name: "Extensions", about: "Your extensions; run one on this page or manage them." },
    CmdInfo { cmd: Cmd::Settings, name: "Settings", about: "Colours and wallpaper for this space; layout, launch, Peek and the switcher for all." },
    CmdInfo { cmd: Cmd::Archive, name: "Archive", about: "Pages swept from the strip. Searchable here; open one to bring it back." },
    CmdInfo { cmd: Cmd::NewSpace, name: "New space", about: "A new space with its own pages, colours and wallpaper." },
    CmdInfo { cmd: Cmd::History, name: "History", about: "Pages you’ve visited, by day. Open one, look in Peek, or delete it from history." },
    CmdInfo { cmd: Cmd::Tour, name: "Take the tour", about: "A minute through Tsubasa and its shortcuts, over the whole screen." },
    CmdInfo { cmd: Cmd::Rewind, name: "Rewind", about: "Your pages as they were: scroll back through the day, or search what you read. Also hold ⌥⌘ and scroll." },
    CmdInfo { cmd: Cmd::CutOut, name: "Cut out a piece", about: "Keeps a piece of the page on this space’s board, and shows it as it is now each time you look." },
    CmdInfo { cmd: Cmd::Board, name: "Cuttings", about: "This space’s board, before its first page: the pieces you cut out of pages." },
    CmdInfo { cmd: Cmd::NextChange, name: "Next change", about: "On a page that changed since you were last there: goes to the next thing that’s new." },
    CmdInfo { cmd: Cmd::Bookmark, name: "Bookmark page", about: "Bookmarks the focused page, or takes its bookmark away." },
    CmdInfo { cmd: Cmd::Bookmarks, name: "Bookmarks", about: "Your bookmarks, by folder. Open one, look in Peek, or remove it." },
    CmdInfo { cmd: Cmd::Reader, name: "Reader", about: "Shows just the page’s article, in a size and theme you choose (from the button at the page’s top). Again, or esc, for the page." },
    CmdInfo { cmd: Cmd::Print, name: "Print page", about: "Prints the focused page, or saves it as a PDF." },
    CmdInfo { cmd: Cmd::PrivateWindow, name: "New private window", about: "A window that keeps no history, cookies or logins once it’s closed." },
    CmdInfo { cmd: Cmd::FillPassword, name: "Fill Password", about: "Your passwords from the Passwords app, at this page’s login field." },
    CmdInfo { cmd: Cmd::Passwords, name: "Passwords", about: "Open Apple’s Passwords app." },
    CmdInfo { cmd: Cmd::CopyCleanLink, name: "Copy clean link", about: "Copies the page’s link without the trackers sites add to it (utm_, fbclid and the like)." },
    CmdInfo { cmd: Cmd::AskAgent, name: "Ask an agent", about: "Claude Code works in the browser for you, in a chat here: on this page (from ⌘L) or any page you add with @. It stops for you at logins and payments." },
    CmdInfo { cmd: Cmd::AgentChats, name: "Agent chats", about: "Your chats with agents: the ones in Tsubasa and the ones in a terminal that used the browser. Open one to read it or carry on." },
    CmdInfo { cmd: Cmd::PageWatches, name: "Page watches", about: "What Tsubasa is watching for you (\"tell me when this is back in stock\"): what each page says now. Ask an agent on a page to start one." },
    CmdInfo { cmd: Cmd::MoveTo, name: "Move page to…", about: "Moves the focused page to another space or into a folder." },
    CmdInfo { cmd: Cmd::Clear, name: "Clear space", about: "Sweeps this space's unpinned pages into the Archive (open one there to bring it back), and takes each pinned page back to its pinned address." },
    CmdInfo { cmd: Cmd::PictureInPicture, name: "Picture in picture", about: "Turns picture in picture on or off for the focused page: when its video plays and you leave the page, the video floats on top until you come back. Also the grip's PiP button." },
];

/// One result.
#[derive(Clone, Debug, PartialEq)]
pub enum Item {
    Page { space: usize, id: PageId },
    Pin(usize),
    Cmd(usize),
    /// Text that looks like an address.
    Url(String),
    /// Anything else: Chrome's default search.
    Search(String),
    Calc { expr: String, value: f64 },
    /// One of the browser's suggestions for the query (an index into `Panel::suggestions`).
    Suggest(usize),
    /// A page in the Archive (an index into `Model::archive`).
    Archived(usize),
    /// "Search YouTube ⇥": the query names a site; choosing it (or Tab) searches that site.
    SiteHint(Site),
    /// "Open copied link": the clipboard holds a web link (`Panel::clipboard`).
    Clipboard,
    /// A search on the site the panel is searching (`text` is what opens: the site's own results
    /// page, or a `site:` search with the default engine), for the words `query`.
    SiteSearch { query: String, text: String },
}

/// A site to search from ⌘T (Tab on its name or address).
#[derive(Clone, Debug, PartialEq)]
pub struct Site {
    pub name: String,
    pub host: String,
    /// Its own search page, `{q}` for the words; None: a `site:` search with the default engine.
    pub template: Option<&'static str>,
}

/// Sites with their own search pages: (name, host, other names, search URL).
const SITES: &[(&str, &str, &[&str], &str)] = &[
    ("YouTube", "youtube.com", &["yt"], "https://www.youtube.com/results?search_query={q}"),
    ("X", "x.com", &["twitter", "twitter.com"], "https://x.com/search?q={q}"),
    ("Google", "google.com", &["g"], "https://www.google.com/search?q={q}"),
    ("DuckDuckGo", "duckduckgo.com", &["ddg"], "https://duckduckgo.com/?q={q}"),
    ("GitHub", "github.com", &["gh"], "https://github.com/search?q={q}&type=repositories"),
    ("Wikipedia", "wikipedia.org", &["wiki", "en.wikipedia.org", "w"], "https://en.wikipedia.org/w/index.php?search={q}"),
    ("Reddit", "reddit.com", &[], "https://www.reddit.com/search/?q={q}"),
    ("Amazon", "amazon.com", &[], "https://www.amazon.com/s?k={q}"),
    ("Google Maps", "maps.google.com", &["maps"], "https://www.google.com/maps/search/{q}"),
    ("Stack Overflow", "stackoverflow.com", &["so"], "https://stackoverflow.com/search?q={q}"),
    ("MDN", "developer.mozilla.org", &["mdn"], "https://developer.mozilla.org/search?q={q}"),
    ("npm", "npmjs.com", &[], "https://www.npmjs.com/search?q={q}"),
    ("crates.io", "crates.io", &["crates"], "https://crates.io/search?q={q}"),
    ("Hacker News", "news.ycombinator.com", &["hn"], "https://hn.algolia.com/?q={q}"),
    ("Spotify", "open.spotify.com", &["spotify"], "https://open.spotify.com/search/{q}"),
];

/// The site a query names (its name, address or a short name; 2+ letters of a name or host), if
/// any: a known site, else any address (searched with `site:`).
pub fn site_for(query: &str) -> Option<Site> {
    let q = query.trim().to_lowercase();
    let q = q.trim_start_matches("https://").trim_start_matches("http://").trim_start_matches("www.").trim_end_matches('/');
    if q.is_empty() || q.contains(char::is_whitespace) {
        return None;
    }
    for (name, host, aliases, template) in SITES {
        let lname = name.to_lowercase();
        let exact = q == *host || q == lname || aliases.contains(&q);
        let prefix = q.len() >= 3 && (host.starts_with(q) || lname.starts_with(q));
        if exact || prefix {
            return Some(Site { name: (*name).into(), host: (*host).into(), template: Some(template) });
        }
    }
    if looks_like_url(q) && !q.contains('/') {
        return Some(Site { name: q.to_string(), host: q.to_string(), template: None });
    }
    None
}

/// Whether a query is a known site's name, address or short name exactly ("github", "yt"): ↵ goes
/// to that site, before anything else.
pub fn names_site(query: &str) -> bool {
    let q = query.trim().to_lowercase();
    let q = q.trim_start_matches("https://").trim_start_matches("http://").trim_start_matches("www.").trim_end_matches('/');
    SITES.iter().any(|(name, host, aliases, _)| q == *host || q == name.to_lowercase() || aliases.contains(&q))
}

/// How well a page answers what was typed (lowercase), for the top hit: 3 its site's name starts
/// with it ("midjou" → midjourney.com), 2 a word of its title does, 1 its site's name has it
/// anywhere ("gpt" → chatgpt.com); 0 not well enough to come first.
pub fn strength(title: &str, url: &str, q: &str) -> u8 {
    let q = q.trim();
    if q.chars().count() < 2 || q.contains(char::is_whitespace) {
        return 0;
    }
    let rest = url.split("://").nth(1).unwrap_or(url).to_lowercase();
    let host = rest.split(['/', '?', '#']).next().unwrap_or("").split(':').next().unwrap_or("");
    let host = host.trim_start_matches("www.");
    // The name without its ending (".com" is in every address).
    let labels: Vec<&str> = host.split('.').collect();
    let name = if labels.len() > 1 { labels[..labels.len() - 1].join(".") } else { host.to_string() };
    if host.starts_with(q) || name.split('.').any(|l| l.starts_with(q)) {
        return 3;
    }
    if title.to_lowercase().split(|c: char| !c.is_alphanumeric()).any(|w| w.starts_with(q)) {
        return 2;
    }
    if q.chars().count() >= 3 && name.contains(q) {
        return 1;
    }
    0
}

impl Site {
    /// Its home page (↵ on the site's row).
    pub fn home(&self) -> String { format!("https://{}", self.host) }

    /// What searching this site for `words` opens.
    pub fn open_text(&self, words: &str) -> String {
        match self.template {
            Some(t) => t.replace("{q}", &encode(words.trim())),
            None => format!("site:{} {}", self.host, words.trim()),
        }
    }
}

fn encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

/// What the browser suggests for a query: a page from history or bookmarks, or a search.
#[derive(Clone, Debug, PartialEq)]
pub struct Suggestion {
    pub title: String,
    /// Where choosing it goes (a search suggestion's results page, too).
    pub url: String,
    pub search: bool,
    /// History (the History scope): the last visit, seconds since the Unix epoch (0: unknown), how
    /// many visits, and the day it falls on as the view layer names it ("Today", "Monday").
    /// A bookmark (the Bookmarks scope): `day` is its folder.
    pub time: f64,
    pub visits: u32,
    pub day: String,
}

impl Suggestion {
    pub fn page(title: &str, url: &str) -> Self { Suggestion { title: title.into(), url: url.into(), search: false, time: 0.0, visits: 0, day: String::new() } }
    pub fn search(text: &str, url: &str) -> Self { Suggestion { search: true, ..Suggestion::page(text, url) } }
}

#[derive(Clone, Debug)]
pub struct Group {
    pub label: String,
    pub items: Vec<Item>,
}

#[derive(Clone, Debug, Default)]
pub struct Panel {
    pub open: bool,
    /// ⌘L: the panel opened on this page (its address, its actions).
    pub addr: Option<PageId>,
    pub query: String,
    pub sel: usize,
    pub scope: Option<Scope>,
    /// The browser's suggestions, and the (trimmed) query they answer.
    pub suggestions: Vec<Suggestion>,
    pub suggest_for: Option<String>,
    /// History scope: older pages can be loaded (the browser said so), and a load is on its way.
    pub history_more: bool,
    pub history_loading: bool,
    /// Searching one site (Tab on its name): the query is what to search it for.
    pub site: Option<Site>,
    /// The clipboard holds a web link: its address, or "" when the view layer may only know that
    /// there is one (macOS asks before an app reads the clipboard). Chosen, the view layer reads
    /// and opens it.
    pub clipboard: Option<String>,
    /// Opened from anywhere (the shortcut, over another app): where what's chosen opens by
    /// default. None: ⌘T or ⌘L in Tsubasa's window.
    pub anywhere: Option<To>,
}

/// Where a result of the panel opened from anywhere opens.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum To {
    /// The mini window, floating over the app in front.
    Mini,
    /// The browser, in the space in front.
    Browser,
    /// The browser, in this space.
    Space(usize),
}

impl To {
    /// ⌘↵: the other of the mini window and the browser.
    pub fn other(self) -> To {
        match self {
            To::Mini => To::Browser,
            To::Browser | To::Space(_) => To::Mini,
        }
    }
}

impl Panel {
    pub fn scope(&self) -> Scope { self.scope.unwrap_or(Scope::All) }

    pub fn open(&mut self, addr: Option<(PageId, String)>) {
        *self = Panel { open: true, addr: addr.as_ref().map(|a| a.0), query: addr.map(|a| a.1).unwrap_or_default(), ..Panel::default() };
    }

    /// Opened from anywhere: ⌘T's panel, its choices opening in `to` unless the keys say otherwise.
    pub fn open_anywhere(&mut self, to: To) {
        *self = Panel { open: true, anywhere: Some(to), ..Panel::default() };
    }

    pub fn close(&mut self) { self.open = false; }

    pub fn type_text(&mut self, t: &str) {
        self.query.extend(t.chars().filter(|c| !c.is_control()));
        self.sel = 0;
    }

    pub fn backspace(&mut self) {
        self.query.pop();
        self.sel = 0;
    }

    /// The browser's suggestions for this query, if they're for the query as it is now.
    pub fn suggestions_now(&self) -> &[Suggestion] {
        match &self.suggest_for {
            Some(q) if q == self.query.trim() => &self.suggestions,
            _ => &[],
        }
    }

    /// The scope after (or before) this one; `bookmarks` false: this browser hasn't that one.
    pub fn next_scope(&mut self, back: bool, bookmarks: bool) {
        let all = if bookmarks { &Scope::ALL[..] } else { &Scope::ALL[..4] };
        let i = all.iter().position(|s| *s == self.scope()).unwrap_or(0) as i32;
        let n = all.len() as i32;
        self.scope = Some(all[(i + if back { n - 1 } else { 1 }).rem_euclid(n) as usize]);
        self.sel = 0;
    }
}

/// How well `text` matches `q` (lowercase): substring first, word starts better; then letters
/// in order. Negative: no match.
pub fn fuzzy(text: &str, q: &str) -> f32 {
    if q.is_empty() {
        return 1.0;
    }
    let t = text.to_lowercase();
    if let Some(i) = t.find(q) {
        let word = i == 0 || t[..i].ends_with([' ', '/', '.', '-']);
        return 200.0 - i as f32 - t.len() as f32 * 0.1 + if word { 40.0 } else { 0.0 };
    }
    let mut want = q.chars().peekable();
    for c in t.chars() {
        if want.peek() == Some(&c) {
            want.next();
        }
    }
    if want.peek().is_none() { 40.0 - t.len() as f32 * 0.1 } else { -1.0 }
}

/// What the field would complete to as you type (as other browsers do): the rest of `url`, when
/// its address (without `https://` and `www.`, unless they were typed) starts with what was typed.
/// None when it doesn't, or when there's nothing more to add.
pub fn completion(typed: &str, url: &str) -> Option<String> {
    if typed.is_empty() || typed.contains(char::is_whitespace) {
        return None;
    }
    let t = typed.to_lowercase();
    let mut a = url.trim();
    if !t.starts_with("http") {
        a = a.split_once("://").map_or(a, |(_, rest)| rest);
        if !t.starts_with("www.") {
            a = a.strip_prefix("www.").unwrap_or(a);
        }
    }
    let a = a.trim_end_matches('/');
    let head = a.get(..typed.len())?;
    (a.len() > typed.len() && head.to_lowercase() == t).then(|| a[typed.len()..].to_string())
}

/// Words other browsers use for the same thing, for finding commands ("close tab": Close page).
fn command_words(q: &str) -> String {
    q.split(' ').map(|w| if w == "tab" || w == "tabs" { "page" } else { w }).collect::<Vec<_>>().join(" ")
}

/// How well a command answers what was typed: 3 its name exactly, 2 its name starts with it, 1 a
/// word of its name does; 0 not well enough to stand out (`fuzzy` still finds it in Commands).
fn command_strength(name: &str, q: &str) -> u8 {
    let n = name.to_lowercase().replace('…', "");
    let q = command_words(q.trim());
    if q.chars().count() < 2 {
        return 0;
    }
    if n == q || n == format!("{q} page") {
        return 3;
    }
    if q.chars().count() >= 3 && n.starts_with(&q) {
        return 2;
    }
    if q.chars().count() >= 3 && n.split(' ').any(|w| w.starts_with(&q)) {
        return 1;
    }
    0
}

/// The command that answers best, with its strength (`command_strength`).
fn command_hit(m: &Model, q: &str) -> Option<(u8, usize)> {
    COMMANDS.iter().enumerate().filter(|(_, c)| !m.without.contains(&c.cmd)).map(|(i, c)| (command_strength(c.name, q), i)).filter(|x| x.0 > 0).max_by_key(|x| (x.0, std::cmp::Reverse(x.1)))
}

pub fn looks_like_url(q: &str) -> bool {
    let q = q.trim();
    if q.is_empty() || q.contains(char::is_whitespace) {
        return false;
    }
    if q.contains("://") || q.starts_with("localhost") {
        return true;
    }
    let host = q.split('/').next().unwrap_or(q);
    let parts: Vec<&str> = host.split(':').next().unwrap_or(host).split('.').collect();
    parts.len() >= 2 && parts.iter().all(|p| !p.is_empty() && p.chars().all(|c| c.is_alphanumeric() || c == '-')) && parts.last().is_some_and(|t| t.len() >= 2 && t.chars().all(char::is_alphabetic))
}

/// A sum: + − × ÷ (also * / x), powers (^), brackets and percentages.
pub fn calc(q: &str) -> Option<f64> {
    let s: Vec<char> = q.chars().filter(|c| !c.is_whitespace()).map(|c| match c {
        '×' | 'x' | 'X' => '*',
        '÷' => '/',
        '−' => '-',
        c => c,
    }).collect();
    if s.is_empty() || !s.iter().any(|c| "+-*/^%".contains(*c)) || !s.iter().all(|c| c.is_ascii_digit() || "+-*/^%.()".contains(*c)) {
        return None;
    }
    struct P<'a> {
        s: &'a [char],
        i: usize,
    }
    impl P<'_> {
        fn peek(&self) -> Option<char> { self.s.get(self.i).copied() }
        fn expr(&mut self) -> Option<f64> {
            let mut v = self.term()?;
            while let Some(c @ ('+' | '-')) = self.peek() {
                self.i += 1;
                let r = self.term()?;
                v = if c == '+' { v + r } else { v - r };
            }
            Some(v)
        }
        fn term(&mut self) -> Option<f64> {
            let mut v = self.power()?;
            while let Some(c @ ('*' | '/')) = self.peek() {
                self.i += 1;
                let r = self.power()?;
                v = if c == '*' { v * r } else { v / r };
            }
            Some(v)
        }
        fn power(&mut self) -> Option<f64> {
            let b = self.unary()?;
            if self.peek() == Some('^') {
                self.i += 1;
                return Some(b.powf(self.power()?));
            }
            Some(b)
        }
        fn unary(&mut self) -> Option<f64> {
            if self.peek() == Some('-') {
                self.i += 1;
                return Some(-self.unary()?);
            }
            let mut v = if self.peek() == Some('(') {
                self.i += 1;
                let v = self.expr()?;
                (self.peek() == Some(')')).then(|| self.i += 1)?;
                v
            } else {
                let start = self.i;
                while self.peek().is_some_and(|c| c.is_ascii_digit() || c == '.') {
                    self.i += 1;
                }
                self.s[start..self.i].iter().collect::<String>().parse().ok()?
            };
            if self.peek() == Some('%') {
                self.i += 1;
                v /= 100.0;
            }
            Some(v)
        }
    }
    let mut p = P { s: &s, i: 0 };
    let v = p.expr()?;
    (p.i == s.len() && v.is_finite()).then_some(v)
}

/// The panel's results for the model as it is.
pub fn results(m: &Model, p: &Panel) -> Vec<Group> {
    let raw = p.query.trim();
    let q = raw.to_lowercase();
    let mut out: Vec<Group> = Vec::new();
    let page_items = |q: &str, limit: usize| -> Vec<Item> {
        let mut v: Vec<(f32, Item)> = m
            .spaces
            .iter()
            .enumerate()
            .flat_map(|(si, s)| {
                s.pages.iter().filter(|pg| !pg.closing).filter_map(move |pg| {
                    let sc = fuzzy(pg.shown_title(), q).max(fuzzy(&pg.title, q) - 10.0).max(fuzzy(&pg.url, q) - 30.0);
                    (sc >= 0.0).then(|| (sc + if si == m.current { 15.0 } else { 0.0 } - if q.is_empty() { (m.spaces[si].pages.len() as f32).min(0.0) } else { 0.0 }, Item::Page { space: si, id: pg.id }))
                })
            })
            .collect();
        if q.is_empty() {
            // Most recently used first.
            let used = |it: &Item| match it {
                Item::Page { space, id } => m.spaces[*space].page(*id).map_or(0.0, |p| p.last_used),
                _ => 0.0,
            };
            v.sort_by(|a, b| used(&b.1).total_cmp(&used(&a.1)));
        } else {
            v.sort_by(|a, b| b.0.total_cmp(&a.0));
        }
        v.into_iter().take(limit).map(|x| x.1).collect()
    };
    let cmd_items = |q: &str, limit: usize| -> Vec<Item> {
        let alt = command_words(q);
        let mut v: Vec<(f32, usize)> = COMMANDS.iter().enumerate().filter(|(_, c)| !m.without.contains(&c.cmd)).filter_map(|(i, c)| { let s = fuzzy(c.name, q).max(fuzzy(c.name, &alt)); (s >= 0.0).then_some((s, i)) }).collect();
        if !q.is_empty() {
            v.sort_by(|a, b| b.0.total_cmp(&a.0));
        }
        v.into_iter().take(limit).map(|x| Item::Cmd(x.1)).collect()
    };

    // The browser's suggestions: pages from history and bookmarks (not ones open already), and
    // searches.
    let open_urls: Vec<&str> = m.spaces.iter().flat_map(|s| s.pages.iter().map(|pg| pg.url.trim_end_matches('/'))).collect();
    let history = |limit: usize| -> Vec<Item> {
        p.suggestions_now()
            .iter()
            .enumerate()
            .filter(|(_, s)| !s.search && !open_urls.contains(&s.url.trim_end_matches('/')))
            .take(limit)
            .map(|(i, _)| Item::Suggest(i))
            .collect()
    };
    let searches = |limit: usize| -> Vec<Item> {
        p.suggestions_now()
            .iter()
            .enumerate()
            .filter(|(_, s)| s.search && s.title.trim().to_lowercase() != q)
            .take(limit)
            .map(|(i, _)| Item::Suggest(i))
            .collect()
    };

    if let Some(site) = &p.site {
        // Searching one site: the words, then the engine's suggestions for them, all on that site.
        let mut items = Vec::new();
        if !raw.is_empty() {
            items.push(Item::SiteSearch { query: raw.into(), text: site.open_text(raw) });
        }
        for s in p.suggestions_now().iter().filter(|s| s.search && s.title.trim().to_lowercase() != q).take(5) {
            items.push(Item::SiteSearch { query: s.title.clone(), text: site.open_text(&s.title) });
        }
        out.push(Group { label: format!("Search {}", site.name), items });
        return out;
    }
    if let Some(addr) = p.addr {
        // ⌘L: typed text goes to this page; untouched, the page's own actions.
        let page = m.spaces.iter().find_map(|s| s.page(addr));
        let current = page.map(|pg| pg.url.clone()).unwrap_or_default();
        if raw.is_empty() || raw == current {
            // A page above the strip (the mini window) has only its own controls: the rest act on the strip.
            let floats = page.is_some_and(|pg| pg.float != crate::model::Float::None);
            let cmds: &[Cmd] = if floats {
                &[Cmd::Reload, Cmd::Back, Cmd::Forward, Cmd::ClosePage]
            } else {
                &[Cmd::Reload, Cmd::AskAgent, Cmd::Back, Cmd::Forward, Cmd::MoveTo, Cmd::SleepPage, Cmd::PictureInPicture, Cmd::Wider, Cmd::Narrower, Cmd::ClosePage]
            };
            out.push(Group { label: "This page".into(), items: cmds.iter().filter(|c| !m.without.contains(c)).filter_map(|c| COMMANDS.iter().position(|x| x.cmd == *c)).map(Item::Cmd).collect() });
            return out;
        }
        let hit = if looks_like_url(raw) { None } else { top_hit(m, p, &q) };
        // A command by its name, as in ⌘T: first when it's the best answer ("reload", "close tab").
        let cmd = if looks_like_url(raw) { None } else { command_hit(m, &q) };
        let first = match (cmd, &hit) {
            (Some((st, i)), hit) if st == 3 || (st == 2 && hit.as_ref().is_none_or(|h| h.0 < 3)) => Some(Item::Cmd(i)),
            _ => None,
        };
        let top = first.clone().or_else(|| hit.map(|h| h.1));
        let mut go = Vec::new();
        if looks_like_url(raw) {
            go.push(Item::Url(raw.into()));
        }
        go.extend(top.clone());
        if !looks_like_url(raw) {
            go.push(Item::Search(raw.into()));
        }
        out.push(Group { label: "Go to".into(), items: go });
        if cmd.is_some() {
            let c = cmd_items(&q, 4);
            if !c.is_empty() {
                out.push(Group { label: "Commands".into(), items: c });
            }
        }
        let hist = history(5);
        if !hist.is_empty() {
            out.push(Group { label: "From history".into(), items: hist });
        }
        let pages = page_items(&q, 4);
        if !pages.is_empty() {
            out.push(Group { label: "Open pages".into(), items: pages });
        }
        return without_twice(out, top);
    }

    let scope = p.scope();
    let (cmd_only, cq) = match q.strip_prefix('>') {
        Some(rest) => (true, rest.trim().to_string()),
        None => (scope == Scope::Commands, q.clone()),
    };
    if cmd_only {
        out.push(Group { label: "Commands".into(), items: cmd_items(&cq, usize::MAX) });
        return out;
    }
    // Bookmarks: the browser's, by folder, as it sent them.
    if scope == Scope::Bookmarks {
        out.extend(by_group(p, "Bookmarks"));
        return out;
    }
    if q.is_empty() {
        if scope == Scope::History {
            if !m.archive.is_empty() {
                out.push(Group { label: "Archive".into(), items: (0..m.archive.len()).rev().take(12).map(Item::Archived).collect() });
            }
            out.extend(by_group(p, "Recent history"));
            return out;
        }
        // A link just copied: first, so ⌘T ↵ opens it.
        if scope == Scope::All && p.clipboard.is_some() {
            out.push(Group { label: "Clipboard".into(), items: vec![Item::Clipboard] });
        }
        let here: Vec<Item> = page_items("", usize::MAX).into_iter().filter(|it| matches!(it, Item::Page { space, .. } if *space == m.current)).collect();
        out.push(Group { label: format!("Pages in {}", m.space().name), items: here });
        let other: Vec<Item> = page_items("", usize::MAX).into_iter().filter(|it| matches!(it, Item::Page { space, .. } if *space != m.current)).take(4).collect();
        if !other.is_empty() {
            out.push(Group { label: "Other spaces".into(), items: other });
        }
        if scope == Scope::All {
            out.push(Group { label: "Suggested".into(), items: [Cmd::NewPage, Cmd::RecentPages, Cmd::Overview, Cmd::MiniWindow, Cmd::Settings].iter().filter_map(|c| COMMANDS.iter().position(|x| x.cmd == *c)).map(Item::Cmd).collect() });
        }
        return out;
    }
    let mut top = Vec::new();
    if let Some(v) = calc(raw) {
        top.push(Item::Calc { expr: raw.into(), value: v });
    }
    if looks_like_url(raw) {
        top.push(Item::Url(raw.into()));
    }
    // Nothing above: the best answer (a site by its name, an open page, a pinned site, a page from
    // history) before the rest, so ↵ goes there.
    let hit = if top.is_empty() && scope == Scope::All { top_hit(m, p, &q) } else { None };
    // A command by its name ("settings", "downloads", "close tab") comes first too: before a page,
    // unless a site's own name starts with what was typed; its name exactly, before anything.
    let cmd = if top.is_empty() && scope == Scope::All { command_hit(m, &q) } else { None };
    let best = match (cmd, hit) {
        (Some((st, i)), hit) if st == 3 || (st == 2 && hit.as_ref().is_none_or(|h| h.0 < 3)) => Some(Item::Cmd(i)),
        (_, hit) => hit.map(|h| h.1),
    };
    top.extend(best.clone());
    if !top.is_empty() {
        out.push(Group { label: "Top hit".into(), items: top });
    }
    if let Some(site) = site_for(raw) {
        if !matches!(&best, Some(Item::SiteHint(_))) {
            out.push(Group { label: "Sites".into(), items: vec![Item::SiteHint(site)] });
        }
    }
    // Commands whose names match well, right under the top hit (otherwise near the end).
    let cmds_first = scope == Scope::All && cmd.is_some();
    if cmds_first {
        let c = cmd_items(&q, 4);
        if !c.is_empty() {
            out.push(Group { label: "Commands".into(), items: c });
        }
    }
    if matches!(scope, Scope::All | Scope::Pages) {
        let pages = page_items(&q, 7);
        if !pages.is_empty() {
            out.push(Group { label: "Pages".into(), items: pages });
        }
        let mut pins: Vec<(f32, usize)> = m.settings.pins.iter().enumerate().filter_map(|(i, pn)| { let s = fuzzy(&pn.name, &q).max(fuzzy(&pn.url, &q) - 30.0); (s >= 0.0).then_some((s, i)) }).collect();
        pins.sort_by(|a, b| b.0.total_cmp(&a.0));
        if !pins.is_empty() {
            out.push(Group { label: "Pinned sites".into(), items: pins.into_iter().take(3).map(|x| Item::Pin(x.1)).collect() });
        }
    }
    if matches!(scope, Scope::All | Scope::History) {
        let mut arch: Vec<(f32, usize)> = m.archive.iter().enumerate().filter_map(|(i, a)| { let s = fuzzy(&a.title, &q).max(fuzzy(&a.url, &q) - 30.0); (s >= 0.0).then_some((s, i)) }).collect();
        arch.sort_by(|a, b| b.0.total_cmp(&a.0));
        if !arch.is_empty() {
            out.push(Group { label: "Archive".into(), items: arch.into_iter().take(3).map(|x| Item::Archived(x.1)).collect() });
        }
        if scope == Scope::History {
            out.extend(by_group(p, "Recent history"));
        } else {
            let hist = history(5);
            if !hist.is_empty() {
                out.push(Group { label: "From history".into(), items: hist });
            }
        }
    }
    if scope == Scope::All && !cmds_first {
        let c = cmd_items(&q, 4);
        if !c.is_empty() {
            out.push(Group { label: "Commands".into(), items: c });
        }
    }
    if !looks_like_url(raw) {
        let mut items = vec![Item::Search(raw.into())];
        if scope == Scope::All {
            items.extend(searches(4));
        }
        out.push(Group { label: "Search".into(), items });
    }
    without_twice(out, best)
}

/// The best answer to come first: a known site named exactly, else the page (open, pinned, from
/// history) that answers best (`strength`), open pages before pinned sites before history.
fn top_hit(m: &Model, p: &Panel, q: &str) -> Option<(u8, Item)> {
    if names_site(q) {
        return site_for(q).map(|s| (3, Item::SiteHint(s)));
    }
    let mut best: Option<(u8, u8, Item)> = None;
    let mut consider = |st: u8, kind: u8, it: Item| {
        if st > 0 && best.as_ref().is_none_or(|b| (st, kind) > (b.0, b.1)) {
            best = Some((st, kind, it));
        }
    };
    for (si, s) in m.spaces.iter().enumerate() {
        for pg in s.pages.iter().filter(|pg| !pg.closing && pg.float == crate::model::Float::None) {
            consider(strength(pg.shown_title(), &pg.url, q), 3, Item::Page { space: si, id: pg.id });
        }
    }
    for (i, pn) in m.settings.pins.iter().enumerate() {
        consider(strength(&pn.name, &pn.url, q), 2, Item::Pin(i));
    }
    let open: Vec<&str> = m.spaces.iter().flat_map(|s| s.pages.iter().map(|pg| pg.url.trim_end_matches('/'))).collect();
    // The browser's answers come best first: the first that answers well enough of each strength.
    for (i, sg) in p.suggestions_now().iter().enumerate() {
        if !sg.search && !open.contains(&sg.url.trim_end_matches('/')) {
            // A word of a title isn't enough here ("rust" is a search, not The Rust Book).
            let st = strength(&sg.title, &sg.url, q);
            consider(if st == 2 { 0 } else { st }, 1, Item::Suggest(i));
        }
    }
    if let Some(site) = site_for(q).filter(|s| s.template.is_some()) {
        consider(1, 0, Item::SiteHint(site));
    }
    best.map(|b| (b.0, b.2))
}

/// The groups without the top hit a second time further down (and without groups left empty).
fn without_twice(mut out: Vec<Group>, top: Option<Item>) -> Vec<Group> {
    let Some(top) = top else { return out };
    let mut seen = false;
    for g in out.iter_mut() {
        g.items.retain(|it| {
            if *it != top {
                return true;
            }
            let first = !seen;
            seen = true;
            first
        });
    }
    out.retain(|g| !g.items.is_empty());
    out
}

/// The pages the browser sent, a group for each day (History, newest first) or folder (Bookmarks);
/// `other` names the ones with neither.
fn by_group(p: &Panel, other: &str) -> Vec<Group> {
    let mut out: Vec<Group> = Vec::new();
    for (i, s) in p.suggestions_now().iter().enumerate().filter(|(_, s)| !s.search) {
        let label = if s.day.is_empty() { other } else { s.day.as_str() };
        match out.last_mut() {
            Some(g) if g.label == label => g.items.push(Item::Suggest(i)),
            _ => out.push(Group { label: label.to_string(), items: vec![Item::Suggest(i)] }),
        }
    }
    out
}

/// Whether a page is asleep (for the result's tag).
pub fn asleep(m: &Model, space: usize, id: PageId) -> bool { m.spaces[space].page(id).is_some_and(|p| p.state == PageState::Asleep) }

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sample;

    #[test]
    fn sums_and_addresses() {
        assert_eq!(calc("2+3*4"), Some(14.0));
        assert_eq!(calc("(1+1)^3"), Some(8.0));
        assert_eq!(calc("50%*120"), Some(60.0));
        assert_eq!(calc("12 × 3"), Some(36.0));
        assert_eq!(calc("hello"), None);
        assert_eq!(calc("42"), None);
        assert!(looks_like_url("github.com/tsubasa"));
        assert!(looks_like_url("https://example.com"));
        assert!(!looks_like_url("frame pacing"));
        assert!(!looks_like_url("1.5"));
    }

    #[test]
    fn typing_finds_pages_then_falls_back_to_search() {
        let m = sample::model((1440.0, 900.0));
        let mut p = Panel::default();
        p.open(None);
        p.type_text("halftone");
        let g = results(&m, &p);
        // The best page is the top hit (↵ goes there); the others under Pages.
        assert_eq!(g[0].label, "Top hit");
        assert!(matches!(g[0].items[0], Item::Page { .. }));
        assert_eq!(g.last().unwrap().items[0], Item::Search("halftone".into()));
        p.query = ">sleep".into();
        let g = results(&m, &p);
        assert_eq!(g[0].label, "Commands");
        assert!(matches!(g[0].items[0], Item::Cmd(i) if COMMANDS[i].cmd == Cmd::SleepPage));
    }

    #[test]
    fn the_browsers_suggestions_join_the_results_for_their_query_only() {
        let m = sample::model((1440.0, 900.0));
        let mut p = Panel::default();
        p.open(None);
        p.query = "rust".into();
        p.suggest_for = Some("rust".into());
        p.suggestions = vec![
            Suggestion::page("The Rust Book", "https://doc.rust-lang.org/book/"),
            Suggestion::search("rust lifetimes", "https://search.example/?q=rust+lifetimes"),
        ];
        let g = results(&m, &p);
        // rust-lang.org's name starts with what was typed: first.
        assert_eq!(g[0].items, vec![Item::Suggest(0)]);
        assert!(!g.iter().skip(1).any(|g| g.items.contains(&Item::Suggest(0))));
        assert_eq!(g.last().unwrap().items, vec![Item::Search("rust".into()), Item::Suggest(1)]);
        // Typed on: the old answers no longer count.
        p.query = "rusty".into();
        assert!(!results(&m, &p).iter().flat_map(|g| &g.items).any(|it| matches!(it, Item::Suggest(_))));
    }

    #[test]
    fn the_address_completes_what_was_typed() {
        assert_eq!(completion("git", "https://github.com/").as_deref(), Some("hub.com"));
        assert_eq!(completion("GitH", "https://www.github.com/aa/tsubasa").as_deref(), Some("ub.com/aa/tsubasa"));
        assert_eq!(completion("www.git", "https://www.github.com/").as_deref(), Some("hub.com"));
        assert_eq!(completion("https://gi", "https://github.com/").as_deref(), Some("thub.com"));
        assert_eq!(completion("github.com", "https://github.com/"), None);
        assert_eq!(completion("hub", "https://github.com/"), None);
        assert_eq!(completion("git hub", "https://github.com/"), None);
    }

    #[test]
    fn commands_come_up_by_name() {
        let m = sample::model((1440.0, 900.0));
        let mut p = Panel::default();
        p.open(None);
        let first = |p: &mut Panel, q: &str| {
            p.query = q.into();
            results(&m, p)[0].items[0].clone()
        };
        let cmd = |c: Cmd| Item::Cmd(COMMANDS.iter().position(|x| x.cmd == c).unwrap());
        assert_eq!(first(&mut p, "settings"), cmd(Cmd::Settings));
        assert_eq!(first(&mut p, "tour"), cmd(Cmd::Tour));
        assert_eq!(first(&mut p, "take the tour"), cmd(Cmd::Tour));
        assert_eq!(first(&mut p, "downl"), cmd(Cmd::Downloads));
        assert_eq!(first(&mut p, "close tab"), cmd(Cmd::ClosePage));
        assert_eq!(first(&mut p, "new tab"), cmd(Cmd::NewPage));
        // A word of its name: Commands right under the top hit, not after history and search.
        p.query = "watches".into();
        let g = results(&m, &p);
        assert!(g.iter().take(2).any(|g| g.label == "Commands" || g.items.contains(&cmd(Cmd::PageWatches))));
        // A site by its name still comes first.
        assert!(matches!(first(&mut p, "github"), Item::SiteHint(_)));
    }

    #[test]
    fn a_good_match_comes_before_the_search_in_both_panels() {
        let m = sample::model((1440.0, 900.0));
        let mut p = Panel::default();
        p.open(None);
        let answer = |p: &mut Panel, q: &str, list: Vec<Suggestion>| {
            p.query = q.into();
            p.suggest_for = Some(q.into());
            p.suggestions = list;
        };
        // A site by its name: ↵ goes to it.
        answer(&mut p, "github", vec![]);
        assert!(matches!(&results(&m, &p)[0].items[0], Item::SiteHint(s) if s.host == "github.com"));
        // A site's name started: its page from history, before the search.
        answer(&mut p, "midjou", vec![Suggestion::page("Midjourney", "https://www.midjourney.com/explore")]);
        assert_eq!(results(&m, &p)[0].items[0], Item::Suggest(0));
        // Part of a site's name.
        answer(&mut p, "gpt", vec![Suggestion::page("ChatGPT", "https://chatgpt.com/")]);
        assert_eq!(results(&m, &p)[0].items[0], Item::Suggest(0));
        // Words of a title only: still a search first.
        answer(&mut p, "lifetimes", vec![Suggestion::page("Lifetimes — The Book", "https://doc.rust-lang.org/book/ch10")]);
        assert!(!results(&m, &p).iter().any(|g| g.label == "Top hit"));
        // ".com" is in every address: nothing.
        assert_eq!(strength("x", "https://midjourney.com/", "com"), 0);
        // ⌘L: the same, the match first, the search after it.
        let id = m.space().pages[0].id;
        let mut l = Panel::default();
        l.open(Some((id, "https://example.com".into())));
        answer(&mut l, "midjou", vec![Suggestion::page("Midjourney", "https://www.midjourney.com/explore")]);
        let g = results(&m, &l);
        assert_eq!(g[0].items, vec![Item::Suggest(0), Item::Search("midjou".into())]);
        // A command by its name comes first in ⌘L too.
        answer(&mut l, "reload", vec![]);
        let reload = COMMANDS.iter().position(|x| x.cmd == Cmd::Reload).unwrap();
        assert_eq!(results(&m, &l)[0].items[0], Item::Cmd(reload));
        answer(&mut l, "close tab", vec![]);
        assert!(matches!(results(&m, &l)[0].items[0], Item::Cmd(i) if COMMANDS[i].cmd == Cmd::ClosePage));
        assert!(!g.iter().skip(1).any(|g| g.items.contains(&Item::Suggest(0))));
    }
}
