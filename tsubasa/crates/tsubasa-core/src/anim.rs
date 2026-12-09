//! Where the strip's things are this frame. Pages, folders, the focus ring and the strip's
//! scroll move on springs stepped here, once per display frame, instead of on Rune's own
//! springs. In Helium the native page views go exactly where Rune draws their backings, ring and
//! grips, because both read these numbers in the same frame.

use std::collections::HashMap;

use crate::layout::{Layout, Rect};
use crate::model::{FolderId, PageId};

/// A spring towards `target`, by response time (seconds) and damping ratio.
#[derive(Clone, Copy, Debug)]
pub struct Spring {
    pub x: f32,
    pub v: f32,
    pub target: f32,
}

#[derive(Clone, Copy, Debug)]
pub struct Feel {
    pub response: f32,
    pub damping: f32,
}

pub const LAYOUT: Feel = Feel { response: 0.38, damping: 1.0 };
pub const SCROLL: Feel = Feel { response: 0.42, damping: 1.0 };

impl Spring {
    pub fn new(x: f32) -> Spring { Spring { x, v: 0.0, target: x } }

    pub fn at_rest(&self) -> bool { (self.x - self.target).abs() < 0.05 && self.v.abs() < 1.0 }

    pub fn jump(&mut self, x: f32) {
        self.x = x;
        self.target = x;
        self.v = 0.0;
    }

    /// Advances by `dt` seconds; true while it still moves.
    pub fn step(&mut self, dt: f32, f: Feel) -> bool {
        if self.at_rest() {
            self.x = self.target;
            self.v = 0.0;
            return false;
        }
        let k = (std::f32::consts::TAU / f.response).powi(2);
        let c = 2.0 * k.sqrt() * f.damping;
        let n = ((dt / 0.002).ceil() as usize).clamp(1, 64);
        let h = dt / n as f32;
        for _ in 0..n {
            let a = -k * (self.x - self.target) - c * self.v;
            self.v += a * h;
            self.x += self.v * h;
        }
        true
    }
}

#[derive(Clone, Copy, Debug)]
pub struct RectAnim([Spring; 4]);

impl RectAnim {
    fn new(r: Rect) -> RectAnim { RectAnim([Spring::new(r.x), Spring::new(r.y), Spring::new(r.w), Spring::new(r.h)]) }
    fn target(&mut self, r: Rect, instant: bool) {
        for (s, v) in self.0.iter_mut().zip([r.x, r.y, r.w, r.h]) {
            if instant { s.jump(v) } else { s.target = v }
        }
    }
    fn step(&mut self, dt: f32, f: Feel) -> bool {
        let mut moving = false;
        for s in &mut self.0 {
            moving |= s.step(dt, f);
        }
        moving
    }
    pub fn rect(&self) -> Rect { Rect { x: self.0[0].x, y: self.0[1].x, w: self.0[2].x.max(0.0), h: self.0[3].x.max(0.0) } }
}

#[derive(Default)]
pub struct Anim {
    pages: HashMap<PageId, RectAnim>,
    folds: HashMap<FolderId, RectAnim>,
    /// Each page's developer room, opening and closing on its own spring (the pane slides out
    /// from behind the page as it opens).
    devs: HashMap<PageId, Spring>,
    /// The page the focus ring sits on: the ring is that page's rect (it doesn't travel between
    /// pages; the view layer animates it in on the new page).
    ring: Option<PageId>,
    pub ring_shown: bool,
    pub scroll: Option<Spring>,
}

