//! Search from anywhere (tsubasa_anywhere.mm): Alt+Shift+Space over any app shows the command panel
//! in a window of its own on the screen the pointer is on, while the browser stays where it is.
//! The panel is the same one, drawn (and clicked) through this window: its place, size and hits
//! stand in for the browser window's meanwhile.

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::{DWMWA_EXCLUDED_FROM_PEEK, DwmSetWindowAttribute};
use windows::Win32::Graphics::Gdi::{GetMonitorInfoW, MONITOR_DEFAULTTONEAREST, MONITORINFO, MonitorFromPoint, MonitorFromWindow, ScreenToClient};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Controls::WM_MOUSELEAVE;
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{PCWSTR, w};

use crate::gfx::{Layer, R};
use crate::win::{Hit, State, Win};

/// Room round the panel for its shadow.
pub const MARGIN: f32 = 44.0;
const WIDTH: f32 = crate::panel::WIDTH + 2.0 * MARGIN;
const HEIGHT: f32 = crate::panel::TALLEST + 2.0 * MARGIN;

/// A window of Tsubasa's besides the browser's, drawn and clicked with the same code: its size and
/// hits stand in for the browser window's meanwhile (`State::through`).
pub struct Pane {
    pub hwnd: HWND,
    pub layer: Layer,
    pub hits: Vec<(R, Hit)>,
    pub w: f32,
    pub h: f32,
    pub dpi: f32,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Which {
    Search,
    Mini,
}

impl Pane {
    pub fn px(&self, v: f32) -> i32 { (v * self.dpi / 96.0).round() as i32 }

    /// A hidden window for one (`class`'s `proc` takes its messages), drawn over whatever is in it.
    pub fn new(st: &State, class: PCWSTR, title: PCWSTR, style: WINDOW_STYLE, ex: WINDOW_EX_STYLE, proc: WNDPROC) -> Option<Pane> {
        unsafe {
            let inst = GetModuleHandleW(None).ok()?;
            // (Registered already: refused, which is fine.)
            RegisterClassExW(&WNDCLASSEXW { cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32, style: CS_DBLCLKS, lpfnWndProc: proc, hInstance: inst.into(), lpszClassName: class, ..Default::default() });
            // (Not owned by the browser's window: an owned window is hidden with a minimized one.)
            let hwnd = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | ex, class, title, WS_POPUP | style, 0, 0, 1, 1, None, None, Some(inst.into()), None).ok()?;
            let Ok(layer) = Layer::new(&st.g, hwnd, true, 1, 1) else {
                let _ = DestroyWindow(hwnd);
                return None;
            };
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, GetWindowLongPtrW(st.hwnd, GWLP_USERDATA));
            Some(Pane { hwnd, layer, hits: vec![], w: 1.0, h: 1.0, dpi: 96.0 })
        }
    }
}

pub struct Search {
    pub pane: Pane,
    /// The app that had the keyboard: it gets it back when nothing was chosen.
    before: HWND,
    pub shown: bool,
}

