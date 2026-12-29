//! The C ABI the view layer calls (`include/tsubasa_core.h`; keep the two in step).
#![allow(unsafe_code)]
#![allow(clippy::missing_safety_doc)]

use std::ffi::{CStr, CString, c_char};

use crate::model::{Audio, BarPos, Corners, Dither, DitherPalette, DitherPattern, Dot, Float, FolderStyle, Launch, Mode, PageState, RingStyle, Source, Spacing, Theme, Width};
use crate::panel::{COMMANDS, Item, Scope};
use crate::state::{Command, Key, Mods, Tsubasa, Show, blank_page, fav_for};
use crate::theme;
use crate::wallpaper;

type Id = u64;

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct TsubasaRect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct TsubasaRgb {
    pub r: f32,
    pub g: f32,
    pub b: f32,
}

fn rgb(c: [f32; 3]) -> TsubasaRgb { TsubasaRgb { r: c[0], g: c[1], b: c[2] } }

#[repr(C)]
#[derive(Clone, Copy)]
pub struct TsubasaLook {
    pub gap: f32,
    pub pad: f32,
    pub band: f32,
    pub radius: f32,
    pub fold_pad: f32,
    pub spine: f32,
    pub deck: f32,
    pub spacing: u32,
    pub continuous: u32,
    pub ring: u32,
    pub folders: u32,
    pub bar_top: u32,
    pub dark: u32,
    pub fg: TsubasaRgb,
    pub accent: TsubasaRgb,
    pub on_accent: TsubasaRgb,
    pub swatch: TsubasaRgb,
    pub ui: f32,
    /// The current space's wallpaper darkness, 0–1.
    pub dim: f32,
    /// The window's buttons show in the bar.
    pub window_buttons: u32,
    /// Every tab in the bar shows its title (off: only the focused one; the rest are icons).
    pub tab_titles: u32,
    /// Long titles in the tab bar get short names from Apple Intelligence.
    pub ai_tab_titles: u32,
    /// The window's corners are concentric with the pages' (`window_corner`).
    pub concentric: u32,
    /// The window's corner radius (as the host measured it, else the usual one).
    pub window_radius: f32,
    /// The radius the window's own corners take, concentric with the pages' (0: the system's).
    pub window_corner: f32,
}

#[repr(C)]
pub struct TsubasaPageInfo {
    pub id: Id,
    pub folder: Id,
    pub space: u32,
    pub flags: u32,
    pub rect: TsubasaRect,
    pub content_w: f32,
    pub alpha: f32,
    pub width: u32,
    pub audio: u32,
    pub loading: f32,
    pub mem_mb: u32,
    pub idle_s: f32,
    pub title: *const c_char,
    pub url: *const c_char,
    pub domain: *const c_char,
    pub fav_letter: *const c_char,
    pub fav_rgb: TsubasaRgb,
    pub dev: f32,
    pub dev_w: f32,
    pub side_w: f32,
}

#[repr(C)]
pub struct TsubasaFoldInfo {
    pub id: Id,
    pub rect: TsubasaRect,
    pub collapsed: u32,
    pub count: u32,
    pub rgb: TsubasaRgb,
    pub name: *const c_char,
}

#[repr(C)]
pub struct TsubasaSpaceInfo {
    pub name: *const c_char,
    pub icon: u32,
    pub swatch: TsubasaRgb,
    pub pages: u32,
    pub asleep: u32,
    pub awake_mb: u32,
    pub current: u32,
    /// Separate logins: the space has its own cookies and logins.
    pub isolated: u32,
    /// Not the current space, and one of its running pages shows more unread items than when the
    /// space was last in front (its title's count went up).
    pub unread: u32,
}

#[repr(C)]
pub struct TsubasaCommand {
    pub kind: u32,
    pub id: Id,
    pub text: *const c_char,
    /// Whose cookies and logins a page it opens gets (Open into a new tab, OpenMini, Restore,
    /// Reopen): 0 the shared ones, or a space's id.
    pub partition: u64,
    /// Restore: the page's saved title (or NULL). `id` is 1 when it comes back asleep.
    pub title: *const c_char,
}

#[repr(C)]
pub struct TsubasaPanelInfo {
    pub open: u32,
    pub addr: Id,
    pub scope: u32,
    pub sel: u32,
    pub show_pins: u32,
    pub query: *const c_char,
    /// The preview's shortcuts on a page (keymap, owner Panel): pin, sleep, close.
    pub preview_keys: [*const c_char; 5],
    /// Opened from anywhere: 1 links open in the mini window, 2 in the browser (0: ⌘T or ⌘L).
    pub anywhere: u32,
}

#[repr(C)]
pub struct TsubasaPanelRow {
    pub group: *const c_char,
    pub kind: u32,
    pub page: Id,
    pub space: u32,
    pub index: u32,
    pub focused: u32,
    pub asleep: u32,
    pub other_space: u32,
    pub title: *const c_char,
    pub sub: *const c_char,
    pub detail: *const c_char,
    pub keys: *const c_char,
    pub space_name: *const c_char,
    pub space_rgb: TsubasaRgb,
    pub fav_letter: *const c_char,
    pub fav_rgb: TsubasaRgb,
    pub value: f64,
}

#[repr(C)]
pub struct TsubasaPin {
    pub name: *const c_char,
    pub url: *const c_char,
    pub rgb: TsubasaRgb,
}

/// Strings handed out, kept alive until the next call of the same kind.
#[derive(Default)]
struct Arena(Vec<CString>);

impl Arena {
    fn put(&mut self, s: &str) -> *const c_char {
        let c = CString::new(s.replace('\0', "")).unwrap_or_default();
        let p = c.as_ptr();
        self.0.push(c);
        p
    }
}

pub struct TsubasaCore {
    r: Tsubasa,
    store: Option<String>,
    pages: Arena,
    folds: Arena,
    spaces: Arena,
    panel: Arena,
    /// The site ⌘T is searching (its own arena: the panel's is refilled with each read of the rows).
    searching: Arena,
    /// The panel's completion (`tsubasa_core_panel_completion`).
    completion: Arena,
    cmd: Arena,
    rules: Arena,
    site: Arena,
    pins: Arena,
    clean: Arena,
    shield_off: CString,
}

fn core<'a>(p: *mut TsubasaCore) -> Option<&'a mut TsubasaCore> {
    // SAFETY: the view layer passes the pointer tsubasa_core_new returned, on the main thread.
    unsafe { p.as_mut() }
}

fn cstr<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        None
    } else {
        // SAFETY: a NUL-terminated string from the caller, valid for this call.
        unsafe { CStr::from_ptr(p) }.to_str().ok()
    }
}

/// # Safety
/// `out` has room for `cap` items, or is null.
unsafe fn slice<'a, T>(out: *mut T, cap: u32) -> &'a mut [T] {
    if out.is_null() || cap == 0 {
        &mut []
    } else {
        // SAFETY: as documented.
        unsafe { std::slice::from_raw_parts_mut(out, cap as usize) }
    }
}

