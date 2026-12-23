//! Moving a page along the strip by its grip (the Mac's `placeMove:`): the strip zooms out around
//! the pointer, the page is in the hand, and the others make a gap where it would go. The pages
//! are windows, so their pictures stand in for them, over the wallpaper, until they've landed.

use std::collections::HashMap;

use windows::Win32::UI::Input::KeyboardAndMouse::{ReleaseCapture, SetCapture};

use crate::core::*;
use crate::draw::fav_tile;
use crate::gfx::{C, R};
use crate::win::{Hit, State};

/// How fast the pages get where they're going.
const SPEED: f32 = 18.0;

#[derive(Clone, Copy, Debug)]
struct Spring {
    at: f32,
    v: f32,
}

impl Spring {
    fn new(at: f32) -> Spring { Spring { at, v: 0.0 } }

    /// Critically damped: gets there without swinging past.
    fn to(&mut self, to: f32, dt: f32) {
        let d = self.at - to;
        let t = (self.v + SPEED * d) * dt;
        let e = (-SPEED * dt).exp();
        self.at = to + (d + t) * e;
        self.v = (self.v - SPEED * t) * e;
    }
}

#[derive(Clone, Copy, Debug)]
struct Card {
    x: Spring,
    y: Spring,
    s: Spring,
}

/// A page as the move sees it: where it is in the strip, and the room its drawers take after it.
#[derive(Clone, Copy, Debug)]
struct Item {
    id: u64,
    r: R,
    after: f32,
    pinned: bool,
}

pub struct Moving {
    pub id: u64,
    from: (f32, f32),
    at: (f32, f32),
    cards: HashMap<u64, Card>,
    left: f32,
    scale: f32,
    grab: f32,
    pub slot: usize,
    home: usize,
    /// The page it would go before (0: the end).
    before: u64,
    /// The furthest it has got the way it's going, and which way that is.
    turn: f32,
    way: f32,
    age: f32,
    /// For the pages' pictures.
    waited: f32,
    /// Let go: the pages are on their way to their places; then the pictures fade off the pages.
    landing: Option<f32>,
    fade: f32,
}

impl Moving {
    fn new(id: u64, items: &[Item], from: (f32, f32), w: f32, pad: f32) -> Option<Moving> {
        let home = items.iter().position(|i| i.id == id)?;
        let mine = items[home];
        let x0 = items.first()?.r.x;
        let last = items.last()?;
        let rail = last.r.right() + last.after - x0 + pad;
        let grab = (from.0 - mine.r.x).clamp(0.0, mine.r.w);
        // All of it when it's short, else close enough to tell the pages apart (it scrolls at the edges).
        let scale = ((w - 80.0) / rail).clamp(0.34, 0.7);
        Some(Moving {
            id,
            from,
            at: from,
            cards: items.iter().map(|i| (i.id, Card { x: Spring::new(i.r.x), y: Spring::new(i.r.y), s: Spring::new(1.0) })).collect(),
            // Zoomed about the pointer: what's under it stays under it.
            left: from.0 - (mine.r.x - x0 + grab) * scale,
            scale,
            grab,
            slot: home,
            home,
            before: 0,
            turn: from.0,
            way: 0.0,
            age: 0.0,
            waited: 0.0,
            landing: None,
            fade: 1.0,
        })
    }

