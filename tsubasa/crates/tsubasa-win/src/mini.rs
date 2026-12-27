//! The mini window (tsubasa_overlays.mm): one page in a small window of its own that floats over
//! every app, with a header (its icon, title and site, copy link, Open in the space shown, close).
//! It keeps its place and size, has the page shortcuts for its own page (tsubasa_window.mm's
//! handleMiniKey) and finds in it.

use std::time::Instant;

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::{DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND, DwmExtendFrameIntoClientArea, DwmSetWindowAttribute};
use windows::Win32::Graphics::Gdi::{ClientToScreen, GetMonitorInfoW, MONITOR_DEFAULTTONEAREST, MONITOR_DEFAULTTONULL, MONITORINFO, MonitorFromRect, ScreenToClient};
use windows::Win32::UI::Controls::MARGINS;
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

use crate::core::{PAGE_CLOSING, PAGE_MINI};
use crate::draw::{I_CLOSE, fav_tile, find_bar, is_light};
use crate::gfx::{Align, C, Font, R};
use crate::search::{Pane, Which, pane_mouse};
use crate::ui::{self, Item};
use crate::win::{Find, Focus, Hit, Out, State, Win};

const HEADER: f32 = 44.0;
const INSET: f32 = 6.0;
const RADIUS: f32 = 11.0;

pub struct Mini {
    pub pane: Pane,
    /// The page in it (0: none, hidden).
    pub tab: u64,
    /// The link was copied: a tick for a moment.
    copied: Option<Instant>,
}

impl Mini {
    /// Where the page goes, in the window (DIPs).
    fn body(&self) -> R { body(self.pane.w, self.pane.h) }
}

fn body(w: f32, h: f32) -> R { R::new(INSET, HEADER, (w - 2.0 * INSET).max(1.0), (h - HEADER - INSET).max(1.0)) }

impl State {
    /// The page in the mini window, 0 when there's none.
    pub fn mini_tab(&self) -> u64 { self.mini.as_ref().map_or(0, |m| m.tab) }

    /// The mini window while it's out.
    pub fn mini_hwnd(&self) -> Option<HWND> { self.mini.as_ref().filter(|m| m.tab != 0).map(|m| m.pane.hwnd) }

    /// Whether the mini window has the keyboard.
    pub fn mini_front(&self) -> bool { self.mini_hwnd().is_some_and(|m| unsafe { GetForegroundWindow() } == m) }

    /// The window a field being typed in is in: the panel's own, the mini window's find bar, or the
    /// browser's.
    pub fn key_window(&self) -> HWND {
        if let Some(s) = self.search.as_ref().filter(|s| s.shown) {
            return s.pane.hwnd;
        }
        match (&self.find, self.mini_hwnd()) {
            (Some(f), Some(m)) if self.focus == Focus::Find && f.tab == self.mini_tab() => m,
            _ => self.hwnd,
        }
    }

    /// A field of Tsubasa's was clicked: from a page, the keyboard comes to the window it's in.
    pub fn take_keyboard(&self) {
        unsafe {
            let _ = SetFocus(Some(self.key_window()));
        }
    }

