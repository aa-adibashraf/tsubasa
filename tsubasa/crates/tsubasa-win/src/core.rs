//! A safe face on tsubasa-core's C ABI (`tsubasa_core.h`), the same contract the macOS host uses,
//! so the two view layers stay in step with one core. Strings come out owned.

use std::ffi::{CStr, CString, c_char};

use tsubasa_core::ffi::*;

pub use tsubasa_core::ffi::{TsubasaLook as Look, TsubasaRect as Rect, TsubasaRgb as Rgb};

pub const PAGE_VISIBLE: u32 = 1;
pub const PAGE_FOCUSED: u32 = 2;
pub const PAGE_ASLEEP: u32 = 4;
pub const PAGE_PINNED: u32 = 8;
pub const PAGE_CLOSING: u32 = 16;
pub const PAGE_FOLDED: u32 = 32;
pub const PAGE_PEEK: u32 = 64;
pub const PAGE_MINI: u32 = 128;
pub const PAGE_DEVELOPER: u32 = 256;
/// Pinned, and somewhere else than its pinned address.
pub const PAGE_PIN_AWAY: u32 = 512;

// Keys, as tsubasa_core_key takes them.
pub const KEY_LEFT: u32 = 1;
pub const KEY_RIGHT: u32 = 2;
pub const KEY_UP: u32 = 3;
pub const KEY_DOWN: u32 = 4;
pub const KEY_ESC: u32 = 5;
pub const KEY_RETURN: u32 = 6;
pub const KEY_BACKSPACE: u32 = 7;
pub const KEY_TEXT: u32 = 8;
pub const KEY_TAB: u32 = 9;

// Modifiers: bit 0 shift, 1 control, 2 option, 3 command.
pub const MODS_SHIFT: u32 = 1;
pub const MODS_CTRL: u32 = 2;
pub const MODS_ALT: u32 = 4;
pub const MODS_CMD: u32 = 8;

fn s(p: *const c_char) -> String {
    if p.is_null() { String::new() } else { unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned() }
}

fn c(text: &str) -> CString { CString::new(text.replace('\0', "")).unwrap_or_default() }

#[derive(Clone, Default)]
pub struct Page {
    pub id: u64,
    pub folder: u64,
    pub space: u32,
    pub flags: u32,
    pub rect: Rect,
    pub content_w: f32,
    /// Room beside it for its developer tools: this frame's, and once settled.
    pub dev: f32,
    pub dev_w: f32,
    /// How much of `dev_w` is an extension's side panel (after the developer tools).
    pub side_w: f32,
    pub alpha: f32,
    pub width: u32,
    pub audio: u32,
    pub loading: f32,
    pub mem_mb: u32,
    /// How long since it was last in front (s).
    pub idle_s: f32,
    pub title: String,
    pub url: String,
    pub domain: String,
    pub fav_letter: String,
    pub fav_rgb: Rgb,
}

impl Page {
    pub fn has(&self, f: u32) -> bool { self.flags & f != 0 }
}

#[derive(Clone, Default)]
pub struct Fold {
    pub id: u64,
    pub rect: Rect,
    pub collapsed: bool,
    pub count: u32,
    pub rgb: Rgb,
    pub name: String,
}

#[derive(Clone, Default)]
pub struct Space {
    pub name: String,
    pub icon: u32,
    pub swatch: Rgb,
    pub pages: u32,
    pub asleep: u32,
    pub awake_mb: u32,
    pub current: bool,
    /// Separate logins: its own cookies and logins.
    pub isolated: bool,
    /// Not in front, and a page's title there shows more unread items than when it last was.
    pub unread: bool,
}

#[derive(Clone, Default)]
pub struct Row {
    pub group: Option<String>,
    pub kind: u32,
    pub page: u64,
    pub space: u32,
    pub index: u32,
    pub focused: bool,
    pub asleep: bool,
    pub other_space: bool,
    pub title: String,
    pub sub: String,
    pub detail: String,
    pub keys: String,
    pub space_name: String,
    pub space_rgb: Rgb,
    pub fav_letter: String,
    pub fav_rgb: Rgb,
    pub value: f64,
}

#[derive(Clone, Default)]
pub struct PanelInfo {
    pub open: bool,
    pub addr: u64,
    pub scope: u32,
    pub sel: u32,
    pub show_pins: bool,
    pub query: String,
    /// Opened from anywhere: 1 its links open in the mini window, 2 in the browser.
    pub anywhere: u32,
}

#[derive(Clone, Default)]
pub struct Pin {
    pub name: String,
    pub url: String,
    pub rgb: Rgb,
}

