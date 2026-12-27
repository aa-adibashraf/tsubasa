//! Tsubasa's window on Windows. One top-level window holds, bottom to top: a composition layer
//! with the wallpaper, folder boxes and shadows; one column window per tab holding the browser's
//! own page window (clipped by it); invisible hit windows wherever Tsubasa's chrome takes the
//! pointer over a page (grips, sleeping pages, open panels); and a composition layer above every
//! child with the chrome itself (corners, the ring, grips, the tab bar, the command panel, popovers).
//!
//! The core moves things; a frame clock thread wakes the window once per display refresh while
//! something moves, and each frame places the page windows and redraws both layers.

use std::cell::{Cell, RefCell};
use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Instant;

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Performance::*;
use windows::Win32::UI::Controls::{MARGINS, WM_MOUSELEAVE};
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::Ime::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

use crate::core::*;
use crate::devtools::Kind;
use crate::field::{Edit, Field};
use crate::gfx::{C, Gfx, Layer, R};
use crate::host::Host;
use crate::sys;

pub const WM_FRAME: u32 = WM_APP + 1;
pub const WM_WALLPAPER: u32 = WM_APP + 2;
/// Makes the calls the state queued for the host (posted, so never inside one of the host's own).
pub const WM_FLUSH: u32 = WM_APP + 3;
/// Shows the menu the state asked for (`State::popup`), with the state free while it's open.
pub const WM_MENU: u32 = WM_APP + 5;
/// Requests from agents wait (pipe.rs).
pub const WM_AGENT: u32 = WM_APP + 7;
/// A private window asks the main one to open Settings (WPARAM: which section).
pub const WM_SETTINGS: u32 = WM_APP + 9;
pub const HOTKEY: i32 = 1;
const TIMER_SAVE: usize = 1;
const TIMER_HOVER: usize = 2;
/// The next of what's to happen in a while (`State::after`).
pub const TIMER_LATER: usize = 3;

fn hit_key(h: Hit, what: u8) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut s = std::collections::hash_map::DefaultHasher::new();
    (h, what).hash(&mut s);
    s.finish()
}

/// What the pointer is over. Registered while drawing, hit-tested topmost first.
#[derive(Clone, Copy, Debug, PartialEq, Hash)]
pub enum Hit {
    None,
    /// The band's empty space: drags the window.
    Caption,
    Wallpaper,
    Space,
    Dock(u64),
    /// The cross on a tab while the pointer is over it.
    DockClose(u64),
    DockMore,
    /// The + at the dock's end: a new page.
    DockPlus,
    /// A folder's label in the dock: a click opens or closes it.
    DockFold(u64),
    /// The "icon /" of a pinned page away from its address: back to it.
    PinBack(u64),
    /// The picked pages' bar: 0 into a folder, 1 sleep, 2 archive, 3 close, 4 move to a space.
    PickDo(u32),
    PickDone,
    Downloads,
    Extensions,
    Memory,
    Search,
    Settings,
    Min,
    Max,
    Close,
    Grip(u64),
    /// Six dots: drags the page along the strip.
    GripMove(u64),
    GripBack(u64),
    GripForward(u64),
    GripReload(u64),
    GripWidth(u64),
    GripPin(u64),
    GripClose(u64),
    /// The site's name on a grip: its address in the panel.
    GripAddress(u64),
    /// Its card, its boosts' wand, its developer menu.
    GripSite(u64),
    GripBoosts(u64),
    GripDev(u64),
    DrawerEdge(Kind, u64),
    Asleep(u64),
    Fold(u64),
    PanelScrim,
    PanelBody,
    PanelField,
    PanelScope(u32),
    PanelPin(u32),
    PanelRow(u32),
    PopScrim,
    PopBody,
    PopSpace(u32),
    PopNewSpace,
    PopSleepIdle,
    PopMove(u64, u32),
    ConfirmYes,
    ConfirmNo,
    Switch(usize),
    PeekScrim(u64),
    PeekOpen(u64),
    PeekClose(u64),
    FindField,
    FindPrev,
    FindNext,
    FindClose,
    /// The gap right of a page: drag to resize it.
    Edge(u64),
    Overview(u64),
    OverviewScrim,
    PopEditSpace(u32),
    PopField,
    /// The colour pad: a space's one to three colours.
    Pad,
    PopDeleteSpace,
    PopDone,
    Prompt(u64, u32),
    /// A space's logins: 0 the shared ones, 1 its own.
    PopLogins(u32),
    PopClearLogins,
    AskYes,
    AskNo,
    /// A control of ui.rs, by its key: something to click, a text field, a slider.
    Act(u64),
    Edit(u64),
    Slide(u64),
    /// A cutting on the board, by its key, and the corner that resizes it.
    Card(u64),
    CardCorner(u64),
    /// Rewind's empty places (a click closes it), and its dial.
    RewindBack,
    RewindDial,
}

impl Hit {
    /// Something to click (a hand over it, as on macOS). The dimmed space round a panel or
    /// popover closes it but isn't a control: the arrow there.
    fn is_button(self) -> bool {
        !matches!(
            self,
            Hit::None
                | Hit::Caption
                | Hit::Wallpaper
                | Hit::PanelBody
                | Hit::PopBody
                | Hit::PanelField
                | Hit::FindField
                | Hit::PopField
                | Hit::Edge(_)
                | Hit::DrawerEdge(..)
                | Hit::Pad
                | Hit::OverviewScrim
                | Hit::PanelScrim
                | Hit::PopScrim
                | Hit::PeekScrim(_)
                | Hit::Fold(_)
                | Hit::Edit(_)
                | Hit::Slide(_)
                | Hit::RewindBack
                | Hit::RewindDial
        )
    }

    fn cursor(self) -> PCWSTR {
        match self {
            Hit::PanelField | Hit::FindField | Hit::PopField | Hit::Edit(_) => IDC_IBEAM,
            Hit::Edge(_) | Hit::DrawerEdge(..) => IDC_SIZEWE,
            Hit::GripMove(_) => IDC_SIZEALL,
            Hit::CardCorner(_) => IDC_SIZENWSE,
            h if h.is_button() => IDC_HAND,
            _ => IDC_ARROW,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Pop {
    Spaces,
    Settings,
    Memory,
    MoveTo(u64),
    Confirm,
    /// A space's name, icon and colours.
    Theme(u32),
    /// A folder's name.
    Folder(u64),
    /// A page's own name (the dock shows it instead of its title).
    Rename(u64),
    /// Separate logins on (true) or off for a space with pages: they reload, so ask.
    Logins(u32, bool),
    /// Delete a space's own logins: ask.
    ClearLogins(u32),
    /// What a site may do and what to do with its page (under the page's grip).
    Site(u64),
    Downloads,
    Extensions,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Focus {
    Page,
    Panel,
    Find,
    /// A popover's field (a space's or a folder's name).
    Pop,
    /// One of ui.rs's fields.
    Ui,
}

/// What a press turned into once the pointer moved.
#[derive(Clone, Copy, PartialEq)]
pub enum Drag {
    /// A tab in the dock, to another place.
    Tab(u64),
    /// A page's right edge; the f32 is the page's left edge.
    Edge(u64, f32),
    /// Its developer tools' far edge; the f32 is their left one.
    DrawerEdge(Kind, u64, f32),
    /// One of the colour pad's dots.
    Pad,
    Slide(u64),
    Edit(u64),
    /// A space in the list of them; the f32 is where on its row it's held.
    Space(u32, f32),
    /// A cutting, or its corner.
    Card,
    /// Rewind's dial; the f32 is where the pointer was.
    Dial(f32),
}

/// A site asking for permissions (one at a time per tab).
#[derive(Clone)]
pub struct Prompt {
    pub site: String,
    pub items: Vec<String>,
    pub once: bool,
    pub quiet: bool,
    /// Not a permission: an address for another app, by its name (and whether it may always open).
    pub app: Option<(String, bool)>,
}

/// The mark under the page in front's tab: each edge on a spring (the Mac's lens).
#[derive(Clone, Copy, Default)]
pub struct Lens {
    pub tab: u64,
    pub l: f32,
    pub r: f32,
    vl: f32,
    vr: f32,
    /// Which way it's going: 1 right, -1 left, 0 settling in place.
    dir: i32,
    pub alpha: f32,
}

impl Lens {
    /// One frame towards `to` (the tab's edges; None: no tab to mark). True while it moves. The
    /// edge ahead is quicker and a little bouncy, the one behind slower, so the lens stretches
    /// towards the next tab and gathers itself into it.
    pub fn step(&mut self, to: Option<(u64, f32, f32)>, dt: f32) -> bool {
        let Some((tab, tl, tr)) = to else {
            self.tab = 0;
            self.alpha = (self.alpha - dt / 0.15).max(0.0);
            return self.alpha > 0.0;
        };
        if self.tab == 0 {
            *self = Lens { tab, l: tl, r: tr, alpha: self.alpha, ..Lens::default() };
        } else if tab != self.tab {
            self.tab = tab;
            let d = (tl + tr) / 2.0 - (self.l + self.r) / 2.0;
            self.dir = if d.abs() < 1.0 { 0 } else if d > 0.0 { 1 } else { -1 };
        }
        self.alpha = (self.alpha + dt / 0.18).min(1.0);
        let spring = |x: &mut f32, v: &mut f32, target: f32, leads: bool| {
            let (response, zeta) = if leads { (0.26f32, 0.72f32) } else { (0.4, 0.9) };
            let k = (std::f32::consts::TAU / response).powi(2);
            let c = 2.0 * std::f32::consts::TAU * zeta / response;
            let h = dt / 4.0;
            for _ in 0..4 {
                *v += (k * (target - *x) - c * *v) * h;
                *x += *v * h;
            }
        };
        spring(&mut self.l, &mut self.vl, tl, self.dir <= 0);
        spring(&mut self.r, &mut self.vr, tr, self.dir >= 0);
        self.r = self.r.max(self.l + 4.0);
        if (self.l - tl).abs() < 0.25 && (self.r - tr).abs() < 0.25 && self.vl.abs() < 2.0 && self.vr.abs() < 2.0 {
            (self.l, self.r, self.vl, self.vr, self.dir) = (tl, tr, 0.0, 0.0, 0);
            return self.alpha < 1.0;
        }
        true
    }
}

pub struct Switcher {
    pub ids: Vec<u64>,
    pub idx: usize,
}

pub struct Find {
    pub tab: u64,
    pub field: Field,
    pub ordinal: i32,
    pub count: i32,
}

pub struct Tab {
    pub column: HWND,
    pub page: HWND,
    placed: Option<(i32, i32, i32, i32)>,
    content: (i32, i32),
    shown: bool,
    pub favicon: Option<ID2D1Bitmap1>,
}

/// Calls to the host, made once the state is no longer borrowed (the host may call back in).
pub enum Out {
    Activate(u64, bool),
    Close(u64),
    Navigate(u64, u32),
    Open(String, u64, u64),
    Restore(String, String, u64, bool),
    Sleep(u64),
    Reopen(u64, u64),
    PanelQuery(String, bool),
    History(String, f64),
    DeleteHistory(String),
    Find(u64, String, bool, bool),
    StopFind(u64),
    BrowserPage(u32),
    Resized(u64, i32, i32),
    Shown(u64, bool),
    Permission(u64, u32),
    ClearPartition(u64),
    /// One of the browser's extras (extras.rs): what, which page, JSON.
    Ask(&'static str, u64, String),
    Closed,
}

/// Wakes the window once per display refresh while it asks.
struct Clock {
    want: Mutex<bool>,
    cv: Condvar,
    posted: AtomicBool,
    hwnd: AtomicIsize,
    alive: AtomicBool,
}

impl Clock {
    fn start(hwnd: HWND) -> Arc<Clock> {
        let c = Arc::new(Clock {
            want: Mutex::new(false),
            cv: Condvar::new(),
            posted: AtomicBool::new(false),
            hwnd: AtomicIsize::new(hwnd.0 as isize),
            alive: AtomicBool::new(true),
        });
        let t = c.clone();
        std::thread::Builder::new()
            .name("tsubasa-frame-clock".into())
            .spawn(move || {
                loop {
                    {
                        let mut w = t.want.lock().unwrap();
                        while !*w && t.alive.load(Ordering::Relaxed) {
                            w = t.cv.wait(w).unwrap();
                        }
                        if !t.alive.load(Ordering::Relaxed) {
                            return;
                        }
                        *w = false;
                    }
                    // The next composition: frames land on the display's refresh.
                    if unsafe { DwmFlush() }.is_err() {
                        std::thread::sleep(std::time::Duration::from_millis(8));
                    }
                    if !t.posted.swap(true, Ordering::AcqRel) {
                        let h = HWND(t.hwnd.load(Ordering::Relaxed) as *mut _);
                        let _ = unsafe { PostMessageW(Some(h), WM_FRAME, WPARAM(0), LPARAM(0)) };
                    }
                }
            })
            .ok();
        c
    }

    fn request(&self) {
        *self.want.lock().unwrap() = true;
        self.cv.notify_one();
    }

    fn stop(&self) {
        self.alive.store(false, Ordering::Relaxed);
        self.cv.notify_one();
    }
}

pub struct State {
    pub hwnd: HWND,
    pub g: Gfx,
    back: Layer,
    front: Layer,
    pub core: Core,
    pub dpi: f32,
    pub scale: f32,
    pub w: f32,
    pub h: f32,
    pub tabs: HashMap<u64, Tab>,
    pub look: Look,
    pub pages: Vec<Page>,
    pub all_pages: Vec<Page>,
    pub folds: Vec<Fold>,
    pub spaces: Vec<Space>,
    pub ring: Option<R>,
    /// Whose ring it is, and since when.
    ring_on: Option<u64>,
    pub ring_since: Option<Instant>,
    pub panel: PanelInfo,
    pub rows: Vec<Row>,
    pub pins: Vec<Pin>,
    pub site: Option<String>,
    /// The rest of the address being typed (shown dim after the text; Tab or Right takes it).
    pub completion: Option<String>,
    pub lens: Lens,
    /// Where each tab in the dock is drawn now (x, width), easing to its place.
    pub dock_at: HashMap<u64, (f32, f32)>,
    /// The dock as it's laid out: where it starts, and each part's tab (0: a folder's label, a line)
    /// and width; where in its tab a drag took hold.
    pub dock_row: (f32, Vec<(u64, f32)>),
    pub dock_grab: f32,
    /// This frame's length, for what draws itself moving; `drew_moving`: it isn't there yet.
    pub dt: f32,
    pub drew_moving: bool,
    pub field: Field,
    pub focus: Focus,
    /// The panel's row last brought into view, the page it last had pictured, and the site it's
    /// searching with when that came.
    pub panel_seen: Option<u32>,
    pub panel_shot: u64,
    /// Its rows are near their end: history has more to come.
    pub panel_end: bool,
    pub panel_chip: Option<(String, Instant)>,
    /// What comes and goes over the window, and what's on its way somewhere (motion.rs); whether
    /// Windows is set to show no animations.
    pub ups: HashMap<u64, crate::motion::Up>,
    pub glides: HashMap<u64, crate::motion::Glide>,
    pub calm: bool,
    pub pop: Option<Pop>,
    pub pop_anchor: f32,
    /// Where its card is, and whether that's under what it's from.
    pub pop_card: R,
    pub pop_below: bool,
    /// The theme popover shows the icons to choose from.
    pub theme_icons: bool,
    /// They have only just come: their search takes the keys.
    pub icons_fresh: bool,
    /// Where the colour pad is, and which of its dots is being moved.
    pub pad_at: R,
    pad_dot: usize,
    /// The pinned site being edited in the panel (their count: a new one).
    pub pin_edit: Option<u32>,
    pub switcher: Option<Switcher>,
    pub find: Option<Find>,
    pub toast: Option<(String, Instant)>,
    pub ev: crate::everyday::Everyday,
    pub wall: Option<ID2D1Bitmap1>,
    pub wall_blur: Option<ID2D1Bitmap1>,
    /// What was rendered of it, the window's size that was for, and how much of the window it covers.
    wall_src: Option<ID2D1Bitmap1>,
    wall_nearest: bool,
    wall_for: (u32, u32),
    wall_cover: (u32, u32),
    /// What `wall` was made of: the render's key, how dark, its size.
    wall_made: Option<(u64, f32, u32, u32)>,
    wall_key: u64,
    wall_asked: u64,
    pub grain: Option<ID2D1Bitmap1>,
    pub grain_amount: f32,
    pub grips: HashMap<u64, f32>,
    /// The grip the pointer was last on, and when.
    grip_left: Option<(u64, Instant)>,
    pub hover: Hit,
    pub pressed: Hit,
    pub hits: Vec<(R, Hit)>,
    /// Over-page regions where the chrome takes the pointer (a hit window each).
    pub over_pages: Vec<R>,
    /// A modal surface is up: one hit window over everything.
    pub modal: bool,
    hit_windows: Vec<HWND>,
    hit_placed: Vec<Option<(i32, i32, i32, i32)>>,
    pub out: VecDeque<Out>,
    last: i64,
    freq: i64,
    pub maximized: bool,
    pub memory_total: u32,
    wake_next: Option<u64>,
    float_next: Option<u32>,
    /// Ctrl+T asked the browser for a new page and the panel opens once it's there: what's typed
    /// meanwhile goes into the panel then (since when, the text).
    typeahead: Option<(std::time::Instant, String)>,
    saved_frozen: bool,
    high_surrogate: Option<u16>,
    peek_raised: Option<u64>,
    /// The page Peek shows.
    pub peek: Option<crate::peek::Peek>,
    /// The page in front before this one.
    pub was_focused: Option<u64>,
    pub started: Instant,
    pub mem_tabs: HashMap<u64, u32>,
    pub drag: Option<Drag>,
    pub press_at: (f32, f32),
    pub pointer: (f32, f32),
    pub pop_field: Field,
    /// Esc in the popover's field: leave the name as it was.
    pub pop_cancel: bool,
    /// Pages picked in the dock (Ctrl- or Shift-click), in the order picked.
    pub picked: Vec<u64>,
    pick_anchor: u64,
    pub prompts: HashMap<u64, Prompt>,
    pub overview: bool,
    /// The strip on its way back for it, or forward again.
    pub zoom: Option<crate::overview::Zoom>,
    /// What a screen reader is told.
    pub access: crate::access::Access,
    /// Its icon, big and small (appicon.rs).
    pub icons: HashMap<u32, HICON>,
    /// The last time ended in a crash: its report.
    pub crash: Option<crate::crashes::Crash>,
    /// A page being dragged along the strip by its grip.
    pub moving: Option<crate::moving::Moving>,
    /// The tab filling the screen, and how the window was before.
    pub fullscreen: Option<(u64, WINDOWPLACEMENT, i32)>,
    pub ui: crate::ui::Ui,
    pub ex: crate::extras::Extras,
    pub prefs: crate::prefs::Prefs,
    /// The settings window, over everything.
    pub sheet: Option<crate::settings::Sheet>,
    pub boosts: crate::boosts::Boosts,
    pub watches: crate::watches::Watches,
    pub agents: crate::agents::Agents,
    /// Developer tools beside their pages, by tab, and the width they open at (-1: the default).
    pub devtools: HashMap<u64, crate::devtools::Drawer>,
    pub dev_width: f32,
    /// Extensions' side panels, and the width the next opens at.
    pub sides: HashMap<u64, crate::devtools::Drawer>,
    pub side_width: f32,
    /// The command panel's own window, from any app (made at its first use).
    pub search: Option<crate::search::Search>,
    /// The mini window (made at its first use).
    pub mini: Option<crate::mini::Mini>,
    pub chat: crate::chat::Chat,
    pub import: Option<crate::import::Import>,
    pipe: Option<std::sync::mpsc::Receiver<crate::pipe::Request>>,
    /// The last notification: its title, words and page.
    pub notice: Option<(String, String, String)>,
    /// The keys that open the panel from any app, as Windows has them.
    pub hotkey: crate::search::Hotkey,
    pub cut: crate::cuttings::Cuttings,
    /// What was read, kept (memory.rs), and going back through it (rewind.rs).
    pub mem: crate::memory::Keeper,
    pub rewind: Option<Box<crate::rewind::Rewind>>,
    /// A page asked for files (files.rs).
    pub files: Option<Box<crate::files::Files>>,
    /// Values on their way to where they're drawn (`ease`), by key.
    pub eases: HashMap<u64, f32>,
    /// Since when the pointer is over the same thing (tooltips).
    pub hover_since: Instant,
    pub favs: crate::favs::Favs,
    /// What was pressed: its tooltip has gone until the pointer comes back to it.
    pub tipped: Hit,
}

/// Takes the browser's extras' questions (what, page, JSON).
pub type Asker = std::rc::Rc<dyn Fn(&str, u64, &str)>;

pub struct Win {
    pub hwnd: HWND,
    pub st: RefCell<State>,
    host: Box<dyn Host>,
    extras: RefCell<Option<Asker>>,
    clock: Arc<Clock>,
    /// A WM_FLUSH is on its way; `flushing`: the host is being called now.
    flush_posted: Cell<bool>,
    flushing: Cell<bool>,
}

/// TSUBASA_DEBUG_FRAMES=<file>: a line per frame (why it ran).
fn debug_frames() -> Option<&'static str> {
    static P: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    P.get_or_init(|| std::env::var("TSUBASA_DEBUG_FRAMES").ok()).as_deref()
}

fn lo(l: LPARAM) -> i32 { (l.0 & 0xffff) as i16 as i32 }
fn hi(l: LPARAM) -> i32 { ((l.0 >> 16) & 0xffff) as i16 as i32 }

fn key_down(vk: VIRTUAL_KEY) -> bool { (unsafe { GetKeyState(vk.0 as i32) }) < 0 }

pub fn class_names() -> (Vec<u16>, Vec<u16>, Vec<u16>) { (sys::wide("TsubasaWindow"), sys::wide("TsubasaColumn"), sys::wide("TsubasaHit")) }

/// Whether a window is one of Tsubasa's columns (what a page's is in).
fn is_column(h: HWND) -> bool {
    let mut name = [0u16; 32];
    let n = unsafe { GetClassNameW(h, &mut name) } as usize;
    class_names().1.strip_suffix(&[0]) == Some(&name[..n])
}

fn register_classes() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let inst = GetModuleHandleW(None).unwrap_or_default();
        let (main, column, hit) = class_names();
        let cursor = LoadCursorW(None, IDC_ARROW).unwrap_or_default();
        let icon = LoadIconW(Some(inst.into()), PCWSTR(1 as _)).unwrap_or_default();
        RegisterClassExW(&WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: CS_DBLCLKS,
            lpfnWndProc: Some(main_proc),
            hInstance: inst.into(),
            hCursor: cursor,
            hIcon: icon,
            hbrBackground: HBRUSH(GetStockObject(BLACK_BRUSH).0),
            lpszClassName: PCWSTR(main.as_ptr()),
            ..Default::default()
        });
        RegisterClassExW(&WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(column_proc),
            hInstance: inst.into(),
            hCursor: cursor,
            hbrBackground: HBRUSH(GetStockObject(WHITE_BRUSH).0),
            lpszClassName: PCWSTR(column.as_ptr()),
            ..Default::default()
        });
        RegisterClassExW(&WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: CS_DBLCLKS,
            lpfnWndProc: Some(hit_proc),
            hInstance: inst.into(),
            hCursor: cursor,
            hbrBackground: HBRUSH(GetStockObject(BLACK_BRUSH).0),
            lpszClassName: PCWSTR(hit.as_ptr()),
            ..Default::default()
        });
    });
}

