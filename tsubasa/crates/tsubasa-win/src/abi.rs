//! The C ABI (`include/tsubasa_win.h`; keep the two in step): how Chromium's Windows page host
//! (`chrome/browser/tsubasa/page_host_win.cc`) drives Tsubasa's window. Every call is on the
//! browser's UI thread, the thread that made the window.
#![allow(clippy::missing_safety_doc)]

use std::ffi::{CStr, c_char, c_void};

use windows::Win32::Foundation::HWND;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::core::Suggestion;
use crate::host::Host;
use crate::win::Win;

/// What Tsubasa asks of the browser (function pointers; any may be null).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TsubasaWinDelegate {
    pub ctx: *mut c_void,
    pub activate_tab: Option<unsafe extern "C" fn(*mut c_void, u64, u32)>,
    pub close_tab: Option<unsafe extern "C" fn(*mut c_void, u64)>,
    pub navigate_tab: Option<unsafe extern "C" fn(*mut c_void, u64, u32)>,
    pub open_text: Option<unsafe extern "C" fn(*mut c_void, *const c_char, u64, u64)>,
    pub restore_url: Option<unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char, u64, u32)>,
    pub sleep_tab: Option<unsafe extern "C" fn(*mut c_void, u64)>,
    pub reopen_tab: Option<unsafe extern "C" fn(*mut c_void, u64, u64)>,
    pub panel_query: Option<unsafe extern "C" fn(*mut c_void, *const c_char, u32)>,
    pub history_query: Option<unsafe extern "C" fn(*mut c_void, *const c_char, f64)>,
    pub delete_history_url: Option<unsafe extern "C" fn(*mut c_void, *const c_char)>,
    pub find_in_tab: Option<unsafe extern "C" fn(*mut c_void, u64, *const c_char, u32, u32)>,
    pub stop_finding: Option<unsafe extern "C" fn(*mut c_void, u64)>,
    pub show_browser_page: Option<unsafe extern "C" fn(*mut c_void, u32)>,
    pub page_resized: Option<unsafe extern "C" fn(*mut c_void, u64, i32, i32)>,
    pub page_shown: Option<unsafe extern "C" fn(*mut c_void, u64, u32)>,
    pub window_closed: Option<unsafe extern "C" fn(*mut c_void)>,
    /// The answer to a permission prompt: 0 block, 1 allow, 2 allow this time, 3 dismissed.
    pub permission_answer: Option<unsafe extern "C" fn(*mut c_void, u64, u32)>,
    /// Delete a space's own storage (its logins and site data). tsubasa_win_new copies the whole
    /// struct: a host must be built from the same header as the DLL it loads.
    pub clear_partition: Option<unsafe extern "C" fn(*mut c_void, u64)>,
}

struct CHost(TsubasaWinDelegate);

fn cs(s: &str) -> std::ffi::CString { std::ffi::CString::new(s.replace('\0', "")).unwrap_or_default() }