    /// A frame with the page in the hand. False: it's no longer there.
    fn hold(&mut self, items: &[Item], w: f32, pad: f32, dt: f32) -> bool {
        let Some(home) = items.iter().position(|i| i.id == self.id) else { return false };
        let mine = items[home];
        let others: Vec<Item> = items.iter().filter(|i| i.id != self.id).copied().collect();
        self.age += dt;
        let gap = mine.r.w + mine.after + pad;
        let x0 = items[0].r.x;
        // Where each of the others sits with this page taken out, from the first page.
        let base = |i: usize| others[i].r.x - x0 - if i >= home { gap } else { 0.0 };
        let rail = gap + others.last().map_or(0.0, |l| base(others.len() - 1) + l.r.w + l.after);
        let s = self.scale;
        let fit = w - 80.0 - rail * s;
        let px = self.at.0;
        // Near the window's edges a longer strip scrolls along.
        const ZONE: f32 = 110.0;
        if fit < 0.0 && self.age > 0.3 {
            let depth = if px > w - ZONE { (px - (w - ZONE)) / ZONE } else if px < ZONE { (px - ZONE) / ZONE } else { 0.0 };
            let d = depth.clamp(-1.3, 1.3);
            self.left -= (180.0 + 900.0 * d.abs()) * d * dt;
        }
        self.left = if fit >= 0.0 { 40.0 + fit / 2.0 } else { self.left.clamp(40.0 + fit, 40.0) };
        // In the middle of the pages' height.
        let top = mine.r.y + mine.r.h * (1.0 - s) / 2.0;

        // The one held: under the pointer sideways, in line with the others, a little raised.
        let held = self.cards.entry(self.id).or_insert(Card { x: Spring::new(mine.r.x), y: Spring::new(mine.r.y), s: Spring::new(1.0) });
        held.s.to(s * 1.03, dt);
        let nod = ((self.at.1 - self.from.1) * 0.12).clamp(-20.0, 20.0);
        held.y.to(mine.r.y + mine.r.h * (1.0 - s * 1.03) / 2.0 - 10.0 + nod, dt);
        held.x = Spring::new(px - self.grab * held.s.at);

        // The slot: where the held page's middle is, among the places its middle could have. It gives
        // way two fifths of the way to the next one, whichever way the page is going; turning back
        // takes a little travel, so a hand that wavers doesn't flip it.
        let turn = (mine.r.w * s * 0.1).max(16.0);
        if self.way == 0.0 && (px - self.turn).abs() > 4.0 {
            self.way = (px - self.turn).signum();
        }
        if (px - self.turn) * self.way > 0.0 {
            self.turn = px;
        } else if (px - self.turn).abs() > turn {
            self.way = -self.way;
            self.turn = px;
        }
        let pins = others.iter().filter(|i| i.pinned).count();
        let (lo, hi) = if mine.pinned { (0, pins) } else { (pins, others.len()) };
        let mut slot = self.slot.clamp(lo, hi);
        let left = self.left;
        let place = |i: usize| {
            let start = if i < others.len() { base(i) } else { others.last().map_or(0.0, |l| base(i - 1) + l.r.w + l.after + pad) };
            left + (start + mine.r.w / 2.0) * s
        };
        let middle = px + (mine.r.w / 2.0 - self.grab) * s;
        let give = if self.way < 0.0 { 0.6 } else { 0.4 };
        let border = |i: usize| place(i) + (place(i + 1) - place(i)) * give;
        while slot < hi && middle > border(slot) {
            slot += 1;
        }
        while slot > lo && middle < border(slot - 1) {
            slot -= 1;
        }
        self.slot = slot;
        self.before = others.get(slot).map_or(0, |i| i.id);
        for (i, o) in others.iter().enumerate() {
            let c = self.cards.entry(o.id).or_insert(Card { x: Spring::new(o.r.x), y: Spring::new(o.r.y), s: Spring::new(1.0) });
            c.x.to(left + (base(i) + if i >= slot { gap } else { 0.0 }) * s, dt);
            c.y.to(top, dt);
            c.s.to(s, dt);
        }
        true
    }

    /// A frame of the pages going to their places. False: they're all there and the pictures gone.
    fn land(&mut self, items: &[Item], w: f32, dt: f32) -> bool {
        let Some(took) = &mut self.landing else { return true };
        *took += dt;
        let mut there = *took > 0.8;
        if !there {
            there = true;
            for i in items {
                let Some(c) = self.cards.get_mut(&i.id) else { continue };
                c.x.to(i.r.x, dt);
                c.y.to(i.r.y, dt);
                c.s.to(1.0, dt);
                let unseen = c.x.at > w && i.r.x > w || c.x.at + i.r.w * c.s.at < 0.0 && i.r.right() < 0.0;
                there &= unseen || (c.x.at - i.r.x).abs() < 0.4 && (c.y.at - i.r.y).abs() < 0.4 && (c.s.at - 1.0).abs() < 0.0004;
            }
        }
        if there {
            self.fade -= dt / 0.12;
        }
        self.fade > 0.0
    }
}