/// The commands' own descriptions, with this keyboard's names for the keys in them.
fn windows_words(t: String) -> String {
    const NAMES: [(&str, &str); 4] = [("What’s coming down, what’s waiting and everything that has landed. Paste links there to get them.", "Files you’ve downloaded, newest first."), ("Hold \u{2303} and tap \u{21E5}", "Hold Ctrl and tap Tab"), ("hold \u{2325}\u{2318} and scroll", "hold Ctrl+Alt and scroll"), ("(from \u{2318}L)", "(from Ctrl+L)")];
    if t.is_ascii() {
        return t;
    }
    NAMES.iter().fold(t, |t, (mac, here)| t.replace(mac, here))
}

#[derive(Clone)]
pub struct Command {
    pub kind: u32,
    pub id: u64,
    pub text: String,
    pub partition: u64,
    pub title: String,
}

/// A space's colours and wallpaper, owned (`TsubasaTheme`).
#[derive(Clone, Default, PartialEq)]
pub struct Theme {
    /// 0 gradient, 1 cumulus, 2 aurora, 3 dusk, 4 image
    pub source: u32,
    pub dots: u32,
    pub hue: [f32; 3],
    pub sat: [f32; 3],
    pub light: f32,
    /// 0 light, 1 dark, 2 auto
    pub mode: u32,
    pub grain: f32,
    /// 0 off, 1 halftone, 2 bayer, 3 noise
    pub dither: u32,
    pub two_tone: bool,
    pub cell: f32,
    pub contrast: f32,
    pub exposure: f32,
    pub image: String,
    pub darkness: f32,
}

pub struct Suggestion {
    pub title: String,
    pub url: String,
    pub search: bool,
    pub visits: u32,
    pub time: f64,
}

pub struct Settings(pub TsubasaSettings);

pub struct Core(*mut TsubasaCore);

impl Drop for Core {
    fn drop(&mut self) { tsubasa_core_free(self.0); }
}

impl Core {
    pub fn new(w: f32, h: f32, scale: f32) -> Core { Core(tsubasa_core_new(w, h, scale)) }
    pub fn raw(&self) -> *mut TsubasaCore { self.0 }
    pub fn resize(&self, w: f32, h: f32, scale: f32) { tsubasa_core_resize(self.0, w, h, scale) }
    pub fn tick(&self, dt: f32) -> u32 { tsubasa_core_tick(self.0, dt) }
    pub fn look(&self) -> Look {
        let mut l: Look = unsafe { std::mem::zeroed() };
        tsubasa_core_look(self.0, &mut l);
        l
    }

    pub fn pages(&self, all: bool) -> Vec<Page> {
        let mut buf: Vec<TsubasaPageInfo> = Vec::with_capacity(256);
        let mut n;
        loop {
            n = unsafe { tsubasa_core_pages(self.0, u32::from(all), buf.as_mut_ptr(), buf.capacity() as u32) } as usize;
            if n <= buf.capacity() {
                break;
            }
            buf.reserve(n);
        }
        unsafe { buf.set_len(n) };
        buf.iter()
            .map(|p| Page {
                id: p.id,
                folder: p.folder,
                space: p.space,
                flags: p.flags,
                rect: p.rect,
                content_w: p.content_w,
                dev: p.dev,
                dev_w: p.dev_w,
                side_w: p.side_w,
                alpha: p.alpha,
                width: p.width,
                audio: p.audio,
                loading: p.loading,
                mem_mb: p.mem_mb,
                idle_s: p.idle_s,
                title: s(p.title),
                url: s(p.url),
                domain: s(p.domain),
                fav_letter: s(p.fav_letter),
                fav_rgb: p.fav_rgb,
            })
            .collect()
    }

    pub fn folds(&self) -> Vec<Fold> {
        let mut buf: Vec<TsubasaFoldInfo> = Vec::with_capacity(64);
        let n = (unsafe { tsubasa_core_folds(self.0, buf.as_mut_ptr(), 64) } as usize).min(64);
        unsafe { buf.set_len(n) };
        buf.iter()
            .map(|f| Fold { id: f.id, rect: f.rect, collapsed: f.collapsed != 0, count: f.count, rgb: f.rgb, name: s(f.name) })
            .collect()
    }

    pub fn ring(&self) -> Option<Rect> {
        let mut r = Rect::default();
        (tsubasa_core_ring(self.0, &mut r) != 0).then_some(r)
    }

