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
use windows::core::w;

use crate::gfx::{Layer, R};
use crate::win::{Hit, State, Win};

/// Room round the panel for its shadow.
pub const MARGIN: f32 = 44.0;
const WIDTH: f32 = 800.0 + 2.0 * MARGIN;
const HEIGHT: f32 = 640.0;

pub struct Search {
    pub hwnd: HWND,
    layer: Layer,
    hits: Vec<(R, Hit)>,
    w: f32,
    h: f32,
    dpi: f32,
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
    fn search_at(&mut self, p: POINT, before: HWND) {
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
            let _ = SetWindowPos(s.hwnd, None, mi.rcWork.left, mi.rcWork.top, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
            s.dpi = GetDpiForWindow(s.hwnd).max(96) as f32;
        }
        let k = s.dpi / 96.0;
        let (sw, sh) = ((mi.rcWork.right - mi.rcWork.left) as f32 / k, (mi.rcWork.bottom - mi.rcWork.top) as f32 / k);
        s.w = WIDTH.min(sw);
        // A little above the middle, where the panel is in the browser too.
        let top = (sh * 0.16 - MARGIN).max(0.0);
        s.h = HEIGHT.min(sh - top);
        let px = |v: f32| (v * k).round() as i32;
        s.before = before;
        s.shown = true;
        s.hits.clear();
        s.layer.resize(px(s.w) as u32, px(s.h) as u32);
        unsafe {
            let _ = SetWindowPos(s.hwnd, Some(HWND_TOPMOST), mi.rcWork.left + px((sw - s.w) / 2.0), mi.rcWork.top + px(top), px(s.w), px(s.h), SWP_SHOWWINDOW);
            let _ = SetForegroundWindow(s.hwnd);
            let _ = SetFocus(Some(s.hwnd));
        }
    }

    fn search_window(&self) -> Option<Search> {
        unsafe {
            static ONCE: std::sync::Once = std::sync::Once::new();
            let inst = GetModuleHandleW(None).ok()?;
            ONCE.call_once(|| {
                RegisterClassExW(&WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    style: CS_DBLCLKS,
                    lpfnWndProc: Some(search_proc),
                    hInstance: inst.into(),
                    lpszClassName: w!("TsubasaSearch"),
                    ..Default::default()
                });
            });
            // (Not owned by the browser's window: an owned window is hidden with a minimized one.)
            let hwnd = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOREDIRECTIONBITMAP, w!("TsubasaSearch"), w!("Tsubasa search"), WS_POPUP, 0, 0, 1, 1, None, None, Some(inst.into()), None).ok()?;
            let yes: windows::core::BOOL = true.into();
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_EXCLUDED_FROM_PEEK, &yes as *const _ as _, 4);
            let Ok(layer) = Layer::new(&self.g, hwnd, true, 1, 1) else {
                let _ = DestroyWindow(hwnd);
                return None;
            };
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, GetWindowLongPtrW(self.hwnd, GWLP_USERDATA));
            Some(Search { hwnd, layer, hits: vec![], w: 1.0, h: 1.0, dpi: 96.0, before: HWND::default(), shown: false })
        }
    }

    /// Whether the panel is in its own window.
    pub fn searching(&self) -> bool { self.search.as_ref().is_some_and(|s| s.shown) }

    /// `f` with the search window's size and hits in the browser window's place.
    fn in_search<T>(&mut self, f: impl FnOnce(&mut State) -> T) -> T {
        let swap = |st: &mut State| {
            if let Some(mut s) = st.search.take() {
                std::mem::swap(&mut st.hits, &mut s.hits);
                std::mem::swap(&mut st.w, &mut s.w);
                std::mem::swap(&mut st.h, &mut s.h);
                std::mem::swap(&mut st.dpi, &mut s.dpi);
                st.scale = st.dpi / 96.0;
                st.search = Some(s);
            }
        };
        swap(self);
        let r = f(self);
        swap(self);
        r
    }

    pub fn draw_search(&mut self) {
        if !self.searching() || !self.panel.open {
            return;
        }
        self.in_search(|st| {
            let Some(mut s) = st.search.take() else { return };
            let begun = s.layer.begin(&st.g, st.dpi);
            st.search = Some(s);
            if begun {
                st.hits.clear();
                crate::draw::panel(st);
                if let Some(mut s) = st.search.take() {
                    s.layer.end(&st.g);
                    st.search = Some(s);
                }
            }
        });
    }

    /// The panel closed: its window goes, and whoever should have the keyboard gets it.
    pub fn search_done(&mut self) {
        let Some(s) = self.search.as_mut().filter(|s| s.shown) else { return };
        s.shown = false;
        let (hwnd, before) = (s.hwnd, s.before);
        let went = self.core.panel_went();
        unsafe {
            let had = GetForegroundWindow() == hwnd;
            if went != 0 {
                // A page was opened or picked: the browser comes forward with it.
                if IsIconic(self.hwnd).as_bool() {
                    let _ = ShowWindow(self.hwnd, SW_RESTORE);
                }
                let _ = SetForegroundWindow(self.hwnd);
            } else if had && !before.is_invalid() && IsWindow(Some(before)).as_bool() {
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
                let _ = GetWindowRect(s.hwnd, &mut r);
            }
        }
        serde_json::json!({"shown": self.searching(), "hits": self.search.as_ref().map(|s| s.hits.len()), "rect": [r.left, r.top, r.right - r.left, r.bottom - r.top], "query": self.panel.query, "rows": self.rows.len(), "went": self.core.panel_went()})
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
        self.with(|st| st.search.as_ref().map(|s| s.hwnd)).flatten().unwrap_or_default()
    }
}

