//! Peek: a page opened from a link without a column of its own, in a card over the strip
//! (tsubasa_overlays.mm's layoutPeek and fillHeader, by its numbers). The page is a window of its
//! own under this layer, so the card is drawn round it: whole while it comes and goes, its picture
//! in it, and with a hole for the page once it's there.

use crate::core::{Page, PAGE_CLOSING, PAGE_FOCUSED, PAGE_MINI, PAGE_PEEK, PAGE_VISIBLE};
use crate::draw::{fav_tile, hit, keycaps, keys_w_h, press, wash, I_CLOSE, I_WINDOW};
use crate::gfx::{Align, Font, C, R};
use crate::motion::{self, come_at};
use crate::ui::{self, key, Act};
use crate::win::{Hit, State};
use std::rc::Rc;
use std::time::Instant;

const HEAD: f32 = 34.0;
const INSET: f32 = 6.0;
/// The page's own corners, and the card's.
pub const BODY_RAD: f32 = 12.0;
const RAD: f32 = 16.0;
/// How long the card comes on its own before the page is put in it.
const COMING: f32 = 0.26;

#[derive(Clone, Copy)]
pub struct Peek {
    pub tab: u64,
    /// The middle of the page it came from.
    centre: f32,
    since: Instant,
}

impl State {
    /// The page peeked at, if any.
    pub fn peeked(&self) -> Option<u64> { self.pages.iter().find(|p| p.has(PAGE_PEEK) && !p.has(PAGE_CLOSING)).map(|p| p.id) }

    /// Notes a page that has just come into Peek, and where from.
    pub fn peek_read(&mut self) {
        let now = self.peeked();
        if self.peek.map(|p| p.tab) == now {
            return;
        }
        let there = self.pages.iter().filter(|p| p.has(PAGE_VISIBLE) && !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) && !p.has(PAGE_CLOSING));
        // The page in front is the one peeked at by now: else the widest one on screen.
        let from = there.clone().find(|p| p.has(PAGE_FOCUSED) || self.was_focused == Some(p.id)).or_else(|| there.max_by(|a, b| a.rect.w.total_cmp(&b.rect.w)));
        let centre = from.map(|p| R::from(p.rect)).map_or(self.w / 2.0, |r| (r.x.max(0.0) + r.right().min(self.w)) / 2.0);
        self.peek = now.map(|tab| Peek { tab, centre, since: Instant::now() });
    }

    /// The card, over the page it came from and inside the window.
    fn peek_card(&self) -> R {
        let (w, band) = ((self.w - 80.0).min(1040.0), self.look.band);
        let (top, bottom) = if self.look.bar_top != 0 { (band + 24.0, 28.0) } else { (28.0, band + 24.0) };
        let centre = self.peek.map_or(self.w / 2.0, |p| p.centre);
        R::new((centre - w / 2.0).clamp(20.0, (self.w - w - 20.0).max(20.0)).round(), top, w, (self.h - top - bottom).max(200.0))
    }

    /// The page in it.
    pub fn peek_rect(&self) -> R {
        let c = self.peek_card();
        R::new(c.x + INSET, c.y + HEAD, c.w - 2.0 * INSET, c.h - HEAD - INSET)
    }

    /// The card is on its way, without its page.
    pub fn peek_coming(&self) -> bool { !self.calm && self.peek.is_some_and(|p| p.since.elapsed().as_secs_f32() < COMING) }
}

pub fn draw(st: &mut State, pages: &[Page]) {
    let page = pages.iter().find(|p| p.has(PAGE_PEEK) && !p.has(PAGE_CLOSING));
    let (dim, card) = (key("peek/dim"), key("peek"));
    let Some(p) = page else {
        come_at(st, dim, false, 0, motion::DIM, |_| (0.0, 0.0));
        return come_at(st, card, false, 0, motion::PEEK, |_| (0.0, 0.0));
    };
    let coming = st.peek_coming();
    st.drew_moving |= coming;
    let id = p.id;
    come_at(st, dim, true, 0, motion::DIM, |st| {
        let (full, c, body) = (R::new(0.0, 0.0, st.w, st.h), st.peek_card(), st.peek_rect());
        let ink = C(0.016, 0.02, 0.04, 0.38);
        match st.g.hole_geometry(full, body, BODY_RAD).filter(|_| !coming) {
            Some(geom) => unsafe { st.g.ctx.FillGeometry(&geom, st.g.brush(ink), None) },
            None => st.g.fill(full, ink),
        }
        // A click on it closes the card; the page in the card has its own.
        for part in [R::new(0.0, 0.0, st.w, c.y), R::new(0.0, c.bottom(), st.w, st.h - c.bottom()), R::new(0.0, c.y, c.x, c.h), R::new(c.right(), c.y, st.w - c.right(), c.h)] {
            if part.w > 0.0 && part.h > 0.0 {
                hit(st, part, Hit::PeekScrim(id));
                st.over_pages.push(part);
            }
        }
        (0.0, 0.0)
    });
    come_at(st, card, true, id, motion::PEEK, |st| {
        whole(st, p, !coming);
        let c = st.peek_card();
        (c.cx(), c.cy())
    });
    // For when it goes: the page's window is gone by then, so its picture goes with the card.
    if !coming {
        let (hits, over) = (st.hits.len(), st.over_pages.len());
        if let Some(r) = st.g.record() {
            st.g.hush(true);
            whole(st, p, false);
            st.g.hush(false);
            let list = st.g.recorded(r);
            motion::leave_as(st, card, list);
        }
        st.hits.truncate(hits);
        st.over_pages.truncate(over);
    }
}