    pub fn spaces(&self) -> Vec<Space> {
        let mut buf: Vec<TsubasaSpaceInfo> = Vec::with_capacity(64);
        let n = (unsafe { tsubasa_core_spaces(self.0, buf.as_mut_ptr(), 64) } as usize).min(64);
        unsafe { buf.set_len(n) };
        buf.iter()
            .map(|x| Space {
                name: s(x.name),
                icon: x.icon,
                swatch: x.swatch,
                pages: x.pages,
                asleep: x.asleep,
                awake_mb: x.awake_mb,
                current: x.current != 0,
                isolated: x.isolated != 0,
                unread: x.unread != 0,
            })
            .collect()
    }

    pub fn memory_mb(&self) -> u32 { tsubasa_core_memory_mb(self.0) }

    pub fn command(&self) -> Option<Command> {
        let mut c: TsubasaCommand = unsafe { std::mem::zeroed() };
        if tsubasa_core_command(self.0, &mut c) == 0 {
            return None;
        }
        Some(Command { kind: c.kind, id: c.id, text: s(c.text), partition: c.partition, title: s(c.title) })
    }

    // --- What was closed, bookmarks, private windows, sleep ---
    /// Commands this browser can't do ("Rewind,CutOut"): not offered.
    pub fn without(&self, commands: &str) {
        let t = c(commands);
        tsubasa_core_without(self.0, t.as_ptr())
    }
    pub fn undo_close(&self) { tsubasa_core_undo_close(self.0) }
    /// The browser was asked for the closed page: true when it didn't come.
    pub fn undo_done(&self) -> bool { tsubasa_core_undo_done(self.0) != 0 }
    /// How many pages the person closed since last asked, and whether one was pinned.
    pub fn closed_note(&self) -> (u32, bool) {
        let mut pinned = 0u32;
        let n = tsubasa_core_closed_note(self.0, &mut pinned);
        (n, pinned != 0)
    }
    /// The bookmarks matching `query`: each one's title, address and folder.
    pub fn panel_bookmarks(&self, query: &str, items: &[(String, String, String)]) {
        let q = c(query);
        let strings: Vec<[CString; 3]> = items.iter().map(|(t, u, f)| [c(t), c(u), c(f)]).collect();
        let raw: Vec<TsubasaSuggestion> =
            strings.iter().map(|[t, u, f]| TsubasaSuggestion { title: t.as_ptr(), url: u.as_ptr(), search: 0, visits: 0, time: 0.0, day: f.as_ptr() }).collect();
        unsafe { tsubasa_core_panel_bookmarks(self.0, q.as_ptr(), raw.as_ptr(), raw.len() as u32) }
    }
    /// The pages that may go to sleep by themselves.
    pub fn may_sleep(&self) -> Vec<u64> {
        let mut buf = vec![0u64; 1024];
        let n = unsafe { tsubasa_core_may_sleep(self.0, buf.as_mut_ptr(), 1024) } as usize;
        buf.truncate(n);
        buf
    }
    /// Makes this a private window's core, set up as `main` is.
    pub fn private(&self, main: &Core) { tsubasa_core_private(self.0, main.0) }

    pub fn tab_add(&self, id: u64, append: bool, active: bool) { tsubasa_core_tab_add(self.0, id, u32::from(append), u32::from(active)) }
    pub fn tab_remove(&self, id: u64) { tsubasa_core_tab_remove(self.0, id) }
    pub fn tab_update(&self, id: u64, title: Option<&str>, url: Option<&str>, loading: f32, audio: u32) {
        let t = title.map(c);
        let u = url.map(c);
        tsubasa_core_tab_update(
            self.0,
            id,
            t.as_ref().map_or(std::ptr::null(), |x| x.as_ptr()),
            u.as_ref().map_or(std::ptr::null(), |x| x.as_ptr()),
            loading,
            audio,
        )
    }
    pub fn tab_activated(&self, id: u64) { tsubasa_core_tab_activated(self.0, id) }
    pub fn tab_asleep(&self, id: u64, asleep: bool) { tsubasa_core_tab_asleep(self.0, id, u32::from(asleep)) }
    pub fn tab_partition(&self, id: u64, partition: u64) { tsubasa_core_tab_partition(self.0, id, partition) }
    pub fn tab_float(&self, id: u64, f: u32) { tsubasa_core_tab_float(self.0, id, f) }

