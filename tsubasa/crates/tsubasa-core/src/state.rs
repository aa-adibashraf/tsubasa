//! Tsubasa's state for a view layer: the model plus what the strip needs to move (scroll, springs,
//! closing pages), the command panel, and requests for the browser. The view layer (AppKit on
//! macOS) calls in for every event and reads positions out once a frame.

use crate::anim::Anim;
use crate::layout::{self, Layout};
use crate::model::{Audio, Fav, Float, FolderId, Model, Page, PageId, PageState, Settings, Width};
use crate::keymap::{self, Action};
use crate::panel::{self, COMMANDS, Cmd, Item, Panel, Site, To};
use crate::theme::hsl;

/// What the browser should do (the view layer drains these after every call).
#[derive(Clone, Debug, PartialEq)]
pub enum Command {
    /// Make this the active tab and give its page keyboard focus.
    Activate(PageId),
    Close(PageId),
    Back(PageId),
    Forward(PageId),
    Reload(PageId),
    /// Typed text or an address: into a page, or (None) as a new tab right of the focused page.
    /// The browser decides between address and search. Empty: a new tab page.
    Open { text: String, into: Option<PageId> },
    /// The panel's query (trimmed) or scope changed: the browser answers with its suggestions
    /// (`suggest`). `history`: the History scope (an empty query wants recent history).
    Suggest { query: String, history: bool },
    /// A saved page to bring back at launch: a background tab at the end (Tsubasa places it).
    Restore(String),
    /// Free the page's memory (the browser discards the tab; it reloads when focused).
    Sleep(PageId),
    /// Something the view layer shows (it owns popovers and overlays).
    Show(Show),
    /// A new tab for the mini window (empty text: a new tab page).
    OpenMini(String),
    /// The History scope: pages from the browser's history matching `query` (empty: all), newest
    /// first, visited before `before` (seconds since the Unix epoch; 0: now). The browser answers
    /// with `history` (appending when `before` isn't 0).
    History { query: String, before: f64 },
    /// Delete every visit to this address from the browser's history.
    DeleteHistory(String),
    /// The Bookmarks scope: the bookmarks matching the text (empty: all). Answered with `bookmarks`.
    Bookmarks(String),
    /// Remove this address's bookmarks.
    RemoveBookmark(String),
    /// Load the page again with other cookies and logins (`partition`: 0 the shared ones, or a
    /// space's id): its space's storage changed. Same tab, a fresh page at its address.
    Reopen { id: PageId, partition: u64 },
    /// A page the person closed, back with its history (empty: the browser's own last closed tab).
    /// `front`: in front, or behind (the others of several).
    UndoClose { url: String, partition: u64, front: bool },
    /// Not for the browser: the tab the next command opens floats (Peek, the mini window).
    /// `take_command` applies it when that command goes out, so the tabs of commands queued before
    /// it (saved pages coming back at launch) don't take the float.
    FloatNext(Float),
}

/// A page the person closed: what it was, and where, for ⇧⌘T.
#[derive(Clone, Debug)]
pub struct Gone {
    page: Page,
    space: u64,
    /// The pages left of it, nearest first (their uids): it goes back after the first still there.
    left: Vec<String>,
    folder: Option<crate::model::Folder>,
    /// When (`Tsubasa::time`): pages closed together come back together.
    at: f64,
    /// It takes the focus when it's back.
    front: bool,
}

/// How many closed pages ⇧⌘T remembers.
const GONE_MOST: usize = 50;

/// A move that waits for the person (the page would reload with other logins).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PendingMove {
    pub id: PageId,
    pub to: usize,
    pub follow: bool,
    /// Out of Peek or the mini window into the space (`unfloat_into`), not a move between strips.
    pub unfloat: bool,
}

/// What the view layer is asked to show.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Show {
    Overview,
    Settings,
    Downloads,
    Extensions,
    Spaces,
    Memory,
    /// The recent-pages switcher, one step (1) or back (-1).
    Switcher(i32),
    /// The panel's preview: the "Move to…" menu of spaces for its page.
    MoveMenu,
    /// A move waits for a yes: the page would reload with the other space's logins.
    ConfirmMove,
    /// Find in the focused page: open the grip's find bar (0), or the next (1) / previous (-1)
    /// match.
    Find(i32),
    /// Apple Passwords: fill on the focused page (its login field), or open the Passwords app.
    FillPassword,
    PasswordsApp,
    /// A space was just made: its theme popover, to name it and pick its icon and colours.
    NewSpace,
    /// ⌘L's "Move page to…": the menu of spaces and folders for the focused page, under it.
    MovePage,
    /// ⌘⇧C: the focused page's link, without trackers, to the clipboard (its grip says so).
    CopyLink,
    /// ⌘T's "Open copied link" when only the view layer can read it: read and open it.
    OpenClipboard,
    /// Ask an agent: the agent chat in ⌘T's place, its question field focused; from ⌘L (true) the
    /// focused page is already in the field.
    AskAgent(bool),
    /// The agent chat, on its list of chats (⌘T's Agent chats).
    AgentChats,
    /// Picture in picture on or off for the focused page (the view layer keeps which pages).
    PictureInPicture,
    /// Bookmark the focused page, or take its bookmark away.
    Bookmark,
    /// Reader on or off for the focused page.
    Reader,
    /// Print the focused page.
    Print,
    /// A new private window.
    PrivateWindow,
    /// The strip as it was, and searching what was read.
    Rewind,
    /// The files a page links to, to pick from.
    PageFiles,
    /// The next thing on the focused page that's new since it was last read.
    NextChange,
    /// Cut a piece out of the focused page, for the space's board.
    CutOut,
    /// The board was asked for, and the space has none.
    NoBoard,
    /// The tour of Tsubasa.
    Tour,
}

/// Seconds since the Unix epoch.
/// The name of the space agents' pages go to.
pub const AGENT_SPACE: &str = "Agents";
/// Seconds the browser gets to close a page after it's asked: a page still there by then is asking
/// the person first ("Leave page?"), and comes back to show it. A close is a few milliseconds.
const HELD_CLOSE: f64 = 1.0;