/// The card and its header, round a hole for the page or with the page's picture.
fn whole(st: &mut State, p: &Page, hole: bool) {
    let (c, body) = (st.peek_card(), st.peek_rect());
    let shape = if hole { st.g.hole_geometry(R::new(0.0, 0.0, st.w, st.h), body, BODY_RAD) } else { None };
    if let Some(s) = &shape {
        st.g.push_clip(s, R::new(0.0, 0.0, st.w, st.h));
    }
    st.g.shadow(c, RAD, 20.0, 24.0, C::black(0.5));
    st.g.round(c, RAD, C(0.11, 0.11, 0.12, 1.0));
    st.g.stroke_round(c.inset(0.5, 0.5), RAD - 0.5, C::white(0.14), 1.0);
    if shape.is_some() {
        st.g.pop_layer();
    } else {
        st.g.round(body, BODY_RAD, C(0.16, 0.16, 0.17, 1.0));
        crate::pictures::fill(st, p.id, body, BODY_RAD, 1.0);
    }
    for part in [R::new(c.x, c.y, c.w, HEAD), R::new(c.x, body.bottom(), c.w, INSET), R::new(c.x, body.y, INSET, body.h), R::new(body.right(), body.y, INSET, body.h)] {
        hit(st, part, Hit::PopBody);
        st.over_pages.push(part);
    }
    header(st, p, c);
}

/// The site, and what can be done with it: open it as a page (in the space shown, or another),
/// keep it in a mini window, close it.
fn header(st: &mut State, p: &Page, c: R) {
    let id = p.id;
    let icon = st.fav(id);
    fav_tile(st, R::new(c.x + 12.0, c.y + 9.0, 16.0, 16.0), &p.fav_letter, p.fav_rgb, icon.as_ref(), 1.0);
    let cur = st.current_space();
    let into = st.spaces.get(cur as usize).filter(|s| !s.name.is_empty()).map_or("Open as page".to_string(), |s| format!("Open in {}", s.name));
    let mut x = c.right() - 8.0;
    x = button(st, x, c.y, "peek/close", I_CLOSE, "", &["Esc"], "Close", Rc::new(move |st| st.core.page(id, 3)));
    x = button(st, x, c.y, "peek/mini", I_WINDOW, "Mini window", &["Alt", "Enter"], "Keep it in a small window over every app", Rc::new(move |st| st.core.tab_float(id, 2)));
    if st.spaces.len() > 1 {
        let r = R::new(x - 30.0, c.y + 4.0, 30.0, 26.0);
        x = button(st, x, c.y, "peek/spaces", '\u{E70D}', "", &[], "Open in another space", Rc::new(move |st| {
            let items = st.space_items(Some(cur), move |st, i| st.core.unfloat_into(id, i));
            st.popup_under(items, r);
        }));
    }
    x = button(st, x, c.y, "peek/open", '\u{E8A7}', &into, &["Ctrl", "Enter"], "Give it a column of its own", Rc::new(move |st| st.core.unfloat_into(id, cur)));
    let site = if p.domain.is_empty() { "New page" } else { &p.domain };
    st.g.text(site, R::new(c.x + 36.0, c.y + 9.0, (x - 4.0 - c.x - 36.0).max(40.0), 16.0), Font::Semi, 12.5, C::white(0.95), Align::Left);
}

/// A header's button, ending at `right`; where the next one ends.
#[allow(clippy::too_many_arguments)]
pub fn button(st: &mut State, right: f32, top: f32, name: &str, glyph: char, words: &str, keys: &[&str], tip: &str, f: Act) -> f32 {
    let keys: Vec<String> = keys.iter().map(|k| k.to_string()).collect();
    let tw = if words.is_empty() { 0.0 } else { st.g.text_w(words, Font::Medium, 12.0).ceil() + 1.0 };
    let kw = if keys.is_empty() { 0.0 } else { keys_w_h(st, &keys, 16.0) };
    let w = 8.0 + 18.0 + if tw > 0.0 { tw + 4.0 } else { 0.0 } + if kw > 0.0 { kw + 4.0 } else { 0.0 } + 4.0;
    let r = R::new(right - w, top + 4.0, w, 26.0);
    let h = ui::act_rc(st, r, name, f);
    ui::tip(st, h, tip);
    let z = press(st, r, h, 0.94);
    wash(st, r, 8.0, h, 0.1);
    st.g.icon(glyph, R::new(r.x + 8.0, r.y, 14.0, r.h), 11.5, C::white(0.95));
    if tw > 0.0 {
        st.g.text(words, R::new(r.x + 26.0, r.y, tw + 1.0, r.h), Font::Medium, 12.0, C::white(0.95), Align::Left);
    }
    if kw > 0.0 {
        keycaps(st, &keys, r.right() - 8.0, r.cy(), 16.0, 1.0);
    }
    st.g.unscale(z);
    r.x - 4.0
}