    pub fn focus(&self, id: u64) { tsubasa_core_focus(self.0, id) }
    pub fn page(&self, id: u64, action: u32) { tsubasa_core_page(self.0, id, action) }
    pub fn page_do(&self, id: u64, what: u32) { tsubasa_core_page_do(self.0, id, what) }
    pub fn page_width(&self, id: u64, width: u32) { tsubasa_core_page_width(self.0, id, width) }
    pub fn page_drag_width(&self, id: u64, points: f32) { tsubasa_core_page_drag_width(self.0, id, points) }
    pub fn page_place(&self, id: u64, before: u64) -> bool { tsubasa_core_page_place(self.0, id, before) != 0 }
    pub fn page_move(&self, id: u64, space: u32) { tsubasa_core_page_move(self.0, id, space) }
    pub fn toggle_folder(&self, id: u64) { tsubasa_core_toggle_folder(self.0, id) }
    /// A pinned page away from its pinned address goes back to it.
    pub fn back_to_pin(&self, id: u64) { tsubasa_core_back_to_pin(self.0, id) }
    /// A page's own name (the dock shows it instead of its title); empty clears it.
    pub fn page_rename(&self, id: u64, name: &str) {
        let n = c(name);
        tsubasa_core_page_rename(self.0, id, n.as_ptr())
    }
    /// A page's title as the dock shows it, and whether it's a name of the person's.
    pub fn page_own_title(&self, id: u64) -> (String, bool) {
        let mut buf = vec![0u8; 1024];
        let named = tsubasa_core_page_own_title(self.0, id, buf.as_mut_ptr() as *mut c_char, buf.len() as u32) != 0;
        let end = buf.iter().position(|b| *b == 0).unwrap_or(buf.len());
        (String::from_utf8_lossy(&buf[..end]).into_owned(), named)
    }
    /// Picture in picture off (false) or back on for a site.
    pub fn pip_site(&self, url: &str, on: bool) {
        let u = c(url);
        tsubasa_core_pip_site(self.0, u.as_ptr(), u32::from(on))
    }
    pub fn pip_on_for(&self, url: &str) -> bool {
        let u = c(url);
        tsubasa_core_pip_on_for(self.0, u.as_ptr()) != 0
    }
    pub fn switch_space(&self, i: u32) { tsubasa_core_switch_space(self.0, i) }
    pub fn wheel(&self, dx: f32) { tsubasa_core_wheel(self.0, dx) }
    pub fn sleep(&self, id: u64) { tsubasa_core_sleep(self.0, id) }
    pub fn key(&self, key: u32, mods: u32, text: &str) -> bool {
        let t = c(text);
        tsubasa_core_key(self.0, key, mods, t.as_ptr()) != 0
    }
    pub fn set(&self, which: u32, value: u32) { tsubasa_core_set(self.0, which, value) }
    pub fn settings(&self) -> Settings {
        let mut s: TsubasaSettings = unsafe { std::mem::zeroed() };
        tsubasa_core_settings(self.0, &mut s);
        Settings(s)
    }
    pub fn open_text(&self, text: &str) {
        let t = c(text);
        tsubasa_core_open_text(self.0, t.as_ptr())
    }
    pub fn open_mini(&self, url: &str) {
        let t = c(url);
        tsubasa_core_open_mini(self.0, t.as_ptr())
    }
    pub fn unfloat_into(&self, id: u64, space: u32) { tsubasa_core_unfloat_into(self.0, id, space) }
    /// Everything where it's going, at once.
    pub fn arrive(&self) { tsubasa_core_arrive(self.0) }
    pub fn go(&self, id: u64) { tsubasa_core_go(self.0, id) }
    pub fn recent(&self) -> Vec<u64> {
        let mut buf = vec![0u64; 512];
        let n = (unsafe { tsubasa_core_recent(self.0, buf.as_mut_ptr(), 512) } as usize).min(512);
        buf.truncate(n);
        buf
    }
    pub fn new_space(&self, name: &str) -> u32 {
        let t = c(name);
        tsubasa_core_new_space(self.0, t.as_ptr())
    }
    pub fn delete_space(&self, space: u32, into: u32) -> bool { tsubasa_core_delete_space(self.0, space, into) != 0 }
    pub fn hold_panel(&self, on: bool) { tsubasa_core_hold_panel(self.0, u32::from(on)) }
    pub fn panel_clipboard(&self, url: Option<&str>) {
        let t = c(url.unwrap_or(""));
        tsubasa_core_panel_clipboard(self.0, t.as_ptr(), u32::from(url.is_some()))
    }
    pub fn clean_link(&self, url: Option<&str>) -> String {
        let t = url.map(c);
        let mut out: *const c_char = std::ptr::null();
        tsubasa_core_clean_link(self.0, t.as_ref().map_or(std::ptr::null(), |x| x.as_ptr()), &mut out);
        s(out)
    }

    pub fn open_store(&self, path: &str) -> bool {
        let t = c(path);
        tsubasa_core_open_store(self.0, t.as_ptr()) != 0
    }
    pub fn needs_save(&self) -> bool { tsubasa_core_needs_save(self.0) != 0 }
    pub fn save(&self) -> bool { tsubasa_core_save(self.0) != 0 }