pub fn win_of(hwnd: HWND) -> Option<&'static Win> {
    let p = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) } as *const Win;
    unsafe { p.as_ref() }
}

impl Tab {
    /// Placed (and shown) afresh at the next frame: its column has another window.
    pub fn unplace(&mut self) {
        self.placed = None;
        self.shown = false;
        self.content = (0, 1);
    }
}

impl Win {
    /// The cursor for what's at a point of one of the other windows, and what that is.
    pub fn set_cursor(&self, which: crate::search::Which, x: f32, y: f32) {
        let h = self.pane_hit(which, x, y);
        unsafe {
            if let Ok(c) = LoadCursorW(None, h.cursor()) {
                SetCursor(Some(c));
            }
        }
    }
    pub fn pane_hit(&self, which: crate::search::Which, x: f32, y: f32) -> Hit {
        let Ok(st) = self.st.try_borrow() else { return Hit::None };
        let pane = match which {
            crate::search::Which::Search => st.search.as_ref().map(|s| &s.pane),
            crate::search::Which::Mini => st.mini.as_ref().map(|m| &m.pane),
        };
        pane.and_then(|p| p.hits.iter().rev().find(|(r, _)| r.contains(x, y)).map(|(_, h)| *h)).unwrap_or(Hit::None)
    }

    /// A new Tsubasa window (hidden; `show` shows it). `x`, `y`, `w`, `h` in device pixels
    /// (CW_USEDEFAULT for x lets Windows place it).
    pub fn create(host: Box<dyn Host>, x: i32, y: i32, w: i32, h: i32) -> Result<Box<Win>> {
        register_classes();
        unsafe {
            let (main, _, _) = class_names();
            let title = sys::wide("Tsubasa");
            let hwnd = CreateWindowExW(
                WINDOW_EX_STYLE(0),
                PCWSTR(main.as_ptr()),
                PCWSTR(title.as_ptr()),
                WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                x,
                y,
                w,
                h,
                None,
                None,
                Some(GetModuleHandleW(None)?.into()),
                None,
            )?;
            // Windows 11's rounded window corners, and the frame's shadow.
            let pref = DWMWCP_ROUND;
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &pref as *const _ as _, std::mem::size_of_val(&pref) as u32);
            let dark: BOOL = true.into();
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark as *const _ as _, std::mem::size_of::<BOOL>() as u32);
            let _ = DwmExtendFrameIntoClientArea(hwnd, &MARGINS { cxLeftWidth: 0, cxRightWidth: 0, cyTopHeight: 1, cyBottomHeight: 0 });
            // Recompute the frame now that WM_NCCALCSIZE takes the caption away.
            let _ = SetWindowPos(hwnd, None, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);

