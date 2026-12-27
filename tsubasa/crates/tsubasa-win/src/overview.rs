//! Overview (Ctrl+Alt+O), as the Mac's `placeOverview:`: the whole strip draws back until it fits
//! the window, a click goes to a page, and it comes forward again. The pages are windows, so their
//! pictures stand in for them over the wallpaper meanwhile, as they do while one is moved.

use std::time::Instant;

use crate::core::*;
use crate::draw::{fav_tile, glass, hit, keycaps, keys_w_h};
use crate::gfx::{Align, C, Font, R};
use crate::motion::{Curve, SMOOTH, bez};
use crate::win::{Hit, State};

const CURVE: Curve = (0.2, 0.9, 0.2, 1.0);
const SECS: f32 = 0.42;
/// Then the pictures fade off the pages.
const FADE: f32 = 0.12;

#[derive(Default)]
pub struct Zoom {
    since: Option<Instant>,
    /// For the pages' pictures.
    waited: f32,
    leaving: bool,
    /// The ways its pages are on.
    ways: Vec<u64>,
}

impl State {
    pub fn set_overview(&mut self, on: bool) {
        if on == self.overview {
            return;
        }
        self.overview = on;
        if on {
            self.picture_for_move();
            self.zoom = Some(Zoom::default());
            self.all_pages = self.core.pages(true);
        } else if self.zoom.as_ref().is_some_and(|z| z.since.is_some()) {
            if let Some(z) = &mut self.zoom {
                (z.since, z.leaving) = (Some(Instant::now()), true);
            }
            // The pictures go straight to the pages' places: were the core on its way there too,
            // they'd chase a moving target.
            self.core.arrive();
            self.read();
        } else {
            self.zoom = None;
        }
    }
}

/// Over the pages, under the bar.
pub fn draw(st: &mut State) {
    let Some(mut z) = st.zoom.take() else { return };
    if !z.leaving && z.waited < 0.25 && !st.move_pictured() {
        z.waited += st.dt.max(0.001);
        st.drew_moving = true;
        st.zoom = Some(z);
        return;
    }
    let since = *z.since.get_or_insert_with(Instant::now);
    let t = since.elapsed().as_secs_f32();
    let secs = if st.calm { 0.0 } else { SECS };
    let a = if z.leaving { 1.0 - (t - secs) / FADE } else { 1.0 }.min(1.0);
    if a <= 0.0 {
        for k in z.ways {
            st.unglide(k);
        }
        return;
    }
    st.drew_moving |= z.leaving;
    let items = st.move_items();
    let (w, full) = (st.w, R::new(0.0, 0.0, st.w, st.h));
    if !z.leaving {
        hit(st, full, Hit::OverviewScrim);
    }
    // The wallpaper over the pages, as it is under them.
    match &st.wall {
        Some(b) => st.g.draw_bitmap(b, full, a, true),
        None => st.g.fill(full, C::rgb(st.look.swatch, a)),
    }
    // The strip as a whole, scaled to fit (at most 0.82) in the middle.
    let span = |f: fn(&R) -> f32, g: fn(f32, f32) -> f32| items.iter().map(|i| f(&i.r)).reduce(g).unwrap_or(0.0);
    let (x0, x1) = (span(|r| r.x, f32::min), span(|r| r.right(), f32::max));
    let (y0, y1) = (span(|r| r.y, f32::min), span(|r| r.bottom(), f32::max));
    let rail = (x1 - x0).max(1.0);
    let s = ((w - 80.0) / rail).min(0.82);
    let (cy, left) = ((y0 + y1) / 2.0, (w - rail * s) / 2.0);
    let rad = st.look.radius;
    // (Once they're there, what moves is a page under the pointer.)
    let step = if t > SECS && !z.leaving { 0.22 } else { SECS };
    for i in &items {
        let Some(p) = st.pages.iter().find(|p| p.id == i.id).cloned() else { continue };
        let over = !z.leaving && st.hover == Hit::Overview(i.id);
        let to = if z.leaving { (i.r.x, i.r.y, 1.0) } else { ((left + (i.r.x - x0) * s).round(), (cy + (i.r.y - cy) * s).round() - if over { 8.0 } else { 0.0 }, s) };
        let k = i.id.wrapping_mul(8) ^ 0x4f76_6572_7669_6577;
        if !z.ways.contains(&k) {
            // From where the page is (one that came since is there already).
            let from = if t < 0.1 { (i.r.x, i.r.y, 1.0) } else { to };
            st.glide(k, from.0, step, CURVE);
            st.glide(k + 1, from.1, step, CURVE);
            st.glide(k + 2, from.2 * 1000.0, step, CURVE);
            z.ways.extend([k, k + 1, k + 2]);
        }
        let (x, y, f) = (st.glide(k, to.0, step, CURVE), st.glide(k + 1, to.1, step, CURVE), st.glide(k + 2, to.2 * 1000.0, step, CURVE) / 1000.0);
        let r = R::new(x, y, i.r.w * f, i.r.h * f);
        if r.x > w + 40.0 || r.right() < -40.0 {
            continue;
        }
        let round = rad * f;
        st.g.round(r, round, C(0.16, 0.16, 0.17, a));
        let asleep = p.has(PAGE_ASLEEP);
        if !crate::pictures::fill(st, i.id, r, round, if asleep { 0.45 * a } else { a }) {
            let fav = st.fav(i.id);
            fav_tile(st, R::new(r.cx() - 26.0, r.cy() - 26.0, 52.0, 52.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), a);
        }
        let front = p.has(PAGE_FOCUSED);
        let (wide, ink) = if over { (3.0, C::rgb(st.look.accent, a)) } else if front { (2.0, C::rgb(st.look.accent, 0.8 * a)) } else { (0.5, C::white(0.16 * a)) };
        st.g.stroke_round(r.inset(wide / 2.0, wide / 2.0), (round - wide / 2.0).max(0.0), ink, wide);
        if !z.leaving {
            hit(st, r, Hit::Overview(i.id));
        }
    }
    label(st, items.len(), if z.leaving { 1.0 - bez(t / 0.18, SMOOTH) } else { bez(t / 0.25, SMOOTH) });
    st.drew_moving |= t < 0.25;
    st.zoom = Some(z);
}