fn domain(url: &str) -> &str {
    let u = url.split("://").nth(1).unwrap_or(url);
    let d = u.split('/').next().unwrap_or(u);
    d.strip_prefix("www.").unwrap_or(d)
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_new(width: f32, height: f32, scale: f32) -> *mut TsubasaCore {
    let r = Tsubasa::browser((width, height), scale);
    Box::into_raw(Box::new(TsubasaCore { r, store: None, pages: Arena::default(), folds: Arena::default(), spaces: Arena::default(), panel: Arena::default(), searching: Arena::default(), completion: Arena::default(), cmd: Arena::default(), rules: Arena::default(), site: Arena::default(), pins: Arena::default(), clean: Arena::default(), shield_off: CString::default() }))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_free(p: *mut TsubasaCore) {
    if !p.is_null() {
        // SAFETY: the pointer came from tsubasa_core_new and isn't used again.
        drop(unsafe { Box::from_raw(p) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_resize(p: *mut TsubasaCore, width: f32, height: f32, scale: f32) {
    if let Some(c) = core(p) {
        c.r.resize((width, height), scale);
    }
}

/// The window's corner radius in points (0 in full screen, where its corners are square).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_window_radius(p: *mut TsubasaCore, radius: f32) {
    if let Some(c) = core(p) {
        let r = radius.max(0.0);
        if c.r.m.window_radius != Some(r) {
            c.r.m.window_radius = Some(r);
            c.r.changed = true;
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tick(p: *mut TsubasaCore, dt: f32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let (moved, changed) = c.r.tick(dt.clamp(0.0, 0.05));
    u32::from(moved) | u32::from(changed) << 1 | u32::from(c.r.panel.open) << 2
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_look(p: *mut TsubasaCore, out: *mut TsubasaLook) {
    let (Some(c), false) = (core(p), out.is_null()) else { return };
    let m = c.r.m.metrics();
    let s = &c.r.m.settings;
    let shown = c.r.m.space().theme.clone();
    let ch = theme::chrome(&shown);
    let look = TsubasaLook {
        gap: m.gap,
        pad: m.pad,
        band: m.band,
        radius: m.radius,
        fold_pad: m.fold_pad,
        spine: m.spine,
        deck: m.deck,
        spacing: Spacing::ALL.iter().position(|x| *x == s.spacing).unwrap_or(1) as u32,
        continuous: u32::from(s.corners == Corners::Squircle),
        ring: match s.ring {
            RingStyle::Glow => 0,
            RingStyle::Hairline => 1,
            RingStyle::Gradient => 2,
            RingStyle::LiftOnly => 3,
        },
        folders: u32::from(s.folders == FolderStyle::Outline),
        bar_top: u32::from(s.bar == BarPos::Top),
        dark: u32::from(ch.dark),
        fg: rgb(ch.fg),
        accent: rgb(ch.accent),
        on_accent: rgb(ch.on_accent),
        swatch: rgb(ch.swatch),
        ui: m.ui,
        dim: shown.darkness,
        window_buttons: u32::from(s.window_buttons),
        tab_titles: u32::from(s.tab_titles),
        ai_tab_titles: u32::from(s.ai_tab_titles),
        concentric: u32::from(s.concentric),
        window_radius: c.r.m.window_radius(),
        window_corner: m.window_corner(s).unwrap_or(0.0),
    };
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(look) };
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_scroll(p: *mut TsubasaCore) -> f32 { core(p).map_or(0.0, |c| c.r.anim.scroll_x()) }

/// # Safety
/// `out` has room for `capacity` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_pages(p: *mut TsubasaCore, all: u32, out: *mut TsubasaPageInfo, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    c.pages.0.clear();
    let r = &c.r;
    let rest = r.layout();
    let l = r.anim.current(&rest);
    let scroll = r.anim.scroll_x();
    let top = r.strip_top();
    let w = r.m.size.0;
    let alpha = if r.panel.open { 0.82 } else { 1.0 };
    let metrics = r.m.metrics();
    let avail = (w - 2.0 * metrics.pad).max(1.0);
    // Every frame of an animation asks (2): the words of a page out of sight aren't copied for it.
    let words = |pg: &crate::model::Page, visible: bool| all != 2 || visible || pg.float != Float::None;
    let mut n = 0;
    for (si, s) in r.m.spaces.iter().enumerate() {
        if all != 1 && si != r.m.current {
            continue;
        }
        for pg in &s.pages {
            if n == out.len() {
                return n as u32;
            }
            let col = if si == r.m.current { l.col(pg.id) } else { None };
            let (rect, visible, folded) = match col {
                Some(cl) => {
                    let x = cl.rect.x - scroll;
                    let vis = !cl.hidden && cl.rect.w > 1.0 && x + cl.rect.w > -200.0 && x < w + 200.0;
                    (TsubasaRect { x, y: cl.rect.y + top, w: cl.rect.w, h: cl.rect.h }, vis, cl.hidden)
                }
                None => (TsubasaRect::default(), false, false),
            };
            let content_w = r.closing_width(pg.id).unwrap_or_else(|| rest.col(pg.id).map_or(rect.w, |cl| cl.rect.w)).max(rect.w);
            let flags = u32::from(visible)
                | u32::from(s.focus == Some(pg.id) && si == r.m.current) << 1
                | u32::from(pg.state == PageState::Asleep) << 2
                | u32::from(pg.pinned) << 3
                | u32::from(pg.closing) << 4
                | u32::from(folded) << 5
                | u32::from(pg.float == Float::Peek) << 6
                | u32::from(pg.float == Float::Mini) << 7
                | u32::from(pg.devtools != 0.0) << 8
                | u32::from(pg.away_from_pin()) << 9;
            let info = TsubasaPageInfo {
                id: pg.id,
                folder: pg.folder.unwrap_or(0),
                space: si as u32,
                flags,
                rect,
                content_w,
                alpha,
                // As it shows on this window (a third on a small screen shows as a half).
                width: pg.width.shown(avail, metrics.gap).code(),
                audio: match pg.audio {
                    Audio::Silent => 0,
                    Audio::Playing => 1,
                    Audio::Muted => 2,
                },
                loading: pg.loading.unwrap_or(-1.0),
                mem_mb: pg.mem_mb,
                idle_s: (r.now - pg.last_used) as f32,
                title: if words(pg, visible) { c.pages.put(pg.shown_title()) } else { c"".as_ptr() },
                url: if words(pg, visible) { c.pages.put(&pg.url) } else { c"".as_ptr() },
                domain: if words(pg, visible) { c.pages.put(domain(&pg.url)) } else { c"".as_ptr() },
                fav_letter: if words(pg, visible) { c.pages.put(&pg.fav.letter) } else { c"".as_ptr() },
                fav_rgb: rgb(pg.fav.rgb),
                dev: col.map_or(0.0, |cl| cl.dev),
                dev_w: if si == r.m.current { rest.col(pg.id).map_or(0.0, |cl| cl.dev) } else { 0.0 },
                side_w: if si == r.m.current { crate::model::side_width(pg.side, r.m.size.0 - 2.0 * r.m.metrics().pad) } else { 0.0 },
            };
            out[n] = info;
            n += 1;
        }
    }
    n as u32
}

/// # Safety
/// `out` has room for `capacity` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_folds(p: *mut TsubasaCore, out: *mut TsubasaFoldInfo, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    c.folds.0.clear();
    let r = &c.r;
    let l = r.anim.current(&r.layout());
    let (scroll, top) = (r.anim.scroll_x(), r.strip_top());
    let dark = theme::chrome(&r.m.space().theme).dark;
    let s = r.m.space();
    let mut n = 0;
    for f in &l.folds {
        let (Some(folder), true) = (s.folder(f.id), n < out.len()) else { continue };
        out[n] = TsubasaFoldInfo {
            id: f.id,
            rect: TsubasaRect { x: f.rect.x - scroll, y: f.rect.y + top, w: f.rect.w, h: f.rect.h },
            collapsed: u32::from(f.collapsed),
            // Its pages in the strip: not ones above it (Peek, the mini window) or closing.
            count: s.pages.iter().filter(|pg| pg.folder == Some(f.id) && pg.float == Float::None && !pg.closing).count() as u32,
            rgb: rgb(theme::folder_colour(folder.hue, dark)),
            name: c.folds.put(&folder.name),
        };
        n += 1;
    }
    n as u32
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_ring(p: *mut TsubasaCore, out: *mut TsubasaRect) -> u32 {
    let (Some(c), false) = (core(p), out.is_null()) else { return 0 };
    let r = &c.r;
    match r.anim.ring().filter(|_| r.anim.ring_shown) {
        Some(rr) => {
            // SAFETY: a valid pointer from the caller.
            unsafe { out.write(TsubasaRect { x: rr.x - r.anim.scroll_x(), y: rr.y + r.strip_top(), w: rr.w, h: rr.h }) };
            1
        }
        None => 0,
    }
}

/// # Safety
/// `out` has room for `capacity` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_spaces(p: *mut TsubasaCore, out: *mut TsubasaSpaceInfo, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    c.spaces.0.clear();
    // What the space in front shows has been seen.
    let cur = c.r.m.current;
    if let Some(s) = c.r.m.spaces.get_mut(cur) {
        for pg in &mut s.pages {
            pg.unread_seen = pg.unread;
        }
    }
    let mut n = 0;
    for (i, s) in c.r.m.spaces.iter().enumerate() {
        if n == out.len() {
            break;
        }
        out[n] = TsubasaSpaceInfo {
            name: c.spaces.put(&s.name),
            icon: s.icon,
            swatch: rgb(theme::chrome(&s.theme).swatch),
            pages: s.pages.len() as u32,
            asleep: s.pages.iter().filter(|pg| pg.state == PageState::Asleep).count() as u32,
            awake_mb: s.pages.iter().filter(|pg| pg.state == PageState::Awake).map(|pg| pg.mem_mb).sum(),
            current: u32::from(i == c.r.m.current),
            isolated: u32::from(s.isolated),
            unread: u32::from(
                i != cur && s.pages.iter().any(|pg| pg.state != PageState::Asleep && pg.unread > pg.unread_seen),
            ),
        };
        n += 1;
    }
    n as u32
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_memory_mb(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| c.r.m.memory_mb()) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_command(p: *mut TsubasaCore, out: *mut TsubasaCommand) -> u32 {
    let (Some(c), false) = (core(p), out.is_null()) else { return 0 };
    let Some(cmd) = c.r.take_command() else { return 0 };
    c.cmd.0.clear();
    let partition = match &cmd {
        Command::Open { into: None, .. } | Command::OpenMini(_) => c.r.partition_for_open(),
        Command::Restore(url) => c.r.partition_for_restore(url),
        Command::Reopen { partition, .. } | Command::UndoClose { partition, .. } => *partition,
        _ => 0,
    };
    // A saved page coming back: whether it comes back asleep (the browser then makes it a tab that
    // knows its address and title but loads nothing until it's woken), and its title.
    let mut title: *const c_char = std::ptr::null();
    let mut asleep = false;
    if let Command::Restore(url) = &cmd {
        if let Some(sp) = c.r.restoring.iter().find(|s| s.url == *url) {
            asleep = sp.asleep;
            title = c.cmd.put(&sp.title);
        }
    }
    let (kind, id, text) = match cmd {
        Command::Activate(id) => (1, id, std::ptr::null()),
        Command::Close(id) => (2, id, std::ptr::null()),
        Command::Back(id) => (3, id, std::ptr::null()),
        Command::Forward(id) => (4, id, std::ptr::null()),
        Command::Reload(id) => (5, id, std::ptr::null()),
        Command::Open { text, into } => (6, into.unwrap_or(0), c.cmd.put(&text)),
        Command::Suggest { query, history } => (7, u64::from(history), c.cmd.put(&query)),
        Command::Restore(url) => (8, u64::from(asleep), c.cmd.put(&url)),
        Command::Sleep(id) => (9, id, std::ptr::null()),
        Command::Show(what) => (
            10,
            match what {
                Show::Overview => 0,
                Show::Settings => 1,
                Show::Downloads => 2,
                Show::Extensions => 3,
                Show::Spaces => 4,
                Show::Memory => 5,
                Show::Switcher(step) => if step >= 0 { 6 } else { 7 },
                Show::MoveMenu => 8,
                Show::Find(step) => if step == 0 { 9 } else if step > 0 { 10 } else { 11 },
                Show::ConfirmMove => 12,
                Show::FillPassword => 13,
                Show::PasswordsApp => 14,
                Show::NewSpace => 15,
                Show::MovePage => 16,
                Show::CopyLink => 17,
                Show::AskAgent(page) => if page { 20 } else { 19 },
                Show::AgentChats => 21,
                Show::PictureInPicture => 22,
                Show::OpenClipboard => 18,
                Show::Bookmark => 23,
                Show::Reader => 24,
                Show::Print => 25,
                Show::PrivateWindow => 26,
                Show::Rewind => 27,
                Show::NextChange => 28,
                Show::CutOut => 29,
                Show::NoBoard => 30,
                Show::PageFiles => 31,
                Show::Tour => 32,
            },
            std::ptr::null(),
        ),
        Command::OpenMini(text) => (11, 0, c.cmd.put(&text)),
        // `before` in milliseconds.
        Command::History { query, before } => (12, (before.max(0.0) * 1000.0) as u64, c.cmd.put(&query)),
        Command::DeleteHistory(url) => (13, 0, c.cmd.put(&url)),
        Command::Reopen { id, .. } => (14, id, std::ptr::null()),
        Command::Bookmarks(query) => (15, 0, c.cmd.put(&query)),
        Command::RemoveBookmark(url) => (16, 0, c.cmd.put(&url)),
        Command::UndoClose { url, front, .. } => (17, u64::from(front), c.cmd.put(&url)),
        Command::FloatNext(_) => unreachable!("take_command applies it"),
    };
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(TsubasaCommand { kind, id, text, partition, title }) };
    kind
}

/// Commands this browser can't do, by name ("Rewind,CutOut", `panel::Cmd`'s): not listed in ⌘T, and
/// their keys go on to the page. Each call replaces the last.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_without(p: *mut TsubasaCore, commands: *const c_char) {
    if let Some(c) = core(p) {
        let names: Vec<&str> = cstr(commands).unwrap_or("").split(',').map(str::trim).collect();
        c.r.m.without = COMMANDS.iter().map(|x| x.cmd).filter(|x| names.contains(&format!("{x:?}").as_str())).collect();
        c.r.changed = true;
    }
}

/// ⇧⌘T: what the person closed last comes back.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_undo_close(p: *mut TsubasaCore) {
    if let Some(c) = core(p) {
        c.r.undo_close();
    }
}

/// After the browser has been asked (kTsubasaCmdUndoClose): 1 if the page didn't come.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_undo_done(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| u32::from(c.r.undo_done())) }

/// How many pages the person has closed since last asked; `pinned` (may be NULL): 1 if one was pinned.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_closed_note(p: *mut TsubasaCore, pinned: *mut u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let (n, pin) = c.r.take_closed_note();
    if !pinned.is_null() {
        // SAFETY: a valid pointer from the caller.
        unsafe { pinned.write(u32::from(pin)) };
    }
    n
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_add(p: *mut TsubasaCore, id: Id, append: u32, active: u32) {
    if let Some(c) = core(p) {
        let mut page = blank_page(id);
        page.width = c.r.m.settings.new_tab_width;
        c.r.add_tab(page, append != 0, active != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_remove(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.remove_tab(id);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_update(p: *mut TsubasaCore, id: Id, title: *const c_char, url: *const c_char, loading: f32, audio: u32) {
    let Some(c) = core(p) else { return };
    let Some(pg) = c.r.page_mut(id) else { return };
    if let Some(t) = cstr(title) {
        pg.title = t.to_string();
        // Fewer than before (read somewhere else, or on the page): that's the new baseline.
        pg.unread = crate::model::unread_in_title(t);
        pg.unread_seen = pg.unread_seen.min(pg.unread);
    }
    let mut first_url = None;
    if let Some(u) = cstr(url) {
        if pg.url != u {
            pg.fav = fav_for(u);
            if pg.url.is_empty() {
                first_url = Some(u.to_string());
            }
        }
        pg.url = u.to_string();
    }
    pg.loading = (loading >= 0.0).then_some(loading);
    pg.audio = match audio {
        1 => Audio::Playing,
        2 => Audio::Muted,
        _ => Audio::Silent,
    };
    let url_now = pg.url.clone();
    if let Some(u) = first_url {
        c.r.dirty = true;
        c.r.adopt_restored(id, &u);
        crate::syncops::after_adopt(&mut c.r, id, c.store.as_deref());
    }
    c.r.route_new_page(id, &url_now);
    c.r.fit_known(id);
    // In its space now (restored, routed): its storage may need to follow.
    c.r.reconcile();
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_asleep(p: *mut TsubasaCore, id: Id, asleep: u32) {
    if let Some(c) = core(p) {
        c.r.browser_asleep(id, asleep != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_activated(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.browser_activated(id);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_focus(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.focus(id);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page(p: *mut TsubasaCore, id: Id, action: u32) {
    if let Some(c) = core(p) {
        c.r.page_cmd(id, ["back", "fwd", "reload", "close"].get(action as usize).copied().unwrap_or(""));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_toggle_folder(p: *mut TsubasaCore, folder: Id) {
    if let Some(c) = core(p) {
        c.r.toggle_folder(folder);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_switch_space(p: *mut TsubasaCore, index: u32) {
    if let Some(c) = core(p) {
        c.r.switch_space(index as usize);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_wheel(p: *mut TsubasaCore, dx: f32) {
    if let Some(c) = core(p) {
        c.r.wheel(dx);
    }
}

/// The hand let go of the strip: it doesn't stay between a board and the first page.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_settle(p: *mut TsubasaCore) {
    if let Some(c) = core(p) {
        c.r.settle();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_set_board(p: *mut TsubasaCore, space: u64, on: u32) {
    if let Some(c) = core(p) {
        c.r.set_board(space, on != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_show_board(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| u32::from(c.r.show_board())) }

/// Where the current space's board is in the window now (0: it has none). `at`: the strip is at it.
///
/// # Safety
/// `out` and `at` can be written.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_board(p: *mut TsubasaCore, out: *mut TsubasaRect, at: *mut u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let Some(b) = c.r.layout().board else { return 0 };
    // SAFETY: as documented.
    unsafe {
        out.write(TsubasaRect { x: b.x - c.r.anim.scroll_x(), y: b.y + c.r.strip_top(), w: b.w, h: b.h });
        at.write(u32::from(c.r.at_board()));
    }
    1
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_sleep(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.sleep(id);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_sleep_space(p: *mut TsubasaCore, space: u32) -> u32 { core(p).map_or(0, |c| c.r.sleep_space(space as usize) as u32) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_sleep_idle(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| c.r.sleep_idle().0 as u32) }

/// The pages that may go to sleep by themselves (`Model::may_sleep`), up to `cap`; how many written.
///
/// # Safety
/// `out` holds `cap` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_may_sleep(
    p: *mut TsubasaCore,
    out: *mut Id,
    cap: u32,
) -> u32 {
    let (Some(c), false) = (core(p), out.is_null()) else { return 0 };
    let ids = c.r.m.may_sleep();
    let n = ids.len().min(cap as usize);
    // SAFETY: as documented.
    unsafe { std::ptr::copy_nonoverlapping(ids.as_ptr(), out, n) };
    n as u32
}

fn key_of(key: u32, text: &str) -> Key {
    match key {
        1 => Key::Left,
        2 => Key::Right,
        3 => Key::Up,
        4 => Key::Down,
        5 => Key::Escape,
        6 => Key::Enter,
        7 => Key::Backspace,
        9 => Key::Tab,
        _ => Key::Text(text.to_string()),
    }
}

fn mods_of(m: u32) -> Mods { Mods { shift: m & 1 != 0, ctrl: m & 2 != 0, alt: m & 4 != 0, cmd: m & 8 != 0 } }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_key(p: *mut TsubasaCore, key: u32, mods: u32, text: *const c_char) -> u32 {
    let Some(c) = core(p) else { return 0 };
    u32::from(c.r.key(&key_of(key, cstr(text).unwrap_or("")), mods_of(mods)))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_set(p: *mut TsubasaCore, which: u32, value: u32) {
    let Some(c) = core(p) else { return };
    let v = value as usize;
    c.r.set_settings(|s| match which {
        0 => s.spacing = Spacing::ALL[v.min(3)],
        // 2: the one build's "Concentric" shape, now squircles that follow the window.
        1 => {
            if v == 2 {
                s.corners = Corners::Squircle;
                s.concentric = true;
            } else {
                s.corners = Corners::ALL[v.min(1)];
            }
        }
        2 => s.ring = [RingStyle::Glow, RingStyle::Hairline, RingStyle::Gradient, RingStyle::LiftOnly][v.min(3)],
        3 => s.folders = if v == 0 { FolderStyle::Spine } else { FolderStyle::Outline },
        4 => s.bar = if v == 0 { BarPos::Bottom } else { BarPos::Top },
        5 => s.launch = [Launch::RestoreAsleep, Launch::KeepPins, Launch::Sweep][v.min(2)],
        6 => s.sweep_hours = (value).clamp(1, 24 * 30),
        7 => s.peek_pinned = v != 0,
        8 => s.peek_shift = v != 0,
        9 => s.peek_cross_site = v != 0,
        10 => s.switcher_all_spaces = v != 0,
        11 => s.window_buttons = v != 0,
        12 => s.ai_names = v != 0,
        13 => s.wake_on_focus = v != 0,
        14 => s.shield = v != 0,
        15 => s.agent_reach = v.min(2) as u8,
        16 => s.agent_pages = v.min(2) as u8,
        17 => s.tab_titles = v != 0,
        18 => s.ai_tab_titles = v != 0,
        19 => s.new_tab_width = if v >= 4 { Width::Fit(0) } else { Width::ALL[v] },
        20 => s.concentric = v != 0,
        21 => s.sleep_hours = value.min(24 * 7),
        _ => {}
    });
}

/// The space agents work in (made if needed); its index.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_agent_space(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| c.r.agent_space() as u32) }

/// The next tab the browser adds goes to space `space`, in the background (for an agent's page).
/// A page a link in another space's page opened (an agent's): into that space, after its opener.
/// 1 if it moved.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_follow_opener(p: *mut TsubasaCore, id: Id, opener: Id) -> u32 {
    core(p).map_or(0, |c| c.r.follow_opener(id, opener) as u32)
}

/// 1 if page `id` is in the agents' space (reads no lists: safe while the caller holds
/// tsubasa_core_pages' or tsubasa_core_spaces' strings).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_in_agent_space(p: *mut TsubasaCore, id: Id) -> u32 {
    core(p).map_or(0, |c| c.r.m.space_of(id).is_some_and(|si| c.r.m.spaces[si].name == crate::state::AGENT_SPACE) as u32)
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_next_tab_in(p: *mut TsubasaCore, space: u32) {
    if let Some(c) = core(p) {
        c.r.pending_space = Some(space as usize);
    }
}

/// The browser measured its memory: `total` MB, and `count` pages' MB (`ids[i]` uses `mb[i]`).
///
/// # Safety
/// `ids` and `mb` hold `count` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_set_memory(p: *mut TsubasaCore, total: u32, ids: *const Id, mb: *const u32, count: u32) {
    let Some(c) = core(p) else { return };
    let pages: Vec<(Id, u32)> = if count == 0 || ids.is_null() || mb.is_null() {
        Vec::new()
    } else {
        // SAFETY: as documented.
        unsafe { std::slice::from_raw_parts(ids, count as usize).iter().copied().zip(std::slice::from_raw_parts(mb, count as usize).iter().copied()).collect() }
    };
    c.r.m.set_memory(total, &pages);
    c.r.changed = true;
}

/// Imports Arc's sidebar (the text of its StorableSidebar.json): its spaces with their pinned
/// tabs and folders (asleep), its favorites as ⌘T's pinned sites. Returns the spaces made (0: it
/// wasn't Arc's sidebar); `pages` and `pins` (may be NULL) get how many of each.
///
/// # Safety
/// `pages` and `pins` are NULL or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_import_arc(p: *mut TsubasaCore, json: *const c_char, pages: *mut u32, pins: *mut u32) -> u32 {
    let (Some(c), Some(json)) = (core(p), cstr(json)) else { return 0 };
    let Some(arc) = crate::import::parse_arc(json) else { return 0 };
    let done = c.r.import_arc(&arc);
    // SAFETY: as documented.
    unsafe {
        if !pages.is_null() {
            pages.write(done.pages as u32);
        }
        if !pins.is_null() {
            pins.write(done.pins as u32);
        }
    }
    done.spaces as u32
}

/// Turns the shield off (`on` 0) or back on for the site of `url`.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_shield_site(p: *mut TsubasaCore, url: *const c_char, on: u32) {
    let (Some(c), Some(url)) = (core(p), cstr(url)) else { return };
    c.r.set_shield_for(url, on != 0);
}

/// A pinned page that wandered off goes back to its pinned address.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_back_to_pin(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.back_to_pin(id);
    }
}

/// Turns picture in picture off (`on` 0) or back on for the site of `url`.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_pip_site(p: *mut TsubasaCore, url: *const c_char, on: u32) {
    let (Some(c), Some(url)) = (core(p), cstr(url)) else { return };
    c.r.set_pip_for(url, on != 0);
}

/// 1 if picture in picture is on for the site of `url` (it is unless turned off for it).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_pip_on_for(p: *mut TsubasaCore, url: *const c_char) -> u32 {
    let (Some(c), Some(url)) = (core(p), cstr(url)) else { return 1 };
    u32::from(c.r.pip_on_for(url))
}

/// The sites the shield is off for, one per line (valid until the next call); "" when none.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_shield_off_sites(p: *mut TsubasaCore) -> *const c_char {
    let Some(c) = core(p) else { return c"".as_ptr() };
    c.shield_off = CString::new(c.r.m.settings.shield_off.join("\n")).unwrap_or_default();
    c.shield_off.as_ptr()
}

// --- The command panel ---

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_open(p: *mut TsubasaCore, addr: u32) {
    if let Some(c) = core(p) {
        c.r.open_panel(addr != 0);
    }
}

/// ⌘L in the mini window: the panel opened on that page (its address; its own controls).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_open_on(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.open_panel_on(id);
    }
}

/// ⌘T from anywhere (the shortcut, over another app): what's chosen opens in the mini window
/// (`browser` 0) or the browser's space in front (1).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_open_anywhere(p: *mut TsubasaCore, browser: u32) {
    if let Some(c) = core(p) {
        c.r.open_panel_anywhere(if browser != 0 { crate::panel::To::Browser } else { crate::panel::To::Mini });
    }
}

/// Where the panel opened from anywhere sent its choice: 0 nowhere, 1 the mini window, 2 the
/// browser. Asked once (it reads 0 after).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_went(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| c.r.take_went()) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_close(p: *mut TsubasaCore) {
    if let Some(c) = core(p) {
        c.r.close_panel();
    }
}

/// The labels of ⌘P, ⌘S, ⌘⌫ in the panel, made once from the keymap.
fn preview_keys() -> [*const c_char; 5] {
    use crate::keymap::{Action, action_label};
    static KEYS: std::sync::OnceLock<[std::ffi::CString; 5]> = std::sync::OnceLock::new();
    let k = KEYS.get_or_init(|| [Action::PreviewPin, Action::PreviewSleep, Action::PreviewClose, Action::PreviewPeek, Action::PreviewMove].map(|a| std::ffi::CString::new(action_label(a)).unwrap_or_default()));
    [k[0].as_ptr(), k[1].as_ptr(), k[2].as_ptr(), k[3].as_ptr(), k[4].as_ptr()]
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_info(p: *mut TsubasaCore, out: *mut TsubasaPanelInfo) {
    let (Some(c), false) = (core(p), out.is_null()) else { return };
    let pn = &c.r.panel;
    c.panel.0.clear();
    let info = TsubasaPanelInfo {
        open: u32::from(pn.open),
        addr: pn.addr.unwrap_or(0),
        scope: Scope::ALL.iter().position(|s| *s == pn.scope()).unwrap_or(0) as u32,
        sel: pn.sel as u32,
        show_pins: u32::from(pn.addr.is_none() && pn.query.trim().is_empty() && matches!(pn.scope(), Scope::All | Scope::Pages)),
        query: c.panel.put(&pn.query),
        preview_keys: preview_keys(),
        anywhere: match pn.anywhere {
            None => 0,
            Some(crate::panel::To::Mini) => 1,
            Some(_) => 2,
        },
    };
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(info) };
}

/// # Safety
/// `out` has room for `capacity` rows.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_panel_rows(p: *mut TsubasaCore, out: *mut TsubasaPanelRow, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    // The panel's own strings (the query) stay: rows get their own space after them.
    let keep = c.panel.0.len().min(1);
    c.panel.0.truncate(keep);
    let r = &c.r;
    let groups = r.panel_results();
    let addr = r.panel.addr.is_some();
    let null = std::ptr::null();
    let mut n = 0;
    for g in &groups {
        for (k, it) in g.items.iter().enumerate() {
            if n == out.len() {
                return n as u32;
            }
            let a = &mut c.panel;
            let group = if k == 0 { a.put(&g.label) } else { null };
            let mut row = TsubasaPanelRow {
                group,
                kind: 0,
                page: 0,
                space: 0,
                index: 0,
                focused: 0,
                asleep: 0,
                other_space: 0,
                title: null,
                sub: null,
                detail: null,
                keys: null,
                space_name: null,
                space_rgb: TsubasaRgb::default(),
                fav_letter: null,
                fav_rgb: TsubasaRgb::default(),
                value: 0.0,
            };
            match it {
                Item::Page { space, id } => {
                    let s = &r.m.spaces[*space];
                    let Some(pg) = s.page(*id) else { continue };
                    row.kind = 1;
                    row.page = *id;
                    row.space = *space as u32;
                    row.focused = u32::from(s.focus == Some(*id) && *space == r.m.current);
                    row.asleep = u32::from(pg.state == PageState::Asleep);
                    row.other_space = u32::from(*space != r.m.current);
                    row.title = a.put(if pg.shown_title().is_empty() { domain(&pg.url) } else { pg.shown_title() });
                    row.sub = a.put(domain(&pg.url));
                    row.detail = a.put(&pg.url);
                    row.space_name = a.put(&s.name);
                    row.space_rgb = rgb(theme::chrome(&s.theme).swatch);
                    row.fav_letter = a.put(&pg.fav.letter);
                    row.fav_rgb = rgb(pg.fav.rgb);
                }
                Item::Pin(i) => {
                    let Some(pin) = r.m.settings.pins.get(*i) else { continue };
                    row.kind = 2;
                    row.index = *i as u32;
                    row.title = a.put(&pin.name);
                    row.sub = a.put(domain(&pin.url));
                    row.detail = a.put(&pin.url);
                    row.keys = a.put(&format!("⌘ {}", i + 1));
                    row.fav_letter = a.put(&pin.name[..1]);
                    row.fav_rgb = rgb(pin.rgb);
                }
                Item::Cmd(i) => {
                    let cmd = &COMMANDS[*i];
                    row.kind = 3;
                    row.index = *i as u32;
                    row.title = a.put(cmd.name);
                    row.detail = a.put(cmd.about);
                    let keys = crate::keymap::label(cmd.cmd);
                    if !keys.is_empty() {
                        row.keys = a.put(&keys);
                    }
                }
                Item::Url(t) => {
                    row.kind = 4;
                    row.title = a.put(&format!("{} {t}", if addr { "Go to" } else { "Open" }));
                    row.sub = a.put(match (addr, r.panel.anywhere) {
                        (true, _) => "in this page",
                        (false, Some(crate::panel::To::Mini)) => "mini window",
                        _ => "new page",
                    });
                    row.detail = a.put(t);
                }
                Item::Search(t) => {
                    row.kind = 5;
                    row.title = a.put(&format!("Search for “{t}”"));
                    row.sub = a.put("web search");
                    row.detail = a.put(t);
                }
                Item::Clipboard => {
                    let url = r.panel.clipboard.as_deref().unwrap_or("");
                    row.kind = 4;
                    row.title = a.put("Open copied link");
                    row.sub = a.put(if url.is_empty() { "from the clipboard" } else { domain(url) });
                    row.detail = a.put(if url.is_empty() { "The link you copied, in a new page" } else { url });
                    row.keys = a.put("↵");
                }
                Item::SiteHint(site) => {
                    // ↵ goes to the site, ⇥ searches it.
                    row.kind = 4;
                    row.title = a.put(&site.name);
                    row.sub = a.put(&site.host);
                    row.detail = a.put(&site.home());
                    row.keys = a.put(&format!("⇥ Search {}", site.name));
                    let fav = fav_for(&site.home());
                    row.fav_letter = a.put(site.name.get(..1).unwrap_or("·"));
                    row.fav_rgb = rgb(fav.rgb);
                }
                Item::SiteSearch { query, text } => {
                    let site = r.panel.site.as_ref().map_or("the site", |s| s.name.as_str());
                    row.kind = 5;
                    row.title = a.put(&format!("Search {site} for “{query}”"));
                    row.sub = a.put(site);
                    row.detail = a.put(text);
                }
                Item::Calc { expr, value } => {
                    row.kind = 6;
                    row.title = a.put(expr);
                    row.value = *value;
                }
                Item::Archived(i) => {
                    let Some(ar) = r.m.archive.get(*i) else { continue };
                    let fav = fav_for(&ar.url);
                    row.kind = 9;
                    row.title = a.put(if ar.title.is_empty() { domain(&ar.url) } else { &ar.title });
                    row.sub = a.put(&format!("archived · {}", domain(&ar.url)));
                    row.detail = a.put(&ar.url);
                    row.space_name = a.put(&ar.space);
                    row.fav_letter = a.put(&fav.letter);
                    row.fav_rgb = rgb(fav.rgb);
                }
                Item::Suggest(i) => {
                    let Some(sg) = r.panel.suggestions.get(*i) else { continue };
                    if sg.search {
                        row.kind = 8;
                        row.title = a.put(&sg.title);
                        row.sub = a.put("search");
                        row.detail = a.put(&sg.url);
                    } else {
                        let fav = fav_for(&sg.url);
                        row.kind = 7;
                        row.value = sg.time;
                        row.index = sg.visits;
                        row.title = a.put(if sg.title.is_empty() { domain(&sg.url) } else { &sg.title });
                        row.sub = a.put(domain(&sg.url));
                        row.detail = a.put(&sg.url);
                        row.fav_letter = a.put(&fav.letter);
                        row.fav_rgb = rgb(fav.rgb);
                    }
                }
            }
            out[n] = row;
            n += 1;
        }
    }
    n as u32
}

/// The site the panel is searching (Tab on its name), or null.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_site(p: *mut TsubasaCore) -> *const c_char {
    let Some(c) = core(p) else { return std::ptr::null() };
    match c.r.panel.site.clone() {
        Some(site) => {
            c.searching.0.clear();
            c.searching.put(&site.name)
        }
        None => std::ptr::null(),
    }
}

/// The rest of the selected result's address after what was typed (shown after the text), or null.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_completion(p: *mut TsubasaCore) -> *const c_char {
    let Some(c) = core(p) else { return std::ptr::null() };
    match c.r.panel_completion() {
        Some(rest) => {
            c.completion.0.clear();
            c.completion.put(&rest)
        }
        None => std::ptr::null(),
    }
}

/// Takes the completion (→ at the end of the field); 1 if there was one.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_complete(p: *mut TsubasaCore) -> u32 {
    core(p).map_or(0, |c| c.r.panel_complete() as u32)
}

/// Stops searching a site (⌫ in the empty field); 1 if it was.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_leave_site(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| u32::from(c.r.leave_site())) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_set_query(p: *mut TsubasaCore, text: *const c_char) {
    if let Some(c) = core(p) {
        c.r.set_query(cstr(text).unwrap_or(""));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_select(p: *mut TsubasaCore, row: u32) {
    if let Some(c) = core(p)
        && c.r.panel.sel != row as usize
    {
        c.r.panel.sel = row as usize;
        c.r.changed = true;
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_scope(p: *mut TsubasaCore, scope: u32) {
    if let Some(c) = core(p) {
        c.r.panel.scope = Scope::ALL.get(scope as usize).copied();
        c.r.panel.sel = 0;
        c.r.changed = true;
        c.r.ask_suggestions();
    }
}

#[repr(C)]
pub struct TsubasaSuggestion {
    pub title: *const c_char,
    pub url: *const c_char,
    pub search: u32,
    pub visits: u32,
    pub time: f64,
    pub day: *const c_char,
}

/// # Safety
/// `items` holds `count` suggestions (or is null).
unsafe fn suggestions(items: *const TsubasaSuggestion, count: u32) -> Vec<crate::panel::Suggestion> {
    let items = if items.is_null() || count == 0 {
        &[][..]
    } else {
        // SAFETY: as documented.
        unsafe { std::slice::from_raw_parts(items, count as usize) }
    };
    items
        .iter()
        .filter_map(|s| {
            let url = cstr(s.url)?.to_string();
            Some(crate::panel::Suggestion {
                title: cstr(s.title).unwrap_or("").to_string(),
                url,
                search: s.search != 0,
                time: if s.time.is_finite() { s.time } else { 0.0 },
                visits: s.visits,
                day: cstr(s.day).unwrap_or("").to_string(),
            })
        })
        .collect()
}

/// # Safety
/// `items` holds `count` suggestions (or is null).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_panel_suggest(p: *mut TsubasaCore, query: *const c_char, items: *const TsubasaSuggestion, count: u32) {
    let Some(c) = core(p) else { return };
    // SAFETY: as documented.
    let list = unsafe { suggestions(items, count) };
    c.r.suggest(cstr(query).unwrap_or(""), list);
}

/// # Safety
/// `items` holds `count` suggestions (or is null).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_panel_history(p: *mut TsubasaCore, query: *const c_char, items: *const TsubasaSuggestion, count: u32, append: u32, more: u32) {
    let Some(c) = core(p) else { return };
    // SAFETY: as documented.
    let list = unsafe { suggestions(items, count) };
    c.r.history(cstr(query).unwrap_or(""), list, append != 0, more != 0);
}

/// # Safety
/// `items` holds `count` suggestions (or is null).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_panel_bookmarks(p: *mut TsubasaCore, query: *const c_char, items: *const TsubasaSuggestion, count: u32) {
    let Some(c) = core(p) else { return };
    // SAFETY: as documented.
    let list = unsafe { suggestions(items, count) };
    c.r.bookmarks(cstr(query).unwrap_or(""), list);
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_more(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| u32::from(c.r.more_history())) }

/// The row's result, as `tsubasa_core_panel_rows` counted them.
fn panel_item(c: &TsubasaCore, row: u32) -> Option<Item> { c.r.panel_results().into_iter().flat_map(|g| g.items).nth(row as usize) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_peek(p: *mut TsubasaCore, row: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let Some(it) = panel_item(c, row) else { return 0 };
    u32::from(c.r.peek(it))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_delete(p: *mut TsubasaCore, row: u32) {
    let Some(c) = core(p) else { return };
    if let Some(Item::Suggest(i)) = panel_item(c, row) {
        c.r.delete_history(i);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_choose(p: *mut TsubasaCore, row: u32, new_page: u32) {
    let Some(c) = core(p) else { return };
    let items: Vec<Item> = c.r.panel_results().into_iter().flat_map(|g| g.items).collect();
    if let Some(it) = items.get(row as usize).cloned() {
        c.r.choose(it, new_page != 0);
    }
}

/// # Safety
/// `out` has room for `capacity` pins. Their strings last until the next call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_pins(p: *mut TsubasaCore, out: *mut TsubasaPin, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    c.pins.0.clear();
    let mut n = 0;
    for pin in &c.r.m.settings.pins {
        if n == out.len() {
            break;
        }
        out[n] = TsubasaPin { name: c.pins.put(&pin.name), url: c.pins.put(&pin.url), rgb: rgb(pin.rgb) };
        n += 1;
    }
    n as u32
}

/// Sets pinned site `index` (index = their count: adds one, up to nine). An empty name is made from
/// the address. Nothing changes for an empty address.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_pin_set(p: *mut TsubasaCore, index: u32, name: *const c_char, url: *const c_char) {
    let Some(c) = core(p) else { return };
    let Some(url) = cstr(url).map(str::trim).filter(|u| !u.is_empty()) else { return };
    let url = if url.contains("://") { url.to_string() } else { format!("https://{url}") };
    let pin = crate::panel::Pin::new(cstr(name).unwrap_or(""), &url);
    let pins = &mut c.r.m.settings.pins;
    let i = index as usize;
    if i < pins.len() {
        pins[i] = pin;
    } else if pins.len() < crate::panel::MAX_PINS {
        pins.push(pin);
    } else {
        return;
    }
    c.r.dirty = true;
    c.r.changed = true;
}

/// Removes pinned site `index`.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_pin_remove(p: *mut TsubasaCore, index: u32) {
    let Some(c) = core(p) else { return };
    if (index as usize) < c.r.m.settings.pins.len() {
        c.r.m.settings.pins.remove(index as usize);
        c.r.dirty = true;
        c.r.changed = true;
    }
}

/// Moves pinned site `from` to `to` (its ⌘ number changes with it).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_pin_move(p: *mut TsubasaCore, from: u32, to: u32) {
    let Some(c) = core(p) else { return };
    let pins = &mut c.r.m.settings.pins;
    let (f, t) = (from as usize, to as usize);
    if f < pins.len() && t < pins.len() && f != t {
        let pin = pins.remove(f);
        pins.insert(t, pin);
        c.r.dirty = true;
        c.r.changed = true;
    }
}

#[repr(C)]
pub struct TsubasaSettings {
    pub launch: u32,
    pub sweep_hours: u32,
    pub peek_pinned: u32,
    pub peek_shift: u32,
    pub peek_cross_site: u32,
    pub switcher_all_spaces: u32,
    pub window_buttons: u32,
    pub ai_names: u32,
    pub wake_on_focus: u32,
    pub shield: u32,
    pub shield_off: u32,
    pub agent_reach: u32,
    pub agent_pages: u32,
    /// How wide new tabs open: 0 ⅓, 1 ½, 2 ⅔, 3 full, 4 fitted to the site.
    pub new_tab_width: u32,
    /// Pages out of sight this many hours go to sleep by themselves (0: never).
    pub sleep_hours: u32,
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_settings(p: *mut TsubasaCore, out: *mut TsubasaSettings) {
    let (Some(c), false) = (core(p), out.is_null()) else { return };
    let s = &c.r.m.settings;
    let v = TsubasaSettings {
        launch: match s.launch {
            Launch::RestoreAsleep => 0,
            Launch::KeepPins => 1,
            Launch::Sweep => 2,
        },
        sweep_hours: s.sweep_hours,
        peek_pinned: u32::from(s.peek_pinned),
        peek_shift: u32::from(s.peek_shift),
        peek_cross_site: u32::from(s.peek_cross_site),
        switcher_all_spaces: u32::from(s.switcher_all_spaces),
        window_buttons: u32::from(s.window_buttons),
        ai_names: u32::from(s.ai_names),
        wake_on_focus: u32::from(s.wake_on_focus),
        shield: u32::from(s.shield),
        shield_off: s.shield_off.len() as u32,
        agent_reach: u32::from(s.agent_reach),
        agent_pages: u32::from(s.agent_pages),
        new_tab_width: if matches!(s.new_tab_width, Width::Fit(_)) { 4 } else { s.new_tab_width.code().min(3) },
        sleep_hours: s.sleep_hours,
    };
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(v) };
}

// --- Pages, spaces, folders ---

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_float(p: *mut TsubasaCore, id: Id, float: u32) {
    if let Some(c) = core(p) {
        c.r.set_float(id, [Float::None, Float::Peek, Float::Mini][(float as usize).min(2)]);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_devtools(p: *mut TsubasaCore, id: Id, width: f32) {
    if let Some(c) = core(p) {
        c.r.set_devtools(id, width);
    }
}

/// Dragging the developer drawer's edge: its width (points) follows at once.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_devtools_drag(p: *mut TsubasaCore, id: Id, width: f32) {
    if let Some(c) = core(p) {
        c.r.drag_devtools(id, width);
    }
}

/// An extension's side panel beside a page: 0 closed, -1 the default width, or its width.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_side(p: *mut TsubasaCore, id: Id, width: f32) {
    if let Some(c) = core(p) {
        c.r.set_side(id, width);
    }
}

/// Dragging the side panel's edge: its width (points) follows at once.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_side_drag(p: *mut TsubasaCore, id: Id, width: f32) {
    if let Some(c) = core(p) {
        c.r.drag_side(id, width);
    }
}

/// Opens text (an address or a search) as a new page right of the focused one.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_open(p: *mut TsubasaCore, text: *const c_char) {
    if let (Some(c), Some(t)) = (core(p), cstr(text)) {
        c.r.commands.push(crate::state::Command::Open { text: t.to_string(), into: None });
        c.r.changed = true;
    }
}

/// A link from another app: opens in the mini window.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_open_mini(p: *mut TsubasaCore, text: *const c_char) {
    if let (Some(c), Some(t)) = (core(p), cstr(text)) {
        c.r.open_mini(t);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_unfloat_into(p: *mut TsubasaCore, id: Id, space: u32) {
    if let Some(c) = core(p) {
        c.r.unfloat_into(id, space as usize);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_go(p: *mut TsubasaCore, id: Id) {
    if let Some(c) = core(p) {
        c.r.go(id);
    }
}

/// # Safety
/// `out` has room for `capacity` ids.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_recent(p: *mut TsubasaCore, out: *mut Id, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    let mut n = 0;
    for (si, id) in c.r.m.recent() {
        let floats = c.r.m.spaces[si].page(id).is_some_and(|pg| pg.float != Float::None || pg.closing);
        if n == out.len() || floats {
            continue;
        }
        out[n] = id;
        n += 1;
    }
    n as u32
}

/// Gives a page a name of its own (the tab bar shows it instead of the page's title); empty or
/// NULL: its own title again.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_rename(p: *mut TsubasaCore, id: Id, name: *const c_char) {
    let Some(c) = core(p) else { return };
    let name = cstr(name).unwrap_or("").trim().to_string();
    if let Some(si) = c.r.m.space_of(id)
        && let Some(pg) = c.r.m.spaces[si].page_mut(id)
        && pg.name != name
    {
        pg.name = name;
        c.r.dirty = true;
        c.r.changed = true;
    }
}

/// A page's address into `out` (NUL-terminated), without touching the lists `tsubasa_core_pages`
/// handed out (their strings stay valid). Its length, or 0 when there's no such page.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_url(p: *mut TsubasaCore, id: Id, out: *mut c_char, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let Some(pg) = c.r.m.spaces.iter().find_map(|s| s.page(id)) else { return 0 };
    let bytes = pg.url.as_bytes();
    if out.is_null() || capacity == 0 {
        return bytes.len() as u32;
    }
    let n = bytes.len().min(capacity as usize - 1);
    // SAFETY: the caller gives `capacity` bytes at `out`.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out.cast::<u8>(), n);
        *out.add(n) = 0;
    }
    bytes.len() as u32
}

/// A page's own title (what the site calls it), whatever name the person gave it.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_own_title(p: *mut TsubasaCore, id: Id, out: *mut c_char, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let Some(pg) = c.r.m.spaces.iter().find_map(|s| s.page(id)) else { return 0 };
    let bytes = pg.title.as_bytes();
    if out.is_null() || capacity == 0 {
        return bytes.len() as u32;
    }
    let n = bytes.len().min(capacity as usize - 1);
    // SAFETY: the caller gives `capacity` bytes at `out`.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out.cast::<u8>(), n);
        *out.add(n) = 0;
    }
    u32::from(!pg.name.is_empty())
}

/// Renames a folder.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_folder_rename(p: *mut TsubasaCore, folder: Id, name: *const c_char) {
    let Some(c) = core(p) else { return };
    if let Some(n) = cstr(name)
        && c.r.m.rename_folder(folder, n)
    {
        c.r.dirty = true;
        c.r.changed = true;
    }
}

#[repr(C)]
pub struct TsubasaFolderColour {
    pub name: *const c_char,
    pub hue: f32,
    pub rgb: TsubasaRgb,
    pub current: u32,
}

/// The colours a folder can be given, as the current space's mode shows them, the folder's own
/// marked current (none, if its hue is one of its own from before).
///
/// # Safety
/// `out` has room for `capacity` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_folder_colours(p: *mut TsubasaCore, folder: Id, out: *mut TsubasaFolderColour, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    let dark = theme::chrome(&c.r.m.space().theme).dark;
    let current = c.r.m.spaces.iter().flat_map(|s| &s.folders).find(|f| f.id == folder).and_then(|f| theme::folder_colour_index(f.hue));
    let mut n = 0;
    for (i, &(name, hue)) in theme::FOLDER_COLOURS.iter().enumerate() {
        if n >= out.len() {
            break;
        }
        out[n] = TsubasaFolderColour { name: name.as_ptr(), hue, rgb: rgb(theme::folder_colour(hue, dark)), current: u32::from(current == Some(i)) };
        n += 1;
    }
    n as u32
}

/// Gives a folder another colour (a hue, 0–360).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_folder_set_hue(p: *mut TsubasaCore, folder: Id, hue: f32) {
    let Some(c) = core(p) else { return };
    if hue.is_finite() && c.r.m.set_folder_hue(folder, hue) {
        c.r.dirty = true;
        c.r.changed = true;
    }
}