            let dpi = GetDpiForWindow(hwnd).max(96) as f32;
            let scale = dpi / 96.0;
            let mut rc = RECT::default();
            let _ = GetClientRect(hwnd, &mut rc);
            let (pw, ph) = ((rc.right - rc.left).max(1) as u32, (rc.bottom - rc.top).max(1) as u32);
            let g = Gfx::new()?;
            let back = Layer::new(&g, hwnd, false, pw, ph)?;
            let front = Layer::new(&g, hwnd, true, pw, ph)?;
            let (wd, hd) = (pw as f32 / scale, ph as f32 / scale);
            let core = Core::new(wd, hd, scale);
            if core.look().continuous != 0 {
                core.set(1, 1);
            }
            let mut freq = 0i64;
            let _ = QueryPerformanceFrequency(&mut freq);
            let mut now = 0i64;
            let _ = QueryPerformanceCounter(&mut now);
            let look = core.look();
            let st = State {
                hwnd,
                g,
                back,
                front,
                core,
                dpi,
                scale,
                w: wd,
                h: hd,
                tabs: HashMap::new(),
                look,
                pages: vec![],
                all_pages: vec![],
                folds: vec![],
                spaces: vec![],
                ring: None,
                ring_on: None,
                ring_since: None,
                panel: PanelInfo::default(),
                rows: vec![],
                pins: vec![],
                site: None,
                field: Field::default(),
                focus: Focus::Page,
                panel_seen: None,
                panel_shot: 0,
                panel_end: false,
                panel_chip: None,
                ups: HashMap::new(),
                glides: HashMap::new(),
                calm: false,
                pop: None,
                pop_anchor: 0.0,
                pop_card: R::default(),
                pop_below: false,
                switcher: None,
                find: None,
                toast: None,
                ev: Default::default(),
                wall: None,
                wall_blur: None,
                wall_src: None,
                wall_nearest: false,
                wall_for: (0, 0),
                wall_cover: (0, 0),
                wall_made: None,
                theme_icons: false,
                icons_fresh: false,
                pad_at: R::default(),
                pad_dot: 0,
                pin_edit: None,
                wall_key: 0,
                wall_asked: 0,
                grain: None,
                grain_amount: 0.0,
                grips: HashMap::new(),
                grip_left: None,
                hover: Hit::None,
                pressed: Hit::None,
                hits: vec![],
                over_pages: vec![],
                modal: false,
                hit_windows: vec![],
                hit_placed: vec![],
                out: VecDeque::new(),
                last: now,
                freq: freq.max(1),
                maximized: false,
                memory_total: 0,
                wake_next: None,
                float_next: None,
                typeahead: None,
                completion: None,
                lens: Lens::default(),
                dock_at: HashMap::new(),
                dock_row: (0.0, vec![]),
                dock_grab: 0.0,
                dt: 0.0,
                drew_moving: false,
                saved_frozen: false,
                high_surrogate: None,
                peek_raised: None,
                peek: None,
                was_focused: None,
                started: Instant::now(),
                mem_tabs: HashMap::new(),
                drag: None,
                press_at: (0.0, 0.0),
                pointer: (0.0, 0.0),
                pop_field: Field::default(),
                pop_cancel: false,
                picked: vec![],
                pick_anchor: 0,
                prompts: HashMap::new(),
                overview: false,
                zoom: None,
                access: Default::default(),
                icons: HashMap::new(),
                crash: None,
                moving: None,
                fullscreen: None,
                ui: Default::default(),
                ex: Default::default(),
                prefs: Default::default(),
                sheet: None,
                boosts: Default::default(),
                watches: Default::default(),
                agents: Default::default(),
                chat: Default::default(),
                import: None,
                pipe: None,
                notice: None,
                hotkey: Default::default(),
                cut: Default::default(),
                mem: Default::default(),
                rewind: None,
                files: None,
                eases: HashMap::new(),
                devtools: HashMap::new(),
                dev_width: -1.0,
                sides: HashMap::new(),
                side_width: -1.0,
                search: None,
                mini: None,
                hover_since: Instant::now(),
                favs: Default::default(),
                tipped: Hit::None,
            };
            let clock = Clock::start(hwnd);
            let win = Box::new(Win { hwnd, st: RefCell::new(st), host, extras: RefCell::new(None), clock, flush_posted: Cell::new(false), flushing: Cell::new(false) });
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, &*win as *const Win as isize);
            SetTimer(Some(hwnd), TIMER_SAVE, 2000, None);
            win.st.borrow_mut().make_grain();
            win.st.borrow().without();
            win.request();
            Ok(win)
        }
    }

    pub fn show(&self, cmd: SHOW_WINDOW_CMD) {
        unsafe {
            let _ = ShowWindow(self.hwnd, cmd);
            let _ = UpdateWindow(self.hwnd);
        }
        self.request();
    }

    pub fn request(&self) { self.clock.request() }

    /// Runs `f` on the state, makes the calls it queued for the host, and asks for a frame.
    pub fn with<T>(&self, f: impl FnOnce(&mut State) -> T) -> Option<T> {
        let r = self.run(f);
        self.request();
        r
    }

    /// As `with`, without asking for a frame (the frame itself).
    /// As `run`, telling the host nothing and drawing nothing.
    pub fn peek<T>(&self, f: impl FnOnce(&mut State) -> T) -> Option<T> { self.st.try_borrow_mut().ok().map(|mut st| f(&mut st)) }

    fn run<T>(&self, f: impl FnOnce(&mut State) -> T) -> Option<T> {
        let r = {
            let Ok(mut st) = self.st.try_borrow_mut() else { return None };
            let r = f(&mut st);
            st.pump();
            r
        };
        self.post_flush();
        Some(r)
    }

    /// The host hears of what the state queued from the message loop, not from inside whatever
    /// called in: a call from the host (a tab added while Chromium's tab strip is changing) that
    /// called straight back into it (opening the next restored tab) would change the strip
    /// re-entrantly, which Chromium forbids.
    fn post_flush(&self) {
        let queued = self.st.try_borrow().is_ok_and(|st| !st.out.is_empty());
        if queued && !self.flushing.get() && !self.flush_posted.replace(true) {
            unsafe {
                if PostMessageW(Some(self.hwnd), WM_FLUSH, WPARAM(0), LPARAM(0)).is_err() {
                    self.flush_posted.set(false);
                }
            }
        }
    }

    fn flush(&self) {
        self.flush_posted.set(false);
        if self.flushing.replace(true) {
            return;
        }
        self.flush_calls();
        self.flushing.set(false);
        // Calls the host's own calls queued.
        self.post_flush();
    }

    fn flush_calls(&self) {
        loop {
            let next = match self.st.try_borrow_mut() {
                Ok(mut st) => st.out.pop_front(),
                Err(_) => return,
            };
            let Some(o) = next else { return };
            let h = &self.host;
            match o {
                Out::Activate(t, wake) => h.activate(t, wake),
                Out::Close(t) => h.close(t),
                Out::Navigate(t, a) => h.navigate(t, a),
                Out::Open(text, t, p) => {
                    crate::probe::note(|| format!("open '{text}' into {t}"));
                    h.open_text(&text, t, p)
                }
                Out::Restore(u, title, p, asleep) => h.restore(&u, &title, p, asleep),
                Out::Sleep(t) => h.sleep(t),
                Out::Reopen(t, p) => {
                    crate::probe::note(|| format!("reopen {t} into storage {p}"));
                    h.reopen(t, p)
                }
                Out::PanelQuery(q, hist) => h.panel_query(&q, hist),
                Out::History(q, before) => h.history_query(&q, before),
                Out::DeleteHistory(u) => h.delete_history(&u),
                Out::Find(t, text, fwd, next) => h.find(t, &text, fwd, next),
                Out::StopFind(t) => h.stop_find(t),
                Out::BrowserPage(w) => h.browser_page(w),
                Out::Resized(t, w, hh) => h.page_resized(t, w, hh),
                Out::Shown(t, s) => h.page_shown(t, s),
                Out::Permission(t, a) => h.permission_answer(t, a),
                Out::ClearPartition(p) => h.clear_partition(p),
                Out::Ask(what, tab, json) => {
                    crate::probe::note(|| format!("ask {what} {tab} {}", json.chars().take(120).collect::<String>()));
                    let f = self.extras.borrow().clone();
                    if let Some(f) = f {
                        f(what, tab, &json);
                    }
                }
                Out::Closed => h.closed(),
            }
        }
    }

    // --- The browser's side (see host.rs for the other way) ---

    /// A tab and its page window (may be null: the host puts its page into the column itself).
    /// Returns the column window. `append`: at the end of the strip (restoring).
    pub fn add_tab(&self, tab: u64, page: HWND, append: bool, active: bool) -> HWND {
        self.with(|st| st.add_tab(tab, page, append, active)).unwrap_or_default()
    }
    pub fn replace_tab(&self, tab: u64, page: HWND) {
        self.with(|st| {
            if let Some(t) = st.tabs.get_mut(&tab) {
                if !page.is_invalid() {
                    adopt_page(page, t.column);
                }
                t.page = page;
                t.content = (0, 0);
                t.placed = None;
            }
        });
    }
    pub fn remove_tab(&self, tab: u64) {
        self.with(|st| {
            st.core.tab_remove(tab);
            if let Some(t) = st.tabs.remove(&tab) {
                unsafe {
                    if !t.page.is_invalid() && IsWindow(Some(t.page)).as_bool() {
                        let _ = ShowWindow(t.page, SW_HIDE);
                        let _ = SetParent(t.page, None);
                    }
                    let _ = DestroyWindow(t.column);
                }
            }
            st.grips.remove(&tab);
            st.prompts.remove(&tab);
            st.forget_page(tab);
            st.forget_devtools(tab);
            st.boosts.forget(tab);
            st.agent_forget(tab);
            if st.fullscreen.as_ref().is_some_and(|f| f.0 == tab) {
                st.set_fullscreen(tab, false);
            }
        });
    }
    pub fn update_tab(&self, tab: u64, title: Option<&str>, url: Option<&str>, loading: f32, audio: u32) {
        self.with(|st| {
            st.core.tab_update(tab, title, url, loading, audio);
            if let Some(url) = url {
                st.bookmark_at(tab, url);
            }
            // -1: done loading (-2: only the title or address changed).
            if (-1.5..0.0).contains(&loading) {
                st.page_loaded(tab);
                st.check_translated(tab);
                st.boosts_loaded(tab, true);
            } else if url.is_some() {
                // The same page at another address (a site that moves about by script).
                st.boosts_loaded(tab, false);
            }
        });
    }
    /// What the browser can do beyond the basics, and who to ask (extras.rs).
    pub fn set_extras(&self, can: &str, ask: Asker) {
        *self.extras.borrow_mut() = Some(ask);
        self.with(|st| {
            st.ex.can = can.split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
            st.extras_ready();
        });
    }
    /// What a page at `url` runs as it commits (the browser may be asking from inside one of
    /// Tsubasa's own calls).
    pub fn page_script(&self, url: &str) -> Option<String> { self.st.try_borrow().ok().and_then(|st| st.boosts.page_script(url)) }
    /// An answer or news from the browser's extras.
    pub fn answer(&self, what: &str, tab: u64, json: &str) {
        let v = serde_json::from_str(json).unwrap_or(serde_json::Value::Null);
        self.with(|st| st.answered(what, tab, v));
    }
    /// A picture from them (premultiplied BGRA; empty: gone).
    pub fn image(&self, what: &str, key: &str, bgra: &[u8], w: u32, h: u32) { self.with(|st| st.image_in(what, key, bgra, w, h)); }
    /// The menu (or file dialog) asked for, shown while the state is free.
    fn show_menu(&self) {
        if let Some(Some(d)) = self.run(|st| if st.ui.hold { None } else { st.ui.dialog.take() }) {
            if let Some(path) = crate::ui::run_dialog(self.hwnd, &d) {
                self.with(|st| (d.done)(st, path));
            }
            return;
        }
        let Some(Some((items, x, y))) = self.run(|st| if st.ui.hold { None } else { st.ui.menu.take() }) else { return };
        // From the window that has the keyboard, or a click elsewhere wouldn't end it.
        let owner = self.with(|st| st.mini_hwnd().filter(|_| st.mini_front())).flatten().unwrap_or(self.hwnd);
        if let Some(f) = crate::ui::track(owner, &items, x, y) {
            self.with(|st| f(st));
        }
    }
    pub fn set_favicon(&self, tab: u64, bgra: &[u8], w: u32, h: u32) {
        self.with(|st| {
            let b = if bgra.is_empty() { None } else { st.g.bitmap(bgra, w, h) };
            if !bgra.is_empty() {
                st.fav_came(tab, bgra, w, h, b.clone());
            }
            if let Some(t) = st.tabs.get_mut(&tab) {
                t.favicon = b;
            }
        });
    }
    pub fn tab_activated(&self, tab: u64) {
        crate::probe::note(|| format!("tab {tab} activated by the browser"));
        self.with(|st| st.core.tab_activated(tab));
    }
    pub fn tab_opened(&self, tab: u64, opener: u64) {
        self.with(|st| {
            let s = st.core.settings().0;
            let pinned = st.core.pages(true).iter().any(|p| p.id == opener && p.has(PAGE_PINNED));
            crate::probe::note(|| format!("tab_opened {tab} opener {opener} pinned {pinned} peek_pinned {}", s.peek_pinned));
            if opener != 0 && pinned && s.peek_pinned != 0 {
                st.core.tab_float(tab, 1);
            }
            st.agent_adopt(tab, opener);
        });
    }
    /// A site asks for permissions: a card under the page's grip. Answered through the host's
    /// permission_answer (0 block, 1 allow, 2 allow this time, 3 dismissed).
    pub fn show_permission(&self, tab: u64, prompt: Prompt) {
        self.with(|st| {
            if st.prompts.get(&tab).is_some_and(|p| p.app.is_some()) {
                st.ex.held.insert(tab, prompt);
            } else {
                st.prompts.insert(tab, prompt);
            }
        });
    }
    pub fn close_permission(&self, tab: u64) {
        self.with(|st| {
            // (An app's question isn't the browser's to close.)
            st.ex.held.remove(&tab);
            if st.prompts.get(&tab).is_some_and(|p| p.app.is_none()) {
                st.prompts.remove(&tab);
            }
        });
    }
    /// A page's fullscreen (a video, a game): the window fills its screen with that page alone.
    pub fn set_tab_fullscreen(&self, tab: u64, on: bool) { self.with(|st| st.set_fullscreen(tab, on)); }
    pub fn peek_tab(&self, tab: u64) {
        crate::probe::note(|| format!("peek_tab {tab}"));
        self.with(|st| st.core.tab_float(tab, 1));
    }
    pub fn set_tab_asleep(&self, tab: u64, asleep: bool) {
        crate::probe::note(|| format!("tab {tab} {}", if asleep { "asleep" } else { "awake" }));
        self.with(|st| st.core.tab_asleep(tab, asleep));
    }
    pub fn set_tab_partition(&self, tab: u64, partition: u64) {
        crate::probe::note(|| format!("tab {tab} in storage {partition}"));
        self.with(|st| st.core.tab_partition(tab, partition));
    }
    pub fn open_store(&self, path: &str) {
        self.with(|st| {
            st.core.open_store(path);
            st.prefs = crate::prefs::Prefs::open(path);
            st.boosts = crate::boosts::Boosts::open(st.prefs.folder());
            st.prefs_ready();
            st.watches_ready();
            st.folder_ready();
            st.app_icon_ready();
            st.crashes_ready();
            // Windows draws circular corners: macOS's continuous ("squircle") radius is too round
            // for them.
            if st.core.look().continuous != 0 {
                st.core.set(1, 1);
            }
        });
    }
    pub fn save_now(&self) {
        self.with(|st| {
            st.core.save();
            st.cuttings_save();
        });
    }
    pub fn freeze_store(&self, frozen: bool) {
        self.with(|st| {
            if frozen {
                st.core.save();
            }
            st.saved_frozen = frozen;
        });
    }
    pub fn set_suggestions(&self, query: &str, items: &[Suggestion]) { self.with(|st| st.core.panel_suggest(query, items)); }
    pub fn set_history(&self, query: &str, items: &[Suggestion], append: bool, more: bool) {
        self.with(|st| {
            if !st.agent_history(query, items) {
                st.core.panel_history(query, items, append, more);
            }
        });
    }
    pub fn set_find_result(&self, tab: u64, ordinal: i32, count: i32) {
        self.with(|st| {
            if let Some(f) = st.find.as_mut().filter(|f| f.tab == tab) {
                f.ordinal = ordinal;
                f.count = count;
            }
        });
    }
    pub fn set_memory(&self, total: u32, tabs: &[(u64, u32)]) {
        self.with(|st| {
            st.memory_total = total;
            st.core.set_memory(total, tabs);
        });
    }
    pub fn show_history(&self) {
        self.with(|st| {
            st.core.panel_open(false);
            st.core.panel_scope(3);
        });
    }
    pub fn page_overscrolled(&self, dx: f32) {
        self.with(|st| {
            st.core.wheel(dx);
            st.settle_soon();
        });
    }
    pub fn open_external(&self, url: &str) { self.with(|st| st.core.open_mini(url)); }
    /// A key the page didn't take yet (the browser asks first, as the macOS host's event monitor
    /// does): true when Tsubasa took it.
    pub fn page_key(&self, vk: u16) -> bool { self.with(|st| if st.mini_front() { st.mini_pressed(vk) } else { st.key_down(vk, true) }).unwrap_or(false) }
    /// A key going up from the page (the switcher commits when Ctrl goes up).
    pub fn page_key_up(&self, vk: u16) -> bool { self.with(|st| st.key_up(vk)).unwrap_or(false) }
    /// The wheel over a page with Alt held moves the strip (the Mac's Option); with Ctrl too it's
    /// Rewind's.
    fn page_wheel(&self, w: WPARAM, over: HWND) -> bool {
        let there = unsafe { GetAncestor(over, GA_ROOT) } == self.hwnd;
        there && self.with(|st| (!key_down(VK_CONTROL) || st.memory_there()) && { st.wheel((w.0 >> 16) as i16 as f32 / 120.0, 0.0); true }).unwrap_or(false)
    }
    /// A press on a page: its window gets the keyboard. Windows gives it to the outermost window only, and
    /// a page's is inside Tsubasa's: it stayed with the page before, and so did what was typed.
    fn page_pressed(&self, over: HWND) {
        // The window in the column the press is in (a page's, or its DevTools'); a menu or a popup of
        // the page's is a window of its own.
        let mut page = over;
        loop {
            let up = unsafe { GetAncestor(page, GA_PARENT) };
            if up.is_invalid() {
                return;
            }
            if is_column(up) {
                break;
            }
            page = up;
        }
        let has = unsafe { GetFocus() };
        if has == page || unsafe { IsChild(page, has) }.as_bool() {
            return;
        }
        let gives = self.with(|st| {
            // The panel, a popover or a question keeps it; a field beside the page is done with.
            if st.modal || matches!(st.focus, Focus::Panel | Focus::Pop) {
                return false;
            }
            st.ui_blur();
            st.focus = Focus::Page;
            true
        });
        if gives == Some(true) {
            unsafe {
                let _ = SetFocus(Some(page));
            }
        }
    }

    /// Tsubasa's keys before the page's, for pages in this process (Chromium's): a hook on this
    /// thread's messages, the macOS host's event monitor. Keys going to Tsubasa's own window
    /// aren't touched (it handles them itself).
    pub fn hook_keys(&self) {
        KEY_HOOK_WINS.with(|w| w.borrow_mut().push(self as *const Win));
        if KEY_HOOK.with(|k| k.get()) != 0 {
            return;
        }
        unsafe {
            if let Ok(h) = SetWindowsHookExW(WH_GETMESSAGE, Some(key_hook), None, windows::Win32::System::Threading::GetCurrentThreadId()) {
                KEY_HOOK.with(|k| k.set(h.0 as isize));
            }
        }
    }

    /// Whether a top-level window is this one, its mini window or its panel's.
    fn has_window(&self, top: HWND) -> bool {
        top == self.hwnd
            || self.st.try_borrow().is_ok_and(|st| [st.search.as_ref().map(|s| s.pane.hwnd), st.mini.as_ref().map(|m| m.pane.hwnd)].contains(&Some(top)))
    }

    /// Makes this a private window, set up as `main` is; nothing in it is saved. Before its pages.
    pub fn start_private(&self, main: &Win) {
        MAIN_HWND.with(|m| m.set(main.hwnd));
        let Ok(m) = main.st.try_borrow() else { return };
        let prefs = m.prefs.unkept();
        self.with(|st| st.start_private(&m.core, prefs));
        let title = sys::wide("Private \u{2014} Tsubasa");
        unsafe {
            let _ = SetWindowTextW(self.hwnd, PCWSTR(title.as_ptr()));
        }
    }

    pub fn column(&self, tab: u64) -> HWND { self.st.borrow().tabs.get(&tab).map(|t| t.column).unwrap_or_default() }
    /// Where a tab's page is now in the window (device pixels), for tests.
    pub fn tab_frame(&self, tab: u64) -> Option<(i32, i32, i32, i32)> { self.st.borrow().tabs.get(&tab).and_then(|t| t.placed) }
    pub fn focused_tab(&self) -> Option<u64> { self.st.borrow().pages.iter().find(|p| p.has(PAGE_FOCUSED)).map(|p| p.id) }

    /// Runs a frame now (tests).
    pub fn frame_now(&self) {
        let _ = self.run(|st| st.frame());
        crate::access::tell(self.hwnd);
    }

    /// Frames until what comes, goes or glides is where it's going (tests: a picture of it there).
    pub fn settle(&self) {
        for _ in 0..30 {
            self.frame_now();
            if !self.with(|st| st.drew_moving).unwrap_or(false) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(14));
        }
    }

    /// Drives the UI from a script (tests): `key` presses a key, `click` clicks at a point.
    pub fn test_key(&self, vk: u16, ctrl: bool, shift: bool, alt: bool) -> bool {
        self.with(|st| st.key_with(vk, ctrl, shift, alt, true)).unwrap_or(false)
    }
    pub fn test_type(&self, text: &str) {
        self.with(|st| {
            for ch in text.chars() {
                st.char_in(ch);
            }
        });
    }
    pub fn test_click(&self, x: f32, y: f32) {
        self.with(|st| {
            st.mouse_move(x, y);
            st.press(x, y);
            st.release(x, y, false);
        });
    }
    pub fn test_hover(&self, x: f32, y: f32) { self.with(|st| st.mouse_move(x, y)); }
    pub fn test_double_click(&self, x: f32, y: f32) { self.with(|st| st.double_click(x, y)); }
    pub fn test_pick(&self, id: u64, range: bool) { self.with(|st| st.pick(id, range)); }
    pub fn test_picked(&self) -> Vec<u64> { self.st.borrow().picked.clone() }
    /// The regions drawn this frame (tests find controls by them).
    pub fn test_hits(&self) -> Vec<(R, Hit)> { self.st.borrow().hits.clone() }
    pub fn test_panel(&self) -> (PanelInfo, Vec<Row>) {
        let st = self.st.borrow();
        (st.panel.clone(), st.rows.clone())
    }
    pub fn test_pages(&self) -> Vec<Page> { self.st.borrow().pages.clone() }
    pub fn test_pop(&self) -> Option<Pop> { self.st.borrow().pop }
    pub fn test_drag(&self, from: (f32, f32), to: (f32, f32)) {
        self.with(|st| {
            st.mouse_move(from.0, from.1);
            st.press(from.0, from.1);
        });
        for i in 1..=8 {
            let f = i as f32 / 8.0;
            let (x, y) = (from.0 + (to.0 - from.0) * f, from.1 + (to.1 - from.1) * f);
            self.with(|st| {
                st.mouse_move(x, y);
                st.drag(x, y);
            });
            self.frame_now();
        }
        self.with(|st| st.release(to.0, to.1, false));
    }
    pub fn test_overview(&self) -> bool { self.st.borrow().overview }
    /// Each tab's column and page window (the self test checks the page fills its column).
    pub fn test_tab_windows(&self) -> Vec<(u64, HWND, HWND)> { self.st.borrow().tabs.iter().map(|(id, t)| (*id, t.column, t.page)).collect() }
    pub fn test_open_folder(&self, folder: u64) { self.with(|st| st.open_folder(folder)); }
    pub fn test_theme(&self, space: u32) -> Theme { self.st.borrow().core.space_theme(space) }
    pub fn test_spaces(&self) -> Vec<Space> { self.st.borrow().spaces.clone() }
    pub fn test_folds(&self) -> Vec<Fold> { self.st.borrow().folds.clone() }
    pub fn test_fullscreen(&self) -> Option<u64> { self.st.borrow().fullscreen.as_ref().map(|f| f.0) }
    pub fn test_prompts(&self) -> usize { self.st.borrow().prompts.len() }
    /// The menu asked for, held instead of shown: its titles ("Width/Full" one level in).
    pub fn test_menu(&self) -> Vec<String> {
        fn names(items: &[crate::ui::Item], at: &str, out: &mut Vec<String>) {
            for i in items.iter().filter(|i| !i.title.is_empty()) {
                out.push(format!("{at}{}", i.title));
                names(&i.sub, &format!("{at}{}/", i.title), out);
            }
        }
        let mut out = vec![];
        if let Some((items, ..)) = &self.st.borrow().ui.menu {
            names(items, "", &mut out);
        }
        out
    }
    pub fn test_hold_menus(&self, on: bool) { self.with(|st| st.ui.hold = on); }
    pub fn test_menu_pick(&self, path: &str) -> bool {
        fn find(items: &[crate::ui::Item], path: &str) -> Option<crate::ui::Act> {
            items.iter().find_map(|i| match path.strip_prefix(i.title.as_str()) {
                Some("") => i.act.clone(),
                Some(rest) if rest.starts_with('/') => find(&i.sub, &rest[1..]),
                _ => None,
            })
        }
        self.with(|st| {
            let act = st.ui.menu.take().and_then(|(items, ..)| find(&items, path));
            act.map(|f| f(st)).is_some()
        })
        .unwrap_or(false)
    }
    pub fn test_right_click(&self, x: f32, y: f32) { self.with(|st| st.right_click(x, y, 0, 0)); }
    /// Clicks one of ui.rs's controls by its name; false when it isn't there (or is scrolled away).
    pub fn test_act(&self, name: &str) -> bool {
        let k = crate::ui::key(name);
        let there = self.st.borrow().hits.iter().chain(self.st.borrow().mini.iter().filter(|m| m.tab != 0).flat_map(|m| &m.pane.hits)).any(|(r, h)| matches!(h, Hit::Act(x) | Hit::Edit(x) if *x == k) && r.h > 0.0);
        if there {
            self.with(|st| if st.hits.iter().any(|(_, h)| *h == Hit::Edit(k)) { st.ui_focus(k) } else { st.ui_click(k) });
        }
        there
    }
    pub fn test_wheel(&self, x: f32, y: f32, by: f32) { self.with(|st| st.ui_wheel(x, y, by)); }
    pub fn test_settings(&self, page: &str) { self.with(|st| st.open_settings(page)); }
    pub fn test_state<T>(&self, f: impl FnOnce(&mut State) -> T) -> Option<T> { self.with(f) }
    pub fn test_with<T>(&self, f: impl FnOnce(&mut State) -> T) -> Option<T> { self.with(|st| f(st)) }
    pub fn test_core<T>(&self, f: impl FnOnce(&Core) -> T) -> Option<T> { self.with(|st| f(&st.core)) }
    pub fn size_dip(&self) -> (f32, f32) {
        let st = self.st.borrow();
        (st.w, st.h)
    }
}

thread_local! {
    static KEY_HOOK: std::cell::Cell<isize> = const { std::cell::Cell::new(0) };
    /// The windows whose pages' keys it sees, the main one first.
    static KEY_HOOK_WINS: RefCell<Vec<*const Win>> = const { RefCell::new(Vec::new()) };
}

thread_local! {
    /// The main window, for its private ones.
    static MAIN_HWND: Cell<HWND> = const { Cell::new(HWND(std::ptr::null_mut())) };
}

/// The main window's settings, from a private one (they're the main one's; it follows them as it opens).
pub fn main_settings(section: usize) {
    let main = MAIN_HWND.with(|m| m.get());
    unsafe {
        if IsIconic(main).as_bool() {
            let _ = ShowWindow(main, SW_RESTORE);
        }
        let _ = SetForegroundWindow(main);
        let _ = PostMessageW(Some(main), WM_SETTINGS, WPARAM(section), LPARAM(0));
    }
}

unsafe extern "system" fn key_hook(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && w.0 as u32 == PM_REMOVE.0 {
        let msg = unsafe { &mut *(l.0 as *mut MSG) };
        // The window the page is in; the main one for what's in neither.
        let top = unsafe { GetAncestor(msg.hwnd, GA_ROOT) };
        let win = KEY_HOOK_WINS.with(|w| {
            let w = w.borrow();
            w.iter().find(|p| unsafe { p.as_ref() }.is_some_and(|win| win.has_window(top))).or(w.first()).and_then(|p| unsafe { p.as_ref() })
        });
        if let Some(win) = win {
            // Tsubasa's own windows (the browser's, the panel's, the mini window's) take theirs themselves.
            let ours = msg.hwnd == win.hwnd || unsafe { GetWindowLongPtrW(msg.hwnd, GWLP_USERDATA) } == win as *const Win as isize;
            let taken = match msg.message {
                WM_KEYDOWN | WM_SYSKEYDOWN if !ours => win.page_key(msg.wParam.0 as u16),
                WM_KEYUP | WM_SYSKEYUP if !ours => win.page_key_up(msg.wParam.0 as u16),
                WM_MOUSEWHEEL if !ours && key_down(VK_MENU) => win.page_wheel(msg.wParam, msg.hwnd),
                WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_POINTERDOWN if !ours => {
                    win.page_pressed(msg.hwnd);
                    false
                }
                _ => false,
            };
            if taken {
                // The page never sees it.
                msg.message = WM_NULL;
            }
        }
    }
    unsafe { CallNextHookEx(None, code, w, l) }
}

impl Drop for Win {
    fn drop(&mut self) {
        crate::probe::gone(self);
        let last = KEY_HOOK_WINS.with(|w| {
            let mut w = w.borrow_mut();
            w.retain(|p| *p != self as *const Win);
            w.is_empty()
        });
        KEY_HOOK.with(|k| {
            if k.get() != 0 && last {
                unsafe {
                    let _ = UnhookWindowsHookEx(HHOOK(k.get() as *mut _));
                }
                k.set(0);
            }
        });
        self.clock.stop();
        unsafe {
            // The other windows first: the mini window's column goes with it.
            let st = self.st.get_mut();
            for h in [st.search.as_ref().map(|s| s.pane.hwnd), st.mini.as_ref().map(|m| m.pane.hwnd)].into_iter().flatten() {
                SetWindowLongPtrW(h, GWLP_USERDATA, 0);
                let _ = DestroyWindow(h);
            }
            SetWindowLongPtrW(self.hwnd, GWLP_USERDATA, 0);
            let _ = DestroyWindow(self.hwnd);
        }
    }
}

impl State {
    /// The browser said what it can do: what depends on it starts.
    fn extras_ready(&mut self) {
        self.ask_host("engines", 0, serde_json::json!({}));
        self.ask_host("shield-off", 0, serde_json::json!({"sites": self.core.shield_off_sites(), "on": self.core.settings().0.shield != 0}));
        self.links_said();
        self.files_ready();
        self.everyday_ready();
        self.folder_ready();
    }

    /// What needs both the browser's word on what it can do and the profile's folder (either may
    /// come first): the shield's lists, agents.
    fn folder_ready(&mut self) {
        if self.can("shield") {
            if let Some(f) = self.prefs.folder() {
                crate::shield::start(f.join("Shield"));
            }
        }
        self.agents_listen();
        self.memory_ready();
        self.cuttings_ready();
    }