impl State {
    /// Alt+Shift+Space.
    pub fn anywhere(&mut self) {
        // Again: it closes.
        if self.panel.open {
            return self.core.panel_close();
        }
        let browser = self.prefs.on("anywhere.browser", false);
        let mut p = POINT::default();
        let before = unsafe {
            let _ = GetCursorPos(&mut p);
            GetForegroundWindow()
        };
        // Tsubasa in front, on this screen: Ctrl+T as usual.
        let here = unsafe { MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST) };
        if before == self.hwnd && unsafe { MonitorFromWindow(self.hwnd, MONITOR_DEFAULTTONEAREST) } == here {
            return self.core.panel_open(false);
        }
        self.search_at(p, before);
        self.core.panel_open_anywhere(browser);
    }

    /// The window, on the screen `p` is on.
    pub fn search_at(&mut self, p: POINT, before: HWND) {
        if self.search.is_none() {
            self.search = self.search_window();
        }
        let Some(s) = self.search.as_mut() else {
            // No window to be had: the browser's own.
            unsafe {
                let _ = SetForegroundWindow(self.hwnd);
            }
            return;
        };
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        unsafe {
            let _ = GetMonitorInfoW(MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &mut mi);
            // There first, small, for that screen's scale.
            let _ = SetWindowPos(s.pane.hwnd, None, mi.rcWork.left, mi.rcWork.top, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
            s.pane.dpi = GetDpiForWindow(s.pane.hwnd).max(96) as f32;
        }
        let k = s.pane.dpi / 96.0;
        let (sw, sh) = ((mi.rcWork.right - mi.rcWork.left) as f32 / k, (mi.rcWork.bottom - mi.rcWork.top) as f32 / k);
        s.pane.w = WIDTH.min(sw);
        // A little above the middle, where the panel is in the browser too.
        let top = ((sh * 0.13).min(116.0) - MARGIN).max(0.0);
        s.pane.h = HEIGHT.min(sh - top);
        let px = |v: f32| (v * k).round() as i32;
        s.before = before;
        s.shown = true;
        s.pane.hits.clear();
        s.pane.layer.resize(px(s.pane.w) as u32, px(s.pane.h) as u32);
        unsafe {
            let _ = SetWindowPos(s.pane.hwnd, Some(HWND_TOPMOST), mi.rcWork.left + px((sw - s.pane.w) / 2.0), mi.rcWork.top + px(top), px(s.pane.w), px(s.pane.h), SWP_SHOWWINDOW);
            let _ = SetForegroundWindow(s.pane.hwnd);
            let _ = SetFocus(Some(s.pane.hwnd));
        }
    }

    fn search_window(&self) -> Option<Search> {
        let pane = Pane::new(self, w!("TsubasaSearch"), w!("Tsubasa search"), WINDOW_STYLE(0), WS_EX_NOREDIRECTIONBITMAP, Some(search_proc))?;
        let yes: windows::core::BOOL = true.into();
        unsafe {
            let _ = DwmSetWindowAttribute(pane.hwnd, DWMWA_EXCLUDED_FROM_PEEK, &yes as *const _ as _, 4);
        }
        Some(Search { pane, before: HWND::default(), shown: false })
    }

    /// Whether the panel is in its own window.
    pub fn searching(&self) -> bool { self.search.as_ref().is_some_and(|s| s.shown) }

    /// `f` with a pane's size and hits in the browser window's place.
    pub fn through<T>(&mut self, which: Which, f: impl FnOnce(&mut State) -> T) -> T {
        self.swap_pane(which);
        let r = f(self);
        self.swap_pane(which);
        r
    }

    fn swap_pane(&mut self, which: Which) {
        let State { search, mini, hits, w, h, dpi, scale, .. } = self;
        let pane = match which {
            Which::Search => search.as_mut().map(|s| &mut s.pane),
            Which::Mini => mini.as_mut().map(|m| &mut m.pane),
        };
        if let Some(p) = pane {
            std::mem::swap(hits, &mut p.hits);
            std::mem::swap(w, &mut p.w);
            std::mem::swap(h, &mut p.h);
            std::mem::swap(dpi, &mut p.dpi);
            *scale = *dpi / 96.0;
        }
    }

    fn pane_layer(&mut self, which: Which) -> Option<(&crate::gfx::Gfx, &mut Layer, f32)> {
        let State { g, search, mini, dpi, .. } = self;
        let pane = match which {
            Which::Search => search.as_mut().map(|s| &mut s.pane),
            Which::Mini => mini.as_mut().map(|m| &mut m.pane),
        };
        pane.map(|p| (&*g, &mut p.layer, *dpi))
    }

    pub fn draw_pane(&mut self, which: Which, draw: impl FnOnce(&mut State)) {
        self.through(which, |st| {
            if !st.pane_layer(which).is_some_and(|(g, l, dpi)| l.begin(g, dpi)) {
                return;
            }
            st.hits.clear();
            draw(st);
            if let Some((g, l, _)) = st.pane_layer(which) {
                l.end(g);
            }
        });
    }

    pub fn draw_search(&mut self) {
        if self.searching() && self.panel.open {
            self.draw_pane(Which::Search, |st| drop(crate::panel::draw(st)));
        }
    }

    /// The panel closed: its window goes, and whoever should have the keyboard gets it.
    pub fn search_done(&mut self) {
        let Some(s) = self.search.as_mut().filter(|s| s.shown) else { return };
        s.shown = false;
        let (hwnd, before) = (s.pane.hwnd, s.before);
        let went = self.core.panel_went();
        // The mini window's page got the choice (or it was asked from there): it has the keyboard.
        let mini = self.mini_hwnd().filter(|m| *m == before || went == 1);
        unsafe {
            let had = GetForegroundWindow() == hwnd;
            if went == 2 {
                // Sent to the browser: it comes forward with it.
                if IsIconic(self.hwnd).as_bool() {
                    let _ = ShowWindow(self.hwnd, SW_RESTORE);
                }
                let _ = SetForegroundWindow(self.hwnd);
            } else if let Some(m) = mini {
                let _ = SetForegroundWindow(m);
            } else if went == 0 && had && !before.is_invalid() && IsWindow(Some(before)).as_bool() {
                let _ = SetForegroundWindow(before);
            }
            let _ = ShowWindow(hwnd, SW_HIDE);
        }
    }

    /// For the self test: the panel out, where it is and what's in it.
    pub fn search_state(&self) -> serde_json::Value {
        let mut r = RECT::default();
        if let Some(s) = &self.search {
            unsafe {
                let _ = GetWindowRect(s.pane.hwnd, &mut r);
            }
        }
        serde_json::json!({"shown": self.searching(), "hits": self.search.as_ref().map(|s| s.pane.hits.len()), "rect": [r.left, r.top, r.right - r.left, r.bottom - r.top], "query": self.panel.query, "rows": self.rows.len(), "went": self.core.panel_went()})
    }
}

