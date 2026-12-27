//! A page's developer tools beside it: a drawer that slides out from behind the page's right edge
//! (the Mac's `TsubasaDevPane`). The host makes the tools' window and hands it over ("devtools":
//! `{"window": n}`, 0 when they close); the core keeps room for the drawer in the strip; the
//! header over it is drawn here.
//!
//! An extension's side panel (`chrome.sidePanel`; the Mac's `TsubasaSidePane`) is the same drawer,
//! after the tools when a page has both ("side": `{"window": n, "extension": id, "name": n}`).

use std::collections::HashMap;
use std::rc::Rc;

use serde_json::Value;
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::Input::KeyboardAndMouse::SetFocus;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::core::*;
use crate::gfx::{Align, C, Font, R};
use crate::ui;
use crate::win::{Drag, Hit, State, adopt_page};

/// The header: </> site, errors, what's changed about the page, the buttons.
const HEADER: f32 = 34.0;
/// Developer tools' orange: here, on the grip, on the page's tile in the dock.
pub const COLOUR: C = C(1.0, 0.62, 0.2, 1.0);

/// Whose drawer.
#[derive(Clone, Copy, PartialEq, Debug, Hash)]
pub enum Kind {
    Tools,
    Side,
}

pub struct Drawer {
    /// The clip the tools' window sits in (a child of Tsubasa's window), and that window.
    column: HWND,
    page: HWND,
    placed: Option<(i32, i32, i32, i32)>,
    page_at: (i32, i32, i32, i32),
    shown: bool,
    /// Its width once out; while it closes, what it was.
    full: f32,
    /// How far out it is this frame, and how far past its page's edge it starts.
    room: f32,
    from: f32,
    /// A side panel's extension, and its name.
    extension: String,
    name: String,
}

/// What each drawer gets of the room open beside a page: (tools, side panel). One spring opens it
/// for both: what's out already keeps its place, the other gets the rest. `to`: where each is going;
/// `at`: where it was (None: the page hasn't one).
fn split(room: f32, to: (f32, f32), at: (Option<f32>, Option<f32>)) -> (f32, f32) {
    match at {
        (_, None) => (room, 0.0),
        (None, Some(_)) => (0.0, room),
        (Some(tools), Some(side)) => {
            if to.0 <= 0.0 || (to.1 > 0.0 && side > to.1 - 1.0 && tools < to.0 - 1.0) {
                let s = room.min(to.1);
                (room - s, s)
            } else {
                let t = room.min(to.0);
                (t, room - t)
            }
        }
    }
}

impl Drawer {
    fn open(&self) -> bool { !self.page.is_invalid() }

    fn let_go(&mut self) {
        let page = std::mem::take(&mut self.page);
        self.page_at = (0, 0, 0, 0);
        unsafe {
            if !page.is_invalid() && IsWindow(Some(page)).as_bool() {
                let _ = ShowWindow(page, SW_HIDE);
                let _ = SetParent(page, None);
            }
        }
    }
}

impl State {
    /// The tools' window for a page (0: they closed).
    pub fn devtools_said(&mut self, tab: u64, v: &Value) { self.drawer_said(Kind::Tools, tab, v) }

    /// An extension's side panel beside a page (window 0: it closed).
    pub fn side_said(&mut self, tab: u64, v: &Value) {
        self.drawer_said(Kind::Side, tab, v);
        if let Some(d) = self.sides.get_mut(&tab).filter(|d| d.open()) {
            d.extension = v["extension"].as_str().unwrap_or("").into();
            d.name = v["name"].as_str().unwrap_or("").into();
            // From Peek or the mini window, the page goes into the strip, where the drawer has room.
            if self.pages.iter().any(|p| p.id == tab && (p.has(PAGE_PEEK) || p.has(PAGE_MINI))) {
                self.core.tab_float(tab, 0);
            }
        }
    }

    fn of(&self, kind: Kind) -> &HashMap<u64, Drawer> {
        match kind {
            Kind::Tools => &self.devtools,
            Kind::Side => &self.sides,
        }
    }

    fn of_mut(&mut self, kind: Kind) -> &mut HashMap<u64, Drawer> {
        match kind {
            Kind::Tools => &mut self.devtools,
            Kind::Side => &mut self.sides,
        }
    }