impl State {
    fn move_items(&self) -> Vec<Item> {
        self.pages
            .iter()
            .filter(|p| !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) && !p.has(PAGE_CLOSING) && !p.has(PAGE_FOLDED) && p.rect.w > 1.0)
            .map(|p| Item { id: p.id, r: R::from(p.rect), after: p.dev, pinned: p.has(PAGE_PINNED) })
            .collect()
    }

    /// A page is in the hand.
    pub fn moving_page(&self) -> bool { self.moving.as_ref().is_some_and(|m| m.landing.is_none()) }

    fn move_seen(&self) -> Vec<Item> { self.move_items().into_iter().filter(|i| i.r.x < self.w && i.r.right() > 0.0).collect() }

    /// A grip is pressed: the pages in view are pictured, should it be dragged.
    pub fn picture_for_move(&mut self) {
        self.ex.pictured.clear();
        for i in self.move_seen() {
            // Sharp enough for as large as they get.
            let w = (i.r.w * self.scale).round().clamp(1.0, 1600.0);
            self.ask_host("snapshot", i.id, serde_json::json!({"w": w as u32, "h": (w * i.r.h / i.r.w).round().clamp(1.0, 2400.0) as u32}));
        }
    }

    /// Whether every page in view that can be pictured has been.
    fn move_pictured(&self) -> bool {
        !self.can("snapshot") || self.move_seen().iter().all(|i| self.ex.pictured.contains(&i.id) || self.pages.iter().any(|p| p.id == i.id && p.has(PAGE_ASLEEP)))
    }

    pub fn begin_move(&mut self, id: u64, from: (f32, f32)) {
        if self.modal || self.fullscreen.is_some() {
            return;
        }
        let items = self.move_items();
        let Some(m) = Moving::new(id, &items, from, self.w, self.look.pad) else { return };
        self.moving = Some(m);
        self.pressed = Hit::None;
        // (The grip's own window goes from under the pointer.)
        unsafe {
            SetCapture(self.hwnd);
        }
    }

    pub fn move_to(&mut self, x: f32, y: f32) {
        if let Some(m) = self.moving.as_mut().filter(|m| m.landing.is_none()) {
            m.at = (x, y);
        }
    }

    /// Let go: where it is (`drop`), or back where it was.
    pub fn end_move(&mut self, drop: bool) {
        let Some(m) = self.moving.as_mut().filter(|m| m.landing.is_none()) else { return };
        m.landing = Some(0.0);
        let (id, before, moved) = (m.id, m.before, m.slot != m.home);
        unsafe {
            let _ = ReleaseCapture();
        }
        if drop {
            if moved {
                self.core.page_place(id, before);
            }
            self.core.go(id);
        }
        // The pictures spring from where they are straight to the pages' places: were the core
        // springing those too, they'd chase a moving target.
        self.core.arrive();
        self.read();
    }

    /// For the self test.
    pub fn moving_state(&self) -> serde_json::Value {
        self.moving.as_ref().map_or(serde_json::Value::Null, |m| {
            let c = m.cards.get(&m.id);
            serde_json::json!({"id": m.id, "slot": m.slot, "home": m.home, "before": m.before, "landing": m.landing.is_some(), "scale": (m.scale * 100.0).round(), "x": c.map(|c| c.x.at.round())})
        })
    }
}