/// The shortcut for search from anywhere: the person's (Alt+Shift+Space to start with), kept as
/// `anywhere.key` (a virtual key) and `anywhere.mods` (RegisterHotKey's), off with `anywhere`.
#[derive(Default)]
pub struct Hotkey {
    /// What Windows has now: the modifiers and the key.
    on: Option<(u32, u32)>,
    /// Another app has it.
    taken: bool,
    /// Settings is waiting for the keys.
    pub recording: bool,
}

/// A key's name on this keyboard.
fn key_name(vk: u32) -> String {
    match vk {
        0x20 => return "Space".into(),
        0x30..=0x39 | 0x41..=0x5A => return char::from(vk as u8).to_string(),
        0x70..=0x87 => return format!("F{}", vk - 0x6F),
        _ => {}
    }
    let mut name = [0u16; 32];
    // The keys beside the main block share their codes with the number pad's: marked as extended.
    let extended = if (0x21..=0x2E).contains(&vk) { 1 << 24 } else { 0 };
    let n = unsafe { GetKeyNameTextW(((MapVirtualKeyW(vk, MAPVK_VK_TO_VSC) << 16) | extended) as i32, &mut name) };
    if n > 0 { String::from_utf16_lossy(&name[..n as usize]) } else { format!("Key {vk}") }
}

pub fn keys_name(mods: u32, vk: u32) -> String {
    let mut s = String::new();
    for (m, n) in [(MOD_CONTROL, "Ctrl+"), (MOD_ALT, "Alt+"), (MOD_SHIFT, "Shift+")] {
        if mods & m.0 != 0 {
            s.push_str(n);
        }
    }
    s + &key_name(vk)
}

impl State {
    /// The shortcut in the preferences, if it's on.
    fn hotkey_wanted(&self) -> Option<(u32, u32)> {
        self.prefs.on("anywhere", true).then(|| (self.prefs.int("anywhere.mods", (MOD_ALT | MOD_SHIFT).0 as i64) as u32, self.prefs.int("anywhere.key", VK_SPACE.0 as i64) as u32))
    }

    /// Asks Windows for the shortcut the preferences have.
    pub fn hotkey_ready(&mut self) {
        let want = self.hotkey_wanted().filter(|_| !self.ui.hold && !self.hotkey.recording);
        if want == self.hotkey.on {
            return;
        }
        unsafe {
            if self.hotkey.on.take().is_some() {
                let _ = UnregisterHotKey(Some(self.hwnd), crate::win::HOTKEY);
            }
            if let Some((mods, vk)) = want {
                self.hotkey.taken = RegisterHotKey(Some(self.hwnd), crate::win::HOTKEY, HOT_KEY_MODIFIERS(mods) | MOD_NOREPEAT, vk).is_err();
                if !self.hotkey.taken {
                    self.hotkey.on = want;
                }
            }
        }
    }

    pub fn hotkey_label(&self) -> String {
        if self.hotkey.recording {
            return "Type a shortcut\u{2026}".into();
        }
        self.hotkey_wanted().map_or("Off".into(), |(mods, vk)| keys_name(mods, vk))
    }

    pub fn hotkey_detail(&self) -> &'static str {
        if self.hotkey.recording {
            "Esc keeps the one there was, Backspace turns it off."
        } else if self.hotkey.taken && self.hotkey_wanted().is_some() {
            "Another app has these keys: click to pick others."
        } else {
            "Opens the command panel over any app. Click to change it."
        }
    }

    /// The setting's button: the next keys are the shortcut (they do nothing else meanwhile).
    pub fn hotkey_pressed(&mut self) {
        self.hotkey.recording = !self.hotkey.recording;
        self.hotkey_ready();
    }

    /// A key while Settings waits for the shortcut: true when it was for it.
    pub fn record_hotkey(&mut self, vk: u16, ctrl: bool, shift: bool, alt: bool) -> bool {
        if self.sheet.is_none() {
            // Settings went: as it was.
            self.hotkey_pressed();
            return false;
        }
        let v = VIRTUAL_KEY(vk);
        match (v, ctrl || alt) {
            (VK_CONTROL | VK_SHIFT | VK_MENU | VK_LCONTROL | VK_RCONTROL | VK_LSHIFT | VK_RSHIFT | VK_LMENU | VK_RMENU | VK_LWIN | VK_RWIN | VK_CAPITAL, _) => return true,
            (VK_ESCAPE, false) => {}
            (VK_BACK | VK_DELETE, false) => self.prefs.set("anywhere", false),
            // (Shift alone, or nothing, would take a letter from every app.)
            (_, false) => {
                return true;
            }
            _ => {
                let mods = if ctrl { MOD_CONTROL.0 } else { 0 } | if alt { MOD_ALT.0 } else { 0 } | if shift { MOD_SHIFT.0 } else { 0 };
                self.prefs.set("anywhere.key", vk as i64);
                self.prefs.set("anywhere.mods", mods as i64);
                self.prefs.set("anywhere", true);
            }
        }
        self.hotkey.recording = false;
        self.hotkey_ready();
        true
    }
}