    /// Room for a drawer in the strip: 0 none, -1 the default width.
    fn drawer_width(&self, kind: Kind, tab: u64, w: f32) {
        match kind {
            Kind::Tools => self.core.tab_devtools(tab, w),
            Kind::Side => self.core.tab_side(tab, w),
        }
    }

    fn drawer_said(&mut self, kind: Kind, tab: u64, v: &Value) {
        let page = HWND(v["window"].as_f64().map(|w| w as i64).unwrap_or(0) as isize as *mut _);
        if page.is_invalid() {
            // The drawer slides back before it goes (`place_devtools`).
            if let Some(d) = self.of_mut(kind).get_mut(&tab) {
                d.let_go();
            }
            self.drawer_width(kind, tab, 0.0);
            return;
        }
        if !self.pages.iter().any(|p| p.id == tab) && !self.tabs.contains_key(&tab) {
            return;
        }
        if !self.of(kind).contains_key(&tab) {
            let column = self.new_column();
            let d = Drawer {
                column,
                page: HWND::default(),
                placed: None,
                page_at: (0, 0, 0, 0),
                shown: false,
                full: 0.0,
                room: 0.0,
                from: 0.0,
                extension: String::new(),
                name: String::new(),
            };
            self.of_mut(kind).insert(tab, d);
        }
        let Some(d) = self.of_mut(kind).get_mut(&tab) else { return };
        if d.page == page {
            return;
        }
        let had = d.open();
        d.let_go();
        d.page = page;
        d.shown = false;
        adopt_page(page, d.column);
        if !had {
            let w = if kind == Kind::Tools { self.dev_width } else { self.side_width };
            self.drawer_width(kind, tab, w);
        }
    }

    pub fn devtools_open(&self, tab: u64) -> bool { self.drawer_open(Kind::Tools, tab) }

    pub fn drawer_open(&self, kind: Kind, tab: u64) -> bool { self.of(kind).get(&tab).is_some_and(Drawer::open) }

    /// The page is gone: its drawers with it.
    pub fn forget_devtools(&mut self, tab: u64) {
        self.forget_drawer(Kind::Tools, tab);
        self.forget_drawer(Kind::Side, tab);
    }

    fn forget_drawer(&mut self, kind: Kind, tab: u64) {
        if let Some(mut d) = self.of_mut(kind).remove(&tab) {
            d.let_go();
            unsafe {
                let _ = DestroyWindow(d.column);
            }
        }
    }

    /// The part of a page's drawer that's out, if any of it is on screen.
    pub fn drawer(&self, kind: Kind, p: &Page) -> Option<R> {
        let o = self.of(kind).get(&p.id)?;
        if self.fullscreen.is_some() || o.room < 0.5 || p.has(PAGE_FOLDED) || p.has(PAGE_PEEK) || p.has(PAGE_MINI) {
            return None;
        }
        let r = R::from(p.rect);
        // A bit shorter than the page.
        let inset = (r.h * 0.012).max(6.0).round();
        let d = R::new(r.right() + o.from, r.y + inset, o.room, r.h - 2.0 * inset);
        (r.w > 1.0 && d.h > HEADER && d.right() > 0.0 && d.x < self.w).then(|| self.snap(d))
    }

    /// The drawers' windows where the drawers are.
    pub fn place_devtools(&mut self) {
        if self.devtools.is_empty() && self.sides.is_empty() {
            return;
        }
        for p in self.pages.clone() {
            let at = (self.devtools.get(&p.id).map(|d| d.room), self.sides.get(&p.id).map(|d| d.room));
            if at == (None, None) {
                continue;
            }
            let (tools, side) = split(p.dev, (p.dev_w - p.side_w, p.side_w), at);
            if let Some(d) = self.devtools.get_mut(&p.id) {
                d.room = tools;
            }
            if let Some(d) = self.sides.get_mut(&p.id) {
                (d.room, d.from) = (side, tools);
            }
        }
        self.place_drawers(Kind::Tools);
        self.place_drawers(Kind::Side);
    }