    pub fn panel_open(&self, addr: bool) { tsubasa_core_panel_open(self.0, u32::from(addr)) }
    pub fn panel_close(&self) { tsubasa_core_panel_close(self.0) }
    pub fn panel_info(&self) -> PanelInfo {
        let mut p: TsubasaPanelInfo = unsafe { std::mem::zeroed() };
        tsubasa_core_panel_info(self.0, &mut p);
        PanelInfo { open: p.open != 0, addr: p.addr, scope: p.scope, sel: p.sel, show_pins: p.show_pins != 0, query: s(p.query), anywhere: p.anywhere }
    }
    pub fn panel_rows(&self) -> Vec<Row> {
        let mut buf: Vec<TsubasaPanelRow> = Vec::with_capacity(400);
        let n = (unsafe { tsubasa_core_panel_rows(self.0, buf.as_mut_ptr(), 400) } as usize).min(400);
        unsafe { buf.set_len(n) };
        buf.iter()
            .map(|r| Row {
                group: (!r.group.is_null()).then(|| s(r.group)),
                kind: r.kind,
                page: r.page,
                space: r.space,
                index: r.index,
                focused: r.focused != 0,
                asleep: r.asleep != 0,
                other_space: r.other_space != 0,
                title: s(r.title),
                sub: windows_words(s(r.sub)),
                detail: windows_words(s(r.detail)),
                keys: s(r.keys),
                space_name: s(r.space_name),
                space_rgb: r.space_rgb,
                fav_letter: s(r.fav_letter),
                fav_rgb: r.fav_rgb,
                value: r.value,
            })
            .collect()
    }
    pub fn panel_site(&self) -> Option<String> {
        let p = tsubasa_core_panel_site(self.0);
        (!p.is_null()).then(|| s(p))
    }
    pub fn panel_set_query(&self, q: &str) {
        let t = c(q);
        tsubasa_core_panel_set_query(self.0, t.as_ptr())
    }
    /// A space's colours and wallpaper (the colour pad).
    pub fn space_theme(&self, space: u32) -> Theme {
        let mut t: TsubasaTheme = unsafe { std::mem::zeroed() };
        tsubasa_core_space_theme(self.0, space, &mut t);
        Theme {
            source: t.source,
            dots: t.dots.clamp(1, 3),
            hue: t.hue,
            sat: t.sat,
            light: t.light,
            mode: t.mode,
            grain: t.grain,
            dither: t.dither,
            two_tone: t.two_tone != 0,
            cell: t.cell,
            contrast: t.contrast,
            exposure: t.exposure,
            image: s(t.image),
            darkness: t.darkness,
        }
    }
    pub fn set_space_theme(&self, space: u32, th: &Theme) {
        let image = c(&th.image);
        let t = TsubasaTheme {
            source: th.source,
            dots: th.dots,
            hue: th.hue,
            sat: th.sat,
            light: th.light,
            mode: th.mode,
            grain: th.grain,
            dither: th.dither,
            two_tone: u32::from(th.two_tone),
            cell: th.cell,
            contrast: th.contrast,
            exposure: th.exposure,
            image: if th.image.is_empty() { std::ptr::null() } else { image.as_ptr() },
            darkness: th.darkness,
        };
        unsafe { tsubasa_core_set_space_theme(self.0, space, &t) }
    }
    /// A new name (None leaves it) and icon (None leaves it).
    pub fn space_edit(&self, space: u32, name: Option<&str>, icon: Option<u32>) {
        let n = name.map(c);
        tsubasa_core_space_edit(self.0, space, n.as_ref().map_or(std::ptr::null(), |x| x.as_ptr()), icon.unwrap_or(u32::MAX))
    }
    pub fn move_space(&self, from: u32, to: u32) { tsubasa_core_move_space(self.0, from, to) }
    /// A page into a folder (of the page's space; after its last page).
    pub fn folder_add(&self, folder: u64, page: u64) { tsubasa_core_folder_add(self.0, folder, page) }
    pub fn folder_rename(&self, folder: u64, name: &str) {
        let n = c(name);
        tsubasa_core_folder_rename(self.0, folder, n.as_ptr())
    }
    /// The colours a folder can be given: (name, hue, as this space shows it, the folder's own).
    pub fn folder_colours(&self, folder: u64) -> Vec<(String, f32, Rgb, bool)> {
        let mut buf: Vec<TsubasaFolderColour> = Vec::with_capacity(16);
        let n = (unsafe { tsubasa_core_folder_colours(self.0, folder, buf.as_mut_ptr(), 16) } as usize).min(16);
        unsafe { buf.set_len(n) };
        buf.iter().map(|x| (s(x.name), x.hue, x.rgb, x.current != 0)).collect()
    }
    pub fn folder_set_hue(&self, folder: u64, hue: f32) { tsubasa_core_folder_set_hue(self.0, folder, hue) }
    /// The rest of the selected result's address after what was typed.
    pub fn panel_completion(&self) -> Option<String> {
        let p = tsubasa_core_panel_completion(self.0);
        (!p.is_null()).then(|| s(p)).filter(|t| !t.is_empty())
    }
    pub fn panel_complete(&self) -> bool { tsubasa_core_panel_complete(self.0) != 0 }
    pub fn panel_open_on(&self, id: u64) { tsubasa_core_panel_open_on(self.0, id) }
    /// Ctrl+T from anywhere: links and searches open in the mini window, or the browser.
    pub fn panel_open_anywhere(&self, browser: bool) { tsubasa_core_panel_open_anywhere(self.0, u32::from(browser)) }
    /// Where the last choice made from anywhere went: 0 nowhere, 1 the mini window, 2 the browser.
    pub fn panel_went(&self) -> u32 { tsubasa_core_panel_went(self.0) }
    /// Whether the page should be measured for its site's width; `page_fit` answers.
    pub fn page_fit_wanted(&self, id: u64) -> bool { tsubasa_core_page_fit_wanted(self.0, id) != 0 }
    pub fn page_fit(&self, id: u64, points: f32) { tsubasa_core_page_fit(self.0, id, points) }
    // --- Links that open in a space (Settings > Spaces) ---
    /// Each rule's site and its space (u32::MAX: its space is gone).
    pub fn link_rules(&self) -> Vec<(String, u32)> {
        let mut out: Vec<TsubasaLinkRule> = (0..256).map(|_| TsubasaLinkRule { pattern: std::ptr::null(), space: 0 }).collect();
        let n = unsafe { tsubasa_core_link_rules(self.0, out.as_mut_ptr(), out.len() as u32) } as usize;
        out[..n].iter().map(|r| (s(r.pattern), r.space)).collect()
    }
    pub fn link_rule_add(&self, text: &str, space: u32) -> bool {
        let t = c(text);
        tsubasa_core_link_rule_add(self.0, t.as_ptr(), space) != u32::MAX
    }
    pub fn link_rule_remove(&self, i: u32) { tsubasa_core_link_rule_remove(self.0, i) }
    pub fn link_rule_space(&self, i: u32, space: u32) { tsubasa_core_link_rule_space(self.0, i, space) }
    /// The rule a page's site would have ("figma.com"); empty: none.
    pub fn link_rule_site(&self, url: &str) -> String {
        let u = c(url);
        s(tsubasa_core_link_rule_site(self.0, u.as_ptr()))
    }
    /// A page one place left (-1) or right (1).
    pub fn page_shift(&self, id: u64, by: i32) -> bool { tsubasa_core_page_shift(self.0, id, by) != 0 }
    pub fn tab_devtools_drag(&self, id: u64, width: f32) { tsubasa_core_tab_devtools_drag(self.0, id, width) }
    pub fn tab_side_drag(&self, id: u64, width: f32) { tsubasa_core_tab_side_drag(self.0, id, width) }
    pub fn tab_side(&self, id: u64, width: f32) { tsubasa_core_tab_side(self.0, id, width) }
    pub fn tab_devtools(&self, id: u64, width: f32) { tsubasa_core_tab_devtools(self.0, id, width) }
    pub fn shield_site(&self, url: &str, on: bool) {
        let u = c(url);
        tsubasa_core_shield_site(self.0, u.as_ptr(), u32::from(on));
    }
    pub fn shield_off_sites(&self) -> String { s(tsubasa_core_shield_off_sites(self.0)) }
    /// Arc's sidebar, as its file has it: (spaces, pages, pinned pages) brought in.
    pub fn import_arc(&self, json: &str) -> (u32, u32, u32) {
        let j = c(json);
        let (mut pages, mut pins) = (0, 0);
        let spaces = unsafe { tsubasa_core_import_arc(self.0, j.as_ptr(), &mut pages, &mut pins) };
        (spaces, pages, pins)
    }