/// Puts a page into a folder of its space.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_folder_add(p: *mut TsubasaCore, folder: Id, id: Id) {
    let Some(c) = core(p) else { return };
    if c.r.m.join_folder(id, folder) {
        c.r.dirty = true;
        c.r.changed = true;
        c.r.reveal_focus(false);
    }
}

/// 0 pin/unpin, 1 new folder, 2 leave folder, 3 archive (close it, keep it in the Archive).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_do(p: *mut TsubasaCore, id: Id, what: u32) {
    let Some(c) = core(p) else { return };
    match what {
        0 => c.r.m.toggle_pin(id),
        1 => {
            // Named for now after the page's site; Tsubasa asks for a name straight away.
            let name = c.r.m.spaces.iter().find_map(|s| s.page(id)).map(|pg| pg.domain().trim_start_matches("www.").to_string()).filter(|d| !d.is_empty());
            c.r.m.new_folder(id, name.as_deref().unwrap_or("Folder"));
        }
        2 => c.r.m.leave_folder(id),
        3 => {
            if let Some(si) = c.r.m.space_of(id)
                && let Some(pg) = c.r.m.spaces[si].page(id)
            {
                let a = crate::model::Archived { title: pg.title.clone(), url: pg.url.clone(), space: c.r.m.spaces[si].name.clone(), when: crate::state::wall_clock() };
                c.r.m.archive.push(a);
                c.r.begin_close(id);
            }
        }
        _ => return,
    }
    c.r.dirty = true;
    c.r.changed = true;
    c.r.reveal_focus(false);
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_move(p: *mut TsubasaCore, id: Id, space: u32) {
    if let Some(c) = core(p) {
        c.r.request_move(id, space as usize, false);
    }
}