    /// The core's mini page goes into the window, or back out of it (each frame, before the pages
    /// are placed).
    pub fn mini_sync(&mut self) {
        let full = self.fullscreen.as_ref().map(|f| f.0);
        let want = self.pages.iter().find(|p| p.has(PAGE_MINI) && !p.has(PAGE_CLOSING) && Some(p.id) != full).map_or(0, |p| p.id);
        let now = self.mini_tab();
        if want == now || want != 0 && !self.tabs.contains_key(&want) {
            return;
        }
        if now != 0 {
            if self.find.as_ref().is_some_and(|f| f.tab == now) {
                self.find = None;
                self.out.push_back(Out::StopFind(now));
                if self.focus == Focus::Find {
                    self.focus = Focus::Page;
                }
            }
            self.return_column(now);
        }
        if want == 0 {
            if let Some(m) = self.mini.as_mut() {
                m.tab = 0;
                unsafe {
                    let _ = ShowWindow(m.pane.hwnd, SW_HIDE);
                }
            }
            return;
        }
        if self.mini.is_none() {
            let Some(pane) = Pane::new(self, w!("TsubasaMini"), w!("Tsubasa mini window"), WS_THICKFRAME | WS_CLIPCHILDREN, WINDOW_EX_STYLE(0), Some(mini_proc)) else { return };
            unsafe {
                let round = DWMWCP_ROUND;
                let _ = DwmSetWindowAttribute(pane.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &round as *const _ as _, 4);
                let _ = DwmExtendFrameIntoClientArea(pane.hwnd, &MARGINS { cxLeftWidth: 0, cxRightWidth: 0, cyTopHeight: 1, cyBottomHeight: 0 });
            }
            self.mini = Some(Mini { pane, tab: 0, copied: None });
        }
        let at = (now == 0).then(|| self.mini_place());
        let column = self.tabs[&want].column;
        let Some(m) = self.mini.as_mut() else { return };
        m.tab = want;
        m.copied = None;
        let hwnd = m.pane.hwnd;
        if let Some(t) = self.tabs.get_mut(&want) {
            t.unplace();
        }
        unsafe {
            let _ = SetParent(column, Some(hwnd));
            if let Some(r) = at {
                let _ = SetWindowPos(hwnd, Some(HWND_TOPMOST), r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_FRAMECHANGED | SWP_NOACTIVATE);
            }
        }
        self.mini_sized();
        unsafe {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            // Refused by Windows while another app has the keyboard, unless Tsubasa was just asked
            // for something: it floats over that app either way.
            let _ = SetForegroundWindow(hwnd);
        }
        self.out.push_back(Out::Activate(want, true));
    }