    /// The browser follows links itself: whether Shift opens them in Peek is told to it.
    pub fn links_said(&mut self) { self.ask_host("links", 0, serde_json::json!({"peekShift": self.core.settings().0.peek_shift != 0})) }

    /// Agents can reach Tsubasa once it's known where things are kept and that pages can be driven.
    fn agents_listen(&mut self) {
        if self.pipe.is_none() && self.agents_there() && self.prefs.folder().is_some() {
            self.pipe = crate::pipe::listen(self.hwnd, WM_AGENT);
            self.agents.running = self.pipe.is_some();
        }
    }

    fn agents_asked(&mut self) {
        while let Some(r) = self.pipe.as_ref().and_then(|p| p.try_recv().ok()) {
            self.agent_request(r.name, r.json, r.reply);
        }
    }

    /// This PC's preferences changed (or were read).
    pub fn prefs_ready(&mut self) {
        self.hotkey_ready();
    }

    /// `to`, reached smoothly over the next frames (`k` names the value; `speed` per second). New
    /// ones start there.
    pub fn ease(&mut self, k: u64, to: f32, speed: f32) -> f32 {
        let dt = self.dt;
        let v = self.eases.entry(k).or_insert(to);
        *v += (to - *v) * (1.0 - (-speed * dt).exp());
        if (*v - to).abs() < 0.004 * to.abs().max(1.0) {
            *v = to;
        } else {
            self.drew_moving = true;
        }
        *v
    }
    /// 0 to 1 while something is so and back while it isn't, quicker or slower each way.
    pub fn toward(&mut self, k: u64, on: bool, up: f32, down: f32) -> f32 {
        let v = self.eases.get(&k).copied().unwrap_or(0.0);
        let to = if on { 1.0 } else { 0.0 };
        if v == to {
            return v;
        }
        let v = v + (to - v) * (1.0 - (-self.dt * if on { up } else { down }).exp());
        if (v - to).abs() >= 0.01 {
            self.eases.insert(k, v);
            self.drew_moving = true;
            return v;
        }
        if on {
            self.eases.insert(k, 1.0);
        } else {
            self.eases.remove(&k);
        }
        to
    }
    /// How lit a control is by the pointer: the Mac's fades in over 0.08 s and out over 0.18 s.
    pub fn lit(&mut self, h: Hit) -> f32 {
        let on = self.hover == h && !matches!(self.pressed, Hit::Slide(_)) && self.drag.is_none();
        self.toward(hit_key(h, 1), on, 40.0, 18.0)
    }
    /// The same as it is, without moving it.
    pub fn lit_now(&self, h: Hit) -> f32 { self.eased(hit_key(h, 1)) }
    /// How far down it's pressed.
    pub fn held(&mut self, h: Hit) -> f32 {
        let on = h != Hit::None && self.pressed == h && self.hover == h && self.drag.is_none();
        self.toward(hit_key(h, 2), on, 45.0, 20.0)
    }
    /// Where a value is now, without moving it.
    pub fn eased(&self, k: u64) -> f32 { self.eases.get(&k).copied().unwrap_or(0.0) }
    /// Forgets where a value was: it starts at its place next time.
    pub fn unease(&mut self, k: u64) { self.eases.remove(&k); }

    pub fn px(&self, v: f32) -> i32 { (v * self.scale).round() as i32 }