pub fn wall_clock() -> f64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64()) }

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Key {
    Left,
    Right,
    Up,
    Down,
    Escape,
    Enter,
    Backspace,
    Tab,
    Text(String),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Mods {
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub cmd: bool,
}

pub struct Tsubasa {
    pub m: Model,
    /// Where the strip is headed (points).
    pub scroll: f32,
    pub anim: Anim,
    /// A clock for "last used" (only order matters).
    pub now: f64,
    /// Seconds of animation time.
    pub time: f64,
    /// Pages narrowing before they close: when to ask the browser, and their width at the start.
    closing: Vec<(PageId, f64, f32)>,
    /// Pages the browser was asked to close (their narrowing done) and their width at the start,
    /// kept until the browser removes the tab: until then the view still draws them, and without
    /// it the page's last few points would spring back to full size and opacity. And when it was
    /// asked: a page still there a while later is asking first ("Leave page?", `HELD_CLOSE`).
    closed: Vec<(PageId, f32, f64)>,
    pub panel: Panel,
    pub commands: Vec<Command>,
    /// Something the views list (tabs, titles, spaces, the panel) changed since the last tick.
    pub changed: bool,
    /// "Last used" follows the wall clock (the browser), not a counter (tests, samples).
    pub wall: bool,
    /// The next tab the browser adds goes here (the mini window asked for it).
    pub pending_float: Option<Float>,
    /// Where the panel opened from anywhere sent its choice, until the view layer asks
    /// (`take_went`): 0 nowhere (closed), 1 the mini window, 2 the browser.
    pub went: u32,
    /// The copied link chosen in the panel opened from anywhere goes to the mini window when the
    /// view layer has read it (`open_text`).
    pub clip_mini: bool,
    /// The last page add_tab put in the space in front, and that space's focus before it (an
    /// agent's page that opened it takes it back: follow_opener).
    last_added: Option<(PageId, usize, Option<PageId>)>,
    /// Where the strip was scrolled before the last page was added: a page that floats right after
    /// arriving (Peek from a link) puts it back, so the strip doesn't move.
    added_scroll: f32,
    /// The next tab the browser adds goes to this space, in the background (an agent opened it).
    pub pending_space: Option<usize>,
    /// Agents' pages (opened into their space, or following an agent's page there): never taken
    /// for a saved page coming back, which would carry them off to that page's space.
    pub agent_pages: std::collections::HashSet<PageId>,
    /// Saved pages waiting for the browser to bring them back (launch).
    pub restoring: Vec<crate::store::SavedPage>,
    /// Pages opened while browsing that haven't had a web address yet: their first one decides
    /// whether a link rule sends them to another space.
    pub fresh: std::collections::HashSet<PageId>,
    /// Pages the person closed, the last one last (⇧⌘T).
    gone: Vec<Gone>,
    /// Asked back while the browser is still closing them: once it has.
    undo_wait: Vec<Gone>,
    /// Asked of the browser (`Command::UndoClose`), in that order.
    undoing: Vec<Gone>,
    /// The next tab the browser adds is this one.
    undo_next: Option<Gone>,
    /// Pages the person just closed, and whether one was pinned (`take_closed_note`).
    closed_note: (u32, bool),
    /// Pages asked to reopen with other storage, until the browser says they have it.
    pub reopening: std::collections::HashSet<PageId>,
    /// A move across spaces with different logins, waiting for the person's yes.
    pub pending_move: Option<PendingMove>,
    /// Something worth saving changed since the last save.
    pub dirty: bool,
    /// Saved folders, until a page of theirs comes back.
    pub saved_folders: Vec<(usize, crate::model::Folder)>,
    /// Restored pages' saved order (to put later ones back between them).
    pub restored_ord: std::collections::HashMap<PageId, usize>,
    /// The empty space ⌘T last opened itself in (see `open_panel_if_empty`).
    empty_opened: Option<usize>,
    /// Something of the view layer's is up (a popover, a new space's theme): an empty space's ⌘T
    /// waits until it's gone, so it never pushes it away.
    pub hold_panel: bool,
    /// The site each fitted page was last fitted to (`Width::Fit`): a page going to another site
    /// is fitted again.
    fitted: std::collections::HashMap<PageId, String>,
    /// Pages opened beside the focused one without focus (⌘-clicks), in a row: the page they were
    /// opened from and the last one. The next goes after it, so they keep their order.
    beside: Option<(PageId, PageId)>,
}

/// A page for a new tab, before the browser has told us its title and address.
pub fn blank_page(id: PageId) -> Page {
    Page {
        id,
        title: String::new(),
        url: String::new(),
        fav: fav_for(""),
        width: Width::Half,
        pinned: false,
        folder: None,
        state: PageState::Awake,
        audio: Audio::Silent,
        loading: None,
        mem_mb: 100,
        last_used: 0.0,
        closing: false,
        float: Float::None,
        partition: None,
        devtools: 0.0,
        side: 0.0,
        unread: 0,
        unread_seen: 0,
        pin_url: String::new(),
        name: String::new(),
        uid: crate::sync::uid(),
    }
}

/// A letter on a colour from the address's host (until the real favicon arrives).
pub fn fav_for(url: &str) -> Fav {
    let u = url.split("://").nth(1).unwrap_or(url);
    let d = u.split('/').next().unwrap_or(u).trim_start_matches("www.");
    let h = d.bytes().fold(0u32, |a, b| (a.wrapping_mul(31) + b as u32) % 360) as f32;
    Fav { letter: d.chars().next().map_or("·".into(), |c| c.to_uppercase().to_string()), rgb: hsl(h, 0.55, 0.45) }
}

impl Tsubasa {
    pub fn new(m: Model) -> Tsubasa {
        let mut r = Tsubasa {
            m,
            scroll: 0.0,
            anim: Anim::default(),
            now: 1_000_000.0,
            time: 0.0,
            closing: Vec::new(),
            closed: Vec::new(),
            panel: Panel::default(),
            commands: Vec::new(),
            changed: true,
            wall: false,
            pending_float: None,
            went: 0,
            clip_mini: false,
            last_added: None,
            added_scroll: 0.0,
            pending_space: None,
            agent_pages: std::collections::HashSet::new(),
            restoring: Vec::new(),
            fresh: std::collections::HashSet::new(),
            reopening: std::collections::HashSet::new(),
            pending_move: None,
            dirty: false,
            saved_folders: Vec::new(),
            restored_ord: std::collections::HashMap::new(),
            empty_opened: None,
            hold_panel: false,
            fitted: std::collections::HashMap::new(),
            beside: None,
            gone: Vec::new(),
            undo_wait: Vec::new(),
            undoing: Vec::new(),
            undo_next: None,
            closed_note: (0, false),
        };
        r.reveal_focus(true);
        r
    }

    /// The browser's model: one space with the Tsubasa theme until spaces are saved (M6).
    pub fn browser(size: (f32, f32), scale: f32) -> Tsubasa {
        let mut spaces = crate::sample::spaces(0.0);
        spaces.truncate(1);
        for s in &mut spaces {
            s.pages.clear();
            s.folders.clear();
            s.focus = None;
            // Calm behind the pages so their shadows read: no halftone (dither is for the
            // person's own images), a little grain.
            s.theme.dither.on = false;
            s.theme.grain = 0.04;
        }
        // The first space: the website's sky (built in: `crate::model::BUILTIN_SKY`), drawn as the
        // site's hero shows it: light, dithered in its own colours, two-pixel cells.
        if let Some(s) = spaces.first_mut() {
            s.theme = crate::model::Theme {
                source: crate::model::Source::Image(crate::model::BUILTIN_SKY.into()),
                dots: vec![crate::model::Dot { h: 220.0, s: 0.8 }],
                light: 0.5,
                mode: crate::model::Mode::Light,
                grain: 0.0,
                darkness: 0.0,
                dither: crate::model::Dither {
                    on: true,
                    pattern: crate::model::DitherPattern::Bayer,
                    palette: crate::model::DitherPalette::Colour,
                    cell: 2.0,
                    contrast: 1.1,
                    exposure: 0.0,
                },
            };
        }
        let mut r = Tsubasa::new(Model::new(spaces, size, scale));
        r.wall = true;
        r.now = wall_clock();
        r
    }

    /// Makes this a private window's: one space, dark, set up as `from` is. Nothing here is saved
    /// (it has no store), and what stays off keeps nothing about its pages elsewhere either.
    pub fn make_private(&mut self, from: &Settings) {
        self.m.settings = from.clone();
        // Short titles are kept on disk; links and pages stay in this window.
        self.m.settings.ai_tab_titles = false;
        self.m.settings.link_rules.clear();
        self.m.spaces.truncate(1);
        self.m.current = 0;
        let s = &mut self.m.spaces[0];
        s.name = "Private".into();
        s.isolated = false;
        s.theme = crate::model::Theme {
            source: crate::model::Source::Gradient,
            dots: vec![crate::model::Dot { h: 262.0, s: 0.45 }, crate::model::Dot { h: 235.0, s: 0.35 }],
            light: 0.16,
            mode: crate::model::Mode::Dark,
            darkness: 0.45,
            ..s.theme.clone()
        };
        s.theme.dither.on = false;
        self.changed = true;
    }

    pub fn strip_top(&self) -> f32 { if self.m.settings.bar == crate::model::BarPos::Top { self.m.metrics().band } else { 0.0 } }
    pub fn strip_h(&self) -> f32 { self.m.size.1 - self.m.metrics().band }
    pub fn layout(&self) -> Layout { layout::layout(self.m.space(), &self.m.metrics(), self.m.size.0, self.strip_h()) }

    fn tick_clock(&mut self) -> f64 {
        self.now = if self.wall { (self.now + 0.001).max(wall_clock()) } else { self.now + 1.0 };
        self.now
    }

    /// Scrolls just enough to show the focused page (at once when `instant`).
    pub fn reveal_focus(&mut self, instant: bool) {
        let l = self.layout();
        let to = match self.m.space().focus {
            Some(id) => layout::scroll_to_show(&l, id, self.scroll, self.m.size.0, self.m.metrics().pad),
            None => 0.0,
        };
        self.scroll = l.on_pages(to, self.m.size.0);
        self.anim.retarget(&l, self.m.space().focus, self.scroll, instant);
        self.changed = true;
    }

    /// Whether the strip is at the space's board rather than its pages.
    pub fn at_board(&self) -> bool {
        let l = self.layout();
        l.board.is_some() && (l.home == 0.0 || self.anim.scroll_x() < l.home * 0.5)
    }

    /// Goes to the space's board, if it has one.
    pub fn show_board(&mut self) -> bool {
        let l = self.layout();
        if l.board.is_none() {
            return false;
        }
        self.scroll = 0.0;
        self.anim.retarget(&l, self.m.space().focus, 0.0, false);
        self.changed = true;
        true
    }

    /// The hand let go of the strip between the board and the first page: it goes to the nearer.
    pub fn settle(&mut self) {
        let l = self.layout();
        if self.scroll > 0.0 && self.scroll < l.home {
            self.scroll = if self.scroll < l.home * 0.5 { 0.0 } else { l.home };
            self.anim.retarget(&l, self.m.space().focus, self.scroll, false);
        }
    }

    /// Gives a space a board, or takes it away. The pages on the screen stay where they are.
    pub fn set_board(&mut self, space: crate::model::SpaceId, on: bool) {
        let Some(i) = self.m.spaces.iter().position(|s| s.id == space) else { return };
        if self.m.spaces[i].board == on {
            return;
        }
        let was = self.layout().home;
        self.m.spaces[i].board = on;
        self.changed = true;
        if i == self.m.current {
            let l = self.layout();
            self.scroll = l.on_pages(self.scroll - was + l.home, self.m.size.0);
            self.anim.retarget(&l, self.m.space().focus, self.scroll, true);
        }
    }

    /// Everything on the strip is where it's going, at once: the view layer brings the pages there
    /// itself (a page let go of after a move), and mustn't chase springs of ours.
    pub fn arrive(&mut self) {
        let l = self.layout();
        self.anim.retarget(&l, self.m.space().focus, self.scroll, true);
        self.changed = true;
    }

    /// A horizontal swipe over the strip moves it by hand.
    pub fn wheel(&mut self, dx: f32) {
        let max = self.layout().max_scroll(self.m.size.0);
        let x = (self.anim.scroll_x() + dx).clamp(0.0, max);
        self.scroll = x;
        self.anim.scroll_by_hand(x);
    }

    /// One display frame. Returns (anything moved, the lists changed).
    pub fn tick(&mut self, dt: f32) -> (bool, bool) {
        self.time += dt as f64;
        let now = self.time;
        let due: Vec<PageId> = self.closing.iter().filter(|c| c.1 <= now).map(|c| c.0).collect();
        if !due.is_empty() {
            let (sent, still): (Vec<_>, Vec<_>) = self.closing.drain(..).partition(|c| c.1 <= now);
            self.closing = still;
            self.closed.extend(sent.into_iter().map(|c| (c.0, c.2, now)));
            // The browser closes the tab and tells us (remove_tab).
            self.commands.extend(due.into_iter().map(Command::Close));
        }
        self.bring_back_held_closes(now);
        self.open_panel_if_empty();
        let (moved, scrolled) = self.anim.step(dt);
        // A close still to send, or one the browser hasn't done yet, keeps frames coming (a float
        // has nothing animating meanwhile).
        (moved || scrolled || !self.closing.is_empty() || !self.closed.is_empty(), std::mem::take(&mut self.changed))
    }

    /// An empty space opens ⌘T, once each time it becomes (or is shown) empty; Esc leaves it
    /// closed. Not while the browser is still bringing saved pages back.
    fn open_panel_if_empty(&mut self) {
        if !self.wall || !self.restoring.is_empty() || self.hold_panel {
            return;
        }
        let cur = self.m.current;
        if !self.m.space().pages.is_empty() {
            if self.empty_opened == Some(cur) {
                self.empty_opened = None;
            }
            return;
        }
        if self.empty_opened != Some(cur) {
            self.empty_opened = Some(cur);
            if !self.panel.open {
                self.open_panel(false);
            }
        }
    }

    /// Pages the browser was asked to close and still has after `HELD_CLOSE`: the page asked
    /// first (a beforeunload "Leave page?" dialog). They come back as they were (in Peek, the mini
    /// window or the strip, where the strip's page is focused), so the question can be seen and
    /// answered; Leave closes the tab, and the browser removes it as usual.
    fn bring_back_held_closes(&mut self, now: f64) {
        let spaces = &self.m.spaces;
        self.closed.retain(|c| spaces.iter().any(|s| s.page(c.0).is_some()));
        let (held, waiting): (Vec<_>, Vec<_>) = self.closed.drain(..).partition(|c| now - c.2 >= HELD_CLOSE);
        self.closed = waiting;
        if held.is_empty() {
            return;
        }
        for (id, ..) in held {
            let Some(si) = self.m.space_of(id) else { continue };
            let Some(p) = self.m.spaces[si].page_mut(id) else { continue };
            p.closing = false;
            self.gone.retain(|g| g.page.id != id);
            self.undo_wait.retain(|g| g.page.id != id);
            let floats = p.float != Float::None;
            self.changed = true;
            if !floats && si == self.m.current {
                self.focus(id);
            }
        }
        self.reveal_focus(false);
    }

    pub fn closing_width(&self, id: PageId) -> Option<f32> {
        self.closing.iter().find(|c| c.0 == id).map(|c| c.2).or_else(|| self.closed.iter().find(|c| c.0 == id).map(|c| c.1))
    }

    // --- From the view layer ---

    /// Focus from Tsubasa's own UI (a click, a key): the browser activates the tab too.
    pub fn focus(&mut self, id: PageId) {
        let now = self.tick_clock();
        // An asleep page wakes when focused, even if it already had focus (slept while focused).
        let asleep = self.m.space().page(id).is_some_and(|p| p.state == PageState::Asleep);
        if self.m.focus(id, now) || asleep {
            self.commands.push(Command::Activate(id));
            self.changed |= asleep;
        }
        self.reveal_focus(false);
    }

    pub fn toggle_folder(&mut self, id: FolderId) {
        let moved = self.m.toggle_folder(id);
        if moved {
            self.activate_focus();
        }
        self.dirty = true;
        self.reveal_focus(false);
        // Closed from inside it: the folder's column stays in view beside the page now in front.
        // Closed from a page outside it, the strip stays on that page.
        if moved && self.m.space().folders.iter().any(|f| f.id == id && f.collapsed) {
            let l = self.layout();
            let pad = self.m.metrics().pad;
            let w = self.m.size.0;
            if let Some(fb) = l.folds.iter().find(|f| f.id == id) {
                let (left, right) = (fb.rect.x - pad, fb.rect.right() + pad);
                let mut to = self.scroll;
                if right > to + w {
                    to = right - w;
                }
                if left < to {
                    to = left;
                }
                // The page in front stays in view too where both fit.
                if let Some(c) = self.m.space().focus.and_then(|f| l.col(f)) {
                    if c.rect.x - pad < to && right - (c.rect.x - pad) <= w {
                        to = c.rect.x - pad;
                    }
                }
                self.scroll = l.on_pages(to, w);
                self.anim.retarget(&l, self.m.space().focus, self.scroll, false);
            }
        }
    }

    pub fn switch_space(&mut self, i: usize) {
        if i < self.m.spaces.len() && i != self.m.current {
            self.m.current = i;
            self.dirty = true;
            self.scroll = 0.0;
            // Its focused page is the browser's active tab now (it wakes, if asleep, by the
            // setting): only the space Tsubasa opened in had its page woken at launch.
            self.activate_focus();
            self.reveal_focus(true);
        }
    }

    pub fn resize(&mut self, size: (f32, f32), scale: f32) {
        self.m.size = size;
        self.m.scale = scale;
        self.reveal_focus(true);
    }

    pub fn set_settings(&mut self, f: impl FnOnce(&mut Settings)) {
        f(&mut self.m.settings);
        self.dirty = true;
        self.push_shield();
        self.reveal_focus(false);
    }

    /// The shield follows the settings (it's a global the browser asks from any thread).
    pub fn push_shield(&self) {
        // In tests, not while a shield test has it loaded (they take turns over the global).
        #[cfg(test)]
        let _turn = crate::shield::TURN.lock().unwrap_or_else(|e| e.into_inner());
        crate::shield::set_on(self.m.settings.shield);
        crate::shield::set_off_sites(&self.m.settings.shield_off);
    }

    /// Turns the shield off (or back on) for the site of `url`.
    pub fn set_shield_for(&mut self, url: &str, on: bool) {
        let Some(host) = crate::shield::host_of(url) else { return };
        self.set_settings(|s| {
            s.shield_off.retain(|h| *h != host);
            if !on {
                s.shield_off.push(host);
            }
        });
        self.changed = true;
    }

    /// Turns picture in picture off (or back on) for the site of `url`.
    pub fn set_pip_for(&mut self, url: &str, on: bool) {
        let Some(host) = crate::shield::host_of(url) else { return };
        self.set_settings(|s| {
            s.pip_off.retain(|h| *h != host);
            if !on {
                s.pip_off.push(host);
            }
        });
        self.changed = true;
    }

    /// Whether picture in picture is on for the site of `url` (on unless turned off for it).
    pub fn pip_on_for(&self, url: &str) -> bool {
        crate::shield::host_of(url).is_none_or(|host| !self.m.settings.pip_off.contains(&host))
    }

    pub fn sleep(&mut self, id: PageId) {
        if self.m.sleep(id) > 0 || self.m.spaces.iter().any(|s| s.page(id).is_some_and(|p| p.state == PageState::Asleep)) {
            self.commands.push(Command::Sleep(id));
        }
        self.changed = true;
    }

    /// Sleeps every awake page of a space (the page in front of you, the current space's focused
    /// one, stays awake); the number put to sleep.
    pub fn sleep_space(&mut self, space: usize) -> usize {
        let Some(s) = self.m.spaces.get(space) else { return 0 };
        let keep = if space == self.m.current { s.focus } else { None };
        let ids: Vec<PageId> = s.pages.iter().filter(|p| p.state == PageState::Awake && Some(p.id) != keep && !p.closing).map(|p| p.id).collect();
        for id in &ids {
            self.m.sleep(*id);
            self.commands.push(Command::Sleep(*id));
        }
        self.changed = true;
        ids.len()
    }

    /// Sleeps awake pages unused for an hour; (pages, MB freed).
    pub fn sleep_idle(&mut self) -> (usize, u32) {
        let idle = self.m.idle(self.now, 3600.0);
        let mb = idle.iter().map(|x| x.2).sum();
        for (_, id, _) in &idle {
            self.m.sleep(*id);
            self.commands.push(Command::Sleep(*id));
        }
        self.changed = true;
        (idle.len(), mb)
    }

    /// A page's own controls: back, forward, reload, close.
    pub fn page_cmd(&mut self, id: PageId, cmd: &str) {
        match cmd {
            "close" => self.begin_close(id),
            "back" => self.commands.push(Command::Back(id)),
            "fwd" => self.commands.push(Command::Forward(id)),
            "reload" => self.commands.push(Command::Reload(id)),
            _ => {}
        }
    }

    /// A pinned page back at its pinned address (the tab bar's "/" button).
    pub fn back_to_pin(&mut self, id: PageId) {
        let Some(url) = self.m.spaces.iter().find_map(|s| s.page(id)).filter(|p| p.away_from_pin()).map(|p| p.pin_url.clone()) else {
            return;
        };
        self.commands.push(Command::Open { text: url, into: Some(id) });
    }

    /// Clear: the space's unpinned pages go to the Archive (closed); pinned ones go back to their
    /// pinned addresses.
    pub fn clear_space(&mut self) {
        let space = self.m.space().name.clone();
        let now = wall_clock();
        let (sweep, back): (Vec<_>, Vec<_>) = self
            .m
            .space()
            .pages
            .iter()
            .filter(|p| !p.closing && p.float == Float::None)
            .partition(|p| !p.pinned);
        let sweep: Vec<(PageId, String, String)> = sweep.iter().map(|p| (p.id, p.title.clone(), p.url.clone())).collect();
        let back: Vec<PageId> = back.iter().filter(|p| p.away_from_pin()).map(|p| p.id).collect();
        for (id, title, url) in sweep {
            if !url.is_empty() {
                self.m.archive.push(crate::model::Archived { title, url, space: space.clone(), when: now });
            }
            self.begin_close(id);
        }
        for id in back {
            self.back_to_pin(id);
        }
        self.dirty = true;
        self.changed = true;
    }

    /// Starts a close: the page narrows to nothing while its neighbours close the gap, focus moves
    /// to its right (else left) neighbour at once, and after the animation the browser closes it.
    pub fn begin_close(&mut self, id: PageId) {
        self.remember(id);
        self.close_quietly(id);
    }

    /// Keeps what a page is and where, for ⇧⌘T.
    fn remember(&mut self, id: PageId) {
        let Some(si) = self.m.space_of(id) else { return };
        let s = &self.m.spaces[si];
        let Some(i) = s.index_of(id) else { return };
        let p = &s.pages[i];
        if p.closing || p.url.is_empty() {
            return;
        }
        let left = s.pages[..i].iter().rev().filter(|q| q.float == Float::None).map(|q| q.uid.clone()).collect();
        let folder = p.folder.and_then(|f| s.folder(f)).cloned();
        self.closed_note = (self.closed_note.0 + 1, self.closed_note.1 || p.pinned);
        self.gone.push(Gone { page: p.clone(), space: s.id, left, folder, at: self.time, front: s.focus == Some(id) });
        if self.gone.len() > GONE_MOST {
            self.gone.remove(0);
        }
    }

    /// Pages the person closed since last asked, and whether one was pinned (the reminder that
    /// ⇧⌘T brings them back).
    pub fn take_closed_note(&mut self) -> (u32, bool) { std::mem::take(&mut self.closed_note) }

    /// ⇧⌘T: what the person closed last, where it was (pages closed together, together). One still
    /// narrowing away just opens again; the rest the browser brings back, with their history.
    pub fn undo_close(&mut self) {
        if self.panel.open {
            self.close_panel();
        }
        self.closed_note = (0, false);
        self.changed = true;
        let Some(at) = self.gone.last().map(|g| g.at) else {
            self.commands.push(Command::UndoClose { url: String::new(), partition: 0, front: true });
            return;
        };
        let from = self.gone.iter().position(|g| g.at == at).unwrap_or(0);
        let mut batch = self.gone.split_off(from);
        // One takes the focus: the first that had it (closing it gave it to the next), else the last.
        let front = batch.iter().position(|g| g.front).unwrap_or(batch.len() - 1);
        for (i, g) in batch.iter_mut().enumerate() {
            g.front = i == front;
        }
        for g in batch {
            let id = g.page.id;
            // Closed: out of the Archive again (Clear, and the grip's Close, put it there).
            if let Some(i) = self.m.archive.iter().rposition(|a| a.url == g.page.url) {
                self.m.archive.remove(i);
                self.dirty = true;
            }
            if self.closing.iter().any(|c| c.0 == id) {
                self.closing.retain(|c| c.0 != id);
                if let Some(p) = self.m.spaces.iter_mut().find_map(|s| s.page_mut(id)) {
                    p.closing = false;
                }
                if g.front {
                    self.go(id);
                }
            } else if self.m.space_of(id).is_some() {
                self.undo_wait.push(g);
            } else {
                self.ask_back(g);
            }
        }
        self.reveal_focus(false);
    }

    fn ask_back(&mut self, g: Gone) {
        let space = self.m.spaces.iter().position(|s| s.id == g.space).unwrap_or(self.m.current);
        self.commands.push(Command::UndoClose { url: g.page.url.clone(), partition: self.m.partition_of(space), front: g.front });
        self.undoing.push(g);
    }

    /// The browser has done what `Command::UndoClose` asked: true if no tab came of it (the next
    /// one isn't it then).
    pub fn undo_done(&mut self) -> bool { self.undo_next.take().is_some() }

    /// A closed page's new tab: the page it was, where it was.
    fn put_back(&mut self, new: Page, g: Gone) {
        let now = self.tick_clock();
        let (id, uid) = (new.id, new.uid);
        // It's a new page to sync (the old one is deleted there): those closed beside it know it by that.
        for o in self.gone.iter_mut().chain(&mut self.undoing).chain(&mut self.undo_wait) {
            for u in o.left.iter_mut().filter(|u| **u == g.page.uid) {
                *u = uid.clone();
            }
        }
        let floated = g.page.float != Float::None;
        let mut p = Page {
            id,
            uid,
            closing: false,
            float: Float::None,
            state: PageState::Awake,
            audio: Audio::Silent,
            loading: None,
            partition: None,
            devtools: 0.0,
            side: 0.0,
            last_used: now,
            ..g.page
        };
        let home = self.m.spaces.iter().position(|s| s.id == g.space);
        let to = home.unwrap_or(self.m.current);
        let s = &mut self.m.spaces[to];
        if home.is_none() {
            p.folder = None;
        }
        if let Some(f) = p.folder {
            if s.folder(f).is_none() {
                match g.folder {
                    Some(fo) => s.folders.push(fo),
                    None => p.folder = None,
                }
            }
            if g.front && let Some(fo) = s.folders.iter_mut().find(|fo| fo.id == f) {
                fo.collapsed = false;
            }
        }
        let at = if floated || home.is_none() {
            s.focus.and_then(|f| s.index_of(f)).map_or(s.pages.len(), |i| i + 1)
        } else {
            g.left.iter().find_map(|u| s.pages.iter().position(|q| q.uid == *u)).map_or(0, |i| i + 1)
        };
        s.pages.insert(at, p);
        s.normalise();
        self.dirty = true;
        self.changed = true;
        if g.front {
            self.go(id);
        }
        self.reveal_focus(false);
    }

    /// A close that isn't the person's here (another device's): as `begin_close`, but not one ⇧⌘T
    /// brings back.
    pub fn close_quietly(&mut self, id: PageId) {
        // A float (the mini window, Peek) of another space: nothing to animate there, the browser
        // closes it now (closing the mini window after going to another space left its page there).
        if self.m.space().index_of(id).is_none() {
            if self.m.spaces.iter().any(|s| s.page(id).is_some_and(|p| p.float != Float::None && !p.closing)) {
                if let Some(p) = self.m.spaces.iter_mut().find_map(|s| s.page_mut(id)) {
                    p.closing = true;
                }
                self.commands.push(Command::Close(id));
                self.changed = true;
            }
            return;
        }
        let s = self.m.space();
        let Some(i) = s.index_of(id) else { return };
        if s.pages[i].closing {
            return;
        }
        let next = s.pages[i + 1..].iter().chain(s.pages[..i].iter().rev()).find(|p| !p.closing).map(|p| p.id);
        let was_focused = s.focus == Some(id);
        if let Some(p) = self.m.space_mut().page_mut(id) {
            p.closing = true;
        }
        let w = self.anim.page(id).map_or(0.0, |r| r.w);
        self.closing.push((id, self.time + 0.3, w));
        if was_focused {
            match next {
                Some(n) => self.focus(n),
                None => self.m.space_mut().focus = None,
            }
        }
        self.reveal_focus(false);
    }

    // --- From the browser ---

    /// A new tab: right of the focused page, or at the end while the browser restores its tabs.
    pub fn add_tab(&mut self, mut p: Page, append: bool, active: bool) {
        if let Some(g) = self.undo_next.take() {
            self.put_back(p, g);
            return;
        }
        let now = self.tick_clock();
        p.last_used = now;
        // An agent's page: into its space at the end, without touching the space in front.
        if let Some(si) = self.pending_space.take().filter(|si| *si < self.m.spaces.len()) {
            let id = p.id;
            self.agent_pages.insert(id);
            let s = &mut self.m.spaces[si];
            s.pages.push(p);
            if s.focus.is_none() {
                s.focus = Some(id);
            }
            s.normalise();
            self.dirty = true;
            self.changed = true;
            return;
        }
        if let Some(f) = self.pending_float.take().filter(|_| !append) {
            p.float = f;
        }
        let floats = p.float != Float::None;
        if !append && !floats {
            self.fresh.insert(p.id);
        }
        let prev_focus = self.m.space().focus;
        let id = p.id;
        self.last_added = Some((id, self.m.current, prev_focus));
        self.added_scroll = self.scroll;
        if append || self.m.space().focus.is_none() {
            let s = self.m.space_mut();
            s.pages.push(p);
            s.normalise();
            if active {
                s.focus = Some(id);
            }
        } else {
            let prev = self.m.space().focus;
            self.m.open(p, now);
            if !active {
                self.m.space_mut().focus = prev;
                // After the ones opened from the same page just before (⌘-clicks in a row).
                if let (Some(from), Some((was_from, last))) = (prev, self.beside)
                    && from == was_from
                {
                    let s = self.m.space_mut();
                    if let (Some(at), Some(after)) = (s.index_of(id), s.index_of(last)) {
                        let page = s.pages.remove(at);
                        let after = if after > at { after - 1 } else { after };
                        s.pages.insert(after + 1, page);
                        s.normalise();
                    }
                }
                self.beside = prev.map(|f| (f, id));
            } else {
                self.beside = None;
            }
        }
        // A floating page never takes the strip's focus.
        if floats {
            self.m.space_mut().focus = prev_focus;
        }
        self.dirty = true;
        self.reveal_focus(false);
    }

    /// A page opened by a link in another space's page (an agent's, working in the background):
    /// it goes there too, right after its opener, a real page of that space (never Peek), and the
    /// space in front gets its focus back as if nothing had opened.
    pub fn follow_opener(&mut self, id: PageId, opener: PageId) -> bool {
        let (Some(from), Some(to)) = (self.m.space_of(id), self.m.space_of(opener)) else { return false };
        if from == to {
            return false;
        }
        let Some(i) = self.m.spaces[from].index_of(id) else { return false };
        let mut page = self.m.spaces[from].pages.remove(i);
        page.float = Float::None;
        page.folder = None;
        page.pinned = false;
        self.fresh.remove(&id);
        self.agent_pages.insert(id);
        if let Some((added, si, prev)) = self.last_added.take() {
            if added == id && si == from {
                self.m.spaces[from].focus = prev;
            }
        }
        if self.m.spaces[from].focus == Some(id) {
            self.m.spaces[from].focus = None;
        }
        self.m.spaces[from].normalise();
        let s = &mut self.m.spaces[to];
        let at = s.index_of(opener).map_or(s.pages.len(), |i| i + 1);
        page.folder = s.pages.get(at.wrapping_sub(1)).and_then(|a| a.folder).filter(|f| s.pages.get(at).is_some_and(|b| b.folder == Some(*f)));
        s.pages.insert(at, page);
        s.focus = Some(id);
        s.normalise();
        self.dirty = true;
        self.changed = true;
        self.reveal_focus(false);
        true
    }

    /// The space agents work in ("Agents"): made, after the others, the first time it's needed.
    pub fn agent_space(&mut self) -> usize {
        if let Some(i) = self.m.spaces.iter().position(|s| s.name == AGENT_SPACE) {
            return i;
        }
        let i = self.m.new_space(AGENT_SPACE);
        // Always the same violet, so it's known at a glance (and the ✦ in the bar matches it).
        let t = &mut self.m.spaces[i].theme;
        t.dots = vec![crate::model::Dot { h: 262.0, s: 0.62 }, crate::model::Dot { h: 292.0, s: 0.55 }];
        t.mode = crate::model::Mode::Dark;
        t.light = 0.46;
        self.dirty = true;
        self.changed = true;
        i
    }

    /// Puts a page above the strip (Peek, the mini window) or back in it (and focuses it there).
    pub fn set_float(&mut self, id: PageId, f: Float) {
        let Some(si) = self.m.space_of(id) else { return };
        let prev = self.m.spaces[si].page(id).map(|p| p.float);
        if let Some(p) = self.m.spaces[si].page_mut(id) {
            p.float = f;
        }
        // Just arrived (a link opening in Peek): the strip as it was before, its focus and its scroll.
        let just_added = f != Float::None && prev == Some(Float::None) && self.last_added.is_some_and(|(added, s, _)| added == id && s == si && si == self.m.current);
        if just_added {
            let (_, _, before) = self.last_added.take().unwrap_or_default();
            self.fresh.remove(&id);
            let s = &mut self.m.spaces[si];
            if before.is_some_and(|b| s.page(b).is_some()) {
                s.focus = before;
            }
            self.scroll = self.added_scroll;
        }
        let s = &mut self.m.spaces[si];
        if f != Float::None && s.focus == Some(id) {
            s.focus = s.pages.iter().filter(|p| p.float == Float::None).max_by(|a, b| a.last_used.total_cmp(&b.last_used)).map(|p| p.id);
        }
        if f == Float::None && prev != Some(Float::None) && si == self.m.current {
            self.focus(id);
        }
        self.changed = true;
        self.dirty = true;
        self.reveal_focus(false);
    }

    /// Developer tools opened (`DEV_DEFAULT` or a width), resized, or closed (0) for a page: the
    /// strip makes room for its pane, and shows it if it's the focused page.
    pub fn set_devtools(&mut self, id: PageId, width: f32) {
        let Some(si) = self.m.space_of(id) else { return };
        let Some(p) = self.m.spaces[si].page_mut(id) else { return };
        if p.devtools == width {
            return;
        }
        let opening = p.devtools == 0.0 && width != 0.0;
        p.devtools = width;
        self.changed = true;
        if si != self.m.current {
            return;
        }
        if opening && self.m.space().focus == Some(id) {
            self.reveal_focus(false);
        } else {
            let l = self.layout();
            self.scroll = self.scroll.clamp(0.0, l.max_scroll(self.m.size.0));
            self.anim.retarget(&l, self.m.space().focus, self.scroll, false);
        }
    }

    /// An extension's side panel opened (`DEV_DEFAULT` or a width), resized, or closed (0) for a page: the
    /// strip makes room for its pane, and shows it if it's the focused page.
    pub fn set_side(&mut self, id: PageId, width: f32) {
        let Some(si) = self.m.space_of(id) else { return };
        let Some(p) = self.m.spaces[si].page_mut(id) else { return };
        if p.side == width {
            return;
        }
        let opening = p.side == 0.0 && width != 0.0;
        p.side = width;
        self.changed = true;
        if si != self.m.current {
            return;
        }
        if opening && self.m.space().focus == Some(id) {
            self.reveal_focus(false);
        } else {
            let l = self.layout();
            self.scroll = self.scroll.clamp(0.0, l.max_scroll(self.m.size.0));
            self.anim.retarget(&l, self.m.space().focus, self.scroll, false);
        }
    }

    /// Dragging a page's right edge: it becomes `points` wide (no narrower than MIN_CUSTOM_WIDTH, no
    /// wider than the strip), kept as a share of the strip so it follows the window's size; dragged
    /// narrower than COMFORT_WIDTH, it keeps those points instead (a phone-width page stays one on
    /// every screen). The strip follows the pointer at once (no spring): its springs are retargeted
    /// instantly.
    pub fn drag_width(&mut self, id: PageId, points: f32) {
        let avail = (self.m.size.0 - 2.0 * self.m.metrics().pad).max(1.0);
        let points = points.clamp(crate::model::MIN_CUSTOM_WIDTH.min(avail), avail);
        let width = if points < crate::model::COMFORT_WIDTH.min(avail) - 0.5 {
            Width::Points(points.round() as u16)
        } else {
            Width::Custom(((points / avail * 1000.0).round().clamp(1.0, 1000.0)) as u16)
        };
        let Some(si) = self.m.space_of(id) else { return };
        let Some(pg) = self.m.spaces[si].page_mut(id) else { return };
        pg.width = width;
        self.fitted.remove(&id);
        self.dirty = true;
        self.changed = true;
        if si == self.m.current {
            let l = self.layout();
            self.scroll = self.scroll.clamp(0.0, l.max_scroll(self.m.size.0));
            self.anim.retarget(&l, self.m.space().focus, self.scroll, true);
        }
    }

    /// The site a fitted page is on, if it isn't fitted to it yet (a web page).
    fn fit_site(&self, id: PageId) -> Option<String> {
        let p = self.m.spaces.iter().find_map(|s| s.page(id))?;
        if !matches!(p.width, Width::Fit(_)) || !(p.url.starts_with("https://") || p.url.starts_with("http://")) {
            return None;
        }
        let host = crate::shield::host_of(&p.url)?;
        (self.fitted.get(&id) != Some(&host)).then_some(host)
    }

    /// A fitted page has an address: if its site's width is remembered it takes it at once, and
    /// needs no measuring.
    pub fn fit_known(&mut self, id: PageId) {
        let Some(host) = self.fit_site(id) else { return };
        if let Some(w) = self.m.settings.fit_for(&host) {
            self.set_fit(id, host, w);
        }
    }

    /// The view layer should measure the page: fitted, awake, and on a site it isn't fitted to yet.
    pub fn fit_wanted(&self, id: PageId) -> bool {
        self.m.spaces.iter().find_map(|s| s.page(id)).is_some_and(|p| p.state == PageState::Awake) && self.fit_site(id).is_some()
    }

    /// The page measured `points` wide (its site's width; at least `COMFORT_WIDTH`, more than the
    /// strip for a site that fills any width): it fits it. A page that wasn't fitted becomes
    /// fitted (a double-click on its edge). The site is remembered only when it came out narrower
    /// than the strip: filling this strip says nothing about a wider window (and a page that
    /// fills opens as wide as the strip anyway, so there's nothing to save it from).
    pub fn fit_page(&mut self, id: PageId, points: f32) {
        let Some(url) = self.m.spaces.iter().find_map(|s| s.page(id)).map(|p| p.url.clone()) else { return };
        let w = points.round().clamp(1.0, f32::from(u16::MAX)) as u16;
        let Some(host) = crate::shield::host_of(&url).filter(|_| url.starts_with("http")) else {
            self.set_width(id, Width::Fit(w));
            return;
        };
        let avail = self.m.size.0 - 2.0 * self.m.metrics().pad;
        if f32::from(w) < avail - 1.0 {
            self.m.settings.remember_fit(&host, w);
            self.dirty = true;
        }
        self.set_fit(id, host, w);
    }

    fn set_fit(&mut self, id: PageId, host: String, w: u16) {
        self.set_width(id, Width::Fit(w));
        self.fitted.insert(id, host);
    }

    /// A page's width, the strip easing to it (a focused page kept in view). A width that isn't
    /// fitted stops it following its sites.
    pub fn set_width(&mut self, id: PageId, width: Width) {
        if !matches!(width, Width::Fit(_)) {
            self.fitted.remove(&id);
        }
        let Some(si) = self.m.space_of(id) else { return };
        let Some(pg) = self.m.spaces[si].page_mut(id) else { return };
        if pg.width == width {
            return;
        }
        pg.width = width;
        self.dirty = true;
        self.changed = true;
        if si == self.m.current {
            if self.m.space().focus == Some(id) {
                self.reveal_focus(false);
            } else {
                let l = self.layout();
                self.scroll = self.scroll.clamp(0.0, l.max_scroll(self.m.size.0));
                self.anim.retarget(&l, self.m.space().focus, self.scroll, false);
            }
        }
    }

    /// Dragging the developer drawer's far edge: its width follows the pointer at once (no
    /// spring), and the pages after it with it.
    pub fn drag_devtools(&mut self, id: PageId, width: f32) {
        let Some(si) = self.m.space_of(id) else { return };
        let Some(p) = self.m.spaces[si].page_mut(id) else { return };
        if p.devtools == 0.0 {
            return;
        }
        p.devtools = width.clamp(crate::model::DEV_MIN, crate::model::DEV_MAX);
        self.changed = true;
        if si == self.m.current {
            let l = self.layout();
            self.scroll = self.scroll.clamp(0.0, l.max_scroll(self.m.size.0));
            self.anim.retarget(&l, self.m.space().focus, self.scroll, true);
        }
    }

    /// Dragging the side panel's far edge: its width follows the pointer at once (no
    /// spring), and the pages after it with it.
    pub fn drag_side(&mut self, id: PageId, width: f32) {
        let Some(si) = self.m.space_of(id) else { return };
        let Some(p) = self.m.spaces[si].page_mut(id) else { return };
        if p.side == 0.0 {
            return;
        }
        p.side = width.clamp(crate::model::DEV_MIN, crate::model::DEV_MAX);
        self.changed = true;
        if si == self.m.current {
            let l = self.layout();
            self.scroll = self.scroll.clamp(0.0, l.max_scroll(self.m.size.0));
            self.anim.retarget(&l, self.m.space().focus, self.scroll, true);
        }
    }

    /// Opens `url` in the mini window (a link from another app).
    /// A mini window already open stays, as a page of its space (not focused).
    pub fn open_mini(&mut self, url: &str) {
        for s in &mut self.m.spaces {
            for p in s.pages.iter_mut().filter(|p| p.float == Float::Mini) {
                p.float = Float::None;
                self.dirty = true;
            }
        }
        self.commands.push(Command::FloatNext(Float::Mini));
        self.commands.push(Command::OpenMini(url.to_string()));
        self.changed = true;
    }

    /// The next command for the browser. A `FloatNext` before it is applied now: the browser adds
    /// that command's tab while it carries it out, before asking for the next one.
    pub fn take_command(&mut self) -> Option<Command> {
        loop {
            if self.commands.is_empty() {
                return None;
            }
            match self.commands.remove(0) {
                Command::FloatNext(f) => self.pending_float = Some(f),
                c => {
                    if matches!(&c, Command::UndoClose { url, .. } if !url.is_empty()) && !self.undoing.is_empty() {
                        self.undo_next = Some(self.undoing.remove(0));
                    }
                    return Some(c);
                }
            }
        }
    }

    /// A float (Peek, the mini window) becomes a page of `space`, right of that space's focused
    /// page, and Tsubasa goes there: "Open in ‹space›" from the float's header.
    pub fn unfloat_into(&mut self, id: PageId, space: usize) {
        let space = space.min(self.m.spaces.len().saturating_sub(1));
        if self.crosses_storage(id, space) {
            self.pending_move = Some(PendingMove { id, to: space, follow: true, unfloat: true });
            self.commands.push(Command::Show(Show::ConfirmMove));
            self.changed = true;
            return;
        }
        self.do_unfloat_into(id, space);
    }

    fn do_unfloat_into(&mut self, id: PageId, space: usize) {
        let Some(from) = self.m.space_of(id) else { return };
        let space = space.min(self.m.spaces.len().saturating_sub(1));
        if from != space {
            let s = &mut self.m.spaces[from];
            let Some(i) = s.index_of(id) else { return };
            let mut p = s.pages.remove(i);
            s.normalise();
            p.folder = None;
            let t = &mut self.m.spaces[space];
            let at = t.focus.and_then(|f| t.index_of(f)).map_or(t.pages.len(), |i| i + 1);
            t.pages.insert(at, p);
            t.normalise();
        }
        if space != self.m.current {
            self.switch_space(space);
        }
        self.set_float(id, Float::None);
    }

    /// Moves a page along its strip (keys, the page menu). Its column slides to its new place.
    pub fn move_within(&mut self, id: PageId, by: i32) -> bool {
        if !self.m.move_within(id, by) {
            return false;
        }
        self.dirty = true;
        self.changed = true;
        self.reveal_focus(false);
        true
    }

    /// Puts a page before another of its space (a drop in the tab bar).
    pub fn place(&mut self, id: PageId, before: Option<PageId>) -> bool {
        if !self.m.place(id, before) {
            return false;
        }
        self.dirty = true;
        self.changed = true;
        self.reveal_focus(false);
        true
    }

    /// Moves a page to another space, right of its focused page. `follow`: Tsubasa goes with it
    /// (keys); otherwise it stays where it is (menus, a drop on a space).
    pub fn move_to_space(&mut self, id: PageId, to: usize, follow: bool) -> bool {
        if !self.m.move_page(id, to) {
            return false;
        }
        self.dirty = true;
        self.changed = true;
        if follow {
            self.switch_space(to);
            self.focus(id);
        }
        self.reveal_focus(false);
        // Into a space with other logins: it reopens there (a person's move was confirmed first).
        self.reconcile();
        true
    }

    /// A new page has its address: if a link rule names another space for it, it goes there
    /// (right of that space's focus) and Tsubasa goes with it when it was the page in front.
    /// Pages wait for a web address (a new tab page or about:blank doesn't count).
    pub fn route_new_page(&mut self, id: PageId, url: &str) {
        if !self.fresh.contains(&id) || !(url.starts_with("http://") || url.starts_with("https://")) {
            return;
        }
        self.fresh.remove(&id);
        let Some(to) = self.m.space_for_url(url) else { return };
        let Some(from) = self.m.space_of(id) else { return };
        if to == from || self.m.spaces[from].page(id).is_some_and(|p| p.float != Float::None) {
            return;
        }
        let follow = from == self.m.current && self.m.space().focus == Some(id);
        self.move_to_space(id, to, follow);
    }

    // --- Separate logins ---

    /// Whether a page, moved to `to`, would need other cookies and logins.
    fn crosses_storage(&self, id: PageId, to: usize) -> bool {
        let page = self.m.spaces.iter().find_map(|s| s.page(id));
        page.and_then(|p| p.partition).is_some_and(|have| have != self.m.partition_of(to))
    }

    /// A move the person asked for (keys, menus, a drop, ⌘T's Move to): across spaces with
    /// different logins it waits for their yes (`confirm_move`), since the page reloads.
    pub fn request_move(&mut self, id: PageId, to: usize, follow: bool) -> bool {
        if to >= self.m.spaces.len() || self.m.space_of(id) == Some(to) {
            return false;
        }
        if self.crosses_storage(id, to) {
            self.pending_move = Some(PendingMove { id, to, follow, unfloat: false });
            self.commands.push(Command::Show(Show::ConfirmMove));
            self.changed = true;
            return true;
        }
        self.move_to_space(id, to, follow)
    }

    /// The person's answer to a pending move.
    pub fn confirm_move(&mut self, yes: bool) {
        let Some(m) = self.pending_move.take() else { return };
        if !yes {
            return;
        }
        if m.unfloat {
            self.do_unfloat_into(m.id, m.to);
        } else {
            self.move_to_space(m.id, m.to, m.follow);
        }
        self.reconcile();
    }

    /// Turns a space's own logins on or off. Its pages reopen with the other storage (the view
    /// layer asks the person first). Off keeps the space's data: on again signs it back in.
    pub fn set_isolated(&mut self, space: usize, on: bool) {
        let Some(s) = self.m.spaces.get_mut(space) else { return };
        if s.isolated == on {
            return;
        }
        s.isolated = on;
        self.dirty = true;
        self.changed = true;
        self.reconcile();
    }

    /// Deletes a space (never the last one). `into`: its pages and folders go to the end of that
    /// space's strip, as they were; None: they close, each kept in the Archive. Link rules for it
    /// follow its pages, or go with it. Tsubasa shows `into` (or a neighbour) if it was in front.
    pub fn delete_space(&mut self, space: usize, into: Option<usize>) -> bool {
        let n = self.m.spaces.len();
        if n < 2 || space >= n || into.is_some_and(|t| t >= n || t == space) {
            return false;
        }
        let shift = |i: usize| if i > space { i - 1 } else { i };
        let was_current = self.m.current == space;
        let mut gone = self.m.spaces.remove(space);
        self.m.current = if was_current { into.map_or(space.min(n - 2), shift) } else { shift(self.m.current) };
        let gone_id = gone.id;
        match into.map(shift) {
            Some(t) => {
                let to_id = self.m.spaces[t].id;
                for r in &mut self.m.settings.link_rules {
                    if r.space == gone_id {
                        r.space = to_id;
                    }
                }
                let dest = &mut self.m.spaces[t];
                let first = gone.pages.iter().find(|p| !p.closing).map(|p| p.id);
                dest.folders.append(&mut gone.folders);
                dest.pages.append(&mut gone.pages);
                if dest.focus.is_none() {
                    dest.focus = first;
                }
                dest.normalise();
            }
            None => {
                self.m.settings.link_rules.retain(|r| r.space != gone_id);
                for p in &gone.pages {
                    if !p.url.is_empty() {
                        self.m.archive.push(crate::model::Archived { title: p.title.clone(), url: p.url.clone(), space: gone.name.clone(), when: wall_clock() });
                    }
                    // A page already closing has its close on the way.
                    if !p.closing {
                        self.commands.push(Command::Close(p.id));
                    }
                    self.fresh.remove(&p.id);
                    self.reopening.remove(&p.id);
                }
            }
        }
        self.pending_move = self.pending_move.take().filter(|m| m.to != space).map(|m| PendingMove { to: shift(m.to), ..m });
        self.saved_folders.retain(|(si, _)| *si != space);
        for (si, _) in &mut self.saved_folders {
            *si = shift(*si);
        }
        self.empty_opened = None;
        self.dirty = true;
        self.changed = true;
        self.scroll = 0.0;
        self.reveal_focus(true);
        // Pages moved into a space with other logins reopen there.
        self.reconcile();
        true
    }

    /// The browser says whose storage a tab has (when it's added, and after a reopen).
    pub fn tab_partition(&mut self, id: PageId, partition: u64) {
        let Some(p) = self.page_mut(id) else { return };
        p.partition = Some(partition);
        let want = self.m.space_of(id).map(|s| self.m.partition_of(s));
        if want == Some(partition) {
            self.reopening.remove(&id);
        }
        self.reconcile();
    }

    /// Every page has its space's storage: any that doesn't (moved, its space changed, brought
    /// back by the browser's own session restore) reopens with it. Pages wait until they have an
    /// address (a restored tab is put in its space when its address arrives).
    pub fn reconcile(&mut self) {
        for si in 0..self.m.spaces.len() {
            let want = self.m.partition_of(si);
            let ids: Vec<PageId> = self.m.spaces[si]
                .pages
                .iter()
                .filter(|p| !p.closing && !p.url.is_empty() && p.partition.is_some_and(|have| have != want))
                .map(|p| p.id)
                .collect();
            for id in ids {
                if self.reopening.insert(id) {
                    self.commands.push(Command::Reopen { id, partition: want });
                }
            }
        }
    }

    /// The storage for a new page the browser opens for Tsubasa (⌘T, a pinned site, the mini
    /// window): the current space's.
    pub fn partition_for_open(&self) -> u64 { self.m.partition_of(self.m.current) }

    /// The storage for a saved page coming back: its saved space's.
    pub fn partition_for_restore(&self, url: &str) -> u64 {
        self.restoring.iter().find(|s| s.url == url).map_or(0, |s| self.m.partition_of(s.space.min(self.m.spaces.len().saturating_sub(1))))
    }

    /// Goes to a page in any space (the switcher, Overview, a result).
    pub fn go(&mut self, id: PageId) {
        if let Some(si) = self.m.space_of(id) {
            self.switch_space(si);
            self.focus(id);
        }
    }

    pub fn remove_tab(&mut self, id: PageId) {
        self.dirty = true;
        self.fresh.remove(&id);
        self.fitted.remove(&id);
        self.reopening.remove(&id);
        self.agent_pages.remove(&id);
        if self.pending_move.is_some_and(|m| m.id == id) {
            self.pending_move = None;
        }
        self.closing.retain(|c| c.0 != id);
        self.closed.retain(|c| c.0 != id);
        let cur = self.m.current;
        if let Some(i) = self.m.spaces.iter().position(|s| s.page(id).is_some()) {
            self.m.current = i;
            self.m.close(id);
            self.m.current = cur;
        }
        // Asked back while it was closing.
        while let Some(i) = self.undo_wait.iter().position(|g| g.page.id == id) {
            let g = self.undo_wait.remove(i);
            self.ask_back(g);
        }
        self.reveal_focus(false);
    }

    pub fn page_mut(&mut self, id: PageId) -> Option<&mut Page> {
        self.changed = true;
        self.m.spaces.iter_mut().find_map(|s| s.page_mut(id))
    }

    /// The browser discarded a tab (asleep) or is loading it again (awake): no echo.
    pub fn browser_asleep(&mut self, id: PageId, asleep: bool) {
        let want = if asleep { PageState::Asleep } else { PageState::Awake };
        if let Some(p) = self.m.spaces.iter_mut().find_map(|s| s.page_mut(id)).filter(|p| p.state != want) {
            p.state = want;
            self.changed = true;
        }
    }

    /// The browser activated a tab (its own shortcut, a new foreground tab): follow, no echo.
    pub fn browser_activated(&mut self, id: PageId) {
        if self.m.space().focus == Some(id) {
            return;
        }
        // A page above the strip (Peek, the mini window) is active in the browser without
        // taking the strip's focus.
        if self.m.spaces.iter().any(|s| s.page(id).is_some_and(|p| p.float != Float::None)) {
            return;
        }
        let now = self.tick_clock();
        let state = self.m.space().page(id).map(|p| p.state);
        self.m.focus(id, now);
        // Going to it isn't waking it: the browser says so once it loads. (At launch it goes to the first
        // page it has back, asleep: called awake with nothing in it, that one was blank.)
        if let (Some(state), Some(p)) = (state, self.m.space_mut().page_mut(id)) {
            p.state = state;
        }
        self.reveal_focus(false);
    }

    // --- The command panel ---

    /// ⌘T, or ⌘L (`addr`): the panel opened on the focused page, its address ready to replace.
    pub fn open_panel(&mut self, addr: bool) {
        let target = if addr { self.m.space().focused().map(|p| (p.id, p.url.clone())) } else { None };
        self.panel.open(target);
        self.went = 0;
        self.clip_mini = false;
        self.changed = true;
        self.ask_suggestions();
    }

    /// ⌘L in the mini window (or Peek): the panel opened on that page, its address ready to replace.
    pub fn open_panel_on(&mut self, id: PageId) {
        let Some(url) = self.m.spaces.iter().find_map(|s| s.page(id)).map(|p| p.url.clone()) else { return };
        self.panel.open(Some((id, url)));
        self.went = 0;
        self.clip_mini = false;
        self.changed = true;
        self.ask_suggestions();
    }

    /// ⌘T from anywhere (the shortcut, over another app): links and searches chosen open in `to`
    /// (⌘↵ the other of the mini window and the browser, ⌃1–9 a space).
    pub fn open_panel_anywhere(&mut self, to: To) {
        self.panel.open_anywhere(to);
        self.went = 0;
        self.clip_mini = false;
        self.changed = true;
    }

    /// Where the panel opened from anywhere sent its choice (0 nowhere, 1 the mini window, 2 the
    /// browser); asked once.
    pub fn take_went(&mut self) -> u32 { std::mem::take(&mut self.went) }

    /// Text to open as a new page (an address or a search): the mini window's when the panel
    /// opened from anywhere sent the copied link there.
    pub fn open_text(&mut self, text: &str) {
        if std::mem::take(&mut self.clip_mini) {
            self.open_mini(text);
        } else {
            self.commands.push(Command::Open { text: text.to_string(), into: None });
        }
    }

    /// Asks the browser for suggestions for the panel as it is now (not for ⌘L's untouched address).
    pub fn ask_suggestions(&mut self) {
        let q = self.panel.query.trim().to_string();
        let history = self.panel.addr.is_none() && self.panel.scope() == panel::Scope::History;
        let bookmarks = self.panel.addr.is_none() && self.panel.scope() == panel::Scope::Bookmarks;
        if self.panel.addr.is_some_and(|a| self.m.spaces.iter().any(|s| s.page(a).is_some_and(|pg| pg.url == q))) {
            return;
        }
        if q.is_empty() && !history && !bookmarks {
            return;
        }
        self.commands.retain(|c| !matches!(c, Command::Suggest { .. } | Command::History { .. } | Command::Bookmarks(_)));
        if bookmarks {
            self.commands.push(Command::Bookmarks(q));
        } else if history {
            // The History scope lists the history itself, by day, and loads more as it scrolls.
            self.panel.history_more = false;
            self.panel.history_loading = true;
            self.commands.push(Command::History { query: q, before: 0.0 });
        } else {
            self.commands.push(Command::Suggest { query: q, history });
        }
    }

    /// Pages from the browser's history for the History scope: the first answer for `query`, or
    /// (`append`) older ones after them. `more`: there are older ones still.
    pub fn history(&mut self, query: &str, items: Vec<panel::Suggestion>, append: bool, more: bool) {
        if query != self.panel.query.trim() || self.panel.scope() != panel::Scope::History {
            return;  // typed on, or left the scope, since
        }
        if append && self.panel.suggest_for.as_deref() == Some(query) {
            let have: std::collections::HashSet<(String, String)> = self.panel.suggestions.iter().map(|s| (s.url.clone(), s.day.clone())).collect();
            self.panel.suggestions.extend(items.into_iter().filter(|s| !have.contains(&(s.url.clone(), s.day.clone()))));
        } else {
            self.panel.suggest_for = Some(query.to_string());
            self.panel.suggestions = items;
        }
        self.panel.history_more = more;
        self.panel.history_loading = false;
        self.changed = true;
    }

    /// The browser's bookmarks for the Bookmarks scope (each one's `day` is its folder).
    pub fn bookmarks(&mut self, query: &str, items: Vec<panel::Suggestion>) {
        if query != self.panel.query.trim() || self.panel.scope() != panel::Scope::Bookmarks {
            return;
        }
        self.panel.suggest_for = Some(query.to_string());
        self.panel.suggestions = items;
        self.changed = true;
    }

    /// Asks for older history when the History scope's list nears its end (from the view layer as
    /// it scrolls, and as the selection moves down). False if there's nothing to load.
    pub fn more_history(&mut self) -> bool {
        let p = &self.panel;
        if !p.open || p.addr.is_some() || p.scope() != panel::Scope::History || !p.history_more || p.history_loading {
            return false;
        }
        let q = p.query.trim().to_string();
        let Some(before) = p.suggestions_now().iter().filter(|s| !s.search && s.time > 0.0).map(|s| s.time).reduce(f64::min) else { return false };
        self.panel.history_loading = true;
        self.commands.push(Command::History { query: q, before });
        true
    }

    /// Deletes a page from the browser's history (a history row's ⌘⌫): every visit to its address.
    /// In the Bookmarks scope: its bookmark.
    pub fn delete_history(&mut self, i: usize) {
        let Some(sg) = self.panel.suggestions.get(i).filter(|s| !s.search) else { return };
        let url = sg.url.clone();
        let n_before: usize = self.panel_results().iter().map(|g| g.items.len()).sum();
        self.panel.suggestions.retain(|s| s.url != url);
        let n: usize = self.panel_results().iter().map(|g| g.items.len()).sum();
        if n < n_before && self.panel.sel >= n {
            self.panel.sel = n.saturating_sub(1);
        }
        self.commands.push(if self.panel.scope() == panel::Scope::Bookmarks { Command::RemoveBookmark(url) } else { Command::DeleteHistory(url) });
        self.changed = true;
    }

    /// The address a result would open (links, history, the Archive, pinned sites), for Peek.
    fn item_url(&self, item: &Item) -> Option<String> {
        match item {
            Item::Suggest(i) => self.panel.suggestions.get(*i).map(|s| s.url.clone()),
            Item::Archived(i) => self.m.archive.get(*i).map(|a| a.url.clone()),
            Item::Pin(i) => self.m.settings.pins.get(*i).map(|p| p.url.clone()),
            Item::Url(t) => Some(t.clone()),
            Item::SiteHint(site) => Some(site.home()),
            _ => None,
        }
    }

    /// Opens a result in Peek, above the strip (⇧↵, the preview's "Open in Peek"). False if it
    /// isn't something to open.
    pub fn peek(&mut self, item: Item) -> bool {
        let Some(url) = self.item_url(&item) else { return false };
        if let Item::Archived(i) = item {
            self.m.archive.remove(i);
            self.dirty = true;
        }
        if self.panel.anywhere.is_some() {
            self.went = 2;
        }
        self.close_panel();
        self.commands.push(Command::FloatNext(Float::Peek));
        self.commands.push(Command::Open { text: url, into: None });
        true
    }

    /// The browser's suggestions for `query`.
    pub fn suggest(&mut self, query: &str, items: Vec<panel::Suggestion>) {
        if query != self.panel.query.trim() {
            return;  // typed on since
        }
        self.panel.suggest_for = Some(query.to_string());
        self.panel.suggestions = items;
        self.changed = true;
    }

    /// Starts searching one site from the panel (Tab on its name): the field empties for the words.
    pub fn enter_site(&mut self, site: Site) {
        self.panel.site = Some(site);
        self.panel.query.clear();
        self.panel.sel = 0;
        self.panel.suggestions.clear();
        self.panel.suggest_for = None;
        self.changed = true;
    }

    /// Back from searching a site (⌫ in an empty field): the site's address back in the field.
    pub fn leave_site(&mut self) -> bool {
        let Some(site) = self.panel.site.take() else { return false };
        self.panel.query = site.host;
        self.panel.sel = 0;
        self.changed = true;
        self.ask_suggestions();
        true
    }

    pub fn close_panel(&mut self) {
        // Nobody wants suggestions for a panel that's gone.
        self.commands.retain(|c| !matches!(c, Command::Suggest { .. }));
        self.panel.close();
        self.changed = true;
    }

    pub fn panel_results(&self) -> Vec<panel::Group> { panel::results(&self.m, &self.panel) }

    pub fn set_query(&mut self, q: &str) {
        if self.panel.query != q {
            self.panel.query = q.to_string();
            self.panel.sel = 0;
            self.changed = true;
            self.ask_suggestions();
        }
    }

    /// The rest of the selected result's address, when it starts with what was typed: the field shows
    /// it after the text, and Tab or → takes it (`panel_complete`).
    pub fn panel_completion(&self) -> Option<String> {
        if !self.panel.open || self.panel.site.is_some() {
            return None;
        }
        let item = self.panel_results().into_iter().flat_map(|g| g.items).nth(self.panel.sel)?;
        let url = match &item {
            Item::Page { space, id } => self.m.spaces.get(*space)?.page(*id)?.url.clone(),
            Item::SiteHint(site) => site.host.clone(),
            Item::Suggest(i) if self.panel.suggestions.get(*i).is_some_and(|s| s.search) => return None,
            Item::Url(_) => return None,
            other => self.item_url(other)?,
        };
        panel::completion(&self.panel.query, &url)
    }

    /// Takes the completion: the field holds the whole address. False if there was none.
    pub fn panel_complete(&mut self) -> bool {
        let Some(rest) = self.panel_completion() else { return false };
        let q = format!("{}{rest}", self.panel.query);
        self.set_query(&q);
        true
    }

    /// Chooses a result. `new_page` (⌘↵): typed text opens as a new tab even from ⌘L; from
    /// anywhere, in the other of the mini window and the browser.
    pub fn choose(&mut self, item: Item, new_page: bool) {
        if let Some(to) = self.panel.anywhere {
            self.choose_anywhere(item, if new_page { to.other() } else { to });
            return;
        }
        self.choose_here(item, new_page);
    }

    /// A result of the panel opened from anywhere: a link or a search opens in `to`; a page, a
    /// command and the rest are the browser's, as from ⌘T.
    pub fn choose_anywhere(&mut self, item: Item, to: To) {
        // Still in the panel (a site to search), or nothing to open (a sum).
        if matches!(item, Item::Calc { .. }) {
            self.choose_here(item, true);
            return;
        }
        let link = matches!(item, Item::Url(_) | Item::Search(_) | Item::Suggest(_) | Item::Pin(_) | Item::Archived(_) | Item::SiteSearch { .. } | Item::SiteHint(_) | Item::Clipboard);
        if link && to == To::Mini {
            self.went = 1;
            let text = match &item {
                Item::Url(t) | Item::Search(t) | Item::SiteSearch { text: t, .. } => Some(t.clone()),
                Item::SiteHint(site) => Some(site.home()),
                _ => self.item_url(&item),
            };
            self.close_panel();
            match item {
                Item::Clipboard => {
                    self.clip_mini = true;
                    self.commands.push(Command::Show(Show::OpenClipboard));
                }
                Item::Archived(i) if i < self.m.archive.len() => {
                    let a = self.m.archive.remove(i);
                    self.dirty = true;
                    self.open_mini(&a.url);
                }
                _ => {
                    if let Some(t) = text {
                        self.open_mini(&t);
                    }
                }
            }
            return;
        }
        if let To::Space(i) = to {
            if link && i < self.m.spaces.len() {
                self.switch_space(i);
            }
        }
        self.went = 2;
        self.choose_here(item, true);
    }

    fn choose_here(&mut self, item: Item, new_page: bool) {
        // A site by its name: ↵ goes to it (⇥ searches it, in `panel_key`).
        if let Item::SiteHint(site) = item {
            let into = if new_page { None } else { self.panel.addr };
            self.close_panel();
            self.commands.push(Command::Open { text: site.home(), into });
            return;
        }
        if let Item::SiteSearch { text, .. } = item {
            let into = if new_page { None } else { self.panel.addr };
            self.close_panel();
            self.commands.push(Command::Open { text, into });
            return;
        }
        let into = if new_page { None } else { self.panel.addr };
        let from_addr = self.panel.addr.is_some();
        // ⌘L on a page above the strip (the mini window): its actions are that page's, not the strip's.
        let float_addr = self.panel.addr.filter(|id| self.m.spaces.iter().find_map(|s| s.page(*id)).is_some_and(|p| p.float != Float::None));
        self.close_panel();
        match item {
            Item::Page { space, id } => {
                if space != self.m.current {
                    self.switch_space(space);
                }
                self.focus(id);
            }
            Item::Pin(i) => {
                if let Some(pin) = self.m.settings.pins.get(i).cloned() {
                    // The site's page in this space if it's open, else a new page.
                    let bare = |u: &str| u.split("://").nth(1).unwrap_or(u).trim_start_matches("www.").trim_end_matches('/').to_string();
                    let host = bare(&pin.url);
                    let open = self.m.space().pages.iter().find(|p| !host.is_empty() && bare(&p.url).starts_with(host.as_str())).map(|p| p.id);
                    match open {
                        Some(id) => self.focus(id),
                        None => self.commands.push(Command::Open { text: pin.url.clone(), into: None }),
                    }
                }
            }
            Item::Url(t) | Item::Search(t) => self.commands.push(Command::Open { text: t, into }),
            Item::Calc { .. } => {}
            // The view layer reads it (now that the person asked) and opens it, and won't offer the
            // same copy again.
            Item::Clipboard => self.commands.push(Command::Show(Show::OpenClipboard)),
            Item::SiteHint(_) | Item::SiteSearch { .. } => unreachable!("handled above"),
            Item::Archived(i) => {
                if i < self.m.archive.len() {
                    let a = self.m.archive.remove(i);
                    self.dirty = true;
                    self.commands.push(Command::Open { text: a.url, into: None });
                }
            }
            Item::Suggest(i) => {
                if let Some(sg) = self.panel.suggestions.get(i) {
                    self.commands.push(Command::Open { text: sg.url.clone(), into });
                }
            }
            Item::Cmd(i) if COMMANDS[i].cmd == Cmd::AskAgent => {
                self.commands.push(Command::Show(Show::AskAgent(from_addr)));
            }
            Item::Cmd(i) if float_addr.is_some() => {
                let id = float_addr.unwrap_or_default();
                match COMMANDS[i].cmd {
                    Cmd::Reload => self.page_cmd(id, "reload"),
                    Cmd::Back => self.page_cmd(id, "back"),
                    Cmd::Forward => self.page_cmd(id, "fwd"),
                    Cmd::ClosePage => self.page_cmd(id, "close"),
                    _ => {}
                }
            }
            Item::Cmd(i) => {
                self.run(COMMANDS[i].cmd);
                self.reveal_focus(false);
            }
        }
    }

    /// A key while the panel is open (the text itself comes through `set_query`). True if taken.
    pub fn panel_key(&mut self, key: &Key, m: Mods) -> bool {
        if let Some(b) = keymap::panel_binding(key, m) {
            return self.preview_key(b.action, key);
        }
        // ⌘Y with the panel open: its History; ⌥⌘B: its Bookmarks.
        let to = keymap::tsubasa_binding(key, m).and_then(|b| match b.action {
            Action::Cmd(Cmd::History) => Some(panel::Scope::History),
            Action::Cmd(Cmd::Bookmarks) if !self.m.without.contains(&Cmd::Bookmarks) => Some(panel::Scope::Bookmarks),
            _ => None,
        });
        if let Some(to) = to {
            if self.panel.addr.is_none() && self.panel.scope() != to {
                self.panel.scope = Some(to);
                self.panel.sel = 0;
                self.ask_suggestions();
                self.changed = true;
            }
            return true;
        }
        let n: usize = self.panel_results().iter().map(|g| g.items.len()).sum();
        match key {
            Key::Escape => self.close_panel(),
            Key::Down if n > 0 => {
                self.panel.sel = (self.panel.sel + 1) % n;
                if self.panel.sel + 8 >= n {
                    self.more_history();
                }
            }
            Key::Up if n > 0 => self.panel.sel = (self.panel.sel + n - 1) % n,
            // Tab takes the completion (a site's row keeps Tab for searching it).
            Key::Tab if !m.shift && !matches!(self.panel_results().into_iter().flat_map(|g| g.items).nth(self.panel.sel), Some(Item::SiteHint(_))) && self.panel_complete() => {}
            Key::Tab if self.panel.site.is_none() && !m.shift && panel::site_for(&self.panel.query).is_some() => {
                if let Some(site) = panel::site_for(&self.panel.query) {
                    self.enter_site(site);
                }
            }
            Key::Tab => {
                if self.panel.addr.is_none() {
                    self.panel.next_scope(m.shift, !self.m.without.contains(&Cmd::Bookmarks));
                    self.ask_suggestions();
                }
            }
            Key::Enter => {
                let items: Vec<Item> = self.panel_results().into_iter().flat_map(|g| g.items).collect();
                let raw = self.panel.query.trim().to_string();
                match items.get(self.panel.sel).cloned() {
                    Some(it) => self.choose(it, m.cmd),
                    None if !raw.is_empty() => self.choose(Item::Search(raw), m.cmd),
                    None => {}
                }
            }
            Key::Text(t) if m.cmd => match t.parse::<usize>() {
                Ok(d) if (1..=9).contains(&d) && d <= self.m.settings.pins.len() => self.choose(Item::Pin(d - 1), false),
                _ => return false,
            },
            // From anywhere, ⌃1–9: the selection (or the text as a search) in that space.
            Key::Text(t) if m.ctrl && self.panel.anywhere.is_some() => match t.parse::<usize>() {
                Ok(d) if (1..=9).contains(&d) && d <= self.m.spaces.len() => {
                    let items: Vec<Item> = self.panel_results().into_iter().flat_map(|g| g.items).collect();
                    let raw = self.panel.query.trim().to_string();
                    match items.get(self.panel.sel).cloned() {
                        Some(it) => self.choose_anywhere(it, To::Space(d - 1)),
                        None if !raw.is_empty() => self.choose_anywhere(Item::Search(raw), To::Space(d - 1)),
                        None => {}
                    }
                }
                _ => return true,
            },
            _ => return false,
        }
        self.changed = true;
        true
    }

    /// ⌘P, ⌘S, ⌘⌫ in the panel: the preview's Pin, Sleep and Close on the selected page. ⌘⌫ on
    /// anything else is the field's (delete to the line's start); ⌘P and ⌘S are taken either way,
    /// so Chrome's Print and Save don't open over the panel.
    fn preview_key(&mut self, action: Action, key: &Key) -> bool {
        let sel = self.panel_results().into_iter().flat_map(|g| g.items).nth(self.panel.sel);
        // A page from history: ⌘⌫ deletes it from history, ⇧↵ opens it in Peek.
        match (&sel, action) {
            (Some(Item::Suggest(i)), Action::PreviewClose) if self.panel.suggestions.get(*i).is_some_and(|s| !s.search) => {
                self.delete_history(*i);
                return true;
            }
            (Some(it), Action::PreviewPeek) => {
                // Not something Peek can show (an open page, a command): as ↵.
                let it = it.clone();
                if !self.peek(it.clone()) {
                    self.choose(it, false);
                }
                return true;
            }
            _ => {}
        }
        let Some(Item::Page { space, id }) = sel else { return !matches!(key, Key::Backspace | Key::Enter) };
        let Some(pg) = self.m.spaces.get(space).and_then(|s| s.page(id)) else { return true };
        let asleep = pg.state == PageState::Asleep;
        let focused = space == self.m.current && self.m.space().focus == Some(id);
        match action {
            Action::PreviewPin => {
                self.m.toggle_pin(id);
                self.dirty = true;
                self.reveal_focus(false);
            }
            // As the preview: no Sleep on the focused page or one asleep already.
            Action::PreviewSleep if !asleep && !focused => self.sleep(id),
            Action::PreviewClose => self.page_cmd(id, "close"),
            Action::PreviewMove => self.commands.push(Command::Show(Show::MoveMenu)),
            _ => return true,
        }
        self.changed = true;
        true
    }

    /// Tsubasa's keys while the panel is closed (`keymap::KEYMAP`, owner Tsubasa). True if taken; the
    /// rest go on to the page and Chrome's menus.
    pub fn key(&mut self, key: &Key, m: Mods) -> bool {
        if self.panel.open {
            // ⇧⌘T there too: closing a space's last page opens the panel.
            if keymap::tsubasa_binding(key, m).is_some_and(|b| b.action == Action::Cmd(Cmd::ReopenPage)) {
                self.undo_close();
                return true;
            }
            return self.panel_key(key, m);
        }
        let Some(b) = keymap::tsubasa_binding(key, m) else { return false };
        let now = self.tick_clock();
        match b.action {
            Action::Address => self.open_panel(true),
            // Before the first page is the space's board, and after it the page it was left for.
            Action::PreviousPage if !self.at_board() && self.layout().home > 0.0 && self.m.space().pages.iter().find(|p| p.float == Float::None).map(|p| p.id) == self.m.space().focus => {
                self.show_board();
                return true;
            }
            Action::PreviousPage if self.at_board() => return true,
            Action::NextPage if self.at_board() => {}
            Action::PreviousPage | Action::NextPage => {
                self.m.step_focus(if b.action == Action::NextPage { 1 } else { -1 }, now);
                self.activate_focus();
            }
            Action::Switcher(step) => {
                self.commands.push(Command::Show(Show::Switcher(step)));
                return true;
            }
            Action::Space(i) => {
                if i >= self.m.spaces.len() {
                    return false;
                }
                self.switch_space(i);
            }
            Action::Find(step) => {
                if self.m.space().focus.is_none() {
                    return false;
                }
                self.commands.push(Command::Show(Show::Find(step)));
                return true;
            }
            Action::MovePage(by) => {
                let Some(id) = self.m.space().focus else { return false };
                self.move_within(id, by);
                return true;
            }
            Action::MoveToSpace(by) => {
                let Some(id) = self.m.space().focus else { return false };
                let to = self.m.current as i32 + by;
                if to >= 0 {
                    self.request_move(id, to as usize, true);
                }
                return true;
            }
            Action::Cmd(Cmd::NewPage) => self.open_panel(false),
            Action::Cmd(Cmd::ClosePage) => match self.m.space().focus {
                Some(id) => self.begin_close(id),
                None => return false,
            },
            Action::Cmd(c) => return self.run(c),
            Action::PreviewPin | Action::PreviewSleep | Action::PreviewClose | Action::PreviewPeek | Action::PreviewMove => return false,
        }
        self.reveal_focus(false);
        true
    }

    /// A command, from a key or the panel. False if it did nothing.
    pub fn run(&mut self, c: Cmd) -> bool {
        if self.m.without.contains(&c) {
            return false;
        }
        let focus = self.m.space().focus;
        match c {
            Cmd::NewPage => self.commands.push(Command::Open { text: String::new(), into: None }),
            Cmd::ClosePage => focus.into_iter().for_each(|id| self.begin_close(id)),
            Cmd::ReopenPage => self.undo_close(),
            Cmd::SleepPage => focus.into_iter().for_each(|id| self.sleep(id)),
            Cmd::Wider => {
                self.m.resize_focused(1);
                self.dirty = true;
            }
            Cmd::Narrower => {
                self.m.resize_focused(-1);
                self.dirty = true;
            }
            Cmd::CollapseFolder => match self.m.space().focused().and_then(|p| p.folder) {
                Some(f) => self.toggle_folder(f),
                None => return false,
            },
            Cmd::Back => focus.into_iter().for_each(|id| self.page_cmd(id, "back")),
            Cmd::Forward => focus.into_iter().for_each(|id| self.page_cmd(id, "fwd")),
            Cmd::Reload => focus.into_iter().for_each(|id| self.page_cmd(id, "reload")),
            Cmd::NextSpace => self.switch_space((self.m.current + 1).min(self.m.spaces.len() - 1)),
            Cmd::PreviousSpace => self.switch_space(self.m.current.saturating_sub(1)),
            Cmd::PinPage => match focus {
                Some(id) => {
                    self.m.toggle_pin(id);
                    self.dirty = true;
                }
                None => return false,
            },
            Cmd::MiniWindow => {
                self.commands.push(Command::FloatNext(Float::Mini));
                self.commands.push(Command::OpenMini(String::new()));
            }
            Cmd::NewSpace => {
                let n = self.m.spaces.len() + 1;
                let i = self.m.new_space(&format!("Space {n}"));
                self.switch_space(i);
                self.dirty = true;
                // Its theme popover comes up to name it: ⌘T waits for that to close.
                self.hold_panel = true;
                self.commands.push(Command::Show(Show::NewSpace));
            }
            // The view layer's.
            Cmd::Spaces => self.commands.push(Command::Show(Show::Spaces)),
            Cmd::Memory => self.commands.push(Command::Show(Show::Memory)),
            Cmd::Overview => self.commands.push(Command::Show(Show::Overview)),
            Cmd::Downloads => self.commands.push(Command::Show(Show::Downloads)),
            Cmd::Extensions => self.commands.push(Command::Show(Show::Extensions)),
            Cmd::Settings => self.commands.push(Command::Show(Show::Settings)),
            Cmd::FillPassword => self.commands.push(Command::Show(Show::FillPassword)),
            Cmd::Passwords => self.commands.push(Command::Show(Show::PasswordsApp)),
            Cmd::CopyCleanLink => self.commands.push(Command::Show(Show::CopyLink)),
            Cmd::AskAgent => self.commands.push(Command::Show(Show::AskAgent(false))),
            Cmd::AgentChats | Cmd::PageWatches => self.commands.push(Command::Show(Show::AgentChats)),
            Cmd::Clear => self.clear_space(),
            Cmd::PictureInPicture => match focus {
                Some(_) => self.commands.push(Command::Show(Show::PictureInPicture)),
                None => return false,
            },
            Cmd::MoveTo => match focus {
                Some(_) => self.commands.push(Command::Show(Show::MovePage)),
                None => return false,
            },
            Cmd::RecentPages => self.commands.push(Command::Show(Show::Switcher(1))),
            Cmd::Board => {
                if !self.show_board() {
                    self.commands.push(Command::Show(Show::NoBoard));
                }
                return true;
            }
            Cmd::Rewind => self.commands.push(Command::Show(Show::Rewind)),
            Cmd::Tour => self.commands.push(Command::Show(Show::Tour)),
            Cmd::PrivateWindow => self.commands.push(Command::Show(Show::PrivateWindow)),
            Cmd::Bookmark | Cmd::Reader | Cmd::Print | Cmd::NextChange | Cmd::CutOut | Cmd::PageFiles => {
                if focus.is_none() {
                    return false;
                }
                self.commands.push(Command::Show(match c {
                    Cmd::Bookmark => Show::Bookmark,
                    Cmd::Reader => Show::Reader,
                    Cmd::NextChange => Show::NextChange,
                    Cmd::CutOut => Show::CutOut,
                    Cmd::PageFiles => Show::PageFiles,
                    _ => Show::Print,
                }));
            }
            Cmd::Archive | Cmd::History | Cmd::Bookmarks => {
                self.open_panel(false);
                self.panel.scope = Some(if c == Cmd::Bookmarks { panel::Scope::Bookmarks } else { panel::Scope::History });
                self.ask_suggestions();
                return true;
            }
        }
        self.reveal_focus(false);
        true
    }

    fn activate_focus(&mut self) {
        if let Some(id) = self.m.space().focus {
            self.commands.push(Command::Activate(id));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_a_browser_cannot_do_are_not_offered() {
        let mut r = Tsubasa::new(crate::sample::model((1440.0, 900.0)));
        r.m.without = vec![Cmd::Rewind, Cmd::Bookmarks];
        r.open_panel(false);
        r.set_query("rewind");
        let listed = |r: &Tsubasa, c: Cmd| r.panel_results().iter().flat_map(|g| g.items.clone()).any(|i| matches!(i, Item::Cmd(i) if COMMANDS[i].cmd == c));
        assert!(!listed(&r, Cmd::Rewind));
        r.m.without.clear();
        assert!(listed(&r, Cmd::Rewind));
        r.m.without = vec![Cmd::Rewind, Cmd::Bookmarks];
        r.close_panel();
        r.commands.clear();
        assert!(!r.key(&Key::Text("y".into()), Mods { cmd: true, alt: true, ..Mods::default() }));
        assert!(r.commands.is_empty());
        // Tab goes round the scopes there are.
        r.open_panel(false);
        for want in [panel::Scope::Pages, panel::Scope::Commands, panel::Scope::History, panel::Scope::All] {
            r.key(&Key::Tab, Mods::default());
            assert_eq!(r.panel.scope(), want);
        }
    }

    #[test]
    fn a_board_is_before_the_first_page_and_only_gone_to() {
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        for id in 1..=3 {
            r.add_tab(blank_page(id), true, id == 1);
        }
        r.m.focus(1, 0.0);
        r.reveal_focus(true);
        let x = |r: &Tsubasa, id| r.anim.current(&r.layout()).col(id).unwrap().rect.x - r.anim.scroll_x();
        let before = (x(&r, 1), x(&r, 2));
        let space = r.m.space().id;
        r.set_board(space, true);
        assert_eq!((x(&r, 1), x(&r, 2)), before, "making it moves nothing");
        assert!(!r.at_board());
        // Left of the first page is the board, and right of it the page again.
        let left = |r: &mut Tsubasa| r.key(&Key::Left, Mods { cmd: true, alt: true, ..Default::default() });
        let right = |r: &mut Tsubasa| r.key(&Key::Right, Mods { cmd: true, alt: true, ..Default::default() });
        assert!(left(&mut r));
        assert_eq!(r.scroll, 0.0);
        for _ in 0..400 {
            r.tick(1.0 / 60.0);
        }
        assert!(r.at_board() && r.m.space().focus == Some(1));
        assert!(right(&mut r));
        for _ in 0..400 {
            r.tick(1.0 / 60.0);
        }
        assert!(!r.at_board() && r.m.space().focus == Some(1));
        assert!((x(&r, 1) - before.0).abs() < 1.0);
        // By hand: it settles on one or the other.
        let home = r.layout().home;
        r.wheel(-home * 0.3);
        r.settle();
        assert_eq!(r.scroll, home);
        r.anim.scroll_by_hand(home);
        r.wheel(-home * 0.7);
        r.settle();
        assert_eq!(r.scroll, 0.0);
        // Another page, and back in the space: at its pages.
        r.m.focus(2, 0.0);
        r.reveal_focus(true);
        assert!(!r.at_board());
        r.set_board(space, false);
        assert!(r.layout().board.is_none() && (x(&r, 2) - before.1).abs() < 1.0);
    }

    #[test]
    fn a_board_fills_a_space_without_pages() {
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        let space = r.m.space().id;
        r.set_board(space, true);
        assert!(r.at_board() && r.layout().home == 0.0);
        r.add_tab(blank_page(1), true, true);
        r.m.focus(1, 0.0);
        r.reveal_focus(true);
        assert!(!r.at_board());
    }

    #[test]
    fn switching_space_activates_its_focused_page() {
        let mut r = tsubasa_with_tabs(2);
        let other = r.m.new_space("Other");
        r.m.current = other;
        r.m.space_mut().pages.push(blank_page(50));
        r.m.space_mut().focus = Some(50);
        r.m.current = 0;
        r.commands.clear();
        r.switch_space(other);
        assert!(r.commands.contains(&Command::Activate(50)));
    }

    fn tsubasa_with_tabs(n: u64) -> Tsubasa {
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        for id in 1..=n {
            r.add_tab(blank_page(id), true, id == 1);
        }
        r
    }

    #[test]
    fn a_page_the_browser_goes_to_wakes_when_it_loads() {
        let mut r = tsubasa_with_tabs(2);
        r.browser_asleep(2, true);
        r.commands.clear();
        r.browser_activated(2);
        assert_eq!(r.m.space().focus, Some(2));
        assert_eq!(r.m.space().page(2).unwrap().state, PageState::Asleep);
        r.browser_asleep(2, false);
        assert_eq!(r.m.space().page(2).unwrap().state, PageState::Awake);
        assert!(r.commands.is_empty());
        // Clicking its cover, while it's in front already, does wake it.
        r.browser_asleep(2, true);
        r.focus(2);
        assert_eq!(r.commands, vec![Command::Activate(2)]);
    }

    #[test]
    fn an_asleep_page_wakes_when_focused_even_if_focused_already() {
        let mut r = tsubasa_with_tabs(2);
        r.sleep(1);
        assert_eq!(r.commands.last(), Some(&Command::Sleep(1)));
        assert_eq!(r.m.space().page(1).unwrap().state, PageState::Asleep);
        r.commands.clear();
        r.focus(1);
        assert_eq!(r.commands, vec![Command::Activate(1)]);
        assert_eq!(r.m.space().page(1).unwrap().state, PageState::Awake);
        // Awake and focused: no echo.
        r.commands.clear();
        r.focus(1);
        assert!(r.commands.is_empty());
        // The browser's own discard and reload follow without commands.
        r.browser_asleep(2, true);
        assert_eq!(r.m.space().page(2).unwrap().state, PageState::Asleep);
        r.browser_asleep(2, false);
        assert_eq!(r.m.space().page(2).unwrap().state, PageState::Awake);
        assert!(r.commands.is_empty());
    }

    #[test]
    fn tab_on_a_sites_name_searches_that_site() {
        let mut r = tsubasa_with_tabs(1);
        r.open_panel(false);
        r.set_query("youtube");
        let rows: Vec<Item> = r.panel_results().into_iter().flat_map(|g| g.items).collect();
        assert!(rows.iter().any(|i| matches!(i, Item::SiteHint(s) if s.name == "YouTube")));
        assert!(r.key(&Key::Tab, Mods::default()));
        assert_eq!(r.panel.site.as_ref().map(|s| s.name.as_str()), Some("YouTube"));
        assert!(r.panel.query.is_empty());
        r.set_query("lofi beats");
        r.commands.clear();
        assert!(r.key(&Key::Enter, Mods::default()));
        assert_eq!(r.commands, vec![Command::Open { text: "https://www.youtube.com/results?search_query=lofi+beats".into(), into: None }]);
        assert!(!r.panel.open);
        // Any address: a site: search; ⌫ in the empty field gives the address back.
        r.open_panel(false);
        r.set_query("example.org");
        assert!(r.key(&Key::Tab, Mods::default()));
        assert!(r.leave_site());
        assert_eq!(r.panel.query, "example.org");
        assert!(r.panel.site.is_none());
        // Plain words: Tab still changes the scope.
        r.set_query("hello there");
        assert!(r.key(&Key::Tab, Mods::default()));
        assert!(r.panel.site.is_none());
    }

    #[test]
    fn tab_completes_the_selected_address() {
        let mut r = tsubasa_with_tabs(1);
        r.open_panel(false);
        r.set_query("tsub");
        r.suggest("tsub", vec![panel::Suggestion::page("What's New", "https://tsubasa.download/changelog")]);
        assert_eq!(r.panel_completion().as_deref(), Some("asa.download/changelog"));
        assert!(r.key(&Key::Tab, Mods::default()));
        assert_eq!(r.panel.query, "tsubasa.download/changelog");
        // Nothing more to add: Tab is the scope's again.
        assert_eq!(r.panel_completion(), None);
        assert!(r.key(&Key::Tab, Mods::default()));
        assert_eq!(r.panel.query, "tsubasa.download/changelog");
    }

    #[test]
    fn a_folder_takes_one_of_the_folder_colours() {
        let mut r = tsubasa_with_tabs(2);
        let fid = r.m.new_folder(1, "F").unwrap();
        let hue = r.m.space().folder(fid).unwrap().hue;
        assert!(crate::theme::folder_colour_index(hue).is_some());
        let teal = crate::theme::FOLDER_COLOURS[4].1;
        assert!(r.m.set_folder_hue(fid, teal));
        assert!(!r.m.set_folder_hue(fid, teal));
        assert_eq!(crate::theme::folder_colour_index(r.m.space().folder(fid).unwrap().hue), Some(4));
        // An older folder's own hue is none of them; 360° is red's 0°-side neighbour, not a new one.
        assert_eq!(crate::theme::folder_colour_index(67.0), None);
        assert_eq!(crate::theme::folder_colour_index(355.2), Some(0));
    }

    #[test]
    fn closing_a_folder_moves_focus_out_and_stepping_opens_it() {
        let mut r = tsubasa_with_tabs(4);
        let fid = r.m.new_folder(2, "F").unwrap();
        r.m.spaces[0].page_mut(3).unwrap().folder = Some(fid);
        r.m.space_mut().normalise();
        let order: Vec<PageId> = r.m.space().pages.iter().map(|p| p.id).collect();
        let first = order.iter().position(|id| r.m.space().page(*id).unwrap().folder == Some(fid)).unwrap();
        let before = order[first - 1];
        let after = order[order.iter().rposition(|id| r.m.space().page(*id).unwrap().folder == Some(fid)).unwrap() + 1];
        r.focus(2);
        r.commands.clear();
        // Closed: the page before it is in front, and the folder's column in view.
        r.toggle_folder(fid);
        assert!(r.m.space().folder(fid).unwrap().collapsed);
        assert_eq!(r.m.space().focus, Some(before));
        assert_eq!(r.commands, vec![Command::Activate(before)]);
        // Opened again: its first page.
        r.commands.clear();
        r.toggle_folder(fid);
        assert_eq!(r.m.space().focus, Some(order[first]));
        assert_eq!(r.commands, vec![Command::Activate(order[first])]);
        r.toggle_folder(fid);
        r.focus(after);
        // Opened and closed again from a page outside it: the focus stays put.
        r.toggle_folder(fid);
        r.focus(after);
        r.commands.clear();
        r.toggle_folder(fid);
        assert!(r.m.space().folder(fid).unwrap().collapsed);
        assert_eq!(r.m.space().focus, Some(after));
        assert!(r.commands.is_empty());
        // Stepping back from the page after it stops on the folder and opens it.
        r.m.step_focus(-1, 0.0);
        let f = r.m.space().focus.unwrap();
        assert_eq!(r.m.space().page(f).unwrap().folder, Some(fid));
        assert!(!r.m.space().folder(fid).unwrap().collapsed);
    }

    #[test]
    fn a_page_an_agents_page_opened_follows_it_into_its_space() {
        let mut r = tsubasa_with_tabs(2);
        let agents = r.agent_space();
        r.pending_space = Some(agents);
        r.add_tab(blank_page(50), false, false);
        r.focus(2);
        // A link on the agent's page opens a tab: the browser adds it in the space in front…
        r.add_tab(blank_page(51), false, true);
        assert_eq!(r.m.space().focus, Some(51));
        // …and it follows its opener, a real page there; the person's focus is as it was.
        assert!(r.follow_opener(51, 50));
        assert_eq!(r.m.space().focus, Some(2));
        assert!(r.m.space().page(51).is_none());
        let s = &r.m.spaces[agents];
        assert_eq!(s.pages.iter().map(|p| p.id).collect::<Vec<_>>(), vec![50, 51]);
        assert_eq!(s.page(51).unwrap().float, Float::None);
        // Same space: nothing to do.
        assert!(!r.follow_opener(2, 1));
    }

    #[test]
    fn a_renamed_page_shows_its_name_and_keeps_it() {
        let mut r = tsubasa_with_tabs(1);
        let id = r.m.space().pages[0].id;
        r.m.space_mut().page_mut(id).unwrap().title = "Inbox (3)".into();
        r.m.space_mut().page_mut(id).unwrap().name = "Work mail".into();
        assert_eq!(r.m.space().page(id).unwrap().shown_title(), "Work mail");
        r.m.space_mut().page_mut(id).unwrap().name.clear();
        assert_eq!(r.m.space().page(id).unwrap().shown_title(), "Inbox (3)");
    }

    #[test]
    fn only_pages_nothing_is_lost_in_may_sleep_by_themselves() {
        let mut r = tsubasa_with_tabs(8);
        r.focus(1);
        for id in 2..=7 {
            let p = r.m.space_mut().page_mut(id).unwrap();
            match id {
                2 => p.pinned = true,
                3 => p.audio = Audio::Playing,
                4 => p.devtools = 400.0,
                5 => p.loading = Some(0.5),
                6 => p.state = PageState::Asleep,
                _ => p.float = Float::Mini,
            }
        }
        r.m.space_mut().page_mut(8).unwrap().loading = None;
        assert_eq!(r.m.may_sleep(), vec![8]);
        // The agents' pages are theirs to put to sleep.
        r.m.space_mut().name = AGENT_SPACE.into();
        assert!(r.m.may_sleep().is_empty());
    }

    #[test]
    fn sleeping_a_space_sleeps_all_but_the_page_in_front() {
        let mut r = tsubasa_with_tabs(3);
        r.focus(2);
        r.commands.clear();
        assert_eq!(r.sleep_space(0), 2);
        assert_eq!(r.commands, vec![Command::Sleep(1), Command::Sleep(3)]);
        assert_eq!(r.m.space().page(2).unwrap().state, PageState::Awake);
        // Again: nothing left to sleep.
        r.commands.clear();
        assert_eq!(r.sleep_space(0), 0);
        assert!(r.commands.is_empty());
        assert_eq!(r.sleep_space(7), 0);
    }

    /// Closes and lets the browser do it.
    fn close_all_the_way(r: &mut Tsubasa, ids: &[PageId]) {
        for id in ids {
            r.begin_close(*id);
        }
        for _ in 0..30 {
            r.tick(1.0 / 60.0);
        }
        for id in ids {
            assert!(r.commands.contains(&Command::Close(*id)));
            r.remove_tab(*id);
        }
        r.commands.clear();
    }

    /// Plays the browser for each page asked back; their ids from `next` on.
    fn bring_back(r: &mut Tsubasa, mut next: PageId) -> Vec<(String, bool)> {
        let mut asked = Vec::new();
        while let Some(c) = r.take_command() {
            if let Command::UndoClose { url, front, .. } = c {
                r.add_tab(blank_page(next), false, front);
                assert!(!r.undo_done(), "the tab was taken for it");
                next += 1;
                asked.push((url, front));
            }
        }
        asked
    }

    fn with_addresses(n: u64) -> Tsubasa {
        let mut r = tsubasa_with_tabs(n);
        for id in 1..=n {
            r.page_mut(id).unwrap().url = format!("https://site{id}.test/");
        }
        r
    }

    fn ids(r: &Tsubasa) -> Vec<PageId> { r.m.space().pages.iter().map(|p| p.id).collect() }

    #[test]
    fn a_closed_page_comes_back_where_it_was() {
        let mut r = with_addresses(5);
        r.page_mut(3).unwrap().width = Width::Full;
        r.page_mut(3).unwrap().name = "Mine".into();
        r.focus(3);
        close_all_the_way(&mut r, &[3]);
        assert_eq!(r.take_closed_note(), (1, false));
        assert_eq!(r.take_closed_note(), (0, false));
        r.focus(5);
        r.undo_close();
        assert_eq!(bring_back(&mut r, 30), [("https://site3.test/".to_string(), true)]);
        assert_eq!(ids(&r), [1, 2, 30, 4, 5]);
        let p = r.m.space().page(30).unwrap();
        assert_eq!((p.width, p.name.as_str()), (Width::Full, "Mine"));
        assert_eq!(r.m.space().focus, Some(30));
        // Nothing left of the person's: the browser's own last one, an ordinary new page.
        r.undo_close();
        assert_eq!(r.take_command(), Some(Command::UndoClose { url: String::new(), partition: 0, front: true }));
        assert!(!r.undo_done());
    }

    #[test]
    fn closed_one_after_another_they_come_back_last_first() {
        let mut r = with_addresses(4);
        close_all_the_way(&mut r, &[2]);
        close_all_the_way(&mut r, &[3]);
        close_all_the_way(&mut r, &[1]);
        for (n, want) in [(10, vec![10, 4]), (11, vec![10, 11, 4]), (12, vec![10, 12, 11, 4])] {
            r.undo_close();
            bring_back(&mut r, n);
            assert_eq!(ids(&r), want);
        }
    }

    #[test]
    fn pages_closed_together_come_back_together() {
        let mut r = with_addresses(5);
        r.focus(3);
        close_all_the_way(&mut r, &[2, 3, 4]);
        assert_eq!(r.take_closed_note().0, 3);
        r.undo_close();
        let asked = bring_back(&mut r, 20);
        assert_eq!(asked.iter().filter(|a| a.1).count(), 1, "one in front");
        assert_eq!(ids(&r), [1, 20, 21, 22, 5]);
    }

    #[test]
    fn undone_while_it_closes_it_just_opens_again() {
        let mut r = with_addresses(3);
        r.focus(2);
        r.begin_close(2);
        r.tick(1.0 / 60.0);
        r.undo_close();
        for _ in 0..60 {
            r.tick(1.0 / 60.0);
        }
        assert!(!r.commands.iter().any(|c| matches!(c, Command::Close(_) | Command::UndoClose { .. })));
        assert!(!r.m.space().page(2).unwrap().closing);
        assert_eq!((ids(&r), r.m.space().focus), (vec![1, 2, 3], Some(2)));
        // Later than that, but before the browser has closed it: once it has.
        r.begin_close(2);
        for _ in 0..25 {
            r.tick(1.0 / 60.0);
        }
        r.undo_close();
        assert!(!r.commands.iter().any(|c| matches!(c, Command::UndoClose { .. })));
        r.remove_tab(2);
        bring_back(&mut r, 9);
        assert_eq!(ids(&r), [1, 9, 3]);
    }

    #[test]
    fn a_pin_and_a_folder_come_back_as_they_were() {
        let mut r = with_addresses(4);
        r.m.toggle_pin(1);
        let f = r.m.new_folder(3, "Work").unwrap();
        close_all_the_way(&mut r, &[1]);
        assert!(r.take_closed_note().1, "it was pinned");
        close_all_the_way(&mut r, &[3]);
        assert!(r.m.space().folder(f).is_none(), "its only page went");
        r.undo_close();
        bring_back(&mut r, 13);
        assert_eq!(r.m.space().page(13).unwrap().folder, Some(f));
        assert!(r.m.space().folder(f).is_some());
        r.undo_close();
        bring_back(&mut r, 11);
        assert!(r.m.space().page(11).unwrap().pinned);
        assert_eq!(ids(&r)[0], 11);
    }

    #[test]
    fn a_last_page_closed_comes_back_over_the_panel() {
        let mut r = with_addresses(1);
        r.wall = true;
        close_all_the_way(&mut r, &[1]);
        r.tick(1.0 / 60.0);
        assert!(r.panel.open);
        assert!(r.key(&Key::Text("t".into()), Mods { cmd: true, shift: true, ..Mods::default() }));
        assert!(!r.panel.open);
        bring_back(&mut r, 7);
        r.tick(1.0 / 60.0);
        assert_eq!((ids(&r), r.panel.open), (vec![7], false));
    }

    #[test]
    fn closing_an_asleep_last_page_leaves_nothing() {
        let mut r = tsubasa_with_tabs(1);
        r.wall = true;
        r.sleep(1);
        r.begin_close(1);
        for _ in 0..30 {
            r.tick(1.0 / 60.0);
        }
        assert!(r.commands.contains(&Command::Close(1)));
        r.remove_tab(1);
        assert!(r.m.space().pages.is_empty());
        assert_eq!(r.m.space().focus, None);
        // The empty space opens ⌘T, once: Esc leaves it closed.
        r.tick(1.0 / 60.0);
        assert!(r.panel.open);
        r.close_panel();
        r.tick(1.0 / 60.0);
        assert!(!r.panel.open);
    }

    #[test]
    fn a_link_opening_in_peek_leaves_the_strip_where_it_was() {
        let mut r = tsubasa_with_tabs(6);
        r.focus(3);
        r.reveal_focus(true);
        let (scroll, focus) = (r.scroll, r.m.space().focus);
        // The browser adds the link's tab next to its opener (the strip scrolls to it), then floats it.
        r.add_tab(blank_page(9), false, true);
        r.set_float(9, Float::Peek);
        assert_eq!(r.m.space().focus, focus);
        assert_eq!(r.scroll, scroll);
        assert!(!r.fresh.contains(&9));
    }

    #[test]
    fn a_close_the_page_holds_brings_it_back() {
        // A page asking "Leave page?" before it closes: the browser keeps the tab, so after a
        // second it comes back where it was (Peek here, the strip below), dialog and all.
        let mut r = tsubasa_with_tabs(3);
        r.reveal_focus(true);
        r.set_float(3, Float::Peek);
        r.page_cmd(3, "close");
        assert!(r.m.space().page(3).unwrap().closing);
        for _ in 0..30 {
            r.tick(1.0 / 60.0);
        }
        assert!(r.commands.contains(&Command::Close(3)));
        assert!(r.m.space().page(3).unwrap().closing, "asked, not yet held");
        for _ in 0..70 {
            r.tick(1.0 / 60.0);
        }
        let p = r.m.space().page(3).unwrap();
        assert!(!p.closing);
        assert_eq!(p.float, Float::Peek);
        // Nothing left to wait for: frames stop.
        assert!(r.closed.is_empty());

        r.focus(2);
        r.page_cmd(1, "close");
        for _ in 0..100 {
            r.tick(1.0 / 60.0);
        }
        assert!(!r.m.space().page(1).unwrap().closing);
        assert_eq!(r.m.space().focus, Some(1), "the page that asks is the one in front");
        // Leave: the browser closes it this time.
        r.page_cmd(1, "close");
        for _ in 0..30 {
            r.tick(1.0 / 60.0);
        }
        r.remove_tab(1);
        assert!(r.m.space().page(1).is_none());
        assert_eq!(r.closing_width(1), None);
    }

    #[test]
    fn closing_animates_then_asks_the_browser() {
        let mut r = tsubasa_with_tabs(3);
        r.reveal_focus(true);
        r.commands.clear();
        assert!(r.key(&Key::Text("w".into()), Mods { cmd: true, ..Mods::default() }));
        // Focus moved to the neighbour at once, and the browser was told.
        assert_eq!(r.m.space().focus, Some(2));
        assert_eq!(r.commands, vec![Command::Activate(2)]);
        r.commands.clear();
        for _ in 0..30 {
            r.tick(1.0 / 60.0);
        }
        assert_eq!(r.commands, vec![Command::Close(1)]);
        // Until the browser removes it, the page keeps its starting width (the view fades and
        // shrinks it against that, to the end).
        let w = r.closing_width(1).expect("still known while the browser closes the tab");
        assert!(w > 100.0);
        r.remove_tab(1);
        assert_eq!(r.closing_width(1), None);
        assert_eq!(r.m.space().pages.len(), 2);
    }

    #[test]
    fn the_panel_opens_types_and_opens_text_in_the_browser() {
        let mut r = tsubasa_with_tabs(2);
        r.commands.clear();
        assert!(r.key(&Key::Text("t".into()), Mods { cmd: true, ..Mods::default() }));
        assert!(r.panel.open);
        r.set_query("example.com");
        assert!(r.key(&Key::Enter, Mods::default()));
        assert!(!r.panel.open);
        assert_eq!(r.commands, vec![Command::Open { text: "example.com".into(), into: None }]);
    }

    #[test]
    fn a_float_opens_as_a_page_in_the_space_asked_for() {
        let mut r = tsubasa_with_tabs(2);
        let second = r.m.new_space("Second");
        r.set_float(2, Float::Mini);
        // Opened in the space shown now: right of its focused page, focused, out of the float.
        r.unfloat_into(2, 0);
        assert_eq!(r.m.space().focus, Some(2));
        assert_eq!(r.m.space().page(2).unwrap().float, Float::None);
        // Into another space: it moves there and Tsubasa goes with it.
        r.set_float(2, Float::Mini);
        r.unfloat_into(2, second);
        assert_eq!(r.m.current, second);
        assert_eq!(r.m.space_of(2), Some(second));
        assert_eq!(r.m.space().focus, Some(2));
    }

    #[test]
    fn a_link_from_another_app_opens_in_the_mini_window_and_the_old_one_stays_as_a_page() {
        let mut r = tsubasa_with_tabs(2);
        r.set_float(2, Float::Mini);
        r.commands.clear();
        r.open_mini("https://example.com/");
        assert_eq!(r.commands, vec![Command::FloatNext(Float::Mini), Command::OpenMini("https://example.com/".into())]);
        assert_eq!(r.m.space().page(2).unwrap().float, Float::None);
        assert_eq!(r.take_command(), Some(Command::OpenMini("https://example.com/".into())));
        r.add_tab(blank_page(3), false, true);
        assert_eq!(r.m.space().page(3).unwrap().float, Float::Mini);
    }

    #[test]
    fn closing_the_mini_window_from_another_space_closes_its_page() {
        let mut r = tsubasa_with_tabs(2);
        r.open_mini("https://link.example/");
        while r.take_command().is_some() {}
        r.add_tab(blank_page(3), false, true);
        assert_eq!(r.m.space().page(3).unwrap().float, Float::Mini);
        let second = r.m.new_space("Second");
        r.switch_space(second);
        r.page_cmd(3, "close");
        assert!(r.commands.contains(&Command::Close(3)));
        // A page of another space that isn't floating isn't closed from here.
        r.commands.clear();
        r.page_cmd(1, "close");
        assert!(!r.commands.contains(&Command::Close(1)));
    }

    #[test]
    fn a_link_that_launches_tsubasa_floats_its_own_tab_not_a_saved_page_coming_back() {
        // At launch the saved pages are queued to come back before the link arrives.
        let mut r = tsubasa_with_tabs(1);
        r.commands = vec![Command::Restore("https://saved.example/a".into()), Command::Restore("https://saved.example/b".into())];
        r.open_mini("https://link.example/");
        // The browser carries out each command (adding its tab) before taking the next.
        let mut next = 10;
        while let Some(c) = r.take_command() {
            if matches!(c, Command::Restore(_) | Command::OpenMini(_)) {
                r.add_tab(blank_page(next), false, false);
                next += 1;
            }
        }
        assert_eq!(r.m.space().page(10).unwrap().float, Float::None);
        assert_eq!(r.m.space().page(11).unwrap().float, Float::None);
        assert_eq!(r.m.space().page(12).unwrap().float, Float::Mini);
        assert_eq!(r.pending_float, None);
    }

    #[test]
    fn cmd_l_offers_move_to_for_its_page() {
        let mut r = tsubasa_with_tabs(2);
        r.open_panel(true);
        let items: Vec<Item> = r.panel_results().into_iter().flat_map(|g| g.items).collect();
        let at = items.iter().position(|it| matches!(it, Item::Cmd(i) if COMMANDS[*i].cmd == Cmd::MoveTo)).expect("Move to in ⌘L");
        r.commands.clear();
        r.choose(items[at].clone(), false);
        assert_eq!(r.commands, vec![Command::Show(Show::MovePage)]);
    }

    #[test]
    fn dragging_a_pages_edge_moves_the_strip_at_once() {
        let mut r = tsubasa_with_tabs(2);
        r.reveal_focus(true);
        let w0 = r.anim.page(1).unwrap().w;
        r.drag_width(1, w0 - 100.0);
        // No spring: the animated width is the new one this very frame.
        assert!((r.anim.page(1).unwrap().w - (w0 - 100.0)).abs() < 2.0);
        assert!(matches!(r.m.space().page(1).unwrap().width, Width::Custom(_)));
    }

    #[test]
    fn an_agents_page_goes_to_its_space_in_the_background() {
        let mut r = tsubasa_with_tabs(2);
        let before = r.m.current;
        let focus = r.m.space().focus;
        let si = r.agent_space();
        assert_eq!(r.agent_space(), si);
        assert_eq!(r.m.spaces[si].name, AGENT_SPACE);
        r.pending_space = Some(si);
        r.add_tab(blank_page(77), false, true);
        assert_eq!(r.m.current, before);
        assert_eq!(r.m.space().focus, focus);
        assert_eq!(r.m.space_of(77), Some(si));
        // Only the next one.
        r.add_tab(blank_page(78), false, false);
        assert_eq!(r.m.space_of(78), Some(before));
    }

    #[test]
    fn an_agents_page_at_a_saved_pages_address_stays_in_its_space() {
        let mut r = tsubasa_with_tabs(2);
        let before = r.m.current;
        // A saved page still waiting to come back, in the person's space…
        r.restoring.push(crate::store::SavedPage {
            space: before,
            ord: 0,
            url: "http://127.0.0.1:3011/#/".into(),
            title: String::new(),
            width: crate::model::Width::Half,
            pinned: false,
            folder: None,
            last_used: 0.0,
            focused: false,
            asleep: false,
            pin_url: String::new(),
            name: String::new(),
            uid: crate::sync::uid(),
            okey: None,
        });
        let si = r.agent_space();
        r.pending_space = Some(si);
        r.add_tab(blank_page(79), false, false);
        // …isn't the agent's page, even at the same address.
        r.adopt_restored(79, "http://127.0.0.1:3011/#/");
        assert_eq!(r.m.space_of(79), Some(si));
        assert_eq!(r.restoring.len(), 1);
        // The person's own tab at that address is still the saved page coming back.
        r.add_tab(blank_page(80), true, false);
        r.adopt_restored(80, "http://127.0.0.1:3011/#/");
        assert!(r.restoring.is_empty());
    }

    #[test]
    fn a_page_dragged_narrow_keeps_its_points() {
        let mut r = tsubasa_with_tabs(2);
        r.drag_width(1, 450.0);
        assert_eq!(r.m.space().page(1).unwrap().width, Width::Points(450));
        r.drag_width(1, 100.0);
        assert_eq!(r.m.space().page(1).unwrap().width, Width::Points(320));
        r.drag_width(1, 700.0);
        assert!(matches!(r.m.space().page(1).unwrap().width, Width::Custom(_)));
    }

    #[test]
    fn a_fitted_page_takes_its_sites_width_and_follows_it_to_other_sites() {
        let mut r = tsubasa_with_tabs(2);
        let avail = 1440.0 - 2.0 * r.m.metrics().pad;
        let w = |r: &Tsubasa| r.layout().col(1).unwrap().rect.w;
        r.set_width(1, Width::Fit(0));
        // Not measured yet: as wide as the strip; a new tab page isn't measured.
        assert_eq!(w(&r), avail.round());
        r.page_mut(1).unwrap().url = "chrome://newtab/".into();
        assert!(!r.fit_wanted(1));
        r.page_mut(1).unwrap().url = "https://www.example.com/a".into();
        r.fit_known(1);
        assert!(r.fit_wanted(1));
        r.fit_page(1, 1012.4);
        assert_eq!(r.m.space().page(1).unwrap().width, Width::Fit(1012));
        assert_eq!(w(&r), 1012.0);
        assert_eq!(r.m.settings.fit_for("example.com"), Some(1012));
        // Same site: nothing to measure. Another: measured again; back: remembered, at once.
        r.page_mut(1).unwrap().url = "https://example.com/b".into();
        r.fit_known(1);
        assert!(!r.fit_wanted(1));
        r.page_mut(1).unwrap().url = "https://news.test/".into();
        r.fit_known(1);
        assert!(r.fit_wanted(1));
        // A site that fills any width: the whole strip, not remembered (a wider window may show
        // where it ends). Never narrower than a comfortable width.
        r.fit_page(1, 60_000.0);
        assert_eq!(w(&r), avail.round());
        assert_eq!(r.m.settings.fit_for("news.test"), None);
        r.page_mut(1).unwrap().url = "https://example.com/c".into();
        r.fit_known(1);
        assert!(!r.fit_wanted(1));
        assert_eq!(w(&r), 1012.0);
        r.fit_page(1, 300.0);
        assert_eq!(w(&r), crate::model::COMFORT_WIDTH);
        // Dragged or set to a preset, it stops following sites.
        r.drag_width(1, 800.0);
        r.page_mut(1).unwrap().url = "https://other.test/".into();
        r.fit_known(1);
        assert!(!r.fit_wanted(1));
        // A double-click on the edge fits it again; an asleep page isn't measured.
        r.fit_page(1, 900.0);
        assert_eq!(r.m.space().page(1).unwrap().width, Width::Fit(900));
        r.page_mut(1).unwrap().url = "https://asleep.test/".into();
        r.page_mut(1).unwrap().state = PageState::Asleep;
        assert!(!r.fit_wanted(1));
        assert_eq!(Width::from_code(Width::Fit(900).code()), Width::Fit(900));
        assert_eq!(Width::from_code(Width::Fit(0).code()), Width::Fit(0));
    }

    #[test]
    fn command_clicked_links_open_beside_in_order_without_focus() {
        let mut r = tsubasa_with_tabs(3);
        r.focus(1);
        for id in [10, 11, 12] {
            r.add_tab(blank_page(id), false, false);
        }
        let order: Vec<PageId> = r.m.space().pages.iter().map(|p| p.id).collect();
        assert_eq!(order, vec![1, 10, 11, 12, 2, 3]);
        assert_eq!(r.m.space().focus, Some(1));
        // From another page: a new row beside it.
        r.focus(2);
        r.add_tab(blank_page(20), false, false);
        let order: Vec<PageId> = r.m.space().pages.iter().map(|p| p.id).collect();
        assert_eq!(order, vec![1, 10, 11, 12, 2, 20, 3]);
    }

    #[test]
    fn remembered_fits_keep_the_newest_sites() {
        let mut s = Settings::default();
        for i in 0..crate::model::MAX_FIT_SITES + 5 {
            s.remember_fit(&format!("s{i}.test"), 700);
        }
        s.remember_fit("s3.test", 800);
        assert_eq!(s.fit_sites.len(), crate::model::MAX_FIT_SITES);
        assert_eq!(s.fit_for("s0.test"), None);
        assert_eq!(s.fit_for("s3.test"), Some(800));
        assert_eq!(s.fit_sites.last().unwrap().0, "s3.test");
    }

    #[test]
    fn developer_tools_open_room_beside_their_page_and_close_it_again() {
        let mut r = tsubasa_with_tabs(2);
        r.reveal_focus(true);
        let before = r.layout();
        let next_x = before.col(2).unwrap().rect.x;
        r.set_devtools(1, crate::model::DEV_DEFAULT);
        let l = r.layout();
        let dev = l.col(1).unwrap().dev;
        assert!(dev >= crate::model::DEV_MIN);
        assert_eq!(l.col(2).unwrap().rect.x, next_x + dev);
        // The room opens on a spring: none at first, all of it once settled.
        assert_eq!(r.anim.dev(1), 0.0);
        for _ in 0..240 {
            r.tick(1.0 / 120.0);
        }
        assert!((r.anim.dev(1) - dev).abs() < 0.5);
        // Dragged wider: the room follows at once, without a spring.
        r.drag_devtools(1, 700.0);
        assert_eq!(r.anim.dev(1), r.layout().col(1).unwrap().dev);
        assert_eq!(r.layout().col(1).unwrap().dev, 700.0f32.min(1440.0 * 0.8));
        r.set_devtools(1, 0.0);
        assert_eq!(r.layout().col(2).unwrap().rect.x, next_x);
    }

    #[test]
    fn a_side_panel_sits_after_the_developer_tools() {
        let mut r = tsubasa_with_tabs(2);
        r.reveal_focus(true);
        let next = r.layout().col(2).unwrap().rect.x;
        r.set_side(1, 420.0);
        assert_eq!(r.layout().col(2).unwrap().rect.x, next + 420.0);
        r.set_devtools(1, 500.0);
        assert_eq!(r.layout().col(1).unwrap().dev, 920.0);
        r.drag_side(1, 100.0);
        assert_eq!(r.layout().col(1).unwrap().dev, 500.0 + crate::model::DEV_MIN);
        r.set_devtools(1, 0.0);
        r.set_side(1, 0.0);
        assert_eq!(r.layout().col(2).unwrap().rect.x, next);
    }

    #[test]
    fn the_panel_pins_sleeps_and_closes_the_selected_page() {
        let mut r = tsubasa_with_tabs(3);
        let cmd = Mods { cmd: true, ..Mods::default() };
        r.key(&Key::Text("t".into()), cmd);
        let at = |r: &Tsubasa, want: PageId| r.panel_results().into_iter().flat_map(|g| g.items).position(|it| matches!(it, Item::Page { id, .. } if id == want));
        r.panel.sel = at(&r, 2).expect("page 2 is listed");
        assert!(r.key(&Key::Text("p".into()), cmd));
        assert!(r.m.space().page(2).unwrap().pinned);
        assert!(r.panel.open);
        r.panel.sel = at(&r, 2).unwrap();
        r.commands.clear();
        assert!(r.key(&Key::Text("s".into()), cmd));
        assert_eq!(r.commands, vec![Command::Sleep(2)]);
        // The focused page doesn't sleep from here (as the preview has no Sleep for it).
        r.panel.sel = at(&r, 1).unwrap();
        r.commands.clear();
        assert!(r.key(&Key::Text("s".into()), cmd));
        assert!(r.commands.is_empty());
        r.panel.sel = at(&r, 3).unwrap();
        assert!(r.key(&Key::Backspace, cmd));
        assert!(r.m.space().page(3).unwrap().closing);
        // Plain ⌫ stays the field's.
        assert!(!r.key(&Key::Backspace, Mods::default()));
    }

    #[test]
    fn a_private_window_takes_the_settings_and_leaves_the_rest() {
        let mut main = tsubasa_with_tabs(2);
        main.m.settings.ai_tab_titles = true;
        main.m.settings.tab_titles = true;
        main.m.settings.link_rules.push(crate::model::LinkRule { pattern: "a.test".into(), space: main.m.space().id });
        main.m.new_space("Work");
        let mut r = tsubasa_with_tabs(0);
        r.make_private(&main.m.settings);
        assert_eq!((r.m.spaces.len(), r.m.space().name.as_str(), r.m.space().pages.len()), (1, "Private", 0));
        assert!(r.m.settings.tab_titles && !r.m.settings.ai_tab_titles && r.m.settings.link_rules.is_empty());
    }

    #[test]
    fn bookmarks_list_by_folder_search_and_delete() {
        let mut r = tsubasa_with_tabs(1);
        r.commands.clear();
        let cmd_alt = Mods { cmd: true, alt: true, ..Mods::default() };
        assert!(r.key(&Key::Text("b".into()), cmd_alt));
        assert_eq!(r.panel.scope(), panel::Scope::Bookmarks);
        assert_eq!(r.commands.last(), Some(&Command::Bookmarks(String::new())));
        let mark = |url: &str, folder: &str| panel::Suggestion { day: folder.into(), ..panel::Suggestion::page(url, url) };
        r.bookmarks("", vec![mark("https://a.test/", "Work"), mark("https://b.test/", "Work"), mark("https://c.test/", "")]);
        let g = r.panel_results();
        assert_eq!(g.iter().map(|g| (g.label.as_str(), g.items.len())).collect::<Vec<_>>(), [("Work", 2), ("Bookmarks", 1)]);
        // ⌘⌫ takes the bookmark away, not the history.
        r.commands.clear();
        assert!(r.key(&Key::Backspace, Mods { cmd: true, ..Mods::default() }));
        assert_eq!(r.commands, vec![Command::RemoveBookmark("https://a.test/".into())]);
        // Typing asks again; an answer for something else doesn't land.
        r.commands.clear();
        r.set_query("rust");
        assert_eq!(r.commands, vec![Command::Bookmarks("rust".into())]);
        r.bookmarks("", vec![mark("https://stale.test/", "")]);
        assert!(r.panel_results().is_empty());
        // ⌘D is for the page, with the panel closed.
        r.close_panel();
        r.commands.clear();
        assert!(r.key(&Key::Text("d".into()), Mods { cmd: true, ..Mods::default() }));
        assert!(r.commands.contains(&Command::Show(Show::Bookmark)));
    }

    #[test]
    fn cmd_y_opens_history_by_day_loads_more_deletes_and_peeks() {
        let mut r = tsubasa_with_tabs(2);
        let cmd = Mods { cmd: true, ..Mods::default() };
        assert!(r.key(&Key::Text("y".into()), cmd));
        assert!(r.panel.open);
        assert_eq!(r.panel.scope(), panel::Scope::History);
        assert_eq!(r.commands.last(), Some(&Command::History { query: String::new(), before: 0.0 }));
        let visit = |url: &str, time: f64, day: &str| panel::Suggestion { time, day: day.into(), visits: 2, ..panel::Suggestion::page(url, url) };
        let first: Vec<_> = (0..12).map(|i| visit(&format!("https://a.test/{i}"), 1000.0 - i as f64, if i < 5 { "Today" } else { "Yesterday" })).collect();
        r.history("", first, false, true);
        let g = r.panel_results();
        assert_eq!(g.iter().map(|g| g.label.as_str()).collect::<Vec<_>>(), ["Today", "Yesterday"]);
        assert_eq!(g[0].items.len(), 5);
        // Moving down near the end asks for older pages, once.
        r.commands.clear();
        for _ in 0..4 {
            r.key(&Key::Down, Mods::default());
        }
        assert_eq!(r.commands, vec![Command::History { query: String::new(), before: 989.0 }]);
        assert!(!r.more_history());
        r.history("", vec![visit("https://a.test/old", 500.0, "Monday"), visit("https://a.test/11", 989.0, "Yesterday")], true, false);
        let g = r.panel_results();
        assert_eq!(g.last().unwrap().label, "Monday");
        assert_eq!(g.iter().map(|g| g.items.len()).sum::<usize>(), 13);
        assert!(!r.more_history());
        // ⌘⌫ deletes the selected page from history.
        r.panel.sel = 0;
        r.commands.clear();
        assert!(r.key(&Key::Backspace, cmd));
        assert_eq!(r.commands, vec![Command::DeleteHistory("https://a.test/0".into())]);
        assert_eq!(r.panel_results()[0].items.len(), 4);
        // ⌘Y again keeps History; ⇥ leaves it and an old answer no longer lands.
        assert!(r.key(&Key::Text("y".into()), cmd));
        assert_eq!(r.panel.scope(), panel::Scope::History);
        // ⇧↵ opens it in Peek: a new tab that floats.
        r.commands.clear();
        assert!(r.key(&Key::Enter, Mods { shift: true, ..Mods::default() }));
        assert!(!r.panel.open);
        assert_eq!(r.commands, vec![Command::FloatNext(Float::Peek), Command::Open { text: "https://a.test/1".into(), into: None }]);
        assert_eq!(r.take_command(), Some(Command::Open { text: "https://a.test/1".into(), into: None }));
        r.add_tab(blank_page(9), false, true);
        assert_eq!(r.m.space().page(9).unwrap().float, Float::Peek);
        // Typing searches history (a new query, from now).
        r.key(&Key::Text("y".into()), cmd);
        r.commands.clear();
        r.set_query("rust");
        assert_eq!(r.commands, vec![Command::History { query: "rust".into(), before: 0.0 }]);
        r.history("", vec![visit("https://stale.test", 1.0, "Today")], false, false);
        assert!(r.panel.suggestions.is_empty());
    }

    fn order(r: &Tsubasa) -> Vec<PageId> { r.m.space().pages.iter().map(|p| p.id).collect() }

    #[test]
    fn pages_move_along_the_strip_around_pins_and_folders() {
        let mut r = tsubasa_with_tabs(6);
        r.m.toggle_pin(1);
        // 1 pinned | 2 3 4 5 6; a folder of 4 and 5.
        let f = r.m.new_folder(4, "Work").unwrap();
        r.m.space_mut().page_mut(5).unwrap().folder = Some(f);
        r.m.space_mut().normalise();
        assert_eq!(order(&r), [1, 2, 3, 4, 5, 6]);
        // A pin can't leave the pins.
        assert!(!r.move_within(1, 1));
        // 3 goes into the folder next to it (at its near end), along it, and out at its far end.
        assert!(r.move_within(3, 1));
        assert_eq!(order(&r), [1, 2, 3, 4, 5, 6]);
        assert_eq!(r.m.space().page(3).unwrap().folder, Some(f));
        assert!(r.move_within(3, 2));
        assert_eq!(order(&r), [1, 2, 4, 5, 3, 6]);
        assert!(r.move_within(3, 1));
        assert_eq!(r.m.space().page(3).unwrap().folder, None);
        assert_eq!(order(&r), [1, 2, 4, 5, 3, 6]);
        // ⌘⇧⌥← moves the focused page: 6 passes 3, goes into the folder, along it and out of it;
        // 2 doesn't pass the pin.
        r.focus(6);
        let csa = Mods { cmd: true, alt: true, shift: true, ..Mods::default() };
        for _ in 0..5 {
            assert!(r.key(&Key::Left, csa));
        }
        assert_eq!(order(&r), [1, 2, 6, 4, 5, 3]);
        assert_eq!(r.m.space().page(6).unwrap().folder, None);
        assert!(!r.move_within(2, -1));
        // In the folder: along it, then out at its end.
        assert!(r.move_within(4, 1));
        assert_eq!(order(&r), [1, 2, 6, 5, 4, 3]);
        assert!(r.move_within(4, 1));
        assert_eq!(r.m.space().page(4).unwrap().folder, None);
        assert_eq!(order(&r), [1, 2, 6, 5, 4, 3]);
        // A drop: between two of a folder's pages joins it; before its first page stays out.
        r.m.space_mut().page_mut(4).unwrap().folder = Some(f);
        r.m.space_mut().normalise();
        assert!(r.place(3, Some(4)));
        assert_eq!(order(&r), [1, 2, 6, 5, 3, 4]);
        assert_eq!(r.m.space().page(3).unwrap().folder, Some(f));
        assert!(r.place(2, Some(5)));
        assert_eq!(order(&r), [1, 6, 2, 5, 3, 4]);
        assert_eq!(r.m.space().page(2).unwrap().folder, None);
        assert!(r.place(6, None));
        assert_eq!(*order(&r).last().unwrap(), 6);
    }

    #[test]
    fn a_page_moves_to_the_space_below_and_tsubasa_follows() {
        let mut r = tsubasa_with_tabs(3);
        let below = r.m.new_space("Below");
        r.focus(2);
        let csa = Mods { cmd: true, alt: true, shift: true, ..Mods::default() };
        // No space above.
        assert!(r.key(&Key::Up, csa));
        assert_eq!(r.m.current, 0);
        assert!(r.key(&Key::Down, csa));
        assert_eq!(r.m.current, below);
        assert_eq!(r.m.space().focus, Some(2));
        assert_eq!(r.m.space_of(2), Some(below));
        assert_eq!(r.m.spaces[0].pages.iter().map(|p| p.id).collect::<Vec<_>>(), [1, 3]);
        // From a menu: it goes there, right of that space's focus, and Tsubasa stays.
        r.switch_space(0);
        assert!(r.move_to_space(3, below, false));
        assert_eq!(r.m.current, 0);
        assert_eq!(r.m.spaces[below].pages.iter().map(|p| p.id).collect::<Vec<_>>(), [2, 3]);
    }

    #[test]
    fn a_copied_link_is_the_panels_first_row() {
        let mut r = tsubasa_with_tabs(2);
        r.open_panel(false);
        r.panel.clipboard = Some("https://example.com/a".into());
        let groups = panel::results(&r.m, &r.panel);
        assert_eq!(groups[0].items, vec![Item::Clipboard]);
        // Chosen: the view layer reads and opens it.
        r.commands.clear();
        r.choose(Item::Clipboard, false);
        assert_eq!(r.commands, vec![Command::Show(Show::OpenClipboard)]);
        assert!(!r.panel.open);
        // Typing hides it.
        r.open_panel(false);
        r.panel.clipboard = Some("https://example.com/a".into());
        r.panel.type_text("exa");
        assert!(panel::results(&r.m, &r.panel).iter().all(|g| !g.items.contains(&Item::Clipboard)));
    }

    #[test]
    fn command_l_in_the_mini_window_acts_on_its_page_not_the_strips() {
        let mut r = tsubasa_with_tabs(2);
        r.m.focus(1, 0.0);
        let mini = 2;
        r.m.spaces[0].page_mut(mini).unwrap().float = Float::Mini;
        r.m.spaces[0].page_mut(mini).unwrap().url = "https://mini.example/".into();
        r.open_panel_on(mini);
        assert_eq!(r.panel.addr, Some(mini));
        assert_eq!(r.panel.query, "https://mini.example/");
        // Only the page's own controls.
        let groups = panel::results(&r.m, &r.panel);
        let cmds: Vec<Cmd> = groups[0].items.iter().filter_map(|i| if let Item::Cmd(c) = i { Some(COMMANDS[*c].cmd) } else { None }).collect();
        assert_eq!(cmds, [Cmd::Reload, Cmd::Back, Cmd::Forward, Cmd::ClosePage]);
        // Reload: the mini window's page, not the strip's focused one.
        let reload = COMMANDS.iter().position(|c| c.cmd == Cmd::Reload).unwrap();
        r.commands.clear();
        r.choose(Item::Cmd(reload), false);
        assert_eq!(r.commands, vec![Command::Reload(mini)]);
        // Typed text goes to it.
        r.open_panel_on(mini);
        r.set_query("example.org");
        r.commands.clear();
        r.choose(Item::Url("example.org".into()), false);
        assert!(r.commands.contains(&Command::Open { text: "example.org".into(), into: Some(mini) }));
        assert_eq!(r.m.space().focus, Some(1));
    }

    #[test]
    fn the_panel_from_anywhere_opens_links_in_the_mini_window_or_where_the_keys_say() {
        let mut r = tsubasa_with_tabs(2);
        let second = r.m.new_space("Second");
        // ↵: a search goes to the mini window.
        r.open_panel_anywhere(To::Mini);
        r.set_query("rust traits");
        r.commands.clear();
        assert!(r.key(&Key::Enter, Mods::default()));
        assert!(r.commands.contains(&Command::OpenMini("rust traits".into())));
        assert!(r.commands.contains(&Command::FloatNext(Float::Mini)));
        assert!(!r.panel.open);
        assert_eq!(r.take_went(), 1);
        assert_eq!(r.take_went(), 0);
        // ⌘↵: the other one, the browser (a new page in the space in front).
        r.pending_float = None;
        r.open_panel_anywhere(To::Mini);
        r.set_query("example.com");
        r.commands.clear();
        r.key(&Key::Enter, Mods { cmd: true, ..Mods::default() });
        assert_eq!(r.commands, vec![Command::Open { text: "example.com".into(), into: None }]);
        assert_eq!(r.take_went(), 2);
        // Set to the browser, ⌘↵ is the mini window.
        r.open_panel_anywhere(To::Browser);
        r.set_query("example.com");
        r.commands.clear();
        r.key(&Key::Enter, Mods { cmd: true, ..Mods::default() });
        assert!(r.commands.contains(&Command::OpenMini("example.com".into())));
        r.pending_float = None;
        // ⌃2: the second space, then the page there.
        r.open_panel_anywhere(To::Mini);
        r.set_query("example.org");
        r.commands.clear();
        assert!(r.key(&Key::Text("2".into()), Mods { ctrl: true, ..Mods::default() }));
        assert_eq!(r.m.current, second);
        assert!(r.commands.contains(&Command::Open { text: "example.org".into(), into: None }));
        assert_eq!(r.take_went(), 2);
        // A page: Tsubasa goes to it, whatever the default.
        r.open_panel_anywhere(To::Mini);
        r.choose(Item::Page { space: 0, id: 1 }, false);
        assert_eq!(r.m.current, 0);
        assert_eq!(r.m.space().focus, Some(1));
        assert_eq!(r.take_went(), 2);
        // Esc: nowhere.
        r.open_panel_anywhere(To::Mini);
        r.key(&Key::Escape, Mods::default());
        assert!(!r.panel.open);
        assert_eq!(r.take_went(), 0);
        // The copied link: read by the view layer, then into the mini window.
        r.open_panel_anywhere(To::Mini);
        r.commands.clear();
        r.choose(Item::Clipboard, false);
        assert_eq!(r.commands, vec![Command::Show(Show::OpenClipboard)]);
        r.open_text("https://example.com/copied");
        assert!(r.commands.contains(&Command::OpenMini("https://example.com/copied".into())));
        assert_eq!(r.take_went(), 1);
        // ⌘T's own panel is untouched: its text opens in the browser.
        r.pending_float = None;
        r.open_panel(false);
        r.set_query("example.net");
        r.commands.clear();
        r.key(&Key::Enter, Mods::default());
        assert_eq!(r.commands, vec![Command::Open { text: "example.net".into(), into: None }]);
        assert_eq!(r.take_went(), 0);
    }

    #[test]
    fn deleting_a_space_moves_its_pages_or_closes_them() {
        use crate::model::LinkRule;
        let mut r = tsubasa_with_tabs(2);
        let b = r.m.new_space("B");
        let c = r.m.new_space("C");
        assert!(r.move_to_space(2, b, true));
        assert_eq!(r.m.current, b);
        r.m.settings.link_rules.push(LinkRule { pattern: "figma.com".into(), space: r.m.spaces[b].id });
        r.commands.clear();
        // Moved: B's page goes to the end of the first space, which Tsubasa now shows; C moves up.
        assert!(r.delete_space(b, Some(0)));
        assert_eq!(r.m.spaces.len(), 2);
        assert_eq!(r.m.current, 0);
        assert_eq!(r.m.space().pages.iter().map(|p| p.id).collect::<Vec<_>>(), [1, 2]);
        assert_eq!(r.m.space_for_url("https://figma.com/x"), Some(0));
        assert!(r.commands.is_empty());
        assert_eq!(r.m.spaces[c - 1].name, "C");
        // Closed: its pages close and go to the Archive; its rules go with it.
        assert!(r.move_to_space(2, 1, false));
        r.m.spaces[1].pages[0].url = "https://example.com/".into();
        r.m.settings.link_rules.push(LinkRule { pattern: "x.com".into(), space: r.m.spaces[1].id });
        let archived = r.m.archive.len();
        assert!(r.delete_space(1, None));
        assert_eq!(r.commands, vec![Command::Close(2)]);
        assert_eq!(r.m.archive.len(), archived + 1);
        assert_eq!(r.m.space_for_url("https://x.com/"), None);
        // Never the last one.
        assert!(!r.delete_space(0, None));
        assert_eq!(r.m.spaces.len(), 1);
    }

    #[test]
    fn an_empty_space_waits_for_a_popover_before_opening_the_panel() {
        let mut r = tsubasa_with_tabs(1);
        r.wall = true;
        r.tick(1.0 / 60.0);
        assert!(!r.panel.open);
        // A new space: its theme popover comes first, ⌘T after it closes.
        r.hold_panel = true;
        let s = r.m.new_space("New");
        r.switch_space(s);
        r.tick(1.0 / 60.0);
        assert!(!r.panel.open);
        r.hold_panel = false;
        r.tick(1.0 / 60.0);
        assert!(r.panel.open);
    }

    #[test]
    fn link_rules_send_new_pages_to_their_space() {
        use crate::model::LinkRule;
        assert_eq!(LinkRule::pattern_of("https://www.Figma.com/file/x"), Some("figma.com".into()));
        assert_eq!(LinkRule::pattern_of("*.figma.com"), Some("*.figma.com".into()));
        assert_eq!(LinkRule::pattern_of("not a site"), None);
        let exact = LinkRule { pattern: "figma.com".into(), space: 0 };
        let wild = LinkRule { pattern: "*.figma.com".into(), space: 0 };
        assert!(exact.matches("https://www.figma.com/x") && exact.matches("https://figma.com"));
        assert!(!exact.matches("https://help.figma.com/") && !exact.matches("https://notfigma.com/"));
        assert!(wild.matches("https://help.figma.com/a") && wild.matches("https://figma.com/") && !wild.matches("https://figma.com.evil.io/"));

        let mut r = tsubasa_with_tabs(2);
        let design = r.m.new_space("Design");
        r.m.settings.link_rules.push(LinkRule { pattern: "*.figma.com".into(), space: r.m.spaces[design].id });
        // A link opened in front: it goes to Design and Tsubasa goes with it.
        r.add_tab(blank_page(10), false, true);
        r.route_new_page(10, "about:blank");
        assert_eq!(r.m.space_of(10), Some(0));
        r.route_new_page(10, "https://www.figma.com/file/abc");
        assert_eq!((r.m.space_of(10), r.m.current), (Some(design), design));
        // Once placed it stays, wherever it goes next.
        r.switch_space(0);
        r.m.move_page(10, 0);
        r.route_new_page(10, "https://figma.com/other");
        assert_eq!(r.m.space_of(10), Some(0));
        // In the background: it goes, Tsubasa stays.
        r.focus(1);
        r.add_tab(blank_page(11), false, false);
        r.route_new_page(11, "https://help.figma.com/");
        assert_eq!((r.m.space_of(11), r.m.current), (Some(design), 0));
        // Restored pages and other sites stay where they are.
        r.add_tab(blank_page(12), true, false);
        r.route_new_page(12, "https://figma.com/");
        r.add_tab(blank_page(13), false, false);
        r.route_new_page(13, "https://example.com/");
        assert_eq!((r.m.space_of(12), r.m.space_of(13)), (Some(0), Some(0)));
    }

    #[test]
    fn a_space_with_its_own_logins_keeps_its_pages_in_its_storage() {
        let mut r = tsubasa_with_tabs(2);
        for id in [1, 2] {
            r.page_mut(id).unwrap().url = format!("https://site.test/{id}");
            r.tab_partition(id, 0);
        }
        assert!(r.commands.iter().all(|c| !matches!(c, Command::Reopen { .. })));
        let work = r.m.new_space("Work");
        let work_id = r.m.spaces[work].id;
        // Turned on: its pages reopen with its own storage, once.
        r.focus(2);
        r.commands.clear();
        r.move_to_space(2, work, false);
        assert!(!r.commands.iter().any(|c| matches!(c, Command::Reopen { .. })), "same storage both sides: no reopen");
        r.set_isolated(work, true);
        assert_eq!(r.commands, vec![Command::Reopen { id: 2, partition: work_id }]);
        r.reconcile();
        assert_eq!(r.commands.len(), 1, "asked once until the browser answers");
        r.tab_partition(2, work_id);
        assert!(!r.reopening.contains(&2));
        // A person's move across storages waits for a yes.
        r.commands.clear();
        r.switch_space(0);
        r.focus(1);
        let csa = Mods { cmd: true, alt: true, shift: true, ..Mods::default() };
        assert!(r.key(&Key::Down, csa));
        assert_eq!(r.commands, vec![Command::Show(Show::ConfirmMove)]);
        assert_eq!(r.m.space_of(1), Some(0));
        r.confirm_move(false);
        assert_eq!(r.m.space_of(1), Some(0));
        r.key(&Key::Down, csa);
        r.commands.clear();
        r.confirm_move(true);
        assert_eq!((r.m.space_of(1), r.m.current), (Some(work), work));
        // (Going to the space activates its focused page too.)
        r.commands.retain(|c| !matches!(c, Command::Activate(_)));
        assert_eq!(r.commands, vec![Command::Reopen { id: 1, partition: work_id }]);
        // New pages open with the current space's storage; saved ones with theirs.
        assert_eq!(r.partition_for_open(), work_id);
        r.switch_space(0);
        assert_eq!(r.partition_for_open(), 0);
        // Off: the pages go back to the shared storage (the space's own is kept).
        r.tab_partition(1, work_id);
        r.commands.clear();
        r.set_isolated(work, false);
        let mut back: Vec<_> = r.commands.clone();
        back.sort_by_key(|c| format!("{c:?}"));
        assert_eq!(back, vec![Command::Reopen { id: 1, partition: 0 }, Command::Reopen { id: 2, partition: 0 }]);
    }

    #[test]
    fn a_link_rule_into_a_space_with_its_own_logins_reopens_without_asking() {
        use crate::model::LinkRule;
        let mut r = tsubasa_with_tabs(1);
        let work = r.m.new_space("Work");
        r.set_isolated(work, true);
        r.m.settings.link_rules.push(LinkRule { pattern: "figma.com".into(), space: r.m.spaces[work].id });
        r.add_tab(blank_page(7), false, true);
        r.tab_partition(7, 0);
        r.page_mut(7).unwrap().url = "https://figma.com/file".into();
        r.commands.clear();
        r.route_new_page(7, "https://figma.com/file");
        assert_eq!(r.m.space_of(7), Some(work));
        assert!(r.commands.contains(&Command::Reopen { id: 7, partition: r.m.spaces[work].id }));
        assert!(!r.commands.contains(&Command::Show(Show::ConfirmMove)));
    }
}