unsafe extern "system" fn search_proc(hwnd: HWND, msg: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    let Some(win) = crate::win::win_of(hwnd) else { return unsafe { DefWindowProcW(hwnd, msg, wp, l) } };
    let at = |l: LPARAM, screen: bool| {
        let mut p = POINT { x: (l.0 & 0xffff) as i16 as i32, y: ((l.0 >> 16) & 0xffff) as i16 as i32 };
        if screen {
            unsafe {
                let _ = ScreenToClient(hwnd, &mut p);
            }
        }
        let k = unsafe { GetDpiForWindow(hwnd) }.max(96) as f32 / 96.0;
        (p.x as f32 / k, p.y as f32 / k)
    };
    match msg {
        WM_ACTIVATE if (wp.0 & 0xffff) as u32 == WA_INACTIVE => {
            // Another window took the keyboard: it closes (unless it's closing already).
            win.with(|st| {
                if st.searching() && st.panel.open {
                    st.core.panel_close();
                }
            });
        }
        WM_MOUSEMOVE => {
            let (x, y) = at(l, false);
            let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
            unsafe {
                let _ = TrackMouseEvent(&mut t);
            }
            win.with(|st| {
                st.in_search(|st| {
                    st.mouse_move(x, y);
                    if wp.0 & 1 != 0 {
                        st.drag(x, y);
                    }
                })
            });
            return LRESULT(0);
        }
        WM_MOUSELEAVE => {
            win.with(|st| st.hover = Hit::None);
        }
        WM_LBUTTONDOWN => {
            let (x, y) = at(l, false);
            win.with(|st| st.in_search(|st| st.press(x, y)));
            return LRESULT(0);
        }
        WM_LBUTTONUP => {
            let (x, y) = at(l, false);
            win.with(|st| st.in_search(|st| st.release(x, y, false)));
            return LRESULT(0);
        }
        WM_LBUTTONDBLCLK => {
            let (x, y) = at(l, false);
            win.with(|st| st.in_search(|st| st.double_click(x, y)));
            return LRESULT(0);
        }
        WM_MOUSEWHEEL => {
            let (x, y) = at(l, true);
            let d = (wp.0 >> 16) as i16 as f32 / 120.0;
            win.with(|st| {
                st.pointer = (x, y);
                st.wheel(d, 0.0)
            });
            return LRESULT(0);
        }
        WM_SETCURSOR => return LRESULT(1),
        WM_KEYDOWN | WM_SYSKEYDOWN => {
            if wp.0 as u16 == VK_F4.0 && msg == WM_SYSKEYDOWN {
                win.with(|st| st.core.panel_close());
                return LRESULT(0);
            }
            win.with(|st| st.in_search(|st| st.key_down(wp.0 as u16, false)));
            return LRESULT(0);
        }
        WM_CHAR => {
            win.with(|st| st.in_search(|st| st.wm_char(wp.0 as u16)));
            return LRESULT(0);
        }
        WM_SYSCHAR => return LRESULT(0),
        WM_ERASEBKGND => return LRESULT(1),
        _ => {}
    }
    unsafe { DefWindowProcW(hwnd, msg, wp, l) }
}