// --- Separate logins ---

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_tab_partition(p: *mut TsubasaCore, id: Id, partition: u64) {
    if let Some(c) = core(p) {
        c.r.tab_partition(id, partition);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_space_isolate(p: *mut TsubasaCore, space: u32, on: u32) {
    if let Some(c) = core(p) {
        c.r.set_isolated(space as usize, on != 0);
    }
}

/// The storage id of a space's own logins (its id), whether or not they're on now.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_space_partition(p: *mut TsubasaCore, space: u32) -> u64 {
    core(p).and_then(|c| c.r.m.spaces.get(space as usize).map(|s| s.id)).unwrap_or(0)
}

#[repr(C)]
pub struct TsubasaPendingMove {
    pub page: Id,
    pub space: u32,
    pub title: *const c_char,
    pub space_name: *const c_char,
    /// 1: into a space with its own logins; 0: out of one (to the shared ones or another's).
    pub into_own: u32,
}

/// The move waiting for the person's yes (`kTsubasaCmdShow` 12); 0 if none.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_pending_move(p: *mut TsubasaCore, out: *mut TsubasaPendingMove) -> u32 {
    let (Some(c), false) = (core(p), out.is_null()) else { return 0 };
    let Some(m) = c.r.pending_move else { return 0 };
    let Some(page) = c.r.m.spaces.iter().find_map(|s| s.page(m.id)) else { return 0 };
    let Some(space) = c.r.m.spaces.get(m.to) else { return 0 };
    c.site.0.clear();
    let title = if page.title.is_empty() { domain(&page.url).to_string() } else { page.title.clone() };
    let v = TsubasaPendingMove {
        page: m.id,
        space: m.to as u32,
        title: c.site.put(&title),
        space_name: c.site.put(&space.name),
        into_own: u32::from(space.isolated),
    };
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(v) };
    1
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_confirm_move(p: *mut TsubasaCore, yes: u32) {
    if let Some(c) = core(p) {
        c.r.confirm_move(yes != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_shift(p: *mut TsubasaCore, id: Id, by: i32) -> u32 { core(p).map_or(0, |c| u32::from(c.r.move_within(id, by))) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_place(p: *mut TsubasaCore, id: Id, before: Id) -> u32 {
    core(p).map_or(0, |c| u32::from(c.r.place(id, (before != 0).then_some(before))))
}

/// Puts everything on the strip where it's going, at once (the view layer animates it there).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_arrive(p: *mut TsubasaCore) {
    if let Some(c) = core(p) {
        c.r.arrive();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_width(p: *mut TsubasaCore, id: Id, width: u32) {
    let Some(c) = core(p) else { return };
    c.r.set_width(id, Width::from_code(width));
    c.r.fit_known(id);
    c.r.reveal_focus(false);
}

/// 1 if the view layer should measure page `id` for its site's width (it's fitted, awake, and on
/// a site it isn't fitted to yet); it answers with tsubasa_core_page_fit.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_fit_wanted(p: *mut TsubasaCore, id: Id) -> u32 { core(p).map_or(0, |c| u32::from(c.r.fit_wanted(id))) }

/// Page `id`'s site is built `points` wide (more than the strip: it fills any width): the page
/// fits it from now on, and the site is remembered.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_fit(p: *mut TsubasaCore, id: Id, points: f32) {
    if let Some(c) = core(p) {
        c.r.fit_page(id, points);
    }
}

/// Drags a page's edge: its width becomes `points` wide (no narrower than MIN_CUSTOM_WIDTH, no
/// wider than the strip), kept as a share of the strip so it follows the window's size.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_page_drag_width(p: *mut TsubasaCore, id: Id, points: f32) {
    if let Some(c) = core(p) {
        c.r.drag_width(id, points);
    }
}

/// A new space (switched to); its index.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_new_space(p: *mut TsubasaCore, name: *const c_char) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let n = c.r.m.spaces.len() + 1;
    let i = c.r.m.new_space(cstr(name).filter(|s| !s.trim().is_empty()).unwrap_or(&format!("Space {n}")));
    c.r.switch_space(i);
    c.r.dirty = true;
    c.r.changed = true;
    i as u32
}

/// Deletes a space: its pages move to `into`'s strip, or close (into = UINT32_MAX). 0 if it can't
/// (the last space, a bad index).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_delete_space(p: *mut TsubasaCore, space: u32, into: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    c.r.delete_space(space as usize, (into != u32::MAX).then_some(into as usize)) as u32
}

/// The clipboard holds a web link (⌘T offers to open it): its address, or "" if it can't be read
/// yet; `has` 0: none.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_panel_clipboard(p: *mut TsubasaCore, url: *const c_char, has: u32) {
    let Some(c) = core(p) else { return };
    let want = (has != 0).then(|| cstr(url).unwrap_or("").to_string());
    if c.r.panel.clipboard != want {
        c.r.panel.clipboard = want;
        c.r.changed = true;
    }
}