    /// A window for a page (or its tools) to sit in, under the others.
    pub fn new_column(&self) -> HWND {
        let (_, column_class, _) = class_names();
        let column = unsafe {
            CreateWindowExW(
                WS_EX_NOPARENTNOTIFY,
                PCWSTR(column_class.as_ptr()),
                PCWSTR::null(),
                WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
                0,
                0,
                1,
                1,
                Some(self.hwnd),
                None,
                Some(GetModuleHandleW(None).unwrap_or_default().into()),
                None,
            )
            .unwrap_or_default()
        };
        unsafe {
            let _ = SetWindowPos(column, Some(HWND_BOTTOM), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
        column
    }

    fn add_tab(&mut self, tab: u64, page: HWND, append: bool, active: bool) -> HWND {
        if let Some(t) = self.tabs.get(&tab) {
            return t.column;
        }
        let column = self.new_column();
        if !page.is_invalid() {
            adopt_page(page, column);
        }
        crate::probe::note(|| format!("add_tab {tab} append {append} active {active} float_next {:?}", self.float_next));
        self.tabs.insert(tab, Tab { column, page, placed: None, content: (0, 0), shown: false, favicon: None });
        self.core.tab_add(tab, append, active);
        if let Some(f) = self.float_next.take() {
            self.core.tab_float(tab, f);
        }
        self.undo_tab_came();
        // An extension put its page in the private window it opened: no search over it.
        if std::mem::take(&mut self.ev.waiting) && self.panel.open && self.field.chars.is_empty() {
            self.core.panel_close();
        }
        column
    }

    fn make_grain(&mut self) {
        // The Mac's tile: white or black by the noise, as strong as it is far from the middle, so
        // it neither lightens nor greys what's under it.
        let n = 512u32;
        let mut px = vec![0u8; (n * n * 4) as usize];
        let mut seed = 0x9e37_79b9u32;
        for p in px.chunks_exact_mut(4) {
            seed ^= seed << 13;
            seed ^= seed >> 17;
            seed ^= seed << 5;
            let v = (seed & 0xffff) as f32 / 65535.0 - 0.5;
            let a = (v.abs() * 2.0 * 255.0).min(255.0) as u8;
            p[..3].fill(if v > 0.0 { a } else { 0 });
            p[3] = a;
        }
        self.grain = self.g.bitmap(&px, n, n);
    }

    pub fn current_space(&self) -> u32 { self.spaces.iter().position(|s| s.current).unwrap_or(0) as u32 }

    pub fn strip_top(&self) -> f32 { if self.look.bar_top != 0 { self.look.band } else { 0.0 } }
    pub fn strip_h(&self) -> f32 { self.h - self.look.band }
    pub fn bar_y(&self) -> f32 { if self.look.bar_top != 0 { 0.0 } else { self.h - self.look.band } }

    /// Where a page shows this frame (window DIPs, on whole device pixels: its window's exact
    /// rectangle, so the corners and the ring drawn round it meet it with no seam), or None when
    /// it's hidden.
    pub fn page_frame(&self, p: &Page) -> Option<R> { self.page_frame_dips(p).map(|r| self.snap(r)) }

    /// `r` moved out to whole device pixels, as `place` puts a window there.
    pub fn snap(&self, r: R) -> R {
        let s = self.scale;
        let (x, y) = ((r.x * s).round(), (r.y * s).round());
        let (rr, b) = ((r.right() * s).round(), (r.bottom() * s).round());
        R::new(x / s, y / s, (rr - x).max(1.0) / s, (b - y).max(1.0) / s)
    }

    fn page_frame_dips(&self, p: &Page) -> Option<R> {
        if let Some((id, ..)) = &self.fullscreen {
            return (*id == p.id).then(|| R::new(0.0, 0.0, self.w, self.h));
        }
        // (The mini window's page is in a window of its own: mini.rs.)
        if p.has(PAGE_FOLDED) || p.has(PAGE_MINI) || !p.has(PAGE_VISIBLE) && !p.has(PAGE_PEEK) {
            return None;
        }
        if p.has(PAGE_PEEK) {
            return Some(self.peek_rect());
        }
        let r = crate::aurora::shrunk(p, R::from(p.rect));
        (r.w > 1.0 && r.h > 1.0 && r.right() > 0.0 && r.x < self.w).then_some(r)
    }

    pub fn hit_at(&self, x: f32, y: f32) -> Hit {
        self.hits.iter().rev().find(|(r, _)| r.contains(x, y)).map_or(Hit::None, |(_, h)| *h)
    }

    // --- Each frame ---

    fn frame(&mut self) {
        let t0 = Instant::now();
        let mut now = 0i64;
        unsafe {
            let _ = QueryPerformanceCounter(&mut now);
        }
        // After a rest, the first frame is one frame's worth (not a jump into what starts moving).
        let gone = ((now - self.last) as f64 / self.freq as f64) as f32;
        let dt = if gone > 0.12 { 1.0 / 60.0 } else { gone.clamp(0.0, 1.0 / 20.0) };
        self.last = now;
        self.dt = dt;
        self.drew_moving = false;
        self.calm = sys::calm();
        let bits = self.core.tick(dt);
        self.pump();
        self.closed_said();
        self.read();
        let local = self.animate(dt);
        self.ask_wallpaper();
        self.mini_sync();
        self.place();
        self.place_devtools();
        self.compose_wall();
        self.draw_back();
        self.draw_front();
        self.draw_search();
        self.draw_mini();
        unsafe {
            let _ = self.g.dcomp.Commit();
        }
        self.place_hits();
        if bits & 1 != 0 || local || self.drew_moving {
            self.want_frame();
        }
        if let Some(path) = debug_frames() {
            use std::io::Write;
            if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
                let loading: Vec<f32> = self.pages.iter().map(|p| p.loading).collect();
                let _ = writeln!(f, "{:.3} ms {:.3} bits {bits} local {local} loading {loading:?} modal {}", self.started.elapsed().as_secs_f32(), t0.elapsed().as_secs_f64() * 1000.0, self.modal);
            }
        }
    }

    fn want_frame(&mut self) {
        // The clock is outside the state; the window asks through a message.
        unsafe {
            let _ = PostMessageW(Some(self.hwnd), WM_FRAME + 10, WPARAM(0), LPARAM(0));
        }
    }

    /// The core's lists and positions, owned, for this frame.
    pub fn read(&mut self) {
        let was_open = self.panel.open;
        self.look = self.core.look();
        let was = self.focused_id();
        self.pages = self.core.pages(false);
        // The page the focus left is still on screen: its picture is kept for the switcher.
        if was.is_some() && was != self.focused_id() {
            self.was_focused = was;
        }
        self.peek_read();
        if let Some(id) = was.filter(|id| self.focused_id() != Some(*id)) {
            self.refresh_picture(id);
        }
        self.folds = self.core.folds();
        self.spaces = self.core.spaces();
        self.ring = self.core.ring().map(R::from);
        let front = self.pages.iter().find(|p| p.has(PAGE_FOCUSED)).map(|p| p.id);
        if front != self.ring_on {
            // (The first page's is just there.)
            self.ring_since = (self.ring_on.is_some() && front.is_some()).then(Instant::now);
            self.ring_on = front;
        }
        self.panel = self.core.panel_info();
        if self.panel.open {
            self.rows = self.core.panel_rows();
            self.pins = if self.panel.show_pins { self.core.pins() } else { vec![] };
            self.pin_icons();
            self.site = self.core.panel_site();
            self.completion = self.core.panel_completion();
            if !was_open {
                // Opened (⌘T, ⌘L, ⌘Y, a click): the field takes the keyboard.
                self.field.set(&self.panel.query, self.panel.addr != 0);
                if let Some((since, text)) = self.typeahead.take() {
                    if !text.is_empty() && since.elapsed().as_secs_f32() < 3.0 && self.panel.query.is_empty() {
                        if let Edit::Changed = self.field.insert(&text) {
                            self.core.panel_set_query(&self.field.text());
                        }
                    }
                }
                (self.panel_seen, self.panel_shot) = (None, 0);
                for k in [0x1e4, 0x1e5] {
                    self.unglide(crate::ui::key("panel/scope") ^ k);
                }
                if self.panel.addr != 0 {
                    self.ask_host("site", self.panel.addr, serde_json::json!({}));
                }
                self.focus = Focus::Panel;
                self.pop = None;
                self.core.hold_panel(false);
                if !self.searching() {
                    unsafe {
                        let _ = SetFocus(Some(self.hwnd));
                    }
                }
                if self.panel.addr == 0 {
                    let link = sys::clipboard_link(self.hwnd);
                    self.core.panel_clipboard(link.as_deref());
                }
            } else if self.panel.query != self.field.text() {
                self.field.set(&self.panel.query, false);
            }
        } else {
            if was_open {
                self.rows.clear();
                self.pin_done(false);
                let elsewhere = self.searching() && self.core.panel_went() == 0;
                self.search_done();
                if self.focus == Focus::Panel {
                    self.focus = Focus::Page;
                }
                if self.focus == Focus::Page && !elsewhere {
                    // The keyboard back to the page (it stayed on this window while the panel had it).
                    if let Some(id) = self.focused_id() {
                        self.out.push_back(Out::Activate(id, false));
                    }
                }
            }
        }
        if self.switcher.is_some() || self.pop.is_some() || self.overview || self.panel.open {
            self.all_pages = self.core.pages(true);
        }
    }

    /// Tsubasa's own animations (grips opening). True while any moves.
    fn animate(&mut self, dt: f32) -> bool {
        let mut moving = false;
        let hover_tab = match self.hover {
            Hit::Grip(t)
            | Hit::GripMove(t)
            | Hit::GripBack(t)
            | Hit::GripForward(t)
            | Hit::GripReload(t)
            | Hit::GripWidth(t)
            | Hit::GripPin(t)
            | Hit::GripClose(t)
            | Hit::GripAddress(t)
            | Hit::GripSite(t)
            | Hit::GripBoosts(t)
            | Hit::GripDev(t) => Some(t),
            // What's new on the page, in its grip.
            Hit::Act(k) => self.pages.iter().map(|p| p.id).find(|id| crate::ui::key(&format!("news/{id}")) == k),
            _ => if let Some(Pop::Site(t)) = self.pop { Some(t) } else { None },
        };
        if let Some(t) = hover_tab {
            self.grip_left = Some((t, Instant::now()));
        }
        let ids: Vec<u64> = self.pages.iter().map(|p| p.id).collect();
        self.grips.retain(|id, _| ids.contains(id));
        for id in ids {
            // The pointer gone, it stays a moment (tsubasa_strip.mm: 0.25 s).
            let lately = self.grip_left.is_some_and(|(t, at)| t == id && at.elapsed().as_secs_f32() < 0.25);
            let want = if lately || self.find.as_ref().is_some_and(|f| f.tab == id) { 1.0 } else { 0.0 };
            let v = self.grips.entry(id).or_insert(0.0);
            if *v != want {
                *v += (want - *v) * (1.0 - (-dt * if want > *v { 17.0 } else { 23.0 }).exp());
                if (*v - want).abs() < 0.004 {
                    *v = want;
                }
                moving = true;
            }
            moving |= lately && Some(id) != hover_tab;
        }
        if let Some((_, t)) = &self.toast {
            if t.elapsed().as_secs_f32() > 1.8 {
                self.toast = None;
            }
            moving = true;
        }
        moving || self.pages.iter().any(|p| p.loading >= 0.0)
    }

    fn ask_wallpaper(&mut self) {
        let (w, h) = (self.back.size.0, self.back.size.1);
        let known = self.wall_asked;
        let (key, job) = self.core.wallpaper(w, h, self.scale, known);
        if let Some(job) = job {
            self.wall_asked = key;
            let hwnd = self.hwnd.0 as isize;
            std::thread::Builder::new()
                .name("tsubasa-wallpaper".into())
                .spawn(move || {
                    let r = job.render(|p, w, h| sys::decode_image(p, w, h));
                    let b = Box::new((key, r));
                    unsafe {
                        let _ = PostMessageW(Some(HWND(hwnd as *mut _)), WM_WALLPAPER, WPARAM(0), LPARAM(Box::into_raw(b) as isize));
                    }
                })
                .ok();
        }
    }

    fn wallpaper_done(&mut self, key: u64, r: Rendered) {
        if key != self.wall_asked {
            return;
        }
        self.wall_key = key;
        self.wall_src = self.g.bitmap(&r.bgra, r.w, r.h);
        self.wall_nearest = r.nearest;
        self.wall_for = r.size;
        self.wall_cover = (r.w * r.divide, r.h * r.divide);
        self.wall_made = None;
        self.grain_amount = r.grain;
    }

    /// The wallpaper as it shows, at the window's size: the render, its grain, and the space's
    /// darkness over both (the Mac's layers). Made once and drawn wherever the wallpaper shows (under
    /// the pages, in their corners, through the glass), so those all match.
    fn compose_wall(&mut self) {
        let (w, h) = (self.px(self.w).max(1) as u32, self.px(self.h).max(1) as u32);
        let dim = self.look.dim.clamp(0.0, 1.0) * 0.85;
        let made = (self.wall_key, dim, w, h);
        let Some(src) = self.wall_src.clone().filter(|_| self.wall_made != Some(made)) else { return };
        let all = R::new(0.0, 0.0, w as f32, h as f32);
        // One made for this size covers it exactly, each dither cell on whole pixels. Another's (the
        // window is being resized) is stretched until its own comes.
        let fits = self.wall_for == (w, h);
        let to = if fits { R::new(0.0, 0.0, self.wall_cover.0 as f32, self.wall_cover.1 as f32) } else { all };
        let Some(b) = self.g.picture(w, h, || {
            self.g.draw_bitmap(&src, to, 1.0, self.wall_nearest && fits);
            if let Some(t) = self.grain.as_ref().filter(|_| self.grain_amount > 0.0) {
                // tsubasa_strip.mm: ±0.07 × grain at mid-grey.
                self.g.tile(t, all, (self.grain_amount * 0.14).min(1.0));
            }
            if dim > 0.0 {
                self.g.fill(all, C::black(dim));
            }
        }) else {
            return;
        };
        if self.wall_made.is_none_or(|m| (m.0, m.1) != (made.0, made.1)) {
            self.wall_blur = self.g.blurred(&b, 60.0 * self.scale);
        }
        self.wall = Some(b);
        self.wall_made = Some(made);
    }

    /// Places the page windows where the core says (only those that moved).
    fn place(&mut self) {
        let mut want: HashMap<u64, (R, f32)> = HashMap::new();
        for p in &self.pages {
            // (A page Peek opens comes once its card is there.)
            if let Some(r) = self.page_frame(p).filter(|_| !(p.has(PAGE_PEEK) && self.peek_coming())) {
                let full = self.fullscreen.as_ref().is_some_and(|f| f.0 == p.id);
                let cw = if full || p.has(PAGE_PEEK) { r.w } else { p.content_w.max(r.w) };
                want.insert(p.id, (r, cw));
            }
        }
        // A page in Peek sits over the strip's.
        let floating = self.fullscreen.as_ref().map(|f| f.0).or_else(|| self.pages.iter().find(|p| p.has(PAGE_PEEK)).map(|p| p.id));
        let mini = self.mini_body();
        let scale = self.scale;
        let gap = self.look.gap;
        let unseen = (((self.w / 2.0 - 1.5 * gap) * scale).round() as i32, ((self.strip_h() - 2.0 * gap) * scale).round() as i32);
        let mut outs = vec![];
        let mut resize_pages: Vec<(HWND, (i32, i32))> = vec![];
        unsafe {
            let Ok(mut dwp) = BeginDeferWindowPos(self.tabs.len() as i32 * 2 + 1) else { return };
            for (id, t) in self.tabs.iter_mut() {
                if let Some((_, (x, y, w, h))) = mini.filter(|m| m.0 == *id) {
                    // In the mini window (another parent: not in this batch).
                    if t.placed != Some((x, y, w, h)) || !t.shown {
                        let _ = SetWindowPos(t.column, None, x, y, w, h, SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW | SWP_NOCOPYBITS);
                        t.placed = Some((x, y, w, h));
                    }
                    if t.content != (w, h) {
                        t.content = (w, h);
                        if !t.page.is_invalid() {
                            resize_pages.push((t.page, (w, h)));
                        }
                        outs.push(Out::Resized(*id, w, h));
                    }
                    if !t.shown {
                        t.shown = true;
                        outs.push(Out::Shown(*id, true));
                    }
                    continue;
                }
                match want.get(id) {
                    Some((r, cw)) => {
                        let x = (r.x * scale).round() as i32;
                        let y = (r.y * scale).round() as i32;
                        let w = ((r.right() * scale).round() as i32 - x).max(1);
                        let h = ((r.bottom() * scale).round() as i32 - y).max(1);
                        let place = (x, y, w, h);
                        if t.placed != Some(place) || !t.shown {
                            let flags = SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW | SWP_NOCOPYBITS;
                            if let Ok(d) = DeferWindowPos(dwp, t.column, None, x, y, w, h, flags) {
                                dwp = d;
                            }
                            t.placed = Some(place);
                        }
                        // Never narrower than its column (rounding apart): the column's own
                        // background would show down its right edge.
                        let content = (((cw * scale).round() as i32).max(w), h);
                        if t.content != content {
                            t.content = content;
                            if !t.page.is_invalid() {
                                // Not in the deferred batch: every window in one must have the same
                                // parent, and a page's parent is its column (Windows drops the
                                // whole batch otherwise).
                                resize_pages.push((t.page, content));
                            }
                            outs.push(Out::Resized(*id, content.0, content.1));
                        }
                        if !t.shown {
                            t.shown = true;
                            outs.push(Out::Shown(*id, true));
                        }
                    }
                    None => {
                        if t.shown {
                            t.shown = false;
                            if let Ok(d) = DeferWindowPos(dwp, t.column, None, 0, 0, 0, 0, SWP_HIDEWINDOW | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE) {
                                dwp = d;
                            }
                            outs.push(Out::Shown(*id, false));
                        }
                        // Never shown yet (an agent's, in a space behind): as big as a new page is,
                        // or it would be laid out, read and clicked at one pixel square.
                        if t.content == (0, 0) && unseen.0 > 1 && unseen.1 > 1 {
                            t.content = unseen;
                            let _ = SetWindowPos(t.column, None, 0, 0, unseen.0, unseen.1, SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOZORDER);
                            if !t.page.is_invalid() {
                                resize_pages.push((t.page, unseen));
                            }
                            outs.push(Out::Resized(*id, unseen.0, unseen.1));
                        }
                    }
                }
            }
            let _ = EndDeferWindowPos(dwp);
            for (page, (w, h)) in resize_pages {
                let _ = SetWindowPos(page, None, 0, 0, w.max(1), h.max(1), SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOCOPYBITS);
            }
            if floating != self.peek_raised {
                self.peek_raised = floating;
                if let Some(t) = floating.and_then(|id| self.tabs.get(&id)) {
                    let _ = SetWindowPos(t.column, Some(HWND_TOP), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
                for h in &self.hit_windows {
                    let _ = SetWindowPos(*h, Some(HWND_TOP), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
        }
        self.out.extend(outs);
    }

    /// Hit windows over the pages wherever the chrome takes the pointer.
    fn place_hits(&mut self) {
        let rects: Vec<R> = if self.modal { vec![R::new(0.0, 0.0, self.w, self.h)] } else { self.over_pages.clone() };
        let (_, _, hit_class) = class_names();
        while self.hit_windows.len() < rects.len() {
            let h = unsafe {
                CreateWindowExW(
                    WS_EX_LAYERED | WS_EX_NOPARENTNOTIFY,
                    PCWSTR(hit_class.as_ptr()),
                    PCWSTR::null(),
                    WS_CHILD | WS_CLIPSIBLINGS,
                    0,
                    0,
                    1,
                    1,
                    Some(self.hwnd),
                    None,
                    Some(GetModuleHandleW(None).unwrap_or_default().into()),
                    None,
                )
                .unwrap_or_default()
            };
            unsafe {
                // Almost transparent: invisible, yet it takes the pointer.
                let _ = SetLayeredWindowAttributes(h, COLORREF(0), 1, LWA_ALPHA);
                SetWindowLongPtrW(h, GWLP_USERDATA, GetWindowLongPtrW(self.hwnd, GWLP_USERDATA));
            }
            self.hit_windows.push(h);
            self.hit_placed.push(None);
        }
        for (i, h) in self.hit_windows.iter().enumerate() {
            let want = rects.get(i).map(|r| {
                let x = self.px(r.x);
                let y = self.px(r.y);
                (x, y, self.px(r.right()) - x, self.px(r.bottom()) - y)
            });
            if self.hit_placed[i] == want {
                continue;
            }
            self.hit_placed[i] = want;
            unsafe {
                match want {
                    Some((x, y, w, hh)) => {
                        let _ = SetWindowPos(*h, Some(HWND_TOP), x, y, w.max(1), hh.max(1), SWP_NOACTIVATE | SWP_SHOWWINDOW);
                    }
                    None => {
                        let _ = ShowWindow(*h, SW_HIDE);
                    }
                }
            }
        }
    }

    fn draw_back(&mut self) {
        let (w, h) = (self.px(self.w).max(1) as u32, self.px(self.h).max(1) as u32);
        self.back.resize(w, h);
        if !self.back.begin(&self.g, self.dpi) {
            return;
        }
        crate::draw::back(self);
        self.back.end(&self.g);
    }

    fn draw_front(&mut self) {
        let (w, h) = (self.px(self.w).max(1) as u32, self.px(self.h).max(1) as u32);
        self.front.resize(w, h);
        if !self.front.begin(&self.g, self.dpi) {
            return;
        }
        self.hits.clear();
        self.over_pages.clear();
        self.ui.begin();
        // (The words under the pages were drawn before: they're the wallpaper's.)
        if let Some(said) = self.g.said.borrow_mut().as_mut() {
            said.clear();
        }
        crate::draw::front(self);
        self.front.end(&self.g);
        self.gather_access();
    }

    fn resized(&mut self) {
        let mut rc = RECT::default();
        unsafe {
            let _ = GetClientRect(self.hwnd, &mut rc);
            self.maximized = IsZoomed(self.hwnd).as_bool();
        }
        let (pw, ph) = ((rc.right - rc.left).max(1), (rc.bottom - rc.top).max(1));
        self.w = pw as f32 / self.scale;
        self.h = ph as f32 / self.scale;
        self.core.resize(self.w, self.h, self.scale);
        self.back.resize(pw as u32, ph as u32);
        self.front.resize(pw as u32, ph as u32);
    }

    // --- The core's requests ---

    /// Takes the core's requests: the browser's go to the host, the window's own are shown here.
    pub fn pump(&mut self) {
        while let Some(c) = (!self.undo_waits()).then(|| self.core.command()).flatten() {
            match c.kind {
                1 => {
                    let wake = self.wake_next.take() == Some(c.id) || self.core.settings().0.wake_on_focus != 0;
                    self.out.push_back(Out::Activate(c.id, wake));
                    if self.focus == Focus::Page {
                        // The page gets the keyboard (the host gives its window focus).
                    }
                }
                2 => self.out.push_back(Out::Close(c.id)),
                3 => self.out.push_back(Out::Navigate(c.id, 0)),
                4 => self.out.push_back(Out::Navigate(c.id, 1)),
                5 => self.out.push_back(Out::Navigate(c.id, 2)),
                6 => {
                    if c.text.is_empty() && c.id == 0 {
                        self.typeahead = Some((std::time::Instant::now(), String::new()));
                    }
                    self.out.push_back(Out::Open(c.text, c.id, c.partition))
                }
                7 => self.out.push_back(Out::PanelQuery(c.text, c.id == 1)),
                8 => self.out.push_back(Out::Restore(c.text, c.title, c.partition, c.id == 1)),
                9 => self.sleep_pictured(c.id),
                10 => self.show(c.id as u32),
                11 => {
                    self.float_next = Some(2);
                    self.out.push_back(Out::Open(c.text, 0, c.partition));
                }
                12 => self.out.push_back(Out::History(c.text, c.id as f64 / 1000.0)),
                13 => self.out.push_back(Out::DeleteHistory(c.text)),
                14 => self.out.push_back(Out::Reopen(c.id, c.partition)),
                15 => self.ask_host("bookmarks", 0, serde_json::json!({"query": c.text})),
                16 => self.remove_bookmark(&c.text),
                17 => self.undo_close(c.text, c.partition, c.id == 1),
                _ => {}
            }
        }
    }

    pub fn focused_id(&self) -> Option<u64> { self.pages.iter().find(|p| p.has(PAGE_FOCUSED)).map(|p| p.id) }

    pub fn toast(&mut self, text: &str) { self.toast = Some((text.to_string(), Instant::now())); }

    pub fn open_pop(&mut self, p: Pop) {
        self.pop = Some(p);
        self.core.hold_panel(true);
        if let Some(x) = self.hits.iter().find(|(_, h)| match p {
            Pop::Spaces => *h == Hit::Space,
            Pop::Settings => *h == Hit::Settings,
            Pop::Memory => *h == Hit::Memory,
            Pop::Downloads => *h == Hit::Downloads,
            Pop::Extensions => *h == Hit::Extensions,
            _ => false,
        }) {
            self.pop_anchor = x.0.cx();
        } else if matches!(p, Pop::Settings | Pop::Memory | Pop::Downloads | Pop::Extensions) {
            // Its button isn't in the bar (Settings › General): where the bar's right group is.
            self.pop_anchor = self.w;
        } else {
            self.pop_anchor = self.w / 2.0;
        }
        self.all_pages = self.core.pages(true);
    }

    pub fn close_pop(&mut self) {
        self.commit_pop_field();
        if self.pop.is_some() {
            self.ui_blur();
        }
        if self.pop.take().is_some() {
            self.core.hold_panel(false);
        }
        if self.focus == Focus::Pop {
            self.focus = Focus::Page;
            if let Some(id) = self.focused_id() {
                self.out.push_back(Out::Activate(id, false));
            }
        }
    }

    /// A space's name, icon and colours, in a popover over the space button.
    pub fn open_theme(&mut self, space: u32) {
        let name = self.core.spaces().get(space as usize).map(|s| s.name.clone()).unwrap_or_default();
        self.close_pop();
        (self.theme_icons, self.icons_fresh) = (false, false);
        self.open_pop(Pop::Theme(space));
        if let Some((r, _)) = self.hits.iter().find(|(_, h)| *h == Hit::Space) {
            self.pop_anchor = r.x + crate::draw::THEME_W / 2.0;
        }
        self.pop_field.set(&name, true);
        self.focus = Focus::Pop;
        unsafe {
            let _ = SetFocus(Some(self.hwnd));
        }
    }

    pub fn open_folder(&mut self, folder: u64) {
        let name = self.core.folds().into_iter().find(|f| f.id == folder).map(|f| f.name).unwrap_or_default();
        self.close_pop();
        self.open_pop(Pop::Folder(folder));
        if let Some(f) = self.folds.iter().find(|f| f.id == folder) {
            self.pop_anchor = f.rect.x + f.rect.w / 2.0;
        }
        self.pop_field.set(&name, true);
        self.focus = Focus::Pop;
        unsafe {
            let _ = SetFocus(Some(self.hwnd));
        }
    }

    /// The dock's tabs, in order.
    fn dock_order(&self) -> Vec<u64> {
        self.pages.iter().filter(|p| !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) && !p.has(PAGE_CLOSING)).map(|p| p.id).collect()
    }

    /// Ctrl-click picks a page (or lets it go), Shift-click the run from the last one picked.
    fn pick(&mut self, id: u64, range: bool) {
        let front = self.focused_id();
        // The first Ctrl-click also picks the page in front, so "this one and that one" just works.
        if self.picked.is_empty() {
            if let Some(f) = front {
                if range {
                    self.pick_anchor = f;
                } else if f != id {
                    self.picked.push(f);
                }
            }
        }
        let order = self.dock_order();
        if range && self.pick_anchor != 0 {
            if let (Some(a), Some(b)) = (order.iter().position(|t| *t == self.pick_anchor), order.iter().position(|t| *t == id)) {
                for t in &order[a.min(b)..=a.max(b)] {
                    if !self.picked.contains(t) {
                        self.picked.push(*t);
                    }
                }
            }
        } else if let Some(i) = self.picked.iter().position(|t| *t == id) {
            self.picked.remove(i);
        } else {
            self.picked.push(id);
        }
        if !range {
            self.pick_anchor = id;
        }
    }

    /// The picked pages in the dock's order.
    pub fn picked_in_order(&self) -> Vec<u64> { self.dock_order().into_iter().filter(|t| self.picked.contains(t)).collect() }

    /// Something for every picked page: 0 into a new folder, 1 sleep, 2 archive, 3 close, 4 move
    /// to a space (a menu), 5 pin or unpin.
    fn pick_do(&mut self, what: u32) {
        let tabs = self.picked_in_order();
        if tabs.is_empty() {
            return;
        }
        if what == 4 {
            let mut p = POINT::default();
            unsafe {
                let _ = GetCursorPos(&mut p);
            }
            let items = self.space_items(Some(self.current_space()), move |st, to| {
                st.pages_do(&tabs, 4, to);
                st.picked.clear();
            });
            self.popup(items, p.x, p.y);
            return;
        }
        self.pages_do(&tabs, what, 0);
        self.picked.clear();
    }

    pub fn pages_do(&mut self, tabs: &[u64], what: u32, space: u32) {
        match what {
            0 => {
                // Into a new folder, in strip order, where the first one is.
                let first = tabs[0];
                self.core.page_do(first, 1);
                let folder = self.core.pages(true).into_iter().find(|p| p.id == first).map_or(0, |p| p.folder);
                if folder != 0 {
                    for t in &tabs[1..] {
                        self.core.folder_add(folder, *t);
                    }
                }
            }
            1 => tabs.iter().for_each(|t| self.core.sleep(*t)),
            2 => tabs.iter().for_each(|t| self.core.page_do(*t, 3)),
            3 => tabs.iter().for_each(|t| self.core.page(*t, 3)),
            4 => tabs.iter().for_each(|t| self.core.page_move(*t, space)),
            5 => tabs.iter().for_each(|t| self.core.page_do(*t, 0)),
            _ => {}
        }
    }

    /// A page's own name, in a popover over its tab.
    pub fn open_rename(&mut self, id: u64) {
        let title = self.pages.iter().find(|p| p.id == id).map(|p| p.title.clone()).unwrap_or_default();
        let anchor = self.hits.iter().find(|(_, h)| *h == Hit::Dock(id)).map(|(r, _)| r.cx());
        self.close_pop();
        self.open_pop(Pop::Rename(id));
        if let Some(x) = anchor {
            self.pop_anchor = x;
        }
        self.pop_field.set(&title, true);
        self.focus = Focus::Pop;
        unsafe {
            let _ = SetFocus(Some(self.hwnd));
        }
    }

    /// The popover's name field, into the space or folder it names.
    fn commit_pop_field(&mut self) {
        if std::mem::take(&mut self.pop_cancel) {
            return;
        }
        let text = self.pop_field.text();
        let text = text.trim();
        if let Some(Pop::Rename(id)) = self.pop {
            // Empty: the page's own title again.
            let (own, named) = self.core.page_own_title(id);
            if (named || text != own) && self.pages.iter().find(|p| p.id == id).is_some_and(|p| p.title != text || (!named && text.is_empty())) {
                self.core.page_rename(id, if text == own { "" } else { text });
            }
            return;
        }
        if text.is_empty() {
            return;
        }
        match self.pop {
            Some(Pop::Theme(i)) => {
                if self.core.spaces().get(i as usize).is_some_and(|s| s.name != text) {
                    self.core.space_edit(i, Some(text), None);
                }
            }
            Some(Pop::Folder(id)) => {
                if self.core.folds().iter().find(|f| f.id == id).is_some_and(|f| f.name != text) {
                    self.core.folder_rename(id, text);
                }
            }
            _ => {}
        }
    }

    /// A theme edit, straight into the space (its wallpaper follows).
    fn edit_theme(&mut self, f: impl FnOnce(&mut Theme)) {
        let Some(Pop::Theme(i)) = self.pop else { return };
        let mut t = self.core.space_theme(i);
        let before = t.clone();
        f(&mut t);
        if t != before {
            self.core.set_space_theme(i, &t);
        }
    }

    /// The colour pad: the dot nearest the press follows the pointer, its hue across and how
    /// strong it is up (TsubasaDotPad).
    fn pad(&mut self, x: f32, y: f32, pressed: bool) {
        let g = crate::draw::pad_grid(self.pad_at);
        if let (true, Some(Pop::Theme(s))) = (pressed, self.pop) {
            let t = self.core.space_theme(s);
            let far = |i: usize| {
                let (px, py) = crate::draw::pad_point(g, t.hue[i], t.sat[i]);
                (px - x).powi(2) + (py - y).powi(2)
            };
            self.pad_dot = (0..t.dots.clamp(1, 3) as usize).min_by(|a, b| far(*a).total_cmp(&far(*b))).unwrap_or(0);
        }
        let i = self.pad_dot;
        self.edit_theme(|t| {
            t.hue[i] = ((x - g.x) / g.w).clamp(0.0, 1.0) * 359.9;
            t.sat[i] = 1.0 - ((y - g.y) / g.h).clamp(0.0, 1.0) * 0.92;
        });
    }

    /// The card for a pinned site's address and name: one of them, or a new one (past their end),
    /// which starts from the page in front.
    pub fn edit_pin(&mut self, i: u32) {
        let (name, url) = match self.pins.get(i as usize) {
            Some(p) => (p.name.clone(), p.url.clone()),
            None => self.pages.iter().find(|p| p.has(PAGE_FOCUSED) && crate::extras::is_web(&p.url)).map_or((String::new(), String::new()), |p| {
                let site = p.url.splitn(4, '/').take(3).collect::<Vec<_>>().join("/");
                (if p.title.chars().count() <= 24 { p.title.clone() } else { String::new() }, site)
            }),
        };
        self.pin_edit = Some(i.min(self.pins.len() as u32));
        self.ui.set_text("pin/url", &url);
        self.ui.set_text("pin/name", &name);
        self.ui_focus(crate::ui::key(if url.is_empty() { "pin/url" } else { "pin/name" }));
        self.pin_select();
    }

    /// All of the field in use, to type over.
    fn pin_select(&mut self) {
        if let Some(f) = self.ui.field.and_then(|k| self.ui.fields.get_mut(&k)) {
            f.select_all();
        }
    }

    fn pin_key(&mut self, v: VIRTUAL_KEY) {
        if v == VK_TAB {
            let url = crate::ui::key("pin/url");
            self.ui_focus(if self.ui.field == Some(url) { crate::ui::key("pin/name") } else { url });
            self.pin_select();
        } else {
            self.pin_done(v == VK_RETURN);
        }
    }

    /// The card goes: what's in it kept, or not. The keyboard goes back to the panel's field.
    pub fn pin_done(&mut self, keep: bool) {
        let Some(i) = self.pin_edit else { return };
        if keep {
            let (name, url) = (self.ui.text("pin/name"), self.ui.text("pin/url"));
            if url.trim().is_empty() {
                self.ui_focus(crate::ui::key("pin/url"));
                return;
            }
            self.core.pin_set(i, name.trim(), url.trim());
        }
        self.pin_edit = None;
        self.ui_blur();
        if self.panel.open {
            self.focus = Focus::Panel;
        }
    }

    /// A tab filling the screen (its fullscreen), or the window back as it was.
    fn set_fullscreen(&mut self, tab: u64, on: bool) {
        unsafe {
            if on {
                if self.fullscreen.is_some() {
                    return;
                }
                let mut wp = WINDOWPLACEMENT { length: std::mem::size_of::<WINDOWPLACEMENT>() as u32, ..Default::default() };
                let _ = GetWindowPlacement(self.hwnd, &mut wp);
                let style = GetWindowLongW(self.hwnd, GWL_STYLE);
                // From the mini window: full screen on its screen, in front.
                let mini = self.mini_hwnd().filter(|_| tab == self.mini_tab());
                let mon = MonitorFromWindow(mini.unwrap_or(self.hwnd), MONITOR_DEFAULTTONEAREST);
                let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
                let _ = GetMonitorInfoW(mon, &mut mi);
                self.fullscreen = Some((tab, wp, style));
                self.close_pop();
                self.core.panel_close();
                SetWindowLongW(self.hwnd, GWL_STYLE, ((style as u32 & !WS_OVERLAPPEDWINDOW.0) | WS_POPUP.0) as i32);
                let r = mi.rcMonitor;
                if mini.is_some() {
                    if IsIconic(self.hwnd).as_bool() {
                        let _ = ShowWindow(self.hwnd, SW_RESTORE);
                    }
                    let _ = SetForegroundWindow(self.hwnd);
                }
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOP), r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_FRAMECHANGED | SWP_NOOWNERZORDER);
            } else if let Some((_, wp, style)) = self.fullscreen.take() {
                SetWindowLongW(self.hwnd, GWL_STYLE, style);
                let _ = SetWindowPlacement(self.hwnd, &wp);
                let _ = SetWindowPos(self.hwnd, None, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER);
            } else {
                return;
            }
            for t in self.tabs.values_mut() {
                t.placed = None;
                t.content = (0, 0);
            }
            self.peek_raised = Some(u64::MAX);
        }
        self.resized();
    }

    /// kTsubasaCmdShow: what the window shows itself.
    pub fn show(&mut self, what: u32) {
        match what {
            0 => {
                self.close_pop();
                self.set_overview(!self.overview);
            }
            4 => self.open_pop(Pop::Spaces),
            1 => self.open_settings(""),
            2 => self.open_downloads(),
            3 => self.open_extensions(),
            5 => self.open_pop(Pop::Memory),
            6 | 7 => {
                let step: i32 = if what == 6 { 1 } else { -1 };
                match &mut self.switcher {
                    Some(sw) => {
                        let n = sw.ids.len() as i32;
                        if n > 0 {
                            sw.idx = ((sw.idx as i32 + step).rem_euclid(n)) as usize;
                        }
                    }
                    None => {
                        let ids = self.core.recent();
                        if ids.len() > 1 {
                            let idx = if step > 0 { 1 } else { ids.len() - 1 };
                            self.switcher = Some(Switcher { ids, idx });
                            self.all_pages = self.core.pages(true);
                            self.refresh_pictures();
                            unsafe {
                                let _ = SetFocus(Some(self.hwnd));
                            }
                        }
                    }
                }
            }
            8 => self.panel_move(),
            16 => {
                if let Some(id) = self.focused_id() {
                    self.core.panel_close();
                    self.open_pop(Pop::MoveTo(id));
                }
            }
            9 => {
                if let Some(id) = self.focused_id() {
                    let keep = self.find.as_ref().filter(|f| f.tab == id).map(|f| f.field.clone());
                    let mut field = keep.unwrap_or_default();
                    field.select_all();
                    self.find = Some(Find { tab: id, field, ordinal: 0, count: 0 });
                    self.focus = Focus::Find;
                    unsafe {
                        let _ = SetFocus(Some(self.hwnd));
                    }
                }
            }
            10 | 11 => {
                if let Some(f) = &self.find {
                    self.out.push_back(Out::Find(f.tab, f.field.text(), what == 10, true));
                } else {
                    self.show(9);
                }
            }
            12 => self.open_pop(Pop::Confirm),
            13 | 14 => self.toast("Apple Passwords is macOS only"),
            15 => {
                let i = self.core.spaces().iter().position(|s| s.current).unwrap_or(0) as u32;
                self.open_theme(i);
            }
            17 => {
                let link = self.core.clean_link(None);
                if !link.is_empty() && sys::set_clipboard_text(self.hwnd, &link) {
                    self.toast("Link copied");
                }
            }
            18 => {
                if let Some(t) = sys::clipboard_link(self.hwnd) {
                    self.core.open_text(&t);
                }
            }
            19..=21 => self.open_agents(what),
            23..=25 => match (self.focused_id(), what) {
                (Some(id), 23) => self.toggle_bookmark(id),
                (Some(id), 24) => self.toggle_reader(id),
                (Some(id), _) => self.ask_host("print", id, serde_json::json!({})),
                _ => self.beep(),
            },
            26 => self.ask_host("private-window", 0, serde_json::json!({})),
            29 => match self.focused_id() {
                Some(id) => self.cut_out(id, None, None),
                None => self.beep(),
            },
            30 => self.go_to_board(),
            27 => self.toggle_rewind(),
            28 => match self.focused_id() {
                Some(id) if self.memory_there() => self.memory_next(id),
                _ => self.beep(),
            },
            _ => {}
        }
    }

    // --- Input ---

    pub fn mouse_move(&mut self, x: f32, y: f32) {
        self.pointer = (x, y);
        let h = if let Some(Drag::Edge(id, _)) = self.drag { Hit::Edge(id) } else if let Some(Drag::DrawerEdge(k, id, _)) = self.drag { Hit::DrawerEdge(k, id) } else { self.hit_at(x, y) };
        if h != self.hover {
            self.hover = h;
            self.hover_since = Instant::now();
            self.tipped = Hit::None;
        }
        if self.panel.open {
            if let Hit::PanelRow(i) = h {
                if i != self.panel.sel {
                    self.core.panel_select(i);
                }
            }
        }
        unsafe {
            if let Ok(c) = LoadCursorW(None, if self.moving_page() { IDC_SIZEALL } else { h.cursor() }) {
                SetCursor(Some(c));
            }
        }
    }

    pub fn press(&mut self, x: f32, y: f32) {
        self.pressed = self.hit_at(x, y);
        self.press_at = (x, y);
        self.pointer = (x, y);
        self.drag = None;
        let shift = key_down(VK_SHIFT);
        if self.ui.field.is_some() && !matches!(self.pressed, Hit::Edit(_)) {
            self.ui_blur();
        }
        match self.pressed {
            Hit::Slide(k) => {
                self.drag = Some(Drag::Slide(k));
                self.ui_slide(k, x);
            }
            Hit::Edit(k) => {
                self.ui_focus(k);
                self.ui_place(k, x, shift);
                self.drag = Some(Drag::Edit(k));
            }
            Hit::RewindDial => self.drag = Some(Drag::Dial(x)),
            Hit::Card(k) | Hit::CardCorner(k) => {
                self.cut_press(k, matches!(self.pressed, Hit::CardCorner(_)));
                self.drag = Some(Drag::Card);
            }
            Hit::Edge(id) => {
                if let Some(p) = self.pages.iter().find(|p| p.id == id) {
                    self.drag = Some(Drag::Edge(id, p.rect.x));
                }
            }
            Hit::DrawerEdge(k, id) => {
                if let Some(r) = self.pages.iter().find(|p| p.id == id).and_then(|p| self.drawer(k, p)) {
                    self.drag = Some(Drag::DrawerEdge(k, id, r.x));
                }
            }
            Hit::Grip(_) | Hit::GripMove(_) => self.picture_for_move(),
            Hit::Pad => {
                self.drag = Some(Drag::Pad);
                self.pad(x, y, true);
            }
            Hit::PopField => {
                let i = self.pop_field_index_at(x);
                self.pop_field.place(i, shift);
                self.focus = Focus::Pop;
                self.take_keyboard();
            }
            Hit::PanelField => {
                let i = self.field_index_at(x, false);
                self.field.place(i, shift);
                self.focus = Focus::Panel;
            }
            Hit::FindField => {
                let i = self.field_index_at(x, true);
                if let Some(f) = self.find.as_mut() {
                    f.field.place(i, shift);
                }
                self.focus = Focus::Find;
                self.take_keyboard();
            }
            _ => {}
        }
    }

    pub fn double_click(&mut self, x: f32, _y: f32) {
        match self.hit_at(x, _y) {
            Hit::PanelField => {
                let i = self.field_index_at(x, false);
                self.field.select_word(i);
            }
            Hit::FindField => {
                let i = self.field_index_at(x, true);
                if let Some(f) = self.find.as_mut() {
                    f.field.select_word(i);
                }
            }
            Hit::Dock(id) => self.open_rename(id),
            Hit::Edge(id) => self.fit_page(id, true),
            Hit::DrawerEdge(k, id) => self.fit_drawer(k, id),
            Hit::Edit(k) => {
                self.ui_focus(k);
                self.ui_place(k, x, false);
                if let Some(f) = self.ui.fields.get_mut(&k) {
                    f.select_word(f.caret);
                }
            }
            h => {
                // A double-click elsewhere acts as a second click.
                self.pressed = h;
                self.release(x, _y, false);
            }
        }
    }

    pub fn drag(&mut self, x: f32, _y: f32) {
        if self.moving_page() {
            return self.move_to(x, _y);
        }
        match self.drag {
            Some(Drag::Edge(id, left)) => {
                self.core.page_drag_width(id, x - left);
                return;
            }
            Some(Drag::DrawerEdge(k, id, left)) => {
                self.drag_drawer(k, id, x - left);
                return;
            }
            Some(Drag::Pad) => {
                self.pad(x, _y, false);
                return;
            }
            Some(Drag::Slide(k)) => {
                self.pointer = (x, _y);
                self.ui_slide(k, x);
                return;
            }
            Some(Drag::Card) => return self.cut_drag(x - self.press_at.0, _y - self.press_at.1),
            Some(Drag::Dial(was)) => {
                self.drag = Some(Drag::Dial(x));
                self.rewind_move(was - x);
                return;
            }
            Some(Drag::Edit(k)) => {
                self.pointer = (x, _y);
                self.ui_place(k, x, true);
                return;
            }
            Some(Drag::Tab(_)) => return,
            Some(Drag::Space(..)) => {
                self.pointer = (x, _y);
                return;
            }
            None => {}
        }
        if let Hit::Dock(id) = self.pressed {
            if (x - self.press_at.0).abs() > 4.0 {
                self.drag = Some(Drag::Tab(id));
                self.dock_grab = self.press_at.0 - self.dock_at.get(&id).map_or(self.press_at.0, |at| at.0);
            }
            return;
        }
        if let Hit::PopSpace(i) = self.pressed {
            if self.spaces.len() > 1 && (_y - self.press_at.1).abs() > 4.0 {
                if let Some((r, _)) = self.hits.iter().find(|x| x.1 == self.pressed) {
                    self.drag = Some(Drag::Space(i, self.press_at.1 - r.y));
                    self.pointer = (x, _y);
                }
            }
            return;
        }
        if let Hit::Grip(id) | Hit::GripMove(id) = self.pressed {
            if (x - self.press_at.0).hypot(_y - self.press_at.1) > 5.0 {
                self.begin_move(id, self.press_at);
                self.move_to(x, _y);
            }
            return;
        }
        match self.pressed {
            Hit::PopField => {
                let i = self.pop_field_index_at(x);
                self.pop_field.place(i, true);
            }
            Hit::PanelField => {
                let i = self.field_index_at(x, false);
                self.field.place(i, true);
            }
            Hit::FindField => {
                let i = self.field_index_at(x, true);
                if let Some(f) = self.find.as_mut() {
                    f.field.place(i, true);
                }
            }
            _ => {}
        }
    }

    fn pop_field_index_at(&self, x: f32) -> usize {
        self.hits.iter().find(|(_, h)| *h == Hit::PopField).map_or(0, |(r, _)| index_at(&self.g, &self.pop_field, *r, 14.0, x))
    }

    /// The dock while a tab is dragged to x: where the tab is, held where it was taken; the tab it
    /// would land before (0: the end); and where each part goes to make room for it.
    pub fn dock_way(&self, id: u64, x: f32) -> (f32, u64, Vec<f32>) {
        let (x0, row) = &self.dock_row;
        let w = row.iter().find(|(t, _)| *t == id).map_or(0.0, |(_, w)| *w);
        let whole: f32 = row.iter().map(|(_, w)| w).sum();
        let left = (x - self.dock_grab).clamp(*x0, (x0 + whole - w).max(*x0));
        let mid = left + w / 2.0;
        let (mut at, mut before, mut gap, mut next) = (*x0, 0, false, false);
        let mut places = Vec::with_capacity(row.len());
        for (t, tw) in row {
            if *t == id {
                places.push(left);
                continue;
            }
            if !gap && mid < at + tw / 2.0 {
                gap = true;
                if *t == 0 { next = true } else { before = *t }
                at += w;
            } else if next && *t != 0 {
                before = *t;
                next = false;
            }
            places.push(at);
            at += tw;
        }
        (left, before, places)
    }

    /// The char of a field under x (the field's text box is registered while drawing).
    fn field_index_at(&self, x: f32, find: bool) -> usize {
        let want = if find { Hit::FindField } else { Hit::PanelField };
        let Some((r, _)) = self.hits.iter().find(|(_, h)| *h == want) else { return 0 };
        let field = if find { self.find.as_ref().map(|f| &f.field) } else { Some(&self.field) };
        let Some(field) = field else { return 0 };
        index_at(&self.g, field, *r, if find { crate::draw::FIND_SIZE * self.look.ui.max(1.0) } else { 22.0 }, x)
    }

    pub fn release(&mut self, x: f32, y: f32, middle: bool) {
        if self.moving_page() {
            return self.end_move(true);
        }
        let h = self.hit_at(x, y);
        let pressed = std::mem::replace(&mut self.pressed, Hit::None);
        match self.drag.take() {
            Some(Drag::Tab(id)) => {
                let before = self.dock_way(id, x).1;
                self.core.page_place(id, before);
                return;
            }
            Some(Drag::Space(i, grab)) => {
                self.pointer = (x, y);
                return self.space_drop(i, grab);
            }
            Some(Drag::Card) => return self.cut_release(),
            Some(Drag::Dial(_)) => {
                // A click goes to its moment; let go, it goes on to the nearest.
                let dx = if (x - self.press_at.0).abs() < 3.0 { x - self.w / 2.0 } else { 0.0 };
                return self.rewind_dial(dx);
            }
            Some(_) => return,
            None => {}
        }
        if h != pressed && !middle {
            return;
        }
        if middle {
            match h {
                Hit::Dock(id) | Hit::Grip(id) | Hit::GripMove(id) | Hit::GripAddress(id) => self.core.page(id, 3),
                _ => {}
            }
            return;
        }
        self.click(h);
    }

    pub fn click(&mut self, h: Hit) {
        let ctrl = key_down(VK_CONTROL);
        match h {
            Hit::RewindBack => self.close_rewind(),
            Hit::Space => {
                if self.pop == Some(Pop::Spaces) { self.close_pop() } else { self.open_pop(Pop::Spaces) }
            }
            Hit::Settings => {
                if self.pop == Some(Pop::Settings) { self.close_pop() } else { self.open_pop(Pop::Settings) }
            }
            Hit::Memory => {
                if self.pop == Some(Pop::Memory) { self.close_pop() } else { self.open_pop(Pop::Memory) }
            }
            Hit::Search => self.core.panel_open(false),
            Hit::Downloads => self.open_downloads(),
            Hit::Extensions => self.open_extensions(),
            Hit::Dock(id) if ctrl || key_down(VK_SHIFT) => self.pick(id, key_down(VK_SHIFT)),
            Hit::PickDo(what) => self.pick_do(what),
            Hit::PickDone => self.picked.clear(),
            Hit::Dock(id) | Hit::Grip(id) | Hit::GripMove(id) | Hit::Asleep(id) => {
                self.picked.clear();
                self.wake_next = Some(id);
                self.core.focus(id);
                if matches!(h, Hit::Asleep(_)) {
                    self.out.push_back(Out::Activate(id, true));
                }
            }
            Hit::DockMore | Hit::DockPlus => self.core.panel_open(false),
            Hit::PinBack(id) => self.core.back_to_pin(id),
            Hit::DockFold(id) => self.core.toggle_folder(id),
            Hit::Min => unsafe {
                let _ = ShowWindow(self.hwnd, SW_MINIMIZE);
            },
            Hit::Max => unsafe {
                let _ = ShowWindow(self.hwnd, if IsZoomed(self.hwnd).as_bool() { SW_RESTORE } else { SW_MAXIMIZE });
            },
            Hit::Close => unsafe {
                let _ = PostMessageW(Some(self.hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
            },
            Hit::GripBack(id) => self.core.page(id, 0),
            Hit::GripForward(id) => self.core.page(id, 1),
            Hit::GripReload(id) => self.core.page(id, 2),
            Hit::GripClose(id) | Hit::DockClose(id) => self.core.page(id, 3),
            Hit::GripAddress(id) => {
                self.core.focus(id);
                self.core.panel_open(true);
            }
            Hit::GripDev(id) => {
                self.core.focus(id);
                if let Some(p) = self.pages.iter().find(|p| p.id == id).cloned() {
                    let items = self.developer_menu(&p);
                    if let Some((r, _)) = self.hits.iter().find(|(_, x)| *x == h).copied() {
                        self.popup_under(items, r);
                    }
                }
            }
            Hit::GripPin(id) => self.core.page_do(id, 0),
            Hit::GripSite(id) => self.open_site(id),
            Hit::GripBoosts(id) => {
                if let Some(p) = self.pages.iter().find(|p| p.id == id).cloned() {
                    let items = self.boost_items(&p);
                    if let Some((r, _)) = self.hits.iter().find(|(_, x)| *x == h).copied() {
                        self.popup_under(items, r);
                    }
                }
            }
            Hit::GripWidth(id) => {
                let w = self.pages.iter().find(|p| p.id == id).map_or(0, |p| p.width);
                self.core.page_width(id, if w >= 3 { 0 } else { w + 1 });
            }
            Hit::Fold(id) => self.core.toggle_folder(id),
            Hit::PanelScrim => self.core.panel_close(),
            Hit::PanelScope(s) => self.core.panel_scope(s),
            Hit::PanelPin(i) => {
                self.core.key(KEY_TEXT, MODS_CMD, &(i + 1).to_string());
            }
            Hit::PanelRow(i) => self.core.panel_choose(i, ctrl),
            Hit::PopScrim => self.close_pop(),
            Hit::PopSpace(i) => {
                self.close_pop();
                self.core.switch_space(i);
            }
            Hit::PopNewSpace => {
                // Then straight into making it its own: the name, the icon, the colours.
                self.close_pop();
                let i = self.core.new_space("");
                self.spaces = self.core.spaces();
                self.open_theme(i);
            }
            Hit::PopSleepIdle => {
                let n = self.core.sleep_idle();
                self.toast(&format!("{n} {} put to sleep", if n == 1 { "page" } else { "pages" }));
            }
            Hit::PopMove(id, space) => {
                self.close_pop();
                self.core.page_move(id, space);
            }
            Hit::ConfirmYes | Hit::ConfirmNo => {
                self.close_pop();
                self.core.confirm_move(h == Hit::ConfirmYes);
            }
            Hit::Switch(i) => {
                if let Some(sw) = &mut self.switcher {
                    sw.idx = i;
                }
                self.commit_switcher();
            }
            Hit::PeekScrim(id) | Hit::PeekClose(id) => self.core.page(id, 3),
            Hit::PeekOpen(id) => self.core.tab_float(id, 0),
            Hit::FindPrev | Hit::FindNext => {
                if let Some(f) = &self.find {
                    self.out.push_back(Out::Find(f.tab, f.field.text(), h == Hit::FindNext, true));
                }
            }
            Hit::FindClose => self.close_find(),
            Hit::Overview(id) => {
                self.wake_next = Some(id);
                self.core.go(id);
                self.set_overview(false);
            }
            Hit::OverviewScrim => self.set_overview(false),
            Hit::PopEditSpace(i) => self.open_theme(i),
            Hit::PopDeleteSpace => {
                if let Some(Pop::Theme(s)) = self.pop {
                    if self.spaces.len() > 1 {
                        // Its pages go to the space before it (or after, for the first).
                        let into = if s == 0 { 1 } else { s - 1 };
                        self.pop_field.set("", false);
                        self.pop = None;
                        self.core.hold_panel(false);
                        self.focus = Focus::Page;
                        if self.core.delete_space(s, into) {
                            self.toast("Space deleted; its pages moved over");
                        }
                    }
                }
            }
            Hit::PopDone => self.close_pop(),
            Hit::PopLogins(v) => {
                if let Some(Pop::Theme(s)) = self.pop {
                    let on = v == 1;
                    match self.spaces.get(s as usize).map(|x| (x.isolated, x.pages)) {
                        Some((now, _)) if now == on => {}
                        // Nothing to reload: no need to ask.
                        Some((_, 0)) => self.core.space_isolate(s, on),
                        Some(_) => {
                            self.close_pop();
                            self.open_pop(Pop::Logins(s, on));
                        }
                        None => {}
                    }
                }
            }
            Hit::PopClearLogins => {
                if let Some(Pop::Theme(s)) = self.pop {
                    self.close_pop();
                    self.open_pop(Pop::ClearLogins(s));
                }
            }
            Hit::AskYes | Hit::AskNo => {
                let pop = self.pop;
                self.close_pop();
                if h == Hit::AskYes {
                    match pop {
                        Some(Pop::Logins(s, on)) => self.core.space_isolate(s, on),
                        Some(Pop::ClearLogins(s)) => {
                            let p = self.core.space_partition(s);
                            if p != 0 {
                                self.out.push_back(Out::ClearPartition(p));
                                self.toast("Signed out of every site in this space");
                            }
                        }
                        _ => {}
                    }
                }
                // Back to the space's card the question came from (the Mac's sheet returns to it).
                if let Some(Pop::Logins(s, _) | Pop::ClearLogins(s)) = pop {
                    self.open_theme(s);
                }
            }
            Hit::Act(k) => self.ui_click(k),
            Hit::Prompt(tab, answer) => {
                if self.prompts.remove(&tab).is_some_and(|p| p.app.is_some()) {
                    self.ask_host("open-app", tab, serde_json::json!({"answer": answer}));
                    if let Some(p) = self.ex.held.remove(&tab) {
                        self.prompts.insert(tab, p);
                    }
                } else {
                    self.out.push_back(Out::Permission(tab, answer));
                }
            }
            _ => {}
        }
    }

    fn close_find(&mut self) {
        if let Some(f) = self.find.take() {
            self.out.push_back(Out::StopFind(f.tab));
            self.out.push_back(Out::Activate(f.tab, true));
        }
        self.focus = Focus::Page;
    }

    fn commit_switcher(&mut self) {
        if let Some(sw) = self.switcher.take() {
            if let Some(id) = sw.ids.get(sw.idx) {
                self.core.go(*id);
            }
        }
    }

    /// Whether a page (or its tools beside it) is under a point: what's there is the page's.
    fn over_page(&self, x: f32, y: f32) -> bool {
        if self.pages.iter().any(|p| self.page_frame(p).is_some_and(|r| r.contains(x, y))) {
            return true;
        }
        let at = unsafe { ChildWindowFromPointEx(self.hwnd, POINT { x: self.px(x), y: self.px(y) }, CWP_SKIPINVISIBLE) };
        !at.is_invalid() && at != self.hwnd && !self.hit_windows.contains(&at)
    }

    pub fn wheel(&mut self, dy: f32, dx: f32) {
        let (x, y) = self.pointer;
        let took = self.ui_wheel(x, y, dy);
        if took && self.panel.open && self.panel_end {
            self.core.panel_more();
        }
        if took || self.sheet.is_some() || self.ui.ask.is_some() {
            return;
        }
        if self.files_shown() {
            return;
        }
        if self.rewind_shown() {
            return self.rewind_wheel(dy, dx);
        }
        // Ctrl+Alt and a scroll goes back through time.
        if key_down(VK_CONTROL) && key_down(VK_MENU) && self.memory_there() && self.fullscreen.is_none() {
            return self.toggle_rewind();
        }
        if self.panel.open {
            return;
        }
        if self.modal || self.pop.is_some() || self.switcher.is_some() {
            return;
        }
        // Over a page a scroll is the page's. Chromium's window for a page passes every wheel on to
        // the window it's in, scrolled by it or not, which moved the strip under a page being
        // scrolled. With Alt held it is the strip's, anywhere (the Mac's Option).
        if self.over_page(x, y) && !key_down(VK_MENU) {
            crate::probe::left_to_page();
            return;
        }
        let d = if dx != 0.0 { dx } else { -dy };
        self.core.wheel(d * 90.0);
        self.settle_soon();
    }

    fn key_up(&mut self, vk: u16) -> bool {
        if vk == VK_CONTROL.0 && self.switcher.is_some() {
            self.commit_switcher();
            return true;
        }
        false
    }

    pub fn key_down(&mut self, vk: u16, from_page: bool) -> bool {
        self.key_with(vk, key_down(VK_CONTROL), key_down(VK_SHIFT), key_down(VK_MENU), from_page)
    }

    /// A key: true when Tsubasa took it. Windows' Ctrl is the macOS ⌘ (Tsubasa's keys), Alt is ⌥;
    /// Ctrl+Tab stays ⌃⇥ (the switcher) and Alt+1–9 is ⌃1–9 (spaces).
    pub fn key_with(&mut self, vk: u16, ctrl: bool, shift: bool, alt: bool, from_page: bool) -> bool {
        let v = VIRTUAL_KEY(vk);
        if self.hotkey.recording && self.record_hotkey(vk, ctrl, shift, alt) {
            return true;
        }
        if self.ui.ask.is_some() {
            match v {
                VK_ESCAPE => self.answer(false),
                VK_RETURN => self.answer(true),
                _ => {}
            }
            return true;
        }
        if self.files_shown() {
            return self.files_key(v, ctrl, shift, alt);
        }
        if self.rewind_shown() {
            return self.rewind_key(v, ctrl, shift, alt);
        }
        if self.import.is_some() {
            match v {
                VK_ESCAPE => self.import = None,
                VK_RETURN => self.import_go(),
                _ => {}
            }
            return true;
        }
        if self.chat.shown && self.chat_key(v, ctrl, shift, alt) {
            return true;
        }
        if self.pin_edit.is_some() && matches!(v, VK_ESCAPE | VK_RETURN | VK_TAB) {
            self.pin_key(v);
            return true;
        }
        if self.ui.field.is_some() && !alt && self.ui_key(v, ctrl, shift) {
            return true;
        }
        if self.boosts.editor.is_some() {
            if v == VK_ESCAPE {
                self.editor_close();
            }
            return !alt;
        }
        if self.sheet.is_some() && self.sheet_key(v, ctrl, alt) {
            return true;
        }
        if let Some(sw) = &mut self.switcher {
            let n = sw.ids.len().max(1);
            match v {
                VK_TAB | VK_RIGHT => sw.idx = if shift && v == VK_TAB { (sw.idx + n - 1) % n } else { (sw.idx + 1) % n },
                VK_LEFT => sw.idx = (sw.idx + n - 1) % n,
                VK_RETURN => self.commit_switcher(),
                VK_ESCAPE => self.switcher = None,
                _ => {}
            }
            return true;
        }
        if v == VK_ESCAPE && self.moving_page() {
            self.end_move(false);
            return true;
        }
        if self.overview && v == VK_ESCAPE {
            self.set_overview(false);
            return true;
        }
        if v == VK_ESCAPE && !self.picked.is_empty() && self.pop.is_none() && !self.panel.open {
            self.picked.clear();
            return true;
        }
        if self.pop.is_some() && self.focus == Focus::Pop {
            return self.pop_key(v, ctrl, shift);
        }
        if self.pop.is_some() {
            match v {
                VK_ESCAPE => self.close_pop(),
                VK_RETURN if self.pop == Some(Pop::Confirm) => self.click(Hit::ConfirmYes),
                VK_RETURN if matches!(self.pop, Some(Pop::Logins(..) | Pop::ClearLogins(_))) => self.click(Hit::AskYes),
                _ => return false,
            }
            return true;
        }
        if self.panel.open {
            return self.panel_key(v, ctrl, shift, alt);
        }
        if self.focus == Focus::Find && self.find.is_some() {
            return self.find_key(v, ctrl, shift);
        }
        // Peek: Esc closes it, Ctrl+Enter keeps the page in the space, Alt+Enter makes it a mini
        // window.
        if let Some(id) = self.peeked().filter(|_| self.focus == Focus::Page && !shift) {
            match v {
                VK_ESCAPE if !ctrl && !alt => {
                    self.core.page(id, 3);
                    return true;
                }
                VK_RETURN if ctrl && !alt => {
                    self.core.unfloat_into(id, self.current_space());
                    return true;
                }
                VK_RETURN if alt && !ctrl => {
                    self.core.tab_float(id, 2);
                    return true;
                }
                _ => {}
            }
        }
        // Enter wakes the page in front when it's asleep (Asleep pages wake: When clicked), as a
        // click on its cover does.
        if v == VK_RETURN && !ctrl && !shift && !alt && self.focus == Focus::Page {
            if let Some(p) = self.pages.iter().find(|p| p.has(PAGE_FOCUSED) && p.has(PAGE_ASLEEP)) {
                let id = p.id;
                self.click(Hit::Asleep(id));
                return true;
            }
        }
        let Some((key, text)) = translate(v, shift) else { return false };
        let mut mods = 0;
        if shift {
            mods |= MODS_SHIFT;
        }
        if alt {
            mods |= MODS_ALT;
        }
        if ctrl {
            mods |= if key == KEY_TAB { MODS_CTRL } else { MODS_CMD };
        }
        if alt && !ctrl && text.len() == 1 && text.as_bytes()[0].is_ascii_digit() {
            mods = MODS_CTRL;
        }
        if mods & (MODS_CMD | MODS_CTRL | MODS_ALT) == 0 {
            return false;
        }
        if self.core.key(key, mods, &text) {
            return true;
        }
        // The browser's own keys (Ctrl+P, Ctrl+Shift+N) while Tsubasa's window has the keyboard: a
        // page's go through the browser.
        match (v, ctrl, shift, alt) {
            _ if from_page => return false,
            (VK_P, true, false, false) if self.can("print") => self.show(25),
            (VK_N, true, true, false) if self.can("private-window") => self.show(26),
            _ => return false,
        }
        true
    }

    fn panel_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool, alt: bool) -> bool {
        let mods = (if shift { MODS_SHIFT } else { 0 }) | (if ctrl { MODS_CMD } else { 0 }) | (if alt { MODS_ALT } else { 0 });
        let core_key = |st: &mut State, k: u32| st.core.key(k, mods, "");
        let edit = match v {
            VK_ESCAPE => {
                core_key(self, KEY_ESC);
                return true;
            }
            VK_UP => {
                core_key(self, KEY_UP);
                return true;
            }
            VK_DOWN => {
                core_key(self, KEY_DOWN);
                return true;
            }
            VK_TAB => {
                core_key(self, KEY_TAB);
                return true;
            }
            VK_RETURN => {
                core_key(self, KEY_RETURN);
                return true;
            }
            VK_BACK => {
                if ctrl && core_key(self, KEY_BACKSPACE) {
                    return true;
                }
                if self.field.chars.is_empty() {
                    self.core.panel_leave_site();
                    return true;
                }
                self.field.backspace(ctrl)
            }
            VK_DELETE => self.field.delete(ctrl),
            VK_LEFT => self.field.step(-1, ctrl, shift),
            VK_RIGHT if !shift && !self.field.has_selection() && self.field.caret == self.field.chars.len() && self.core.panel_complete() => return true,
            VK_RIGHT => self.field.step(1, ctrl, shift),
            VK_HOME => self.field.home(shift),
            VK_END => self.field.end(shift),
            _ if ctrl => {
                let Some((key, text)) = translate(v, shift) else { return true };
                match text.as_str() {
                    "a" => self.field.select_all(),
                    "c" => {
                        if self.field.has_selection() {
                            sys::set_clipboard_text(self.hwnd, &self.field.selected());
                        }
                        Edit::None
                    }
                    "x" => match self.field.cut() {
                        Some(t) => {
                            sys::set_clipboard_text(self.hwnd, &t);
                            Edit::Changed
                        }
                        None => Edit::None,
                    },
                    "v" => match sys::clipboard_text(self.hwnd) {
                        Some(t) => self.field.insert(&t.replace(['\r', '\n'], " ")),
                        None => Edit::None,
                    },
                    _ => {
                        self.core.key(key, mods, &text);
                        Edit::None
                    }
                }
            }
            _ => return false,
        };
        if let Edit::Changed = edit {
            self.core.panel_set_query(&self.field.text());
        }
        true
    }

    fn pop_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool) -> bool {
        match v {
            VK_ESCAPE => {
                // Esc leaves the name as it was.
                self.pop_cancel = true;
                self.pop_field.set("", false);
                self.close_pop();
            }
            VK_RETURN => {
                self.commit_pop_field();
                if matches!(self.pop, Some(Pop::Folder(_) | Pop::Rename(_))) {
                    self.close_pop();
                } else {
                    let t = self.pop_field.text();
                    self.pop_field.set(t.trim(), true);
                }
            }
            VK_BACK => {
                self.pop_field.backspace(ctrl);
            }
            VK_DELETE => {
                self.pop_field.delete(ctrl);
            }
            VK_LEFT => {
                self.pop_field.step(-1, ctrl, shift);
            }
            VK_RIGHT => {
                self.pop_field.step(1, ctrl, shift);
            }
            VK_HOME => {
                self.pop_field.home(shift);
            }
            VK_END => {
                self.pop_field.end(shift);
            }
            _ if ctrl => match translate(v, shift).map(|t| t.1).as_deref() {
                Some("a") => {
                    self.pop_field.select_all();
                }
                Some("v") => {
                    if let Some(t) = sys::clipboard_text(self.hwnd) {
                        self.pop_field.insert(&t.replace(['\r', '\n'], " "));
                    }
                }
                Some("c") => {
                    if self.pop_field.has_selection() {
                        sys::set_clipboard_text(self.hwnd, &self.pop_field.selected());
                    }
                }
                _ => {}
            },
            _ => return false,
        }
        true
    }

    fn find_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool) -> bool {
        let Some(f) = self.find.as_mut() else { return false };
        let edit = match v {
            VK_ESCAPE => {
                self.close_find();
                return true;
            }
            VK_RETURN => {
                self.out.push_back(Out::Find(f.tab, f.field.text(), !shift, true));
                return true;
            }
            VK_BACK => f.field.backspace(ctrl),
            VK_DELETE => f.field.delete(ctrl),
            VK_LEFT => f.field.step(-1, ctrl, shift),
            VK_RIGHT => f.field.step(1, ctrl, shift),
            VK_HOME => f.field.home(shift),
            VK_END => f.field.end(shift),
            _ if ctrl => {
                match translate(v, shift).map(|t| t.1).as_deref() {
                    Some("a") => f.field.select_all(),
                    Some("v") => match sys::clipboard_text(self.hwnd) {
                        Some(t) => f.field.insert(&t.replace(['\r', '\n'], " ")),
                        None => Edit::None,
                    },
                    Some("g") | Some("f") => {
                        self.out.push_back(Out::Find(f.tab, f.field.text(), !shift, true));
                        return true;
                    }
                    _ => Edit::None,
                }
            }
            _ => return false,
        };
        if let Edit::Changed = edit {
            self.out.push_back(Out::Find(f.tab, f.field.text(), true, false));
        }
        true
    }

    fn char_in(&mut self, ch: char) {
        if ch.is_control() {
            return;
        }
        let mut buf = [0u8; 4];
        let s = ch.encode_utf8(&mut buf);
        if !self.panel.open {
            if let Some((since, text)) = self.typeahead.as_mut().filter(|(since, _)| since.elapsed().as_secs_f32() < 3.0) {
                let _ = since;
                text.push(ch);
                return;
            }
        }
        if self.files_shown() && self.ui.ask.is_none() {
            self.files_type(s);
        } else if self.rewind_shown() && self.ui.ask.is_none() && self.ui.field.is_none() {
            self.rewind_type(s);
        } else if self.chat.shown && self.ui.ask.is_none() {
            self.chat_char(s);
        } else if self.ui.field.is_some() {
            self.ui_char(s);
        } else if self.panel.open && self.focus == Focus::Panel {
            if let Edit::Changed = self.field.insert(s) {
                self.core.panel_set_query(&self.field.text());
            }
        } else if self.focus == Focus::Pop && self.pop.is_some() {
            self.pop_field.insert(s);
        } else if self.focus == Focus::Find {
            if let Some(f) = self.find.as_mut() {
                if let Edit::Changed = f.field.insert(s) {
                    self.out.push_back(Out::Find(f.tab, f.field.text(), true, false));
                }
            }
        }
    }

    pub fn wm_char(&mut self, unit: u16) {
        if (0xD800..0xDC00).contains(&unit) {
            self.high_surrogate = Some(unit);
            return;
        }
        let units: Vec<u16> = match self.high_surrogate.take() {
            Some(h) if (0xDC00..0xE000).contains(&unit) => vec![h, unit],
            _ => vec![unit],
        };
        if key_down(VK_CONTROL) && !key_down(VK_MENU) {
            return;
        }
        for ch in char::decode_utf16(units).flatten() {
            self.char_in(ch);
        }
    }

    /// Puts the input method's window at the caret.
    pub fn place_ime(&self, x: f32, y: f32, h: f32) {
        unsafe {
            let hwnd = self.key_window();
            let himc = ImmGetContext(hwnd);
            if himc.is_invalid() {
                return;
            }
            let cf = COMPOSITIONFORM { dwStyle: CFS_POINT, ptCurrentPos: POINT { x: self.px(x), y: self.px(y) }, rcArea: RECT::default() };
            let _ = ImmSetCompositionWindow(himc, &cf);
            let cand = CANDIDATEFORM {
                dwIndex: 0,
                dwStyle: CFS_EXCLUDE,
                ptCurrentPos: POINT { x: self.px(x), y: self.px(y + h) },
                rcArea: RECT { left: self.px(x), top: self.px(y), right: self.px(x + 2.0), bottom: self.px(y + h) },
            };
            let _ = ImmSetCandidateWindow(himc, &cand);
            let _ = ImmReleaseContext(hwnd, himc);
        }
    }
}

/// How far a field's text is scrolled to keep its caret in `w`.
pub fn field_scroll(g: &Gfx, f: &Field, w: f32, size: f32) -> f32 {
    let before: String = f.chars[..f.caret.min(f.chars.len())].iter().collect();
    (g.text_w(&before, crate::gfx::Font::Ui, size) - (w - 4.0)).max(0.0)
}

/// The char of a field, drawn in `r`, under x.
pub fn index_at(g: &Gfx, f: &Field, r: R, size: f32, x: f32) -> usize {
    let l = g.layout(&f.text(), crate::gfx::Font::Ui, size, 100_000.0, r.h);
    let (mut trailing, mut inside) = (BOOL(0), BOOL(0));
    let mut m = windows::Win32::Graphics::DirectWrite::DWRITE_HIT_TEST_METRICS::default();
    unsafe {
        let _ = l.HitTestPoint(x - r.x + field_scroll(g, f, r.w, size), r.h / 2.0, &mut trailing, &mut inside, &mut m);
    }
    f.char_at_utf16(m.textPosition + if trailing.as_bool() { m.length } else { 0 })
}

/// A virtual key as the core takes it: (key, text).
fn translate(v: VIRTUAL_KEY, shift: bool) -> Option<(u32, String)> {
    let k = match v {
        VK_LEFT => (KEY_LEFT, String::new()),
        VK_RIGHT => (KEY_RIGHT, String::new()),
        VK_UP => (KEY_UP, String::new()),
        VK_DOWN => (KEY_DOWN, String::new()),
        VK_ESCAPE => (KEY_ESC, String::new()),
        VK_RETURN => (KEY_RETURN, String::new()),
        VK_BACK => (KEY_BACKSPACE, String::new()),
        VK_TAB => (KEY_TAB, String::new()),
        VK_OEM_PLUS => (KEY_TEXT, if shift { "+" } else { "=" }.into()),
        VK_ADD => (KEY_TEXT, "+".into()),
        VK_OEM_MINUS | VK_SUBTRACT => (KEY_TEXT, "-".into()),
        VK_OEM_COMMA => (KEY_TEXT, ",".into()),
        VK_OEM_PERIOD => (KEY_TEXT, ".".into()),
        _ if (0x41..=0x5A).contains(&v.0) => (KEY_TEXT, ((v.0 as u8 + 32) as char).to_string()),
        _ if (0x30..=0x39).contains(&v.0) => (KEY_TEXT, ((v.0 as u8) as char).to_string()),
        _ if (0x60..=0x69).contains(&v.0) => (KEY_TEXT, ((v.0 as u8 - 0x30) as char).to_string()),
        _ => return None,
    };
    Some(k)
}

// --- Window procedures ---

fn client_point(from: HWND, to: HWND, l: LPARAM) -> (i32, i32) {
    let mut p = [POINT { x: lo(l), y: hi(l) }];
    if from != to {
        unsafe {
            MapWindowPoints(Some(from), Some(to), &mut p);
        }
    }
    (p[0].x, p[0].y)
}

/// Mouse messages from the window itself or a hit window (coordinates into the window's).
fn mouse(win: &Win, from: HWND, msg: u32, w: WPARAM, l: LPARAM) -> Option<LRESULT> {
    let (px, py) = if msg == WM_MOUSEWHEEL || msg == WM_MOUSEHWHEEL {
        let mut p = POINT { x: lo(l), y: hi(l) };
        unsafe {
            let _ = ScreenToClient(win.hwnd, &mut p);
        }
        (p.x, p.y)
    } else {
        client_point(from, win.hwnd, l)
    };
    let scale = win.st.try_borrow().map(|s| s.scale).unwrap_or(1.0);
    let (x, y) = (px as f32 / scale, py as f32 / scale);
    match msg {
        WM_MOUSEMOVE => {
            let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: from, dwHoverTime: 0 };
            unsafe {
                let _ = TrackMouseEvent(&mut t);
            }
            let dragging = w.0 & 1 != 0;
            // The button came up where we couldn't see it (another app took the mouse).
            if !dragging && msg == WM_MOUSEMOVE {
                win.with(|st| {
                    if !st.ui.hold {
                        st.end_move(false);
                    }
                });
            }
            win.with(|st| {
                st.mouse_move(x, y);
                if dragging {
                    st.drag(x, y);
                }
            });
        }
        WM_MOUSELEAVE => {
            unsafe {
                SetTimer(Some(win.hwnd), TIMER_HOVER, 60, None);
            }
        }
        WM_LBUTTONDOWN => {
            unsafe {
                SetCapture(from);
            }
            win.with(|st| {
                st.tipped = st.hover;
                st.press(x, y)
            });
        }
        WM_LBUTTONDBLCLK => {
            win.with(|st| st.double_click(x, y));
        }
        WM_LBUTTONUP => {
            unsafe {
                let _ = ReleaseCapture();
            }
            win.with(|st| st.release(x, y, false));
        }
        WM_MBUTTONUP => {
            win.with(|st| st.release(x, y, true));
        }
        WM_RBUTTONUP => {
            let mut sp = POINT { x: px, y: py };
            unsafe {
                let _ = ClientToScreen(win.hwnd, &mut sp);
            }
            win.with(|st| st.right_click(x, y, sp.x, sp.y));
        }
        WM_MOUSEWHEEL => {
            let d = (w.0 >> 16) as i16 as f32 / 120.0;
            win.with(|st| {
                st.pointer = (x, y);
                st.wheel(d, 0.0)
            });
        }
        WM_MOUSEHWHEEL => {
            let d = (w.0 >> 16) as i16 as f32 / 120.0;
            win.with(|st| {
                st.pointer = (x, y);
                st.wheel(0.0, d)
            });
        }
        _ => return None,
    }
    Some(LRESULT(0))
}

unsafe extern "system" fn hit_proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    if let Some(win) = win_of(hwnd) {
        if msg == WM_MOUSEACTIVATE {
            return LRESULT(MA_NOACTIVATE as isize);
        }
        if msg == WM_SETCURSOR {
            let mut p = POINT::default();
            unsafe {
                let _ = GetCursorPos(&mut p);
                let _ = ScreenToClient(win.hwnd, &mut p);
            }
            if let Ok(st) = win.st.try_borrow() {
                let h = st.hit_at(p.x as f32 / st.scale, p.y as f32 / st.scale);
                unsafe {
                    if let Ok(c) = LoadCursorW(None, h.cursor()) {
                        SetCursor(Some(c));
                    }
                }
                return LRESULT(1);
            }
        }
        if let Some(r) = mouse(win, hwnd, msg, w, l) {
            return r;
        }
    }
    unsafe { DefWindowProcW(hwnd, msg, w, l) }
}