impl Win {
    /// For the self test: the panel in its own window, without taking the person's keyboard's app.
    pub fn test_search(&self) -> HWND {
        self.with(|st| {
            let mut r = RECT::default();
            unsafe {
                let _ = GetWindowRect(st.hwnd, &mut r);
            }
            st.search_at(POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 }, st.hwnd);
            st.core.panel_open_anywhere(false);
        });
        self.with(|st| st.search.as_ref().map(|s| s.pane.hwnd)).flatten().unwrap_or_default()
    }
}

/// The pointer's messages in a pane.
pub fn pane_mouse(win: &Win, which: Which, hwnd: HWND, msg: u32, wp: WPARAM, l: LPARAM) -> Option<LRESULT> {
    let mut p = POINT { x: (l.0 & 0xffff) as i16 as i32, y: ((l.0 >> 16) & 0xffff) as i16 as i32 };
    if msg == WM_MOUSEWHEEL {
        unsafe {
            let _ = ScreenToClient(hwnd, &mut p);
        }
    }
    let k = unsafe { GetDpiForWindow(hwnd) }.max(96) as f32 / 96.0;
    let (x, y) = (p.x as f32 / k, p.y as f32 / k);
    match msg {
        WM_MOUSEMOVE => {
            let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
            unsafe {
                let _ = TrackMouseEvent(&mut t);
            }
            win.with(|st| {
                st.through(which, |st| {
                    st.mouse_move(x, y);
                    if wp.0 & 1 != 0 {
                        st.drag(x, y);
                    }
                })
            });
        }
        WM_MOUSELEAVE => {
            win.with(|st| st.hover = Hit::None);
        }
        WM_LBUTTONDOWN => {
            unsafe {
                SetCapture(hwnd);
            }
            win.with(|st| st.through(which, |st| st.press(x, y)));
        }
        WM_LBUTTONUP => {
            unsafe {
                let _ = ReleaseCapture();
            }
            win.with(|st| st.through(which, |st| st.release(x, y, false)));
        }
        WM_LBUTTONDBLCLK => {
            win.with(|st| st.through(which, |st| st.double_click(x, y)));
        }
        WM_MOUSEWHEEL => {
            let d = (wp.0 >> 16) as i16 as f32 / 120.0;
            win.with(|st| {
                st.pointer = (x, y);
                st.wheel(d, 0.0)
            });
        }
        WM_SETCURSOR => {
            let mut p = POINT::default();
            unsafe {
                let _ = GetCursorPos(&mut p);
                let _ = ScreenToClient(hwnd, &mut p);
            }
            win.set_cursor(which, p.x as f32 / k, p.y as f32 / k);
            return Some(LRESULT(1));
        }
        _ => return None,
    }
    Some(LRESULT(0))
}

unsafe extern "system" fn search_proc(hwnd: HWND, msg: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    let Some(win) = crate::win::win_of(hwnd) else { return unsafe { DefWindowProcW(hwnd, msg, wp, l) } };
    if let Some(r) = pane_mouse(win, Which::Search, hwnd, msg, wp, l) {
        return r;
    }
    match msg {
        WM_ACTIVATE if (wp.0 & 0xffff) as u32 == WA_INACTIVE => {
            // Another window took the keyboard: it closes (unless it's closing already).
            win.with(|st| {
                if st.searching() && st.panel.open {
                    st.core.panel_close();
                }
            });
        }
        WM_KEYDOWN | WM_SYSKEYDOWN => {
            if wp.0 as u16 == VK_F4.0 && msg == WM_SYSKEYDOWN {
                win.with(|st| st.core.panel_close());
                return LRESULT(0);
            }
            win.with(|st| st.through(Which::Search, |st| st.key_down(wp.0 as u16, false)));
            return LRESULT(0);
        }
        WM_CHAR => {
            win.with(|st| st.wm_char(wp.0 as u16));
            return LRESULT(0);
        }
        WM_SYSCHAR => return LRESULT(0),
        WM_ERASEBKGND => return LRESULT(1),
        _ => {}
    }
    unsafe { DefWindowProcW(hwnd, msg, wp, l) }
}