impl Host for CHost {
    fn activate(&self, tab: u64, wake: bool) {
        if let Some(f) = self.0.activate_tab {
            unsafe { f(self.0.ctx, tab, u32::from(wake)) }
        }
    }
    fn close(&self, tab: u64) {
        if let Some(f) = self.0.close_tab {
            unsafe { f(self.0.ctx, tab) }
        }
    }
    fn navigate(&self, tab: u64, action: u32) {
        if let Some(f) = self.0.navigate_tab {
            unsafe { f(self.0.ctx, tab, action) }
        }
    }
    fn open_text(&self, text: &str, tab: u64, partition: u64) {
        if let Some(f) = self.0.open_text {
            let t = cs(text);
            unsafe { f(self.0.ctx, t.as_ptr(), tab, partition) }
        }
    }
    fn restore(&self, url: &str, title: &str, partition: u64, asleep: bool) {
        if let Some(f) = self.0.restore_url {
            let (u, t) = (cs(url), cs(title));
            unsafe { f(self.0.ctx, u.as_ptr(), t.as_ptr(), partition, u32::from(asleep)) }
        }
    }
    fn sleep(&self, tab: u64) {
        if let Some(f) = self.0.sleep_tab {
            unsafe { f(self.0.ctx, tab) }
        }
    }
    fn reopen(&self, tab: u64, partition: u64) {
        if let Some(f) = self.0.reopen_tab {
            unsafe { f(self.0.ctx, tab, partition) }
        }
    }
    fn panel_query(&self, query: &str, history: bool) {
        if let Some(f) = self.0.panel_query {
            let q = cs(query);
            unsafe { f(self.0.ctx, q.as_ptr(), u32::from(history)) }
        }
    }
    fn history_query(&self, query: &str, before: f64) {
        if let Some(f) = self.0.history_query {
            let q = cs(query);
            unsafe { f(self.0.ctx, q.as_ptr(), before) }
        }
    }
    fn delete_history(&self, url: &str) {
        if let Some(f) = self.0.delete_history_url {
            let u = cs(url);
            unsafe { f(self.0.ctx, u.as_ptr()) }
        }
    }
    fn find(&self, tab: u64, text: &str, forward: bool, next: bool) {
        if let Some(f) = self.0.find_in_tab {
            let t = cs(text);
            unsafe { f(self.0.ctx, tab, t.as_ptr(), u32::from(forward), u32::from(next)) }
        }
    }
    fn stop_find(&self, tab: u64) {
        if let Some(f) = self.0.stop_finding {
            unsafe { f(self.0.ctx, tab) }
        }
    }
    fn browser_page(&self, which: u32) {
        if let Some(f) = self.0.show_browser_page {
            unsafe { f(self.0.ctx, which) }
        }
    }
    fn page_resized(&self, tab: u64, w: i32, h: i32) {
        if let Some(f) = self.0.page_resized {
            unsafe { f(self.0.ctx, tab, w, h) }
        }
    }
    fn page_shown(&self, tab: u64, shown: bool) {
        if let Some(f) = self.0.page_shown {
            unsafe { f(self.0.ctx, tab, u32::from(shown)) }
        }
    }
    fn permission_answer(&self, tab: u64, answer: u32) {
        if let Some(f) = self.0.permission_answer {
            unsafe { f(self.0.ctx, tab, answer) }
        }
    }
    fn clear_partition(&self, partition: u64) {
        if let Some(f) = self.0.clear_partition {
            unsafe { f(self.0.ctx, partition) }
        }
    }
    fn closed(&self) {
        if let Some(f) = self.0.window_closed {
            unsafe { f(self.0.ctx) }
        }
    }
}

pub type TsubasaWin = Win;

fn win<'a>(p: *mut TsubasaWin) -> Option<&'a Win> { unsafe { p.as_ref() } }

fn opt(p: *const c_char) -> Option<String> { (!p.is_null()).then(|| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()) }

#[repr(C)]
pub struct TsubasaWinSuggestion {
    pub title: *const c_char,
    pub url: *const c_char,
    pub search: u32,
    pub visits: u32,
    pub time: f64,
}