    // --- Boards: room before a space's first page, for its cuttings ---
    pub fn set_board(&self, space: u64, on: bool) { tsubasa_core_set_board(self.0, space, u32::from(on)) }
    /// Goes to the current space's board: false when it has none.
    pub fn show_board(&self) -> bool { tsubasa_core_show_board(self.0) != 0 }
    /// Where it is in the window now, and whether the strip is at it rather than at the pages.
    pub fn board(&self) -> Option<(Rect, bool)> {
        let (mut r, mut at) = (Rect::default(), 0u32);
        (unsafe { tsubasa_core_board(self.0, &mut r, &mut at) } != 0).then_some((r, at != 0))
    }
    /// The hand let go: the strip doesn't stay between a board and the first page.
    pub fn settle(&self) { tsubasa_core_settle(self.0) }

    // --- Agents ---
    pub fn agent_space(&self) -> u32 { tsubasa_core_agent_space(self.0) }
    pub fn next_tab_in(&self, space: u32) { tsubasa_core_next_tab_in(self.0, space) }
    pub fn page_in_agent_space(&self, id: u64) -> bool { tsubasa_core_page_in_agent_space(self.0, id) != 0 }
    pub fn tab_follow_opener(&self, id: u64, opener: u64) -> bool { tsubasa_core_tab_follow_opener(self.0, id, opener) != 0 }