    fn place_drawers(&mut self, kind: Kind) {
        let ids: Vec<u64> = self.of(kind).keys().copied().collect();
        let mut said: Vec<(u64, bool)> = vec![];
        for id in ids {
            let p = self.pages.iter().find(|p| p.id == id).cloned();
            let r = p.as_ref().and_then(|p| self.drawer(kind, p));
            let to = p.as_ref().map(|p| if kind == Kind::Tools { p.dev_w - p.side_w } else { p.side_w });
            // Closed and slid all the way back: gone.
            let out = self.of(kind).get(&id).map_or(0.0, |d| d.room);
            if !self.drawer_open(kind, id) && to.is_none_or(|to| out < 0.5 && to <= 0.0) {
                self.forget_drawer(kind, id);
                continue;
            }
            let s = self.scale;
            let Some(d) = self.of_mut(kind).get_mut(&id) else { continue };
            if let Some(w) = to.filter(|w| *w > 0.0) {
                d.full = w;
            }
            let Some(r) = r.filter(|_| d.open()) else {
                if d.shown {
                    d.shown = false;
                    said.push((id, false));
                    unsafe {
                        let _ = ShowWindow(d.column, SW_HIDE);
                    }
                }
                continue;
            };
            let px = |v: f32| (v * s).round() as i32;
            let (x, y) = (px(r.x), px(r.y + HEADER));
            let (w, h) = ((px(r.right()) - x).max(1), (px(r.bottom()) - y).max(1));
            // The tools keep their full width: they slide out rather than grow.
            let full = px(d.full).max(w);
            unsafe {
                if d.placed != Some((x, y, w, h)) || !d.shown {
                    if !d.shown {
                        said.push((id, true));
                    }
                    d.placed = Some((x, y, w, h));
                    d.shown = true;
                    let _ = SetWindowPos(d.column, None, x, y, w, h, SWP_NOACTIVATE | SWP_NOZORDER | SWP_SHOWWINDOW | SWP_NOCOPYBITS);
                }
                if d.page_at != (w - full, 0, full, h) {
                    d.page_at = (w - full, 0, full, h);
                    let _ = SetWindowPos(d.page, None, w - full, 0, full, h, SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOCOPYBITS);
                }
            }
        }
        // Chromium draws the tools only while it knows they're seen, as it does pages.
        for (id, on) in said {
            let what = if kind == Kind::Tools { "developer" } else { "side" };
            self.ask_host(what, id, serde_json::json!({"action": if on { 6 } else { 7 }}));
        }
    }

    pub fn drag_drawer(&mut self, kind: Kind, id: u64, w: f32) {
        match kind {
            Kind::Tools => {
                self.core.tab_devtools_drag(id, w);
                self.dev_width = w.clamp(300.0, 900.0);
            }
            Kind::Side => {
                self.core.tab_side_drag(id, w);
                self.side_width = w.clamp(300.0, 900.0);
            }
        }
    }

    /// The width it opens at unless dragged: a double click on its edge.
    pub fn fit_drawer(&mut self, kind: Kind, id: u64) {
        match kind {
            Kind::Tools => self.dev_width = -1.0,
            Kind::Side => self.side_width = -1.0,
        }
        self.drawer_width(kind, id, -1.0);
    }

    pub fn devtools_focus(&self, id: u64) {
        if let Some(d) = self.devtools.get(&id).filter(|d| d.open()) {
            unsafe {
                let _ = SetFocus(Some(d.page));
            }
        }
    }

    /// For the self test: where a drawer's windows are.
    pub fn devtools_state(&self, id: u64) -> Value { self.drawer_state(Kind::Tools, id) }

    pub fn drawer_state(&self, kind: Kind, id: u64) -> Value {
        self.of(kind).get(&id).map_or(Value::Null, |d| serde_json::json!({"open": d.open(), "placed": d.placed, "page": d.page_at, "shown": d.shown, "full": d.full, "from": d.from, "name": d.name}))
    }
}

/// The drawers' cards and headers, over the wallpaper beside their pages.
pub fn drawers(st: &mut State) {
    // The side panels first: the tools' far corners are over them.
    draw_drawers(st, Kind::Side);
    draw_drawers(st, Kind::Tools);
}