impl Anim {
    /// New targets from a fresh layout. New pages grow from nothing at their place; pages that
    /// are gone are dropped (Helium hides their views at once).
    pub fn retarget(&mut self, l: &Layout, focus: Option<PageId>, scroll: f32, instant: bool) {
        self.pages.retain(|id, _| l.col(*id).is_some());
        for c in &l.cols {
            let r = if c.hidden { Rect { w: 0.0, ..c.rect } } else { c.rect };
            match self.pages.get_mut(&c.id) {
                Some(a) => a.target(r, instant),
                None => {
                    let mut a = RectAnim::new(if instant { r } else { Rect { w: 0.0, ..r } });
                    a.target(r, instant);
                    self.pages.insert(c.id, a);
                }
            }
        }
        self.devs.retain(|id, _| l.col(*id).is_some());
        for c in &l.cols {
            let d = if c.hidden { 0.0 } else { c.dev };
            match self.devs.get_mut(&c.id) {
                Some(s) if instant => s.jump(d),
                Some(s) => s.target = d,
                None => {
                    self.devs.insert(c.id, Spring::new(d));
                }
            }
        }
        self.folds.retain(|id, _| l.folds.iter().any(|f| f.id == *id));
        for f in &l.folds {
            match self.folds.get_mut(&f.id) {
                Some(a) => a.target(f.rect, instant),
                None => {
                    self.folds.insert(f.id, RectAnim::new(f.rect));
                }
            }
        }
        self.ring = focus.filter(|id| l.col(*id).is_some_and(|c| !c.hidden));
        self.ring_shown = self.ring.is_some();
        match &mut self.scroll {
            Some(s) if !instant => s.target = scroll,
            _ => self.scroll = Some(Spring::new(scroll)),
        }
    }

    /// The strip moved by hand (a swipe): no spring.
    pub fn scroll_by_hand(&mut self, x: f32) { self.scroll.get_or_insert(Spring::new(x)).jump(x); }

    pub fn scroll_x(&self) -> f32 { self.scroll.map_or(0.0, |s| s.x) }

    /// Advances everything by `dt`; returns (anything on the strip moved, the scroll moved).
    pub fn step(&mut self, dt: f32) -> (bool, bool) {
        let mut moved = false;
        for a in self.pages.values_mut().chain(self.folds.values_mut()) {
            moved |= a.step(dt, LAYOUT);
        }
        for s in self.devs.values_mut() {
            moved |= s.step(dt, LAYOUT);
        }
        let scrolled = self.scroll.as_mut().is_some_and(|s| s.step(dt, SCROLL));
        (moved, scrolled)
    }

    pub fn page(&self, id: PageId) -> Option<Rect> { self.pages.get(&id).map(RectAnim::rect) }
    /// A page's developer room this frame.
    pub fn dev(&self, id: PageId) -> f32 { self.devs.get(&id).map_or(0.0, |s| s.x.max(0.0)) }
    pub fn fold(&self, id: FolderId) -> Option<Rect> { self.folds.get(&id).map(RectAnim::rect) }
    pub fn ring(&self) -> Option<Rect> { self.page(self.ring?) }
    /// The page the ring is on.
    pub fn ring_page(&self) -> Option<PageId> { self.ring }

    /// The layout as it stands this frame (each rect where its spring is).
    pub fn current(&self, l: &Layout) -> Layout {
        let mut out = l.clone();
        for c in &mut out.cols {
            if let Some(r) = self.page(c.id) {
                c.rect = r;
            }
            c.dev = self.dev(c.id);
        }
        for f in &mut out.folds {
            if let Some(r) = self.fold(f.id) {
                f.rect = r;
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::layout;
    use crate::model::{Metrics, Settings};
    use crate::sample;

    #[test]
    fn springs_settle_on_their_targets() {
        let mut s = Spring::new(0.0);
        s.target = 100.0;
        let mut frames = 0;
        while s.step(1.0 / 120.0, LAYOUT) {
            frames += 1;
            assert!(frames < 240, "never settled");
        }
        assert_eq!(s.x, 100.0);
    }

    #[test]
    fn the_ring_jumps_to_the_focused_page_and_follows_it() {
        let mut m = sample::model((1440.0, 900.0));
        let met = Metrics::new(&Settings::default());
        let mut a = Anim::default();
        let l = layout(m.space(), &met, 1440.0, 868.0);
        a.retarget(&l, m.space().focus, 0.0, true);
        let to = m.space().pages[1].id;
        m.focus(to, 1.0);
        let l = layout(m.space(), &met, 1440.0, 868.0);
        a.retarget(&l, Some(to), 0.0, false);
        a.step(1.0 / 60.0);
        // No travel: the ring is on the new page at once, wherever its spring has it.
        assert_eq!(a.ring_page(), Some(to));
        assert_eq!(a.ring(), a.page(to));
    }
}