    pub fn panel_leave_site(&self) -> bool { tsubasa_core_panel_leave_site(self.0) != 0 }
    pub fn sleep_idle(&self) -> u32 { tsubasa_core_sleep_idle(self.0) }
    pub fn sleep_space(&self, space: u32) -> u32 { tsubasa_core_sleep_space(self.0, space) }
    /// The move waiting for a yes: (title, space name, into its own logins).
    pub fn pending_move(&self) -> Option<(String, String, bool)> {
        let mut m: TsubasaPendingMove = unsafe { std::mem::zeroed() };
        (tsubasa_core_pending_move(self.0, &mut m) != 0).then(|| (s(m.title), s(m.space_name), m.into_own != 0))
    }
    pub fn confirm_move(&self, yes: bool) { tsubasa_core_confirm_move(self.0, u32::from(yes)) }
    /// Separate logins on or off for a space (its pages reload with the other storage).
    pub fn space_isolate(&self, space: u32, on: bool) { tsubasa_core_space_isolate(self.0, space, u32::from(on)) }
    /// The storage id of a space's own logins, whether or not they're on.
    pub fn space_partition(&self, space: u32) -> u64 { tsubasa_core_space_partition(self.0, space) }
    pub fn panel_select(&self, row: u32) { tsubasa_core_panel_select(self.0, row) }
    pub fn panel_scope(&self, scope: u32) { tsubasa_core_panel_scope(self.0, scope) }
    pub fn panel_choose(&self, row: u32, new_page: bool) { tsubasa_core_panel_choose(self.0, row, u32::from(new_page)) }
    pub fn panel_more(&self) -> bool { tsubasa_core_panel_more(self.0) != 0 }
    /// Forgets a row's page from history, or its bookmark.
    pub fn panel_delete(&self, row: u32) { tsubasa_core_panel_delete(self.0, row) }
    pub fn panel_peek(&self, row: u32) -> bool { tsubasa_core_panel_peek(self.0, row) != 0 }
    /// A pinned site's name and address (at their end: a new one).
    pub fn pin_set(&self, i: u32, name: &str, url: &str) {
        let (n, u) = (c(name), c(url));
        tsubasa_core_pin_set(self.0, i, n.as_ptr(), u.as_ptr())
    }
    pub fn pin_remove(&self, i: u32) { tsubasa_core_pin_remove(self.0, i) }
    pub fn pin_move(&self, from: u32, to: u32) { tsubasa_core_pin_move(self.0, from, to) }
    pub fn pins(&self) -> Vec<Pin> {
        let mut buf: Vec<TsubasaPin> = Vec::with_capacity(16);
        let n = (unsafe { tsubasa_core_pins(self.0, buf.as_mut_ptr(), 16) } as usize).min(16);
        unsafe { buf.set_len(n) };
        buf.iter().map(|p| Pin { name: s(p.name), url: s(p.url), rgb: p.rgb }).collect()
    }

    fn with_suggestions<R>(items: &[Suggestion], f: impl FnOnce(&[TsubasaSuggestion]) -> R) -> R {
        let strings: Vec<(CString, CString)> = items.iter().map(|i| (c(&i.title), c(&i.url))).collect();
        let raw: Vec<TsubasaSuggestion> = items
            .iter()
            .zip(&strings)
            .map(|(i, (t, u))| TsubasaSuggestion {
                title: t.as_ptr(),
                url: u.as_ptr(),
                search: u32::from(i.search),
                visits: i.visits,
                time: i.time,
                day: std::ptr::null(),
            })
            .collect();
        f(&raw)
    }
    pub fn panel_suggest(&self, query: &str, items: &[Suggestion]) {
        let q = c(query);
        Self::with_suggestions(items, |raw| unsafe { tsubasa_core_panel_suggest(self.0, q.as_ptr(), raw.as_ptr(), raw.len() as u32) })
    }
    pub fn panel_history(&self, query: &str, items: &[Suggestion], append: bool, more: bool) {
        let q = c(query);
        Self::with_suggestions(items, |raw| unsafe {
            tsubasa_core_panel_history(self.0, q.as_ptr(), raw.as_ptr(), raw.len() as u32, u32::from(append), u32::from(more))
        })
    }