unsafe extern "system" fn column_proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT { unsafe { DefWindowProcW(hwnd, msg, w, l) } }

/// No caption: the client area runs to the top edge (the tab bar is the title bar); the side and
/// bottom frames stay for resizing and the shadow.
unsafe fn nc_calc_size(hwnd: HWND, w: WPARAM, l: LPARAM) -> LRESULT {
    let params = unsafe { &mut *(l.0 as *mut NCCALCSIZE_PARAMS) };
    let top = params.rgrc[0].top;
    let r = unsafe { DefWindowProcW(hwnd, WM_NCCALCSIZE, w, l) };
    params.rgrc[0].top = top;
    if unsafe { IsZoomed(hwnd) }.as_bool() {
        params.rgrc[0].top += frame_px(hwnd).1;
    }
    r
}

fn frame_px(hwnd: HWND) -> (i32, i32) {
    unsafe {
        let dpi = GetDpiForWindow(hwnd);
        let pad = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
        (GetSystemMetricsForDpi(SM_CXFRAME, dpi) + pad, GetSystemMetricsForDpi(SM_CYFRAME, dpi) + pad)
    }
}

unsafe extern "system" fn main_proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    if msg == WM_NCCALCSIZE && w.0 != 0 {
        return unsafe { nc_calc_size(hwnd, w, l) };
    }
    let Some(win) = win_of(hwnd) else { return unsafe { DefWindowProcW(hwnd, msg, w, l) } };
    match msg {
        WM_GETOBJECT => {
            if let Some(r) = crate::access::asked(hwnd, w, l) {
                return r;
            }
        }
        WM_FLUSH => {
            win.flush();
            return LRESULT(0);
        }
        WM_MENU => {
            win.show_menu();
            return LRESULT(0);
        }
        WM_AGENT => {
            win.with(|st| st.agents_asked());
            return LRESULT(0);
        }
        crate::chat::WM_CHAT => {
            win.with(|st| st.chat_said());
            return LRESULT(0);
        }
        crate::notify::WM_NOTICE => {
            win.with(|st| st.notice_said(l));
            return LRESULT(0);
        }
        WM_HOTKEY if w.0 as i32 == HOTKEY => {
            win.with(|st| st.anywhere());
            return LRESULT(0);
        }
        crate::probe::WM_PROBE => {
            crate::probe::step(win);
            return LRESULT(0);
        }
        WM_NCHITTEST => {
            let r = unsafe { DefWindowProcW(hwnd, msg, w, l) };
            if r.0 as u32 != HTCLIENT {
                return r;
            }
            let mut p = POINT { x: lo(l), y: hi(l) };
            unsafe {
                let _ = ScreenToClient(hwnd, &mut p);
            }
            if win.st.try_borrow().is_ok_and(|st| st.fullscreen.is_some()) {
                return LRESULT(HTCLIENT as isize);
            }
            let (fx, fy) = frame_px(hwnd);
            let zoomed = unsafe { IsZoomed(hwnd) }.as_bool();
            if !zoomed && p.y < fy {
                let mut rc = RECT::default();
                unsafe {
                    let _ = GetClientRect(hwnd, &mut rc);
                }
                return LRESULT(if p.x < fx * 2 { HTTOPLEFT } else if p.x > rc.right - fx * 2 { HTTOPRIGHT } else { HTTOP } as isize);
            }
            if let Ok(st) = win.st.try_borrow() {
                match st.hit_at(p.x as f32 / st.scale, p.y as f32 / st.scale) {
                    Hit::Caption => return LRESULT(HTCAPTION as isize),
                    Hit::Max if !st.modal => return LRESULT(HTMAXBUTTON as isize),
                    _ => {}
                }
            }
            return LRESULT(HTCLIENT as isize);
        }
        WM_NCLBUTTONDOWN if w.0 as u32 == HTMAXBUTTON => return LRESULT(0),
        WM_NCLBUTTONUP if w.0 as u32 == HTMAXBUTTON => {
            win.with(|st| st.click(Hit::Max));
            return LRESULT(0);
        }
        WM_NCMOUSEMOVE => {
            let mut p = POINT { x: lo(l), y: hi(l) };
            unsafe {
                let _ = ScreenToClient(hwnd, &mut p);
            }
            win.with(|st| {
                let (x, y) = (p.x as f32 / st.scale, p.y as f32 / st.scale);
                st.hover = st.hit_at(x, y);
            });
            let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE | TME_NONCLIENT, hwndTrack: hwnd, dwHoverTime: 0 };
            unsafe {
                let _ = TrackMouseEvent(&mut t);
            }
        }
        WM_NCMOUSELEAVE => unsafe {
            SetTimer(Some(hwnd), TIMER_HOVER, 60, None);
        },
        WM_ACTIVATE => {
            if (w.0 & 0xffff) as u32 != WA_INACTIVE {
                // Back from the mini window: the strip's page is the browser's active one again.
                win.with(|st| {
                    if st.mini_tab() != 0 && st.focus == Focus::Page && !st.modal {
                        if let Some(id) = st.focused_id() {
                            st.out.push_back(Out::Activate(id, false));
                        }
                    }
                });
            }
            win.request();
        }
        WM_SETCURSOR if (l.0 & 0xffff) as u32 == HTCLIENT => {
            let mut p = POINT::default();
            unsafe {
                let _ = GetCursorPos(&mut p);
                let _ = ScreenToClient(hwnd, &mut p);
            }
            if let Ok(st) = win.st.try_borrow() {
                let h = if let Some(Drag::Edge(id, _)) = st.drag { Hit::Edge(id) } else if let Some(Drag::DrawerEdge(k, id, _)) = st.drag { Hit::DrawerEdge(k, id) } else { st.hit_at(p.x as f32 / st.scale, p.y as f32 / st.scale) };
                unsafe {
                    if let Ok(c) = LoadCursorW(None, h.cursor()) {
                        SetCursor(Some(c));
                    }
                }
                return LRESULT(1);
            }
        }
        WM_ERASEBKGND => return LRESULT(1),
        WM_PAINT => {
            let mut ps = PAINTSTRUCT::default();
            unsafe {
                BeginPaint(hwnd, &mut ps);
                let _ = EndPaint(hwnd, &ps);
            }
            win.request();
            return LRESULT(0);
        }
        WM_SIZE => {
            win.with(|st| st.resized());
            win.frame_now();
        }
        WM_DPICHANGED => {
            let r = unsafe { &*(l.0 as *const RECT) };
            win.with(|st| {
                st.dpi = (w.0 & 0xffff) as f32;
                st.scale = st.dpi / 96.0;
                st.app_icon_ready();
                for t in st.tabs.values_mut() {
                    t.placed = None;
                    t.content = (0, 0);
                }
                st.wall_asked = 0;
            });
            unsafe {
                let _ = SetWindowPos(hwnd, None, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
            }
            return LRESULT(0);
        }
        WM_GETMINMAXINFO => {
            let mm = unsafe { &mut *(l.0 as *mut MINMAXINFO) };
            mm.ptMinTrackSize = POINT { x: 640, y: 420 };
            return LRESULT(0);
        }
        WM_FRAME => {
            win.clock.posted.store(false, Ordering::Release);
            win.frame_now();
            return LRESULT(0);
        }
        m if m == WM_FRAME + 10 => {
            win.request();
            return LRESULT(0);
        }
        WM_WALLPAPER => {
            let b = unsafe { Box::from_raw(l.0 as *mut (u64, Rendered)) };
            let (key, r) = *b;
            win.with(|st| st.wallpaper_done(key, r));
            return LRESULT(0);
        }
        crate::memory::WM_MEMORY => {
            win.with(|st| st.memory_said());
            return LRESULT(0);
        }
        WM_SETTINGS => {
            win.with(|st| st.open_settings(crate::settings::section_name(w.0)));
            return LRESULT(0);
        }
        WM_TIMER => {
            if w.0 == TIMER_SAVE {
                win.run(|st| {
                    if !st.saved_frozen && st.core.needs_save() {
                        st.core.save();
                    }
                });
            } else if w.0 == TIMER_LATER {
                unsafe {
                    let _ = KillTimer(Some(hwnd), TIMER_LATER);
                }
                win.with(|st| st.run_later());
            } else if w.0 == TIMER_HOVER {
                unsafe {
                    let _ = KillTimer(Some(hwnd), TIMER_HOVER);
                }
                let mut p = POINT::default();
                unsafe {
                    let _ = GetCursorPos(&mut p);
                    let _ = ScreenToClient(hwnd, &mut p);
                }
                win.with(|st| {
                    let inside = p.x >= 0 && p.y >= 0 && (p.x as f32) < st.w * st.scale && (p.y as f32) < st.h * st.scale;
                    let h = if inside { st.hit_at(p.x as f32 / st.scale, p.y as f32 / st.scale) } else { Hit::None };
                    // Over a page itself (no hit window there): nothing of Tsubasa's.
                    let over_page = inside && !st.modal && h == Hit::None;
                    st.hover = if over_page { Hit::None } else { h };
                });
            }
            return LRESULT(0);
        }
        WM_KEYDOWN | WM_SYSKEYDOWN => {
            let vk = w.0 as u16;
            if vk == VK_F4.0 && msg == WM_SYSKEYDOWN {
                return unsafe { DefWindowProcW(hwnd, msg, w, l) };
            }
            if win.with(|st| st.key_down(vk, false)).unwrap_or(false) {
                return LRESULT(0);
            }
            if msg == WM_SYSKEYDOWN {
                return unsafe { DefWindowProcW(hwnd, msg, w, l) };
            }
            return LRESULT(0);
        }
        WM_KEYUP | WM_SYSKEYUP => {
            let vk = w.0 as u16;
            if win.with(|st| st.key_up(vk)).unwrap_or(false) {
                return LRESULT(0);
            }
        }
        WM_CHAR => {
            win.with(|st| st.wm_char(w.0 as u16));
            return LRESULT(0);
        }
        WM_SYSCHAR => return LRESULT(0),
        WM_IME_STARTCOMPOSITION => {
            if let Ok(st) = win.st.try_borrow() {
                if let Some((r, _)) = st.hits.iter().find(|(_, h)| matches!(h, Hit::PanelField | Hit::FindField | Hit::PopField | Hit::Edit(_))) {
                    st.place_ime(r.x, r.y, r.h);
                }
            }
        }
        WM_SETFOCUS => {
            // Windows gives the keyboard to this window when it's activated (a click on a page
            // too): while a page has it in Tsubasa's sense, it goes on to the page's window.
            let page = win.st.try_borrow().ok().and_then(|st| {
                if st.focus != Focus::Page || st.modal {
                    return None;
                }
                let id = st.focused_id()?;
                st.tabs.get(&id).map(|t| t.page).filter(|p| !p.is_invalid())
            });
            if let Some(page) = page {
                unsafe {
                    if IsWindowVisible(page).as_bool() {
                        let _ = SetFocus(Some(page));
                    }
                }
            }
            win.request();
        }
        WM_CLOSE => {
            win.with(|st| {
                st.core.save();
                st.saved_frozen = true;
                st.notice_gone();
                st.hide_panes();
                st.out.push_back(Out::Closed);
            });
            return LRESULT(0);
        }
        WM_DESTROY => {
            win.clock.stop();
        }
        _ => {}
    }
    if let Some(r) = mouse(win, hwnd, msg, w, l) {
        return r;
    }
    unsafe { DefWindowProcW(hwnd, msg, w, l) }
}