/// Opens text (an address or a search) in a new page of the current space.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_open_text(p: *mut TsubasaCore, text: *const c_char) {
    let Some(c) = core(p) else { return };
    if let Some(t) = cstr(text).filter(|t| !t.trim().is_empty()) {
        c.r.open_text(t.trim());
    }
}

/// A link without its trackers (valid until the next call); how many parameters went. NULL url:
/// the focused page's (an empty string when there's none).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_clean_link(p: *mut TsubasaCore, url: *const c_char, out: *mut *const c_char) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let url = match cstr(url) {
        Some(u) => u.to_string(),
        None => {
            let s = c.r.m.space();
            s.focus.and_then(|id| s.page(id)).map(|pg| pg.url.clone()).unwrap_or_default()
        }
    };
    let (clean, removed) = crate::cleanlink::clean_link(&url);
    c.clean.0.clear();
    if !out.is_null() {
        // SAFETY: the caller's out pointer, for this call.
        unsafe { *out = c.clean.put(&clean) };
    }
    removed as u32
}

/// While something of the view layer's is up (a popover), an empty space doesn't open ⌘T; it
/// opens once that's gone.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_hold_panel(p: *mut TsubasaCore, on: u32) {
    if let Some(c) = core(p) {
        c.r.hold_panel = on != 0;
    }
}

