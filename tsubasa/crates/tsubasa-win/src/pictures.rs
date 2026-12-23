//! Pages' pictures (tsubasa_window.mm's snapshots): kept as a page loses the focus or goes to
//! sleep and refreshed as they're shown, for the switcher, the overview, the dock's hover preview
//! and the cover of a sleeping page. A page out of sight can't be pictured: its last one stands in.

use std::time::Instant;

use serde_json::json;
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;

use crate::core::*;
use crate::draw::fav_tile;
use crate::gfx::{Align, C, Font, R};
use crate::win::{Hit, Out, State};

impl State {
    pub fn picture(&self, id: u64) -> Option<ID2D1Bitmap1> { self.ex.images.get(&format!("snapshot/{id}")).cloned() }

    /// Asks for a page's picture now, as wide as a switcher card is at 2x and of the page's shape.
    pub fn refresh_picture(&mut self, id: u64) {
        let Some(r) = self.all_pages.iter().chain(&self.pages).find(|p| p.id == id && !p.has(PAGE_ASLEEP)).and_then(|p| self.page_frame(p)) else { return };
        if r.w > 1.0 && r.h > 1.0 {
            let w = 572.0f32;
            self.ask_host("snapshot", id, json!({"w": w as u32, "h": (w * r.h / r.w).round().clamp(1.0, 1200.0) as u32}));
        }
    }

    /// Where a page is, if any of it is in view.
    fn on_screen(&self, id: u64) -> Option<R> { self.pages.iter().find(|p| p.id == id).and_then(|p| self.page_frame(p)).filter(|r| r.x < self.w && r.right() > 0.0 && r.w > 1.0 && r.h > 1.0) }

    /// Those on screen (the others keep their last).
    pub fn refresh_pictures(&mut self) {
        let ids: Vec<u64> = self.pages.iter().filter(|p| self.on_screen(p.id).is_some()).map(|p| p.id).collect();
        for id in ids {
            self.refresh_picture(id);
        }
    }

    /// Puts a page to sleep in the browser, once its picture is taken for the cover.
    pub fn sleep_pictured(&mut self, id: u64) {
        let seen = self.on_screen(id).filter(|_| self.can("snapshot"));
        let Some(r) = seen else { return self.out.push_back(Out::Sleep(id)) };
        // Under the cover's tint, half its size is plenty.
        self.ask_host("snapshot", id, json!({"w": (r.w / 2.0) as u32 + 1, "h": (r.h / 2.0) as u32 + 1}));
        self.after(0.3, move |st| {
            // (Woken again in the meantime: it stays.)
            if st.core.pages(true).iter().any(|p| p.id == id && p.has(PAGE_ASLEEP)) {
                st.out.push_back(Out::Sleep(id));
            }
        });
    }

    /// The icon of an address's site, asked for the first time it's wanted.
    pub fn site_icon(&mut self, url: &str) -> Option<ID2D1Bitmap1> {
        if !url.is_empty() && self.ex.icons.insert(url.to_string()) {
            self.ask_host("icon", 0, json!({"url": url}));
        }
        self.ex.images.get(&format!("icon/{url}")).cloned()
    }

    /// The pinned sites' icons, asked for once each.
    pub fn pin_icons(&mut self) {
        for url in self.pins.iter().map(|p| p.url.clone()).collect::<Vec<_>>() {
            if self.ex.icons.insert(url.clone()) {
                self.ask_host("icon", 0, json!({"url": url}));
            }
        }
    }
}

/// A picture filling a round frame from its top, never squeezed: false when there's none yet.
pub fn fill(st: &State, id: u64, r: R, rad: f32, alpha: f32) -> bool {
    let Some(b) = st.picture(id) else { return false };
    let size = unsafe { b.GetPixelSize() };
    if size.width == 0 || size.height == 0 {
        return false;
    }
    let (w, h) = (size.width as f32, size.height as f32);
    let k = (r.w / w).max(r.h / h);
    if let Some(geom) = st.g.round_geometry(r, rad) {
        st.g.fill_with_bitmap(&geom, &b, R::new(r.x + (r.w - w * k) / 2.0, r.y, w * k, h * k), false, alpha);
    }
    true
}

/// A page in the dock under the pointer for a moment: its picture, title and site on a card
/// beside the bar (tsubasa_overlays.mm's previewTab).
pub fn preview(st: &mut State) {
    let Hit::Dock(id) = st.hover else {
        // Moving along the dock shows the next at once.
        if st.ex.previewed.is_some_and(|(_, t)| t.elapsed().as_secs_f32() > 0.3) {
            st.ex.previewed = None;
        }
        return;
    };
    if st.modal || st.drag.is_some() {
        return;
    }
    if st.ex.previewed.is_none() && st.hover_since.elapsed().as_secs_f32() < 0.45 {
        st.drew_moving = true;
        return;
    }
    let fresh = st.ex.previewed.is_none_or(|(was, _)| was != id);
    st.ex.previewed = Some((id, Instant::now()));
    if fresh {
        st.refresh_picture(id);
    }
    let Some(p) = st.pages.iter().find(|p| p.id == id).cloned() else { return };
    let Some(at) = st.hits.iter().find(|(_, h)| *h == Hit::Dock(id)).map(|(r, _)| *r) else { return };
    let (w, h) = (264.0, 206.0);
    let y = if st.look.bar_top != 0 { at.bottom() + 10.0 } else { at.y - 10.0 - h };
    let c = R::new((at.cx() - w / 2.0).min(st.w - w - 8.0).max(8.0).round(), y.round(), w, h);
    st.over_pages.push(c);
    for i in 1..=6 {
        let f = i as f32 * 2.0;
        st.g.round(R::new(c.x - f, c.y - f + f * 0.4, c.w + 2.0 * f, c.h + 2.0 * f), 14.0 + f, C::black(0.03));
    }
    st.g.round(c, 14.0, C(0.09, 0.09, 0.10, 0.985));
    st.g.stroke_round(c.inset(0.5, 0.5), 13.5, C::white(0.11), 1.0);
    let pic = R::new(c.x + 8.0, c.y + 8.0, w - 16.0, 150.0);
    st.g.round(pic, 9.0, C::white(0.07));
    if !fill(st, id, pic, 9.0, 1.0) {
        let fav = st.tabs.get(&id).and_then(|t| t.favicon.clone());
        fav_tile(st, R::new(pic.cx() - 20.0, pic.cy() - 20.0, 40.0, 40.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), 1.0);
    }
    let title = if !p.title.is_empty() { &p.title } else if !p.domain.is_empty() { &p.domain } else { "New page" };
    st.g.text(title, R::new(c.x + 12.0, c.y + 163.0, w - 24.0, 18.0), Font::Semi, 12.5, C::white(0.95), Align::Left);
    let sub = if p.has(PAGE_ASLEEP) { format!("{} \u{B7} asleep", p.domain) } else { p.domain.clone() };
    st.g.text(&sub, R::new(c.x + 12.0, c.y + 181.0, w - 24.0, 16.0), Font::Ui, 11.0, C::white(0.55), Align::Left);
}