/// Makes a browser's page window (a top-level one, as Chromium makes it) a child of a tab's column:
/// child style first (then `SetParent` keeps it a child), at the column's corner rather than where
/// its screen position lands in the column; `place` gives it its size.
pub fn adopt_page(page: HWND, column: HWND) {
    unsafe {
        let style = GetWindowLongW(page, GWL_STYLE) as u32;
        SetWindowLongW(page, GWL_STYLE, ((style & !(WS_POPUP.0 | WS_CAPTION.0 | WS_THICKFRAME.0 | WS_SYSMENU.0 | WS_MINIMIZEBOX.0 | WS_MAXIMIZEBOX.0)) | WS_CHILD.0) as i32);
        let ex = GetWindowLongW(page, GWL_EXSTYLE) as u32;
        SetWindowLongW(page, GWL_EXSTYLE, (ex & !(WS_EX_APPWINDOW.0 | WS_EX_TOOLWINDOW.0 | WS_EX_TOPMOST.0)) as i32);
        let _ = SetParent(page, Some(column));
        let mut r = RECT::default();
        let _ = GetClientRect(column, &mut r);
        let _ = SetWindowPos(page, None, 0, 0, (r.right - r.left).max(1), (r.bottom - r.top).max(1), SWP_NOACTIVATE | SWP_NOZORDER | SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    }
}