fn suggestions(items: *const TsubasaWinSuggestion, count: u32) -> Vec<Suggestion> {
    if items.is_null() {
        return vec![];
    }
    unsafe { std::slice::from_raw_parts(items, count as usize) }
        .iter()
        .map(|s| Suggestion { title: opt(s.title).unwrap_or_default(), url: opt(s.url).unwrap_or_default(), search: s.search != 0, visits: s.visits, time: s.time })
        .collect()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_new(delegate: *const TsubasaWinDelegate, x: i32, y: i32, w: i32, h: i32) -> *mut TsubasaWin {
    let Some(d) = (unsafe { delegate.as_ref() }) else { return std::ptr::null_mut() };
    match Win::create(Box::new(CHost(*d)), x, y, w, h) {
        Ok(b) => Box::into_raw(b),
        Err(_) => std::ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_free(p: *mut TsubasaWin) {
    if !p.is_null() {
        drop(unsafe { Box::from_raw(p) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_hwnd(p: *mut TsubasaWin) -> HWND { win(p).map(|w| w.hwnd).unwrap_or_default() }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_show(p: *mut TsubasaWin, maximized: u32) {
    if let Some(w) = win(p) {
        w.show(if maximized != 0 { SW_SHOWMAXIMIZED } else { SW_SHOW });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_open_store(p: *mut TsubasaWin, path: *const c_char) {
    if let (Some(w), Some(path)) = (win(p), opt(path)) {
        w.open_store(&path);
        crate::probe::maybe_start(w);
    }
}

/// Makes `p` a private window, set up as `main` is and saved nowhere: instead of opening a store,
/// before its pages are added.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_start_private(p: *mut TsubasaWin, main: *mut TsubasaWin) {
    if let (Some(w), Some(main)) = (win(p), win(main)) {
        w.start_private(main);
        crate::probe::maybe_start_private(w);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_save(p: *mut TsubasaWin) {
    if let Some(w) = win(p) {
        w.save_now();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_freeze_store(p: *mut TsubasaWin, frozen: u32) {
    if let Some(w) = win(p) {
        w.freeze_store(frozen != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_add_tab(p: *mut TsubasaWin, tab: u64, page: HWND, append: u32, active: u32) -> HWND {
    win(p).map(|w| w.add_tab(tab, page, append != 0, active != 0)).unwrap_or_default()
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_replace_tab(p: *mut TsubasaWin, tab: u64, page: HWND) {
    if let Some(w) = win(p) {
        w.replace_tab(tab, page);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_remove_tab(p: *mut TsubasaWin, tab: u64) {
    if let Some(w) = win(p) {
        w.remove_tab(tab);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_update_tab(p: *mut TsubasaWin, tab: u64, title: *const c_char, url: *const c_char, loading: f32, audio: u32) {
    if let Some(w) = win(p) {
        w.update_tab(tab, opt(title).as_deref(), opt(url).as_deref(), loading, audio);
    }
}

/// `bgra`: premultiplied, w × h × 4 (NULL clears it).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_set_favicon(p: *mut TsubasaWin, tab: u64, bgra: *const u8, w: u32, h: u32) {
    if let Some(win) = win(p) {
        let px = if bgra.is_null() { &[][..] } else { unsafe { std::slice::from_raw_parts(bgra, (w * h * 4) as usize) } };
        win.set_favicon(tab, px, w, h);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_tab_activated(p: *mut TsubasaWin, tab: u64) {
    if let Some(w) = win(p) {
        w.tab_activated(tab);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_tab_opened(p: *mut TsubasaWin, tab: u64, opener: u64) {
    if let Some(w) = win(p) {
        w.tab_opened(tab, opener);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_peek_tab(p: *mut TsubasaWin, tab: u64) {
    if let Some(w) = win(p) {
        w.peek_tab(tab);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_set_tab_asleep(p: *mut TsubasaWin, tab: u64, asleep: u32) {
    if let Some(w) = win(p) {
        w.set_tab_asleep(tab, asleep != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_set_tab_partition(p: *mut TsubasaWin, tab: u64, partition: u64) {
    if let Some(w) = win(p) {
        w.set_tab_partition(tab, partition);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_set_suggestions(p: *mut TsubasaWin, query: *const c_char, items: *const TsubasaWinSuggestion, count: u32) {
    if let Some(w) = win(p) {
        w.set_suggestions(&opt(query).unwrap_or_default(), &suggestions(items, count));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_set_history(p: *mut TsubasaWin, query: *const c_char, items: *const TsubasaWinSuggestion, count: u32, append: u32, more: u32) {
    if let Some(w) = win(p) {
        w.set_history(&opt(query).unwrap_or_default(), &suggestions(items, count), append != 0, more != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_set_find_result(p: *mut TsubasaWin, tab: u64, ordinal: i32, count: i32) {
    if let Some(w) = win(p) {
        w.set_find_result(tab, ordinal, count);
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_set_memory(p: *mut TsubasaWin, total: u32, ids: *const u64, mb: *const u32, count: u32) {
    if let Some(w) = win(p) {
        let tabs: Vec<(u64, u32)> = if ids.is_null() || mb.is_null() {
            vec![]
        } else {
            let ids = unsafe { std::slice::from_raw_parts(ids, count as usize) };
            let mb = unsafe { std::slice::from_raw_parts(mb, count as usize) };
            ids.iter().copied().zip(mb.iter().copied()).collect()
        };
        w.set_memory(total, &tabs);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_show_history(p: *mut TsubasaWin) {
    if let Some(w) = win(p) {
        w.show_history();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_key(p: *mut TsubasaWin, vk: u32) -> u32 { win(p).map_or(0, |w| u32::from(w.page_key(vk as u16))) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_key_up(p: *mut TsubasaWin, vk: u32) -> u32 { win(p).map_or(0, |w| u32::from(w.page_key_up(vk as u16))) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_page_overscrolled(p: *mut TsubasaWin, dx: f32) {
    if let Some(w) = win(p) {
        w.page_overscrolled(dx);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_open_external(p: *mut TsubasaWin, url: *const c_char) {
    if let (Some(w), Some(u)) = (win(p), opt(url)) {
        w.open_external(&u);
    }
}

/// A site asks for permissions (one prompt at a time per tab): `items` are `count` lines ("Show
/// notifications"); `once`: "Allow this time" is offered. Answered through permission_answer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_show_permission(
    p: *mut TsubasaWin,
    tab: u64,
    site: *const c_char,
    items: *const *const c_char,
    count: u32,
    once: u32,
    quiet: u32,
) {
    let Some(w) = win(p) else { return };
    let items = if items.is_null() {
        vec![]
    } else {
        unsafe { std::slice::from_raw_parts(items, count as usize) }.iter().filter_map(|s| opt(*s)).collect()
    };
    w.show_permission(tab, crate::win::Prompt { site: opt(site).unwrap_or_default(), items, once: once != 0, quiet: quiet != 0, app: None });
}

/// The request went (answered or not): its card goes.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_close_permission(p: *mut TsubasaWin, tab: u64) {
    if let Some(w) = win(p) {
        w.close_permission(tab);
    }
}

/// A page entered (1) or left (0) fullscreen: Tsubasa's window fills its screen with it alone.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_set_tab_fullscreen(p: *mut TsubasaWin, tab: u64, on: u32) {
    if let Some(w) = win(p) {
        w.set_tab_fullscreen(tab, on != 0);
    }
}

/// Tsubasa's keys before the pages' (pages in this process): a hook on this thread's messages.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_hook_keys(p: *mut TsubasaWin) {
    if let Some(w) = win(p) {
        w.hook_keys();
    }
}

/// The column window holding a tab's page (the host may put its page into it itself).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_column(p: *mut TsubasaWin, tab: u64) -> HWND { win(p).map(|w| w.column(tab)).unwrap_or_default() }

/// What the browser can do beyond the delegate, by name (extras.rs): `can` is a comma-separated
/// list ("script,site,zoom"), `ask` takes a question (what, which tab, JSON). The struct may grow:
/// `size` says how much of it the host knows.
#[repr(C)]
pub struct TsubasaWinExtras {
    pub size: u32,
    pub ctx: *mut c_void,
    pub can: *const c_char,
    pub ask: Option<unsafe extern "C" fn(*mut c_void, *const c_char, u64, *const c_char)>,
}

/// # Safety
/// `extras` holds at least its `size` bytes; `ctx` and `ask` live as long as the window.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_set_extras(p: *mut TsubasaWin, extras: *const TsubasaWinExtras) {
    let (Some(w), Some(e)) = (win(p), unsafe { extras.as_ref() }) else { return };
    if (e.size as usize) < std::mem::size_of::<TsubasaWinExtras>() {
        return;
    }
    let Some(ask) = e.ask else { return };
    let ctx = e.ctx;
    w.set_extras(&opt(e.can).unwrap_or_default(), std::rc::Rc::new(move |what, tab, json| {
        let (what, json) = (cs(what), cs(json));
        unsafe { ask(ctx, what.as_ptr(), tab, json.as_ptr()) }
    }));
}

/// An answer to a question, or news (JSON).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_answer(p: *mut TsubasaWin, what: *const c_char, tab: u64, json: *const c_char) {
    if let (Some(w), Some(what)) = (win(p), opt(what)) {
        w.answer(&what, tab, &opt(json).unwrap_or_default());
    }
}

/// A picture (an extension's icon, a page's snapshot): premultiplied BGRA, w x h x 4; NULL: gone.
///
/// # Safety
/// `bgra` holds w x h x 4 bytes, or is NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_image(p: *mut TsubasaWin, what: *const c_char, key: *const c_char, bgra: *const u8, w: u32, h: u32) {
    if let (Some(win), Some(what), Some(key)) = (win(p), opt(what), opt(key)) {
        let px = if bgra.is_null() { &[][..] } else { unsafe { std::slice::from_raw_parts(bgra, w as usize * h as usize * 4) } };
        win.image(&what, &key, px, w, h);
    }
}

/// The script a page at `url` gets as it commits (the person's boosts), run in Tsubasa's own world;
/// NULL: none. Free it with tsubasa_win_free_text.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_win_page_script(p: *mut TsubasaWin, url: *const c_char) -> *mut c_char {
    let js = win(p).and_then(|w| opt(url).and_then(|u| w.page_script(&u)));
    js.map_or(std::ptr::null_mut(), |s| cs(&s).into_raw())
}

/// # Safety
/// `text` came from this library, once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_win_free_text(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { std::ffi::CString::from_raw(text) });
    }
}