    /// A page's column back in the browser's window.
    fn return_column(&mut self, tab: u64) {
        let main = self.hwnd;
        if let Some(t) = self.tabs.get_mut(&tab) {
            t.unplace();
            unsafe {
                let _ = ShowWindow(t.column, SW_HIDE);
                let _ = SetParent(t.column, Some(main));
                let _ = SetWindowPos(t.column, Some(HWND_BOTTOM), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
        }
    }

    /// Where the window goes: where it was left, else the browser window's top right (screen pixels).
    fn mini_place(&self) -> RECT {
        let v = |k: &str| self.prefs.int(k, i64::MIN);
        let (x, y, w, h) = (v("mini.x"), v("mini.y"), v("mini.w"), v("mini.h"));
        if w > 0 && h > 0 && x != i64::MIN && y != i64::MIN {
            let r = RECT { left: x as i32, top: y as i32, right: (x + w) as i32, bottom: (y + h) as i32 };
            // (A screen that's gone since: not there.)
            let head = RECT { bottom: r.top + 40, ..r };
            if !unsafe { MonitorFromRect(&head, MONITOR_DEFAULTTONULL) }.is_invalid() {
                return r;
            }
        }
        let mut b = RECT::default();
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        unsafe {
            let mut wp = WINDOWPLACEMENT { length: std::mem::size_of::<WINDOWPLACEMENT>() as u32, ..Default::default() };
            let _ = GetWindowRect(self.hwnd, &mut b);
            // Minimized, the window is nowhere: where it will be.
            if IsIconic(self.hwnd).as_bool() && GetWindowPlacement(self.hwnd, &mut wp).is_ok() {
                b = wp.rcNormalPosition;
            }
            let _ = GetMonitorInfoW(MonitorFromRect(&b, MONITOR_DEFAULTTONEAREST), &mut mi);
        }
        let s = mi.rcWork;
        let (w, h) = (self.px(420.0).min(s.right - s.left), self.px(600.0).min(s.bottom - s.top));
        let left = (b.right.min(s.right) - self.px(30.0) - w).clamp(s.left, s.right - w);
        let top = (b.top.max(s.top) + self.px(46.0)).clamp(s.top, s.bottom - h);
        RECT { left, top, right: left + w, bottom: top + h }
    }

    /// The window's size as it is now.
    fn mini_sized(&mut self) {
        let Some(m) = self.mini.as_mut() else { return };
        let mut rc = RECT::default();
        unsafe {
            let _ = GetClientRect(m.pane.hwnd, &mut rc);
            m.pane.dpi = GetDpiForWindow(m.pane.hwnd).max(96) as f32;
        }
        let (w, h) = ((rc.right - rc.left).max(1), (rc.bottom - rc.top).max(1));
        let k = m.pane.dpi / 96.0;
        (m.pane.w, m.pane.h) = (w as f32 / k, h as f32 / k);
        m.pane.layer.resize(w as u32, h as u32);
    }

    /// The page's place in the window (device pixels), for `place`.
    pub fn mini_body(&self) -> Option<(u64, (i32, i32, i32, i32))> {
        let m = self.mini.as_ref().filter(|m| m.tab != 0)?;
        let b = m.body();
        let (x, y) = (m.pane.px(b.x), m.pane.px(b.y));
        Some((m.tab, (x, y, (m.pane.px(b.right()) - x).max(1), (m.pane.px(b.bottom()) - y).max(1))))
    }

    fn mini_left(&mut self) {
        let Some(hwnd) = self.mini_hwnd() else { return };
        let mut r = RECT::default();
        if unsafe { GetWindowRect(hwnd, &mut r) }.is_ok() {
            for (k, v) in [("mini.x", r.left), ("mini.y", r.top), ("mini.w", r.right - r.left), ("mini.h", r.bottom - r.top)] {
                self.prefs.set(k, v);
            }
        }
    }

    /// The browser's window is closing: these go with it.
    pub fn hide_panes(&mut self) {
        for h in [self.search.as_ref().map(|s| s.pane.hwnd), self.mini.as_ref().map(|m| m.pane.hwnd)].into_iter().flatten() {
            unsafe {
                let _ = ShowWindow(h, SW_HIDE);
            }
        }
    }

    // --- Its look ---

    pub fn draw_mini(&mut self) {
        if self.mini_tab() != 0 {
            self.draw_pane(Which::Mini, draw);
        }
    }

    // --- Its keys ---

    /// A key in the mini window: its page's own shortcuts act on it, the strip's page shortcuts do
    /// nothing, the browser's own bring the browser forward. True when Tsubasa took it.
    pub fn mini_key(&mut self, vk: u16, ctrl: bool, shift: bool, alt: bool) -> bool {
        let tab = self.mini_tab();
        let v = VIRTUAL_KEY(vk);
        if self.focus == Focus::Find && self.find.as_ref().is_some_and(|f| f.tab == tab) {
            return self.key_with(vk, ctrl, shift, alt, false);
        }
        if !ctrl && !alt {
            return false; // the page's
        }
        match (v, ctrl, shift, alt) {
            (VK_L, true, false, false) => {
                self.mini_panel();
                self.core.panel_open_on(tab);
            }
            (VK_T, true, false, false) => {
                self.mini_panel();
                self.core.panel_open_anywhere(self.prefs.on("anywhere.browser", false));
            }
            (VK_C, true, true, false) => self.mini_copy(),
            (VK_OEM_4, true, false, false) => self.core.page(tab, 0),
            (VK_OEM_6, true, false, false) => self.core.page(tab, 1),
            (VK_R, true, false, false) => self.core.page(tab, 2),
            (VK_W, true, false, false) => self.core.page(tab, 3),
            (VK_F, true, false, false) => self.mini_find(0),
            (VK_G, true, _, false) => self.mini_find(if shift { -1 } else { 1 }),
            // The strip's page: sleep, width, pin, folder, move.
            (VK_S | VK_OEM_PLUS | VK_OEM_MINUS | VK_P | VK_G | VK_LEFT | VK_RIGHT, true, _, true) => {}
            (VK_UP | VK_DOWN, true, true, true) => {}
            _ => {
                if !self.key_with(vk, ctrl, shift, alt, true) {
                    return false; // Chromium's, or the page's
                }
                // Another mini window (Ctrl+Alt+N) comes here; the rest is the browser's to show.
                if (v, ctrl, shift, alt) != (VK_N, true, false, true) {
                    unsafe {
                        if IsIconic(self.hwnd).as_bool() {
                            let _ = ShowWindow(self.hwnd, SW_RESTORE);
                        }
                        let _ = SetForegroundWindow(self.hwnd);
                    }
                }
            }
        }
        true
    }

    /// The command panel over the mini window, on its screen.
    fn mini_panel(&mut self) {
        let Some(m) = self.mini_hwnd() else { return };
        let mut r = RECT::default();
        unsafe {
            let _ = GetWindowRect(m, &mut r);
        }
        self.search_at(POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 }, m);
    }

    fn mini_copy(&mut self) {
        let tab = self.mini_tab();
        let Some(url) = self.pages.iter().find(|p| p.id == tab).map(|p| p.url.clone()).filter(|u| !u.is_empty()) else { return };
        let clean = self.core.clean_link(Some(&url));
        if crate::sys::set_clipboard_text(self.hwnd, &clean) {
            if let Some(m) = self.mini.as_mut() {
                m.copied = Some(Instant::now());
            }
        }
    }

    /// Find in its page: the header's find bar, or the next (1) or previous (-1) match.
    fn mini_find(&mut self, step: i32) {
        let tab = self.mini_tab();
        if step != 0 {
            if let Some(f) = self.find.as_ref().filter(|f| f.tab == tab && !f.field.chars.is_empty()) {
                self.out.push_back(Out::Find(tab, f.field.text(), step > 0, true));
                return;
            }
        }
        if let Some(f) = self.find.take_if(|f| f.tab != tab) {
            self.out.push_back(Out::StopFind(f.tab));
        }
        let mut field = self.find.take().map(|f| f.field).unwrap_or_default();
        field.select_all();
        self.find = Some(Find { tab, field, ordinal: 0, count: 0 });
        self.focus = Focus::Find;
        if let Some(m) = self.mini_hwnd() {
            unsafe {
                let _ = SetFocus(Some(m));
            }
        }
    }

    fn mini_open(&mut self, space: u32) {
        let tab = self.mini_tab();
        self.core.unfloat_into(tab, space);
        unsafe {
            if IsIconic(self.hwnd).as_bool() {
                let _ = ShowWindow(self.hwnd, SW_RESTORE);
            }
            let _ = SetForegroundWindow(self.hwnd);
        }
    }

    /// For the self test: what the mini window is and holds.
    pub fn mini_state(&self) -> serde_json::Value {
        let Some(m) = &self.mini else { return serde_json::Value::Null };
        let mut r = RECT::default();
        let column = self.tabs.get(&m.tab).map(|t| t.column).unwrap_or_default();
        unsafe {
            let _ = GetWindowRect(m.pane.hwnd, &mut r);
            serde_json::json!({"tab": m.tab, "rect": [r.left, r.top, r.right - r.left, r.bottom - r.top], "shown": IsWindowVisible(m.pane.hwnd).as_bool(),
                "holds": !column.is_invalid() && GetParent(column).is_ok_and(|p| p == m.pane.hwnd), "column": IsWindowVisible(column).as_bool(), "body": self.mini_body().map(|b| b.1),
                "find": self.find.as_ref().filter(|f| f.tab == m.tab).map(|f| f.field.text()), "searching": self.searching()})
        }
    }
}

fn draw(st: &mut State) {
    let (w, h) = (st.w, st.h);
    let Some(tab) = st.mini.as_ref().map(|m| m.tab) else { return };
    let Some(p) = st.pages.iter().find(|p| p.id == tab).cloned() else { return };
    let b = body(w, h);
    let cur = st.spaces.iter().position(|s| s.current).unwrap_or(0);
    let space = st.spaces.get(cur).map_or(st.look.accent, |s| s.swatch);
    // The frame, in the space's colour, round the page.
    let tint = |v: f32, c: f32| v * 0.76 + c * 0.24;
    let frame = C(tint(0.12, space.r), tint(0.12, space.g), tint(0.13, space.b), 1.0);
    if let Some(geom) = st.g.hole_geometry(R::new(0.0, 0.0, w, h), b, RADIUS) {
        unsafe { st.g.ctx.FillGeometry(&geom, st.g.brush(frame), None) };
    }
    st.g.stroke_round(b.inset(-0.25, -0.25), RADIUS, C::black(0.35), 0.5);
    st.hits.push((R::new(0.0, 0.0, w, HEADER), Hit::Caption));

    // Right to left: close, Open in the space (and its menu), copy link.
    let mut x = w - 10.0 - 28.0;
    let circle = |st: &mut State, x: f32, glyph: char, name: &str, tip: &str, f: Box<dyn Fn(&mut State)>| {
        let r = R::new(x, 8.0, 28.0, 28.0);
        let h = ui::act(st, r, name, move |st| f(st));
        ui::tip(st, h, tip);
        if st.hover == h {
            st.g.round(r, 14.0, C::white(0.12));
        }
        st.g.icon(glyph, r, 11.0, C::white(0.8));
    };
    circle(st, x, I_CLOSE, "mini/close", "Close", Box::new(move |st| st.core.page(tab, 3)));

    let finding = st.find.as_ref().is_some_and(|f| f.tab == tab);
    let name = st.spaces.get(cur).map(|s| s.name.clone()).filter(|n| !n.is_empty());
    let label = name.map_or("Open as page".to_string(), |n| format!("Open in {n}"));
    let room = if finding { 74.0 } else { 150.0 };
    let lw = st.g.text_w(&label, Font::Semi, 12.0).min(room) + 1.0;
    let many = st.spaces.len() > 1;
    let ow = 28.0 + lw + if many { 24.0 } else { 10.0 };
    x -= 6.0 + ow;
    let open = R::new(x, 9.0, ow, 26.0);
    let whole = R::new(open.x, open.y, if many { ow - 22.0 } else { ow }, open.h);
    let into = ui::act(st, whole, "mini/open", move |st| st.mini_open(cur as u32));
    ui::tip(st, into, "Open as a page in this space");
    let mut lit = st.hover == into;
    // (White on the Mac on every space: dark on the few it can't be read on.)
    let ink = if is_light(space) { C::black(0.85) } else { C::WHITE };
    let mut other = Hit::None;
    if many {
        let r = R::new(open.right() - 22.0, open.y, 22.0, open.h);
        other = ui::act(st, r, "mini/spaces", move |st| {
            let items: Vec<Item> = st.spaces.iter().enumerate().map(|(i, s)| Item::new(s.name.clone(), move |st: &mut State| st.mini_open(i as u32)).checked(i == cur)).collect();
            let Some(m) = st.mini_hwnd() else { return };
            let mut p = POINT { x: st.px(open.x), y: st.px(open.bottom() + 4.0) };
            unsafe {
                let _ = ClientToScreen(m, &mut p);
            }
            st.popup(items, p.x, p.y);
        });
        ui::tip(st, other, "Open in another space");
        lit |= st.hover == other;
    }
    st.g.round(open, 13.0, C::rgb(space, if lit { 1.0 } else { 0.85 }));
    st.g.icon('\u{E8A7}', R::new(open.x + 10.0, open.y, 14.0, open.h), 10.0, ink);
    st.g.text(&label, R::new(open.x + 28.0, open.y, lw, open.h), Font::Semi, 12.0, ink, Align::Left);
    if other != Hit::None {
        st.g.icon('\u{E70D}', R::new(open.right() - 24.0, open.y, 12.0, open.h), 8.0, C(ink.0, ink.1, ink.2, ink.3 * 0.8));
    }

    if !p.url.is_empty() && !finding {
        x -= 4.0 + 28.0;
        let ticked = st.mini.as_ref().and_then(|m| m.copied).is_some_and(|t| t.elapsed().as_secs_f32() < 1.2);
        circle(st, x, if ticked { '\u{E73E}' } else { '\u{E71B}' }, "mini/copy", "Copy link", Box::new(State::mini_copy));
        if ticked {
            st.drew_moving = true;
        }
    }

    // Left: the find bar while finding, else the icon, and the title over the site.
    if finding {
        let r = R::new(10.0, 8.0, (x - 18.0).max(120.0), 28.0);
        st.g.round(r, 9.0, C::white(0.08));
        find_bar(st, r, 1.0);
    } else {
        let fav = st.fav(tab);
        fav_tile(st, R::new(14.0, 13.0, 18.0, 18.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), 1.0);
        let (tx, tw) = (40.0, (x - 8.0 - 40.0).max(40.0));
        let site = p.domain.strip_prefix("www.").unwrap_or(&p.domain);
        let title = if !p.title.is_empty() { p.title.as_str() } else if !site.is_empty() { site } else { "Loading…" };
        let one = p.url.is_empty() && site.is_empty();
        st.g.text(title, R::new(tx, if one { 13.0 } else { 6.0 }, tw, 17.0), Font::Semi, 12.5, C::white(0.96), Align::Left);
        if !one {
            let mut dx = tx;
            if p.url.starts_with("https://") {
                st.g.icon('\u{E72E}', R::new(tx, 23.0, 10.0, 15.0), 8.0, C::white(0.45));
                dx += 13.0;
            }
            st.g.text(if site.is_empty() { &p.url } else { site }, R::new(dx, 23.0, tw - (dx - tx), 15.0), Font::Ui, 11.0, C::white(0.6), Align::Left);
        }
    }

    // Loading: a line along the page's top.
    if p.loading >= 0.0 {
        st.g.round(R::new(b.x, b.y, b.w * p.loading.clamp(0.04, 1.0), 2.0), 1.0, C::rgb(space, 1.0));
    }
}

unsafe extern "system" fn mini_proc(hwnd: HWND, msg: u32, wp: WPARAM, l: LPARAM) -> LRESULT {
    let plain = || unsafe { DefWindowProcW(hwnd, msg, wp, l) };
    // The whole window is Tsubasa's to draw: no frame of Windows', but its edges and shadow.
    if msg == WM_NCCALCSIZE && wp.0 != 0 {
        return LRESULT(0);
    }
    let Some(win) = crate::win::win_of(hwnd) else { return plain() };
    let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96) as f32 / 96.0;
    match msg {
        WM_NCHITTEST => {
            let mut p = POINT { x: (l.0 & 0xffff) as i16 as i32, y: ((l.0 >> 16) & 0xffff) as i16 as i32 };
            let mut rc = RECT::default();
            unsafe {
                let _ = ScreenToClient(hwnd, &mut p);
                let _ = GetClientRect(hwnd, &mut rc);
            }
            let (x, y) = (p.x as f32 / dpi, p.y as f32 / dpi);
            let (w, h) = (rc.right as f32 / dpi, rc.bottom as f32 / dpi);
            let near = |v: f32, to: f32, d: f32| (v - to).abs() < d;
            let (left, right) = (x < INSET, x > w - INSET);
            let (top, bottom) = (y < 5.0, y > h - INSET);
            let c = 14.0;
            let edge = match (left, right, top, bottom) {
                (true, _, _, _) | (_, _, true, _) if near(x, 0.0, c) && near(y, 0.0, c) => HTTOPLEFT,
                (_, true, _, _) | (_, _, true, _) if near(x, w, c) && near(y, 0.0, c) => HTTOPRIGHT,
                (true, _, _, _) | (_, _, _, true) if near(x, 0.0, c) && near(y, h, c) => HTBOTTOMLEFT,
                (_, true, _, _) | (_, _, _, true) if near(x, w, c) && near(y, h, c) => HTBOTTOMRIGHT,
                (true, ..) => HTLEFT,
                (_, true, ..) => HTRIGHT,
                (_, _, true, _) => HTTOP,
                (_, _, _, true) => HTBOTTOM,
                _ => 0,
            };
            if edge != 0 {
                return LRESULT(edge as isize);
            }
            let h = win.pane_hit(Which::Mini, x, y);
            return LRESULT(if h == Hit::Caption { HTCAPTION } else { HTCLIENT } as isize);
        }
        // (No menu, no zooming: it's a small floating window.)
        WM_NCLBUTTONDBLCLK | WM_NCRBUTTONUP => return LRESULT(0),
        WM_NCMOUSEMOVE => {
            win.with(|st| st.hover = Hit::None);
        }
        WM_NCACTIVATE => return unsafe { DefWindowProcW(hwnd, msg, wp, LPARAM(-1)) },
        WM_SETCURSOR if (l.0 & 0xffff) as u32 != HTCLIENT => return plain(),
        WM_GETMINMAXINFO => {
            let mm = unsafe { &mut *(l.0 as *mut MINMAXINFO) };
            mm.ptMinTrackSize = POINT { x: (320.0 * dpi) as i32, y: (260.0 * dpi) as i32 };
            return LRESULT(0);
        }
        WM_SIZE => {
            win.with(|st| st.mini_sized());
            win.frame_now();
            return LRESULT(0);
        }
        WM_EXITSIZEMOVE => {
            win.with(|st| st.mini_left());
            return LRESULT(0);
        }
        WM_DPICHANGED => {
            let r = unsafe { &*(l.0 as *const RECT) };
            unsafe {
                let _ = SetWindowPos(hwnd, None, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
            }
            win.with(|st| st.mini_sized());
            return LRESULT(0);
        }
        WM_ACTIVATE if (wp.0 & 0xffff) as u32 != WA_INACTIVE => {
            // Its page is the browser's active one while it has the keyboard (Chromium's own keys:
            // zoom, print).
            win.with(|st| {
                let tab = st.mini_tab();
                if tab != 0 && st.focus != Focus::Find {
                    st.out.push_back(Out::Activate(tab, false));
                }
            });
            return LRESULT(0);
        }
        WM_SETFOCUS => {
            // On to the page, unless its find bar is being typed in.
            let page = win.st.try_borrow().ok().and_then(|st| if st.focus == Focus::Find { None } else { st.tabs.get(&st.mini_tab()).map(|t| t.page).filter(|p| !p.is_invalid()) });
            if let Some(page) = page {
                unsafe {
                    let _ = SetFocus(Some(page));
                }
            }
            return LRESULT(0);
        }
        WM_KEYDOWN | WM_SYSKEYDOWN => {
            if wp.0 as u16 == VK_F4.0 && msg == WM_SYSKEYDOWN {
                return plain();
            }
            win.with(|st| st.mini_pressed(wp.0 as u16));
            return LRESULT(0);
        }
        WM_CHAR => {
            win.with(|st| st.wm_char(wp.0 as u16));
            return LRESULT(0);
        }
        WM_SYSCHAR => return LRESULT(0),
        WM_CLOSE => {
            win.with(|st| st.core.page(st.mini_tab(), 3));
            return LRESULT(0);
        }
        WM_ERASEBKGND => return LRESULT(1),
        _ => {}
    }
    if let Some(r) = pane_mouse(win, Which::Mini, hwnd, msg, wp, l) {
        return r;
    }
    plain()
}

impl State {
    /// A key pressed in the mini window or its page.
    pub fn mini_pressed(&mut self, vk: u16) -> bool {
        let down = |v: VIRTUAL_KEY| unsafe { GetKeyState(v.0 as i32) } < 0;
        self.mini_key(vk, down(VK_CONTROL), down(VK_SHIFT), down(VK_MENU))
    }
}

impl Win {
    /// For the self test: a key in the mini window.
    pub fn test_mini_key(&self, vk: u16, ctrl: bool, shift: bool, alt: bool) -> bool { self.with(|st| st.mini_key(vk, ctrl, shift, alt)).unwrap_or(false) }
}