/// Moves a space from one place in the list to another (the spaces popover's drag).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_move_space(p: *mut TsubasaCore, from: u32, to: u32) {
    let Some(c) = core(p) else { return };
    if c.r.m.move_space(from as usize, to as usize) {
        c.r.dirty = true;
        c.r.changed = true;
    }
}

/// Renames a space or changes its icon (NULL name leaves it; icon > 3 leaves it).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_space_edit(p: *mut TsubasaCore, index: u32, name: *const c_char, icon: u32) {
    let Some(c) = core(p) else { return };
    let Some(s) = c.r.m.spaces.get_mut(index as usize) else { return };
    if let Some(n) = cstr(name).filter(|n| !n.trim().is_empty()) {
        s.name = n.trim().to_string();
    }
    if icon != u32::MAX && icon < 10_000 {
        s.icon = icon;
    }
    c.r.dirty = true;
    c.r.changed = true;
}

/// A space's colours and wallpaper.
#[repr(C)]
pub struct TsubasaTheme {
    pub source: u32,  // 0 gradient, 1 cumulus, 2 aurora, 3 dusk, 4 image
    pub dots: u32,    // how many of hue/sat are used, 1–3
    pub hue: [f32; 3],
    pub sat: [f32; 3],
    pub light: f32,
    pub mode: u32,  // 0 light, 1 dark, 2 auto
    pub grain: f32,
    pub dither: u32,  // 0 off, 1 halftone, 2 bayer, 3 noise
    pub two_tone: u32,
    pub cell: f32,
    pub contrast: f32,
    pub exposure: f32,
    pub image: *const c_char,  // source 4: a file path
    pub darkness: f32,         // 0–1
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_space_theme(p: *mut TsubasaCore, index: u32, out: *mut TsubasaTheme) {
    let (Some(c), false) = (core(p), out.is_null()) else { return };
    let Some(s) = c.r.m.spaces.get(index as usize) else { return };
    let t = &s.theme;
    let mut hue = [0.0; 3];
    let mut sat = [0.0; 3];
    for (i, d) in t.dots.iter().take(3).enumerate() {
        hue[i] = d.h;
        sat[i] = d.s;
    }
    let image = match &t.source {
        Source::Image(path) => c.spaces.put(path),
        _ => std::ptr::null(),
    };
    let v = TsubasaTheme {
        source: match t.source {
            Source::Gradient => 0,
            Source::Cumulus => 1,
            Source::Aurora => 2,
            Source::Dusk => 3,
            Source::Image(_) => 4,
        },
        dots: t.dots.len().clamp(1, 3) as u32,
        hue,
        sat,
        light: t.light,
        mode: match t.mode {
            Mode::Light => 0,
            Mode::Dark => 1,
            Mode::Auto => 2,
        },
        grain: t.grain,
        dither: if !t.dither.on {
            0
        } else {
            match t.dither.pattern {
                DitherPattern::Halftone => 1,
                DitherPattern::Bayer => 2,
                DitherPattern::Noise => 3,
            }
        },
        two_tone: u32::from(t.dither.palette == DitherPalette::TwoTone),
        cell: t.dither.cell,
        contrast: t.dither.contrast,
        exposure: t.dither.exposure,
        image,
        darkness: t.darkness,
    };
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(v) };
}

/// # Safety
/// `theme` is valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_set_space_theme(p: *mut TsubasaCore, index: u32, theme: *const TsubasaTheme) {
    let Some(c) = core(p) else { return };
    // SAFETY: as documented.
    let Some(t) = (unsafe { theme.as_ref() }) else { return };
    let Some(s) = c.r.m.spaces.get_mut(index as usize) else { return };
    let n = t.dots.clamp(1, 3) as usize;
    s.theme = Theme {
        source: match t.source {
            1 => Source::Cumulus,
            2 => Source::Aurora,
            3 => Source::Dusk,
            4 => match cstr(t.image) {
                Some(path) if !path.is_empty() => Source::Image(path.to_string()),
                _ => Source::Gradient,
            },
            _ => Source::Gradient,
        },
        dots: (0..n).map(|i| Dot { h: t.hue[i].rem_euclid(360.0), s: t.sat[i].clamp(0.0, 1.0) }).collect(),
        light: t.light.clamp(0.0, 1.0),
        mode: [Mode::Light, Mode::Dark, Mode::Auto][(t.mode as usize).min(2)],
        grain: t.grain.clamp(0.0, 1.0),
        darkness: t.darkness.clamp(0.0, 1.0),
        dither: Dither {
            on: t.dither != 0,
            pattern: [DitherPattern::Halftone, DitherPattern::Halftone, DitherPattern::Bayer, DitherPattern::Noise][(t.dither as usize).min(3)],
            palette: if t.two_tone != 0 { DitherPalette::TwoTone } else { DitherPalette::Colour },
            cell: t.cell.clamp(1.0, 6.0),
            contrast: t.contrast.clamp(0.5, 2.5),
            exposure: t.exposure.clamp(-0.5, 0.5),
        },
    };
    c.r.dirty = true;
    c.r.changed = true;
}