/// Which space it is, how many pages it has, and what to do.
fn label(st: &mut State, n: usize, a: f32) {
    if a <= 0.0 {
        return;
    }
    let name = st.spaces.iter().find(|s| s.current).map(|s| s.name.clone()).unwrap_or_default();
    let more = format!("\u{b7} {n} page{} \u{b7} click one to go there", if n == 1 { "" } else { "s" });
    let esc = vec!["Esc".to_string()];
    let (nw, mw, ew) = (st.g.text_w(&name, Font::Semi, 12.5).ceil() + 1.0, st.g.text_w(&more, Font::Ui, 12.5).ceil() + 1.0, keys_w_h(st, &esc, 17.0));
    let w = 34.0 + nw + 4.0 + mw + 8.0 + ew + 12.0;
    let r = R::new(((st.w - w) / 2.0).round(), if st.look.bar_top != 0 { st.look.band + 14.0 } else { 14.0 }, w, 32.0);
    if a < 1.0 {
        st.g.push_fade(r.inset(-2.0, -2.0), a);
    }
    glass(st, r, 16.0, false, 1.0);
    st.g.icon('\u{F0E2}', R::new(r.x + 12.0, r.y + 8.0, 16.0, 16.0), 12.0, C::white(0.7));
    st.g.text(&name, R::new(r.x + 34.0, r.y, nw, r.h), Font::Semi, 12.5, C::WHITE, Align::Left);
    st.g.text(&more, R::new(r.x + 38.0 + nw, r.y, mw, r.h), Font::Ui, 12.5, C::white(0.6), Align::Left);
    keycaps(st, &esc, r.right() - 12.0, r.cy(), 17.0, 1.0);
    if a < 1.0 {
        st.g.pop_layer();
    }
}