fn draw_drawers(st: &mut State, kind: Kind) {
    if st.of(kind).is_empty() {
        return;
    }
    let rad = (st.look.radius * 0.85).max(6.0);
    for p in st.pages.clone() {
        let Some(r) = st.drawer(kind, &p) else { continue };
        let open = st.drawer_open(kind, p.id);
        let card = C(0.110, 0.114, 0.133, 1.0);
        // Where the tools' own window is, only the header is ours.
        st.g.fill(if open { R::new(r.x, r.y, r.w, HEADER) } else { r }, card);
        let full = st.of(kind).get(&p.id).map_or(r.w, |d| d.full).max(r.w);
        // Laid out at its full width, sliding out with the tools.
        let h = R::new(r.right() - full, r.y, full, HEADER);
        st.g.clip(r);
        st.g.fill(h, C::white(0.045));
        st.g.fill(R::new(h.x, h.bottom() - 0.5, h.w, 0.5), C::white(0.09));
        if open {
            match kind {
                Kind::Tools => header(st, &p, h, r),
                Kind::Side => side_header(st, &p, h, r),
            }
        }
        // Rounded on the far side only: the near side is against the page.
        st.g.unclip();
        st.g.clip(R::new(r.right() - rad, r.y, rad, r.h));
        crate::draw::corners(st, &p, R::new(r.x - 2.0 * rad, r.y, r.w + 2.0 * rad, r.h), rad);
        st.g.stroke_round(R::new(r.x - 40.0, r.y, r.w + 40.0, r.h).inset(0.25, 0.25), rad, C::white(0.14), 0.5);
        st.g.unclip();
        // Its far edge drags once it's all the way out.
        if open && r.w > full - 2.0 && !st.modal {
            let gap = st.look.gap.max(6.0);
            st.hits.push((R::new(r.right(), r.y + 44.0, gap, (r.h - 88.0).max(10.0)), Hit::DrawerEdge(kind, p.id)));
            if st.hover == Hit::DrawerEdge(kind, p.id) || matches!(st.drag, Some(Drag::DrawerEdge(k, id, _)) if (k, id) == (kind, p.id)) {
                st.g.round(R::new(r.right() + gap / 2.0 - 2.0, r.cy() - 30.0, 4.0, 60.0), 2.0, C::white(0.85));
            }
        }
    }
}

/// An extension's icon and name, and the ✕.
fn side_header(st: &mut State, p: &Page, h: R, shown: R) {
    let id = p.id;
    let Some((extension, name)) = st.sides.get(&id).map(|d| (d.extension.clone(), d.name.clone())) else { return };
    let b = 24.0;
    let close = R::new(h.right() - 6.0 - b, h.y + (h.h - b) / 2.0, b, b);
    if close.x >= shown.x {
        let hit = ui::act_rc(st, close, &format!("side/{id}/close"), Rc::new(move |st: &mut State| st.ask_host("side", id, serde_json::json!({"action": 0}))));
        ui::tip(st, hit, "Close side panel");
        crate::draw::wash(st, close, 7.0, hit, 0.10);
        st.g.icon('\u{E711}', close, 11.5, C::white(0.72));
    }
    let icon = R::new(h.x + 12.0, h.y + (h.h - 16.0) / 2.0, 16.0, 16.0);
    crate::cards::extension_icon(st, &serde_json::json!({"id": extension, "name": name}), icon);
    let x = icon.right() + 8.0;
    st.g.text(&name, R::new(x, h.y, (close.x - 6.0 - x).max(0.0), h.h), Font::Semi, 12.0, C::white(0.92), Align::Left);
}