/// Makes `p` a private window's core, set up as `from` is (null: as new). Call before adding tabs,
/// and don't open a store in it.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_private(p: *mut TsubasaCore, from: *mut TsubasaCore) {
    let settings = core(from).map(|c| c.r.m.settings.clone()).unwrap_or_default();
    if let Some(c) = core(p) {
        c.r.make_private(&settings);
    }
}

// --- Saving ---

/// Opens Tsubasa's store (an SQLite file) and takes what it saved; call before adding tabs. 1 when
/// there was something to restore.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_open_store(p: *mut TsubasaCore, path: *const c_char) -> u32 {
    let (Some(c), Some(path)) = (core(p), cstr(path)) else { return 0 };
    c.store = Some(path.to_string());
    match crate::store::load(path) {
        Ok(Some(saved)) => {
            c.r.restore(saved);
            1
        }
        Ok(None) => 0,
        Err(e) => {
            eprintln!("tsubasa-core: can't read {path}: {e}");
            0
        }
    }
}

/// Whether there's something to save.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_needs_save(p: *mut TsubasaCore) -> u32 { core(p).map_or(0, |c| u32::from(c.r.dirty && c.store.is_some())) }

/// Saves to the store now (1 when written).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_save(p: *mut TsubasaCore) -> u32 {
    let Some(c) = core(p) else { return 0 };
    let Some(path) = c.store.clone() else { return 0 };
    match crate::store::save(&c.r, &path) {
        Ok(()) => {
            c.r.dirty = false;
            1
        }
        Err(e) => {
            eprintln!("tsubasa-core: can't save {path}: {e}");
            0
        }
    }
}

// --- The wallpaper ---

pub struct TsubasaWallpaperJob {
    theme: crate::model::Theme,
    w: u32,
    h: u32,
    image: Option<CString>,
}

/// # Safety
/// `key` is null or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_wallpaper_job(p: *mut TsubasaCore, w: u32, h: u32, key: *mut u64) -> *mut TsubasaWallpaperJob {
    let Some(c) = core(p) else { return std::ptr::null_mut() };
    let theme = c.r.m.space().theme.clone();
    if !key.is_null() {
        use std::hash::{Hash, Hasher};
        let mut s = std::collections::hash_map::DefaultHasher::new();
        wallpaper::key(&theme, w, h).hash(&mut s);
        format!("{:?}{}", theme.dither, theme.grain).hash(&mut s);
        // SAFETY: as documented.
        unsafe { key.write(s.finish()) };
    }
    let image = match &theme.source {
        Source::Image(path) => CString::new(path.as_str()).ok(),
        _ => None,
    };
    Box::into_raw(Box::new(TsubasaWallpaperJob { theme, w: w.max(2), h: h.max(2), image }))
}

/// A dither cell for a screen of `scale` device pixels a point: the theme counts them in a Mac's
/// (two a point), so on a coarser screen there are fewer to a cell, and it looks as fine as there.
/// Bayer and noise cells stay whole pixels; a halftone keeps enough of them to draw a dot with.
fn cell_at(d: &crate::model::Dither, scale: f32) -> f32 {
    let c = d.cell * scale / 2.0;
    if d.pattern == DitherPattern::Halftone { c.max(1.34) } else { c.round().max(1.0) }
}

/// The screen the job's wallpaper is for, in device pixels a point (without this, a Mac's two).
/// Call it on a new job, before its plan.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_wallpaper_scale(job: *mut TsubasaWallpaperJob, scale: f32) {
    // SAFETY: a job from tsubasa_wallpaper_job, or null.
    let Some(j) = (unsafe { job.as_mut() }) else { return };
    if scale > 0.0 {
        j.theme.dither.cell = cell_at(&j.theme.dither, scale);
    }
}

/// How the view layer should keep a wallpaper, cheapest first that looks the same.
#[repr(C)]
#[derive(Default)]
pub struct TsubasaWallpaperPlan {
    /// 0 full colour at full size; 1 smooth (colour, scaled up with linear filtering);
    /// 2 two-tone mask (one byte a pixel: ink where 255, paper where 0); 3 colour cells (one
    /// pixel per dither cell, scaled up with nearest filtering).
    pub kind: u32,
    /// Render at the window's device size divided by this (1, 4, or the dither cell).
    pub divide: u32,
    /// Scale up with nearest-neighbour filtering (dither cells), not linear.
    pub nearest: u32,
    /// The grain to draw over it at full sharpness (taken out of the render), 0–1.
    pub grain: f32,
    /// Two-tone: the colours exactly as the render writes them (0–255).
    pub ink: [u8; 3],
    pub paper: [u8; 3],
}

fn plan_of(t: &crate::model::Theme, image: bool) -> TsubasaWallpaperPlan {
    let dither = t.dither.on && t.source != Source::Gradient;
    let q = |c: [f32; 3]| c.map(|v| (v.clamp(0.0, 1.0) * 255.0 + 0.5) as u8);
    let (ink, paper) = crate::theme::ink_paper(t);
    let cell = t.dither.cell;
    // A whole number of device pixels a cell, and a pattern that's flat inside each cell.
    let cells = dither && t.dither.pattern != DitherPattern::Halftone && cell >= 2.0 && cell.fract() == 0.0;
    let mut p = TsubasaWallpaperPlan { grain: t.grain, ink: q(ink), paper: q(paper), ..Default::default() };
    if !dither {
        if image {
            // A photo keeps its colour and detail: full size, grain baked in.
            p.kind = 0;
            p.divide = 1;
            p.grain = 0.0;
        } else {
            p.kind = 1;
            p.divide = 4;
        }
    } else if t.dither.palette == DitherPalette::TwoTone {
        p.kind = 2;
        p.divide = if cells { cell as u32 } else { 1 };
        p.nearest = u32::from(cells);
    } else if cells {
        p.kind = 3;
        p.divide = cell as u32;
        p.nearest = 1;
    } else {
        // A colour halftone: its dots are finer than a cell.
        p.kind = 0;
        p.divide = 1;
    }
    p
}

/// How to keep this job's wallpaper (see TsubasaWallpaperPlan). Call it on a job made at the
/// window's full device size to learn `divide`, then make the job at that size divided and call
/// it again: that second call adjusts the job to match (grain out when drawn on top, one pixel a
/// cell when divided by the cell).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_wallpaper_plan(job: *mut TsubasaWallpaperJob, out: *mut TsubasaWallpaperPlan) {
    // SAFETY: a job from tsubasa_wallpaper_job, or null.
    let (Some(j), false) = (unsafe { job.as_mut() }, out.is_null()) else { return };
    let p = plan_of(&j.theme, j.image.is_some());
    if p.kind != 0 {
        // Drawn on top by the view layer instead.
        j.theme.grain = 0.0;
    }
    if p.divide > 1 && p.nearest != 0 {
        // Rendering one pixel a cell: the pattern's cell becomes one pixel.
        j.theme.dither.cell = 1.0;
    }
    // SAFETY: a valid pointer from the caller.
    unsafe { out.write(p) };
}

/// The image the job's wallpaper is made from (a path), or NULL for a built-in: then the view
/// layer decodes it and calls tsubasa_wallpaper_render_image.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_wallpaper_image(job: *const TsubasaWallpaperJob) -> *const c_char {
    // SAFETY: a job from tsubasa_wallpaper_job, or null.
    unsafe { job.as_ref() }.and_then(|j| j.image.as_ref()).map_or(std::ptr::null(), |p| p.as_ptr())
}

/// # Safety
/// `src` holds sw × sh × 4 bytes (straight-alpha sRGB, the image scaled to fill w × h's aspect);
/// `rgba` holds w × h × 4.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_wallpaper_render_image(job: *mut TsubasaWallpaperJob, src: *const u8, sw: u32, sh: u32, rgba: *mut u8) {
    // SAFETY: as documented.
    let Some(j) = (unsafe { job.as_ref() }) else { return };
    if src.is_null() || rgba.is_null() || sw == 0 || sh == 0 {
        return;
    }
    // SAFETY: as documented.
    let src = unsafe { std::slice::from_raw_parts(src, (sw * sh * 4) as usize) };
    let px = wallpaper::render_final_from(&j.theme, j.w, j.h, src, sw, sh);
    // SAFETY: as documented; px has exactly w × h × 4 bytes.
    unsafe { std::ptr::copy_nonoverlapping(px.as_ptr(), rgba, px.len()) };
}

/// # Safety
/// `job` came from tsubasa_wallpaper_job; `rgba` holds w × h × 4 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_wallpaper_render(job: *mut TsubasaWallpaperJob, rgba: *mut u8) {
    // SAFETY: as documented.
    let Some(j) = (unsafe { job.as_ref() }) else { return };
    if rgba.is_null() {
        return;
    }
    let px = wallpaper::render_final(&j.theme, j.w, j.h);
    // SAFETY: as documented; px has exactly w × h × 4 bytes.
    unsafe { std::ptr::copy_nonoverlapping(px.as_ptr(), rgba, px.len()) };
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_wallpaper_free(job: *mut TsubasaWallpaperJob) {
    if !job.is_null() {
        // SAFETY: the pointer came from tsubasa_wallpaper_job and isn't used again.
        drop(unsafe { Box::from_raw(job) });
    }
}

/// What was read (memory.rs), behind a lock: one thread at a time works in it.
pub struct TsubasaMemory(std::sync::Mutex<crate::memory::Memory>);

/// # Safety
/// `key` is 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_memory_open(path: *const c_char, key: *const u8) -> *mut TsubasaMemory {
    let Some(path) = cstr(path) else { return std::ptr::null_mut() };
    if key.is_null() {
        return std::ptr::null_mut();
    }
    let mut k = [0u8; 32];
    // SAFETY: as documented.
    unsafe { std::ptr::copy_nonoverlapping(key, k.as_mut_ptr(), 32) };
    crate::memory::Memory::open(path, &k).map_or(std::ptr::null_mut(), |m| Box::into_raw(Box::new(TsubasaMemory(std::sync::Mutex::new(m)))))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_memory_close(m: *mut TsubasaMemory) {
    if !m.is_null() {
        // SAFETY: the pointer came from tsubasa_memory_open and isn't used again.
        drop(unsafe { Box::from_raw(m) });
    }
}

/// # Safety
/// `picture` has `length` bytes (or is null).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_memory_call(m: *mut TsubasaMemory, op: *const c_char, args: *const c_char, picture: *const u8, length: usize) -> *mut c_char {
    // SAFETY: a pointer from tsubasa_memory_open, not closed yet.
    let (Some(m), Some(op)) = (unsafe { m.as_ref() }, cstr(op)) else { return std::ptr::null_mut() };
    let args = cstr(args).and_then(|a| serde_json::from_str(a).ok()).unwrap_or(serde_json::Value::Null);
    // SAFETY: as documented.
    let picture = (!picture.is_null() && length > 0).then(|| unsafe { std::slice::from_raw_parts(picture, length) });
    let Ok(mut m) = m.0.lock() else { return std::ptr::null_mut() };
    m.call(op, &args, picture).map_or(std::ptr::null_mut(), |v| out_string(v.to_string()))
}

