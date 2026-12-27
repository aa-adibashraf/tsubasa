//! The page an agent is on (tsubasa_strip.mm's TsubasaAgentGlow and TsubasaAgentPointer): a violet
//! rim, an aurora inside it, and the agent's own pointer with its name, gliding to where it points
//! and rippling where it clicks. And how a page looks on its way out, or under the panel: paler,
//! which over a page's own window is the wallpaper drawn over it.

use std::time::Instant;

use crate::core::{Page, PAGE_CLOSING, PAGE_MINI, PAGE_PEEK};
use crate::gfx::{Align, C, Font, R};
use crate::ui::key;
use crate::win::State;

/// Where an agent points on a page (its CSS px).
#[derive(Clone, Copy)]
pub struct Pointed {
    at: (f32, f32),
    from: Option<(f32, f32)>,
    since: Instant,
    click: bool,
}

struct Curtain {
    /// Where along the top (0-1), and how much of the width.
    at: f32,
    length: f32,
    /// How far down it reaches.
    depth: f32,
    colour: C,
    /// Seconds for one sway, and for one brightening.
    drift: f32,
    glow: f32,
}
const CURTAINS: [Curtain; 3] = [
    Curtain { at: 0.22, length: 0.62, depth: 170.0, colour: C(0.20, 0.82, 0.74, 1.0), drift: 23.0, glow: 11.0 },
    Curtain { at: 0.55, length: 0.70, depth: 210.0, colour: C(0.36, 0.88, 0.58, 1.0), drift: 29.0, glow: 14.0 },
    Curtain { at: 0.84, length: 0.58, depth: 160.0, colour: C(0.56, 0.44, 1.0, 1.0), drift: 26.0, glow: 12.5 },
];
const RIM: C = C(0.58, 0.46, 1.0, 1.0);
const POINTER: C = C(0.5, 0.32, 1.0, 1.0);
/// The light wanders over tens of seconds: a frame this often shows all of it.
const PACE: f32 = 1.0 / 15.0;

/// There and back over `half` seconds each way, easing at both ends.
fn sway(t: f32, half: f32) -> f32 { 0.5 - 0.5 * (std::f32::consts::PI * t / half).cos() }

/// How much of a closing page is left, from its column's width: it holds a moment, then goes.
fn left(p: &Page) -> f32 { if p.has(PAGE_CLOSING) && p.content_w > 1.0 { (p.rect.w / p.content_w).clamp(0.0, 1.0) } else { 1.0 } }

/// A page's frame, smaller about its middle as it closes.
pub fn shrunk(p: &Page, r: R) -> R {
    let k = 0.82 + 0.18 * left(p);
    if k >= 1.0 { r } else { R::new(r.cx() - r.w * k / 2.0, r.cy() - r.h * k / 2.0, r.w * k, r.h * k) }
}

/// How solid a page is: paler under the panel (the core's 0.82), gone as it closes.
pub fn solid(st: &State, p: &Page) -> f32 {
    let t = left(p);
    t * t * (3.0 - 2.0 * t) * (1.0 - 0.18 * st.eased(key("pages/veil")))
}

impl State {
    pub fn agent_points(&mut self, tab: u64, x: f32, y: f32, click: bool) {
        let from = self.agents.pointer.get(&tab).map(|p| p.at).filter(|_| self.eased(key("agent/pointer") ^ tab) > 0.0);
        self.agents.pointer.insert(tab, Pointed { at: (x, y), from, since: Instant::now(), click });
    }
}

/// What's over a page's own window, under everything else of Tsubasa's.
pub fn over(st: &mut State, p: &Page, r: R, rad: f32) {
    if p.has(PAGE_PEEK) || p.has(PAGE_MINI) {
        return;
    }
    // (Under the page Peek shows.)
    let shape = st.peeked().filter(|_| !st.peek_coming()).and_then(|_| st.g.hole_geometry(R::new(0.0, 0.0, st.w, st.h), st.peek_rect(), crate::peek::BODY_RAD));
    if let Some(s) = &shape {
        st.g.push_clip(s, R::new(0.0, 0.0, st.w, st.h));
    }
    cover(st, p, r, rad);
    if shape.is_some() {
        st.g.pop_layer();
    }
}

fn cover(st: &mut State, p: &Page, r: R, rad: f32) {
    let pale = 1.0 - solid(st, p);
    if pale > 0.002 {
        if let Some(shape) = st.g.round_geometry(r, rad) {
            match &st.wall {
                Some(b) => st.g.fill_with_bitmap(&shape, b, R::new(0.0, 0.0, st.w, st.h), true, pale),
                None => unsafe { st.g.ctx.FillGeometry(&shape, st.g.brush(C::rgb(st.look.swatch, pale)), None) },
            }
        }
    }
    let using = st.agent_in_use() == Some(p.id);
    if using {
        glow(st, r, rad);
    }
    // Its rim: strong where an agent is, thin where one may be, else a hairline.
    let (w, ink) = if using {
        (2.5, C(0.66, 0.52, 1.0, 1.0))
    } else if st.agents.granted.contains(&p.id) {
        (1.5, C(0.62, 0.45, 1.0, 0.95))
    } else {
        (0.5, C::white(0.16))
    };
    st.g.stroke_round(r.inset(w / 2.0, w / 2.0), (rad - w / 2.0).max(0.0), ink.a(ink.3 * (1.0 - pale)), w);
}