fn header(st: &mut State, p: &Page, h: R, shown: R) {
    let id = p.id;
    let v = st.ex.developer.get(&id).cloned().unwrap_or_default();
    let b = 24.0;
    let mut right = h.right() - 6.0;
    let buttons: [(&str, char, &str); 4] = [
        ("close", '\u{E711}', "Close Developer Tools (F12)"),
        ("menu", '\u{E712}', "Developer: cache, network, appearance, widths\u{2026}"),
        ("inspect", '\u{E8B0}', "Inspect an element (Ctrl+Shift+C)"),
        ("console", '\u{E756}', "Console (Ctrl+Shift+J)"),
    ];
    for (i, (name, icon, tip)) in buttons.into_iter().enumerate() {
        right -= b;
        let r = R::new(right, h.y + (h.h - b) / 2.0, b, b);
        if r.x < shown.x {
            break;
        }
        let act: ui::Act = match i {
            0 => Rc::new(move |st: &mut State| st.developer(id, 3)),
            1 => Rc::new(move |st: &mut State| {
                if let Some(p) = st.pages.iter().find(|p| p.id == id).cloned() {
                    let items = st.developer_menu(&p);
                    st.popup_under(items, r);
                }
            }),
            2 => Rc::new(move |st: &mut State| st.developer(id, 2)),
            _ => Rc::new(move |st: &mut State| st.developer(id, 1)),
        };
        let hit = ui::act_rc(st, r, &format!("devtools/{id}/{name}"), act);
        ui::tip(st, hit, tip);
        crate::draw::wash(st, r, 7.0, hit, 0.10);
        st.g.icon(icon, r, 11.5, C::white(0.72));
    }
    right -= 6.0;
    let mut pills: Vec<(String, C, C)> = vec![];
    let errors = v["errors"].as_u64().unwrap_or(0);
    if errors > 0 {
        pills.push((if errors > 99 { "99+".into() } else { errors.to_string() }, C(1.0, 0.27, 0.23, 0.40), C(1.0, 0.80, 0.77, 1.0)));
    }
    for t in changes(&v) {
        pills.push((t.into(), C::white(0.10), C::white(0.85)));
    }
    let widths: Vec<f32> = pills.iter().map(|(t, ..)| (st.g.text_w(t, Font::Semi, 10.5) + 12.0).max(17.0)).collect();
    let mut x = h.x + 12.0;
    st.g.icon('\u{E943}', R::new(x, h.y, 15.0, h.h), 12.0, COLOUR);
    x += 22.0;
    let site = if p.domain.is_empty() { "New page" } else { &p.domain };
    let room = right - x - widths.iter().map(|w| w + 5.0).sum::<f32>() - 4.0;
    let w = (st.g.text_w(site, Font::Semi, 12.0) + 2.0).min(room).max(0.0);
    st.g.text(site, R::new(x, h.y, w, h.h), Font::Semi, 12.0, C::white(0.92), Align::Left);
    x += w + 8.0;
    for ((text, fill, ink), w) in pills.into_iter().zip(widths) {
        if x + w > right {
            break;
        }
        let r = R::new(x, h.y + (h.h - 17.0) / 2.0, w, 17.0);
        st.g.round(r, 8.5, fill);
        if fill.0 > fill.2 {
            st.g.stroke_round(r.inset(0.25, 0.25), 8.25, C(1.0, 0.45, 0.40, 0.65), 0.5);
        }
        st.g.text(&text, r, Font::Semi, 10.5, ink, Align::Center);
        x += w + 5.0;
    }
}

/// What the developer menu has changed about a page, in a few words each.
fn changes(v: &Value) -> Vec<&'static str> {
    let mut out = vec![];
    match v["network"].as_u64().unwrap_or(0) {
        1 => out.push("Fast 4G"),
        2 => out.push("Slow 4G"),
        3 => out.push("3G"),
        4 => out.push("Offline"),
        _ => {}
    }
    match v["scheme"].as_u64().unwrap_or(0) {
        1 => out.push("Light"),
        2 => out.push("Dark"),
        _ => {}
    }
    if v["reduceMotion"].as_bool().unwrap_or(false) {
        out.push("Reduced motion");
    }
    if v["cacheOff"].as_bool().unwrap_or(false) {
        out.push("No cache");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn two_drawers_share_the_room() {
        // One alone has it all.
        assert_eq!(split(200.0, (400.0, 0.0), (Some(0.0), None)), (200.0, 0.0));
        assert_eq!(split(200.0, (0.0, 320.0), (None, Some(0.0))), (0.0, 200.0));
        // A panel opening beside open tools: they stay, it gets the rest.
        assert_eq!(split(500.0, (400.0, 320.0), (Some(400.0), Some(0.0))), (400.0, 100.0));
        // Tools opening before an open panel: it stays out, moving along.
        assert_eq!(split(420.0, (400.0, 320.0), (Some(0.0), Some(320.0))), (100.0, 320.0));
        // The tools closing: the panel keeps its width.
        assert_eq!(split(420.0, (0.0, 320.0), (Some(400.0), Some(320.0))), (100.0, 320.0));
    }

    #[test]
    fn changes_in_words() {
        assert!(changes(&Value::Null).is_empty());
        assert_eq!(changes(&serde_json::json!({"network": 4, "scheme": 2, "reduceMotion": true, "cacheOff": true})), ["Offline", "Dark", "Reduced motion", "No cache"]);
    }
}