/// Over the pages, under the bar.
pub fn draw(st: &mut State) {
    let Some(mut m) = st.moving.take() else { return };
    // The pages stay until their pictures are here to stand in for them (a moment, at most).
    if m.landing.is_none() && m.waited < 0.25 && !st.move_pictured() {
        m.waited += st.dt.max(0.001);
        st.drew_moving = true;
        st.moving = Some(m);
        return;
    }
    m.waited = 1.0;
    let items = st.move_items();
    let (w, dt) = (st.w, st.dt.max(0.001));
    if m.landing.is_none() && !m.hold(&items, w, st.look.pad, dt) {
        // Its page went.
        unsafe {
            let _ = ReleaseCapture();
        }
        m.landing = Some(0.0);
    }
    st.drew_moving = true;
    if !m.land(&items, w, dt) {
        return;
    }
    let a = m.fade.clamp(0.0, 1.0);
    let full = R::new(0.0, 0.0, st.w, st.h);
    st.hits.push((full, Hit::OverviewScrim));
    // The wallpaper over the pages, as it is under them.
    match &st.wall {
        Some(b) => st.g.draw_bitmap(b, full, a, st.wall_nearest),
        None => st.g.fill(full, C::rgb(st.look.swatch, a)),
    }
    let rad = st.look.radius;
    let order = items.iter().filter(|i| i.id != m.id).chain(items.iter().filter(|i| i.id == m.id));
    for i in order {
        let Some(c) = m.cards.get(&i.id) else { continue };
        let s = c.s.at;
        let r = R::new(c.x.at, c.y.at, i.r.w * s, i.r.h * s);
        if r.x > w + 40.0 || r.right() < -40.0 {
            continue;
        }
        let held = i.id == m.id;
        let round = rad * s;
        if held {
            for k in 1..=8 {
                let f = k as f32 * 3.0;
                st.g.round(R::new(r.x - f, r.y - f + f * 0.5, r.w + 2.0 * f, r.h + 2.0 * f), round + f, C::black(0.035 * a));
            }
        }
        let Some(p) = st.pages.iter().find(|p| p.id == i.id).cloned() else { continue };
        st.g.round(r, round, C(0.16, 0.16, 0.17, a));
        if !crate::pictures::fill(st, i.id, r, round, a) {
            let fav = st.tabs.get(&i.id).and_then(|t| t.favicon.clone());
            fav_tile(st, R::new(r.cx() - 26.0, r.cy() - 26.0, 52.0, 52.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), a);
        }
        if held {
            st.g.stroke_round(r.inset(1.25, 1.25), (round - 1.25).max(0.0), C::rgb(st.look.accent, a), 2.5);
        } else {
            st.g.stroke_round(r.inset(0.25, 0.25), round, C::white(0.16 * a), 0.5);
        }
    }
    st.moving = Some(m);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strip(n: u64, w: f32, pinned: u64) -> Vec<Item> { (0..n).map(|i| Item { id: i + 1, r: R::new(10.0 + i as f32 * (w + 10.0), 10.0, w, 700.0), after: 0.0, pinned: i < pinned }).collect() }

    fn hold(m: &mut Moving, items: &[Item], x: f32) {
        let from = m.at.0;
        for i in 1..=30 {
            m.at.0 = from + (x - from) * i as f32 / 30.0;
            assert!(m.hold(items, 1400.0, 10.0, 1.0 / 60.0));
        }
        for _ in 0..60 {
            m.hold(items, 1400.0, 10.0, 1.0 / 60.0);
        }
    }

    #[test]
    fn a_page_goes_where_it_is_held() {
        let items = strip(4, 400.0, 0);
        let mut m = Moving::new(1, &items, (210.0, 20.0), 1400.0, 10.0).unwrap();
        // Still where it was, until it's taken somewhere.
        hold(&mut m, &items, 211.0);
        assert_eq!((m.slot, m.before), (0, 2));
        // To the far right: the end.
        hold(&mut m, &items, 1390.0);
        assert_eq!((m.slot, m.before), (3, 0));
        // And back.
        hold(&mut m, &items, 20.0);
        assert_eq!((m.slot, m.before), (0, 2));
    }

    #[test]
    fn pins_stay_first() {
        let items = strip(4, 400.0, 2);
        let mut m = Moving::new(4, &items, (1300.0, 20.0), 1400.0, 10.0).unwrap();
        hold(&mut m, &items, 0.0);
        assert_eq!((m.slot, m.before), (2, 3));
        let mut m = Moving::new(1, &items, (100.0, 20.0), 1400.0, 10.0).unwrap();
        hold(&mut m, &items, 1390.0);
        assert_eq!((m.slot, m.before), (1, 3));
    }

    #[test]
    fn a_long_strip_scrolls_at_the_edge() {
        let items = strip(12, 600.0, 0);
        let mut m = Moving::new(1, &items, (300.0, 20.0), 1400.0, 10.0).unwrap();
        assert_eq!(m.scale, 0.34);
        m.at.0 = 1395.0;
        for _ in 0..400 {
            m.hold(&items, 1400.0, 10.0, 1.0 / 60.0);
        }
        assert_eq!((m.slot, m.before), (11, 0));
    }

    #[test]
    fn it_lands_and_ends() {
        let items = strip(3, 400.0, 0);
        let mut m = Moving::new(2, &items, (600.0, 20.0), 1400.0, 10.0).unwrap();
        hold(&mut m, &items, 900.0);
        m.landing = Some(0.0);
        let mut frames = 0;
        while m.land(&items, 1400.0, 1.0 / 60.0) {
            frames += 1;
            assert!(frames < 90);
        }
        assert!((m.cards[&2].x.at - items[1].r.x).abs() < 1.0);
    }

    #[test]
    fn a_page_that_went_ends_it() {
        let items = strip(3, 400.0, 0);
        let mut m = Moving::new(2, &items, (600.0, 20.0), 1400.0, 10.0).unwrap();
        assert!(!m.hold(&items[..1], 1400.0, 10.0, 0.016));
    }
}