fn glow(st: &mut State, r: R, rad: f32) {
    let t = if st.calm { 2.25 } else { st.started.elapsed().as_secs_f32() };
    // Smaller pages get shallower light.
    let k = (r.w.min(r.h) / 600.0).clamp(0.5, 1.0);
    st.g.push_round_clip(r, rad);
    let d = 34.0 * k;
    let a = 0.55 + 0.45 * sway(t, 4.5);
    let stops = [(0.0, RIM.a(0.30 * a)), (0.4, RIM.a(0.10 * a)), (1.0, RIM.a(0.0))];
    st.g.round_grad(R::new(r.x, r.y, r.w, d), 0.0, (r.x, r.y), (r.x, r.y + d), &stops);
    st.g.round_grad(R::new(r.x, r.bottom() - d, r.w, d), 0.0, (r.x, r.bottom()), (r.x, r.bottom() - d), &stops);
    st.g.round_grad(R::new(r.x, r.y, d, r.h), 0.0, (r.x, r.y), (r.x + d, r.y), &stops);
    st.g.round_grad(R::new(r.right() - d, r.y, d, r.h), 0.0, (r.right(), r.y), (r.right() - d, r.y), &stops);
    for (i, c) in CURTAINS.iter().enumerate() {
        let n = i as f32;
        let a = 0.45 + 0.55 * sway(t + 2.7 * n, c.glow / 2.0);
        let x = r.x + c.at * r.w - 60.0 - 15.0 * n + (120.0 + 25.0 * n) * sway(t + 4.1 * n, c.drift / 2.0);
        let (w, h) = ((c.length * r.w).max(220.0) / 2.0, c.depth * k);
        let stops = [(0.0, c.colour.a(0.42 * a)), (0.38, c.colour.a(0.22 * a)), (0.72, c.colour.a(0.06 * a)), (1.0, c.colour.a(0.0))];
        st.g.radial(R::new(x - w, r.y, 2.0 * w, h), x, r.y, w, h, &stops);
    }
    st.g.pop_layer();
    // The next frame of it, if nothing else asks for one sooner.
    if !st.calm && !st.agents.lit {
        st.agents.lit = true;
        st.after(PACE, |st| st.agents.lit = false);
    }
}

/// The agent's pointer: there while the agent is on the page.
pub fn pointer(st: &mut State, tab: u64, r: R) {
    let Some(p) = st.agents.pointer.get(&tab).copied() else { return };
    let here = st.agent_in_use() == Some(tab);
    let a = st.toward(key("agent/pointer") ^ tab, here, 14.0, 7.0);
    if a <= 0.0 {
        return;
    }
    let t = p.since.elapsed().as_secs_f32();
    let glide = if st.calm || p.from.is_none() { 1.0 } else { 1.0 - (1.0 - (t / 0.32).min(1.0)).powi(4) };
    let from = p.from.unwrap_or(p.at);
    let (x, y) = (r.x + from.0 + (p.at.0 - from.0) * glide, r.y + from.1 + (p.at.1 - from.1) * glide);
    st.g.clip(r);
    // Its click, once it has arrived.
    let since = t - if p.from.is_some() { 0.3 } else { 0.05 };
    if p.click && since < 0.55 {
        st.drew_moving = true;
        if since >= 0.0 {
            let v = sway(since, 0.55);
            let (cx, cy, d) = (r.x + p.at.0, r.y + p.at.1, 8.0 * (0.6 + 2.8 * v));
            let ink = C(0.58, 0.4, 1.0, 1.0 - v);
            st.g.circle(cx, cy, d, ink.a(0.18 * ink.3));
            st.g.stroke_round(R::new(cx - d, cy - d, 2.0 * d, 2.0 * d), d, ink, 2.5 * d / 8.0);
        }
    }
    st.drew_moving |= glide < 1.0;
    // An arrow with a white edge (its tip at the point), the name in a tag under it.
    let arrow = [(0.0, 0.0), (0.0, 18.0), (4.6, 13.8), (7.6, 20.4), (10.6, 19.1), (7.7, 12.6), (13.6, 12.6)];
    let at = |dy: f32| arrow.map(|(ax, ay)| (x + ax, y + ay + dy));
    let name = st.agents.now.as_ref().map(|n| n.name.clone()).filter(|n| !n.is_empty()).unwrap_or("Agent".into());
    let w = st.g.text_w(&name, Font::Semi, 11.5).ceil() + 14.0;
    let tag = R::new(x + 9.0, y + 21.0, w, 19.0);
    st.g.shadow(tag, 9.5, 3.0, 1.5, C::black(0.35 * a));
    st.g.shape(&at(1.5), Some(C::black(0.22 * a)), C::black(0.12 * a), 3.0);
    st.g.shape(&at(0.0), Some(POINTER.a(a)), C::white(a), 1.6);
    st.g.round(tag, 9.5, POINTER.a(a));
    st.g.stroke_round(tag, 9.5, C::white(0.85 * a), 1.0);
    st.g.text(&name, R::new(tag.x + 7.0, tag.y, w, tag.h), Font::Semi, 11.5, C::white(a), Align::Left);
    st.g.unclip();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_light_sways_there_and_back() {
        assert!(sway(0.0, 2.0).abs() < 1e-5 && (sway(2.0, 2.0) - 1.0).abs() < 1e-5 && sway(4.0, 2.0).abs() < 1e-5);
        assert!((sway(1.0, 2.0) - 0.5).abs() < 1e-5);
    }
}