    pub fn set_memory(&self, total: u32, tabs: &[(u64, u32)]) {
        let ids: Vec<u64> = tabs.iter().map(|t| t.0).collect();
        let mb: Vec<u32> = tabs.iter().map(|t| t.1).collect();
        unsafe { tsubasa_core_set_memory(self.0, total, ids.as_ptr(), mb.as_ptr(), ids.len() as u32) }
    }

    /// The wallpaper for the current space at `w` × `h` device pixels: its key, and a job to render
    /// on any thread (`None` when the key is `known`), for a screen of `scale` pixels a DIP. Follows
    /// the ABI's two steps: the plan at the full size says how much smaller to render; the job made
    /// at that size is planned again.
    pub fn wallpaper(&self, w: u32, h: u32, scale: f32, known: u64) -> (u64, Option<Wallpaper>) {
        let mut key = 0u64;
        let full = unsafe { tsubasa_wallpaper_job(self.0, w, h, &mut key) };
        key ^= u64::from(scale.to_bits()).rotate_left(17);
        if key == known || full.is_null() {
            tsubasa_wallpaper_free(full);
            return (key, None);
        }
        let mut plan = TsubasaWallpaperPlan::default();
        tsubasa_wallpaper_scale(full, scale);
        tsubasa_wallpaper_plan(full, &mut plan);
        let div = plan.divide.max(1);
        let (job, jw, jh) = if div > 1 {
            tsubasa_wallpaper_free(full);
            // Rounded up: it covers the window with every cell whole (the last ones run over its edge).
            let (dw, dh) = (w.div_ceil(div).max(2), h.div_ceil(div).max(2));
            let j = unsafe { tsubasa_wallpaper_job(self.0, dw, dh, std::ptr::null_mut()) };
            tsubasa_wallpaper_scale(j, scale);
            tsubasa_wallpaper_plan(j, &mut plan);
            (j, dw, dh)
        } else {
            (full, w, h)
        };
        (key, Some(Wallpaper { job, w: jw, h: jh, size: (w, h), divide: div, nearest: plan.nearest != 0, grain: plan.grain }))
    }
}

/// A wallpaper to render (Send: the job owns its theme).
pub struct Wallpaper {
    job: *mut TsubasaWallpaperJob,
    pub w: u32,
    pub h: u32,
    /// The window's size it's for, and how many of its pixels one of the render's covers.
    size: (u32, u32),
    divide: u32,
    nearest: bool,
    grain: f32,
}
unsafe impl Send for Wallpaper {}

impl Drop for Wallpaper {
    fn drop(&mut self) { tsubasa_wallpaper_free(self.job) }
}

pub struct Rendered {
    /// Premultiplied BGRA, `w` × `h`.
    pub bgra: Vec<u8>,
    pub w: u32,
    pub h: u32,
    pub size: (u32, u32),
    pub divide: u32,
    pub nearest: bool,
    pub grain: f32,
}

impl Wallpaper {
    /// Renders it (any thread). `decode` turns an image path into straight RGBA filling about
    /// the given size.
    pub fn render(self, decode: impl Fn(&str, u32, u32) -> Option<(Vec<u8>, u32, u32)>) -> Rendered {
        let (w, h) = (self.w, self.h);
        let mut rgba = vec![0u8; (w * h * 4) as usize];
        let image = tsubasa_wallpaper_image(self.job);
        let mut done = false;
        if !image.is_null() {
            if let Some((src, sw, sh)) = decode(&s(image), w, h) {
                unsafe { tsubasa_wallpaper_render_image(self.job, src.as_ptr(), sw, sh, rgba.as_mut_ptr()) };
                done = true;
            }
        }
        if !done {
            unsafe { tsubasa_wallpaper_render(self.job, rgba.as_mut_ptr()) };
        }
        // Straight RGBA → premultiplied BGRA.
        for px in rgba.chunks_exact_mut(4) {
            let a = px[3] as u32;
            let (r, g, b) = (px[0] as u32, px[1] as u32, px[2] as u32);
            px[0] = ((b * a + 127) / 255) as u8;
            px[1] = ((g * a + 127) / 255) as u8;
            px[2] = ((r * a + 127) / 255) as u8;
        }
        Rendered { bgra: rgba, w, h, size: self.size, divide: self.divide, nearest: self.nearest, grain: self.grain }
    }
}