/// The picture of a visit, or null. Its length goes to `length`; free it with tsubasa_memory_free.
///
/// # Safety
/// `length` can be written.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_memory_picture(m: *mut TsubasaMemory, visit: i64, length: *mut usize) -> *mut u8 {
    // SAFETY: a pointer from tsubasa_memory_open, not closed yet.
    let Some(bytes) = unsafe { m.as_ref() }.and_then(|m| m.0.lock().ok()?.picture(visit)) else { return std::ptr::null_mut() };
    let bytes = bytes.into_boxed_slice();
    // SAFETY: as documented.
    unsafe { length.write(bytes.len()) };
    Box::into_raw(bytes).cast()
}

/// # Safety
/// `bytes` and `length` came from tsubasa_memory_picture.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_memory_free(bytes: *mut u8, length: usize) {
    if !bytes.is_null() {
        // SAFETY: as documented: the boxed slice it was made from.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(bytes, length)) });
    }
}

/// The downloads' list (downloads.rs), behind a lock: one thread at a time works in it.
pub struct TsubasaDownloads(std::sync::Mutex<crate::downloads::Downloads>);

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_downloads_open(path: *const c_char) -> *mut TsubasaDownloads {
    let Some(path) = cstr(path) else { return std::ptr::null_mut() };
    crate::downloads::Downloads::open(path).map_or(std::ptr::null_mut(), |d| Box::into_raw(Box::new(TsubasaDownloads(std::sync::Mutex::new(d)))))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_downloads_close(d: *mut TsubasaDownloads) {
    if !d.is_null() {
        // SAFETY: the pointer came from tsubasa_downloads_open and isn't used again.
        drop(unsafe { Box::from_raw(d) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_downloads_call(d: *mut TsubasaDownloads, op: *const c_char, args: *const c_char) -> *mut c_char {
    let Some(op) = cstr(op) else { return std::ptr::null_mut() };
    let args = cstr(args).and_then(|a| serde_json::from_str(a).ok()).unwrap_or(serde_json::Value::Null);
    // SAFETY: null, or a pointer from tsubasa_downloads_open, not closed yet.
    let out = match unsafe { d.as_ref() } {
        Some(d) => d.0.lock().ok().and_then(|mut d| d.call(op, &args)),
        None => crate::downloads::think(op, &args),
    };
    out.map_or(std::ptr::null_mut(), |v| out_string(v.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Dither, DitherPalette, DitherPattern, Source};

    #[test]
    fn wallpaper_plans_pick_the_cheapest_storage_that_looks_the_same() {
        let mut t = crate::sample::spaces(0.0)[0].theme.clone();
        t.dither = Dither { on: true, pattern: DitherPattern::Halftone, palette: DitherPalette::TwoTone, cell: 2.0, contrast: 1.3, exposure: 0.0 };
        let p = plan_of(&t, false);
        assert_eq!((p.kind, p.divide, p.nearest), (2, 1, 0));
        t.dither.pattern = DitherPattern::Bayer;
        let p = plan_of(&t, false);
        assert_eq!((p.kind, p.divide, p.nearest), (2, 2, 1));
        t.dither.palette = DitherPalette::Colour;
        let p = plan_of(&t, true);
        assert_eq!((p.kind, p.divide, p.nearest), (3, 2, 1));
        t.dither.on = false;
        assert_eq!(plan_of(&t, true).kind, 0);
        t.source = Source::Gradient;
        assert_eq!(plan_of(&t, false).divide, 4);
    }

    #[test]
    fn dither_cells_are_as_fine_on_any_screen() {
        let mut d = Dither { on: true, pattern: DitherPattern::Bayer, palette: DitherPalette::Colour, cell: 2.0, contrast: 1.2, exposure: 0.0 };
        // A point is a point: one pixel at 100%, two at 200% (a Mac's), never none.
        assert_eq!((cell_at(&d, 1.0), cell_at(&d, 1.5), cell_at(&d, 2.0), cell_at(&d, 3.0)), (1.0, 2.0, 2.0, 3.0));
        d.cell = 1.0;
        assert_eq!(cell_at(&d, 1.0), 1.0);
        d.cell = 6.0;
        assert_eq!((cell_at(&d, 1.0), cell_at(&d, 2.0)), (3.0, 6.0));
        d.pattern = DitherPattern::Halftone;
        d.cell = 2.0;
        assert_eq!(cell_at(&d, 2.0), 2.0);
        assert!(cell_at(&d, 1.0) * 3.0 >= 4.0);
    }

    #[test]
    fn a_bayer_render_at_one_pixel_a_cell_matches_the_full_one() {
        let mut t = crate::sample::spaces(0.0)[2].theme.clone();
        t.grain = 0.0;
        t.dither = Dither { on: true, pattern: DitherPattern::Bayer, palette: DitherPalette::TwoTone, cell: 2.0, contrast: 1.2, exposure: 0.0 };
        let full = crate::wallpaper::render_final(&t, 64, 40);
        let mut small_t = t.clone();
        small_t.dither.cell = 1.0;
        let small = crate::wallpaper::render_final(&small_t, 32, 20);
        // Most cells agree (the smooth source under them is sampled a little differently).
        let mut same = 0;
        for y in 0..20u32 {
            for x in 0..32u32 {
                let a = &small[((y * 32 + x) * 4) as usize..][..3];
                let b = &full[(((y * 2) * 64 + x * 2) * 4) as usize..][..3];
                same += usize::from(a == b);
            }
        }
        assert!(same * 100 / 640 >= 90, "only {same} of 640 cells match");
    }
}

// --- Link rules (Settings › Spaces) ---

#[repr(C)]
pub struct TsubasaLinkRule {
    pub pattern: *const c_char,
    /// The space's index, or u32::MAX when its space is gone.
    pub space: u32,
}

/// # Safety
/// `out` has room for `capacity` rules.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_core_link_rules(p: *mut TsubasaCore, out: *mut TsubasaLinkRule, capacity: u32) -> u32 {
    let Some(c) = core(p) else { return 0 };
    // SAFETY: as documented.
    let out = unsafe { slice(out, capacity) };
    c.rules.0.clear();
    let mut n = 0;
    for rule in &c.r.m.settings.link_rules {
        if n == out.len() {
            break;
        }
        let space = c.r.m.spaces.iter().position(|s| s.id == rule.space).map_or(u32::MAX, |i| i as u32);
        out[n] = TsubasaLinkRule { pattern: c.rules.put(&rule.pattern), space };
        n += 1;
    }
    n as u32
}

/// Adds a rule (or moves an existing one for the same site to `space`). Returns the rule's index,
/// or u32::MAX when `text` isn't a site.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_link_rule_add(p: *mut TsubasaCore, text: *const c_char, space: u32) -> u32 {
    let Some(c) = core(p) else { return u32::MAX };
    let (Some(pattern), Some(sp)) = (cstr(text).and_then(crate::model::LinkRule::pattern_of), c.r.m.spaces.get(space as usize)) else {
        return u32::MAX;
    };
    let space = sp.id;
    let rules = &mut c.r.m.settings.link_rules;
    let i = match rules.iter().position(|r| r.pattern == pattern) {
        Some(i) => {
            rules[i].space = space;
            i
        }
        None => {
            rules.push(crate::model::LinkRule { pattern, space });
            rules.len() - 1
        }
    };
    c.r.dirty = true;
    c.r.changed = true;
    i as u32
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_link_rule_remove(p: *mut TsubasaCore, index: u32) {
    if let Some(c) = core(p)
        && (index as usize) < c.r.m.settings.link_rules.len()
    {
        c.r.m.settings.link_rules.remove(index as usize);
        c.r.dirty = true;
        c.r.changed = true;
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_link_rule_space(p: *mut TsubasaCore, index: u32, space: u32) {
    if let Some(c) = core(p)
        && let Some(id) = c.r.m.spaces.get(space as usize).map(|s| s.id)
        && let Some(rule) = c.r.m.settings.link_rules.get_mut(index as usize)
    {
        rule.space = id;
        c.r.dirty = true;
        c.r.changed = true;
    }
}

/// The rule pattern for a page's site ("figma.com"), as the page menu offers it; empty if none.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_link_rule_site(p: *mut TsubasaCore, url: *const c_char) -> *const c_char {
    let Some(c) = core(p) else { return std::ptr::null() };
    c.site.0.clear();
    let site = cstr(url).filter(|u| u.starts_with("http")).and_then(crate::model::LinkRule::pattern_of).unwrap_or_default();
    c.site.put(&site)
}

// MARK: Sync (iPhone plan M7; crate::syncops)

fn sync_secret(code: *const c_char) -> Option<[u8; 32]> { cstr(code).and_then(crate::syncops::secret_from_code) }

fn out_string(s: String) -> *mut c_char { CString::new(s).map_or(std::ptr::null_mut(), CString::into_raw) }

/// A new pairing code (52 letters and digits in groups of four). Free it with tsubasa_shield_free.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_sync_new_code() -> *mut c_char { out_string(crate::syncops::code(&crate::syncops::new_secret())) }

/// The server's room and write token for a code ({"room", "token"} as JSON; NULL if the code isn't
/// one). Free it with tsubasa_shield_free.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_sync_keys(code: *const c_char) -> *mut c_char {
    let Some(s) = sync_secret(code) else { return std::ptr::null_mut() };
    let k = crate::syncops::keys(&s);
    out_string(serde_json::json!({ "room": k.room, "token": k.token, "code": crate::syncops::code(&s) }).to_string())
}

/// This device's changes since `since` (a stamp; "" the first time), sealed for the room: JSON
/// {"blob", "latest"} (pass latest as since next time, once the blob is delivered), or NULL when
/// there's nothing to send. `extra`: JSON records to send along (a send to a device), or NULL.
/// Save first. Free it with tsubasa_shield_free.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_sync_message(p: *mut TsubasaCore, code: *const c_char, since: *const c_char, name: *const c_char, extra: *const c_char) -> *mut c_char {
    let (Some(c), Some(s)) = (core(p), sync_secret(code)) else { return std::ptr::null_mut() };
    let Some(path) = c.store.clone() else { return std::ptr::null_mut() };
    let extra: Vec<serde_json::Value> = cstr(extra).and_then(|e| serde_json::from_str(e).ok()).unwrap_or_default();
    let key = crate::syncops::keys(&s).key;
    match crate::syncops::message(&path, &key, cstr(since).unwrap_or(""), cstr(name).unwrap_or(""), &extra) {
        Some((blob, latest)) => out_string(serde_json::json!({ "blob": blob, "latest": latest }).to_string()),
        None => std::ptr::null_mut(),
    }
}

/// Opens and merges a message from the room: JSON {"ok", "changed", "from", "sends"}. Then pump the
/// commands (pages new here come as restores). Free it with tsubasa_shield_free.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_sync_receive(p: *mut TsubasaCore, code: *const c_char, blob: *const c_char) -> *mut c_char {
    let (Some(c), Some(s), Some(blob)) = (core(p), sync_secret(code), cstr(blob)) else { return std::ptr::null_mut() };
    let Some(path) = c.store.clone() else { return std::ptr::null_mut() };
    let key = crate::syncops::keys(&s).key;
    // A store not written yet has no tables (or device) to merge into.
    if !std::path::Path::new(&path).exists() {
        let _ = crate::store::save(&c.r, &path);
    }
    out_string(crate::syncops::receive(&mut c.r, &path, &key, blob).to_string())
}

/// This device's id in sync (its store's).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_core_sync_device(p: *mut TsubasaCore) -> *mut c_char {
    let Some(c) = core(p) else { return std::ptr::null_mut() };
    out_string(c.store.as_deref().and_then(crate::syncops::device).unwrap_or_default())
}
