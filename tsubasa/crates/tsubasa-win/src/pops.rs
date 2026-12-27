//! The bar's own popovers, as the Mac's (tsubasa_bar.mm's fillSpaces and fillMemory) by its
//! numbers: the spaces, which a drag puts in another order, and what the pages take in memory.

use crate::core::{Page, PAGE_ASLEEP};
use crate::draw::{fav_tile, hit, keycaps, lift, megabytes, pop_card, press, space_icon, wash, I_ADD, I_DELETE, I_SLEEP};
use crate::gfx::{Align, Font, C, R};
use crate::settings::pop_item;
use crate::ui::{self, key};
use crate::win::{Hit, State};
use std::rc::Rc;

/// What a popover is, small at its top.
pub fn title(st: &State, c: R, words: &str) { st.g.text(words, R::new(c.x + 14.0, c.y + 12.0, c.w - 28.0, 16.0), Font::Semi, 11.0, C::white(0.55), Align::Left) }

/// The line between a popover's parts.
pub fn line(st: &State, c: R, y: f32) { st.g.fill(R::new(c.x + 14.0, y, c.w - 28.0, 1.0), C::white(0.1)) }

/// How far apart the spaces' rows are.
const PITCH: f32 = 42.0;

/// Where a space's row is while the one at `from` is held over `to`.
fn slot(i: usize, from: usize, to: usize) -> usize {
    if i == from {
        to
    } else if from < i && i <= to {
        i - 1
    } else if to <= i && i < from {
        i + 1
    } else {
        i
    }
}

impl State {
    /// A space's row held at `y`: where its top is, and the place it would take.
    fn space_held(&self, from: usize, grab: f32) -> (f32, usize) {
        let top = self.pop_card.y + 34.0;
        let last = self.spaces.len().saturating_sub(1);
        let at = (self.pointer.1 - grab).clamp(top, top + last as f32 * PITCH);
        debug_assert!(from <= last);
        (at, ((at - top) / PITCH).round() as usize)
    }

    /// Let go: the space goes there.
    pub fn space_drop(&mut self, from: u32, grab: f32) {
        let to = self.space_held(from as usize, grab).1 as u32;
        for i in 0..self.spaces.len() {
            self.unglide(key(&format!("pop/space/{i}")));
        }
        if to != from {
            self.core.move_space(from, to);
        }
    }
}

pub fn spaces(st: &mut State) {
    let list = st.spaces.clone();
    let n = list.len();
    let c = pop_card(st, 280.0, 34.0 + n as f32 * PITCH + 10.0 + 60.0 + 8.0);
    title(st, c, "Spaces");
    let top = c.y + 34.0;
    let held = match st.drag {
        Some(crate::win::Drag::Space(i, grab)) if (i as usize) < n => Some((i as usize, st.space_held(i as usize, grab))),
        _ => None,
    };
    // The one held is over the others.
    let order = (0..n).filter(|i| held.is_none_or(|h| h.0 != *i)).chain(held.map(|h| h.0));
    for i in order.collect::<Vec<_>>() {
        let s = &list[i];
        let k = key(&format!("pop/space/{i}"));
        let y = match held {
            Some((from, (at, _))) if from == i => at,
            Some((from, (_, to))) => st.glide(k, top + slot(i, from, to) as f32 * PITCH, 0.18, crate::motion::SMOOTH),
            None => top + i as f32 * PITCH,
        };
        let r = R::new(c.x + 6.0, y, c.w - 12.0, 40.0);
        let h = Hit::PopSpace(i as u32);
        hit(st, r, h);
        let over = held.is_some_and(|h| h.0 == i);
        let z = if over { press(st, r, Hit::None, 1.0) } else { press(st, r, h, 0.98) };
        if over {
            lift(st, r, 9.0, 0.5, 1.0);
            st.g.round(r, 9.0, C(0.25, 0.25, 0.26, 1.0));
        } else {
            if s.current {
                st.g.round(r, 9.0, C::white(0.07));
            }
            wash(st, r, 9.0, h, 0.12);
        }
        let swatch = R::new(r.x + 8.0, r.y + 9.0, 22.0, 22.0);
        st.g.circle(swatch.cx(), swatch.cy(), 11.0, C::rgb(s.swatch, 1.0));
        st.g.icon(space_icon(s.icon), swatch, 11.0, C::WHITE);
        let mut end = r.right() - 10.0 - keycaps(st, &["Alt".into(), (i + 1).to_string()], r.right() - 10.0, r.cy(), 18.0, 1.0);
        // The whole space asleep, but for the page in front.
        let awake = s.pages.saturating_sub(s.asleep);
        let can = awake - u32::from(s.current && awake > 0);
        let nr = R::new(end - 32.0, r.y + 8.0, 26.0, 24.0);
        let nap = small(st, nr, &format!("pop/nap/{i}"), I_SLEEP, can > 0, C::white(0.14), Rc::new(move |st| drop(st.core.sleep_space(i as u32))));
        ui::tip(st, nap, if can > 0 { format!("Sleep {can} {} in this space", if can == 1 { "page" } else { "pages" }) } else { "Nothing to sleep".into() });
        end = nr.x;
        if n > 1 {
            let br = R::new(nr.x - 28.0, r.y + 8.0, 26.0, 24.0);
            let bin = small(st, br, &format!("pop/bin/{i}"), I_DELETE, true, C(1.0, 0.27, 0.23, 0.22), Rc::new(move |st| {
                st.close_pop();
                st.delete_space_ask(i as u32);
            }));
            ui::tip(st, bin, "Delete this space\u{2026}");
            end = br.x;
        }
        let w = end - 4.0 - (r.x + 40.0);
        st.g.text(&s.name, R::new(r.x + 40.0, r.y + 4.0, w, 17.0), Font::Medium, 13.0, C::white(0.95), Align::Left);
        let mut detail = if s.asleep > 0 { format!("{} pages \u{B7} {} asleep", s.pages, s.asleep) } else { format!("{} {}", s.pages, if s.pages == 1 { "page" } else { "pages" }) };
        if s.isolated {
            detail += " \u{B7} own logins";
        }
        if s.unread {
            // Something new there: a dot on the swatch's shoulder.
            st.g.circle(swatch.right() - 2.5, swatch.y + 2.5, 3.5, C::rgb(st.look.accent, 1.0));
            detail += " \u{B7} new";
        }
        st.g.text(&detail, R::new(r.x + 40.0, r.y + 21.0, w, 15.0), Font::Ui, 11.0, C::white(0.55), Align::Left);
        st.g.unscale(z);
    }
    let mut y = top + n as f32 * PITCH;
    line(st, c, y + 4.0);
    y += 10.0;
    for (h, glyph, words) in [(Hit::PopNewSpace, I_ADD, "New space"), (Hit::PopEditSpace(st.current_space()), '\u{E790}', "Theme and icon\u{2026}")] {
        let r = R::new(c.x + 6.0, y, c.w - 12.0, 30.0);
        hit(st, r, h);
        let z = press(st, r, h, 0.98);
        wash(st, r, 9.0, h, 0.08);
        st.g.icon(glyph, R::new(r.x + 10.0, r.y, 18.0, r.h), 12.5, C::white(0.95));
        st.g.text(words, R::new(r.x + 40.0, r.y, r.w - 50.0, r.h), Font::Ui, 13.0, C::white(0.95), Align::Left);
        st.g.unscale(z);
        y += 30.0;
    }
}

/// A row's small button.
fn small(st: &mut State, r: R, name: &str, glyph: char, can: bool, fill: C, f: ui::Act) -> Hit {
    let h = if can { ui::act_rc(st, r, name, f) } else { ui::act(st, r, name, |_| ()) };
    let z = press(st, r, if can { h } else { Hit::None }, 0.9);
    if can {
        let k = st.lit(h);
        st.g.round(r, 8.0, fill.a(fill.3 * k));
    }
    st.g.icon(glyph, r, 11.5, C::white(if can { 0.6 } else { 0.18 }));
    st.g.unscale(z);
    h
}

pub fn memory(st: &mut State) {
    let list = st.spaces.clone();
    let mem = if st.memory_total > 0 { st.memory_total } else { st.core.memory_mb() };
    let mut awake: Vec<Page> = st.all_pages.iter().filter(|p| !p.has(PAGE_ASLEEP)).cloned().collect();
    awake.sort_by_key(|p| std::cmp::Reverse(p.mem_mb));
    awake.truncate(5);
    let w = 320.0;
    let c = pop_card(st, w, 36.0 + list.len() as f32 * 22.0 + 6.0 + 22.0 + if awake.is_empty() { 22.0 } else { awake.len() as f32 * 26.0 } + 6.0 + 42.0);
    title(st, c, "Memory");
    st.g.text(&if mem > 0 { megabytes(mem) } else { "Measuring\u{2026}".into() }, R::new(c.right() - 134.0, c.y + 12.0, 120.0, 16.0), Font::Mono, 11.0, C::white(0.95), Align::Right);
    let mut y = c.y + 36.0;
    let most = list.iter().map(|s| s.awake_mb).max().unwrap_or(0).max(1) as f32;
    for (i, s) in list.iter().enumerate() {
        st.g.text(&s.name, R::new(c.x + 14.0, y, 90.0, 16.0), Font::Medium, 12.0, C::white(0.95), Align::Left);
        let track = R::new(c.x + 108.0, y + 5.0, w - 188.0, 6.0);
        st.g.round(track, 3.0, C::white(0.08));
        let k = st.glide(key(&format!("pop/mem/{i}")), s.awake_mb as f32 / most, 0.3, crate::motion::SMOOTH);
        if k > 0.004 {
            st.g.round(R::new(track.x, track.y, (track.w * k).max(6.0), 6.0), 3.0, C::rgb(s.swatch, 1.0));
        }
        st.g.text(&megabytes(s.awake_mb), R::new(c.right() - 80.0, y, 66.0, 16.0), Font::Mono, 11.0, C::white(0.55), Align::Right);
        y += 22.0;
    }
    y += 6.0;
    st.g.text("Heaviest awake pages", R::new(c.x + 14.0, y, 200.0, 16.0), Font::Semi, 11.0, C::white(0.55), Align::Left);
    y += 22.0;
    if awake.is_empty() {
        st.g.text("Every page is asleep.", R::new(c.x + 14.0, y, w - 28.0, 16.0), Font::Ui, 12.0, C::white(0.55), Align::Left);
        y += 22.0;
    }
    for p in awake {
        let id = p.id;
        let icon = st.fav(id);
        fav_tile(st, R::new(c.x + 14.0, y + 3.0, 16.0, 16.0), &p.fav_letter, p.fav_rgb, icon.as_ref(), 1.0);
        let words = [&p.title, &p.domain].into_iter().find(|t| !t.is_empty()).map_or("New page", |t| t);
        st.g.text(words, R::new(c.x + 38.0, y + 3.0, w - 178.0, 16.0), Font::Ui, 12.0, C::white(0.95), Align::Left);
        st.g.text(&megabytes(p.mem_mb), R::new(c.right() - 140.0, y + 3.0, 62.0, 16.0), Font::Mono, 11.0, C::white(0.55), Align::Right);
        let r = R::new(c.right() - 70.0, y, 56.0, 22.0);
        let h = ui::act(st, r, &format!("pop/sleep/{id}"), move |st| st.core.sleep(id));
        let z = press(st, r, h, 0.94);
        let k = st.lit(h);
        st.g.round(r, 11.0, C::white(0.07 + 0.07 * k));
        st.g.text("Sleep", r, Font::Medium, 11.0, C::white(0.95), Align::Center);
        st.g.unscale(z);
        y += 26.0;
    }
    y += 6.0;
    let r = R::new(c.x + 10.0, y, w - 20.0, 30.0);
    hit(st, r, Hit::PopSleepIdle);
    let z = press(st, r, Hit::PopSleepIdle, 0.98);
    let k = st.lit(Hit::PopSleepIdle);
    st.g.round(r, 9.0, C::white(0.07 + 0.07 * k));
    st.g.icon(I_SLEEP, R::new(r.x + 10.0, r.y, 18.0, r.h), 12.0, C::white(0.95));
    st.g.text("Sleep pages idle over 1 hour", R::new(r.x + 36.0, r.y, r.w - 50.0, r.h), Font::Medium, 12.5, C::white(0.95), Align::Left);
    st.g.unscale(z);
}

/// The layout, a choice a row (the Mac's fillLayout), and everything else there is to set.
pub fn layout(st: &mut State) {
    let l = st.look;
    let words = |t: &[&str]| t.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let rows: [(&str, u32, Vec<String>, u32, &'static [u32]); 4] = [
        ("Spacing", 0, words(&["Tight", "Compact", "Relaxed", "Airy"]), l.spacing, &[0, 1, 2, 3]),
        ("Focus", 2, words(&["Glow", "Hairline", "Lift only"]), l.ring, &[0, 1, 3]),
        ("Folders", 3, words(&["Spine", "Outline"]), l.folders, &[0, 1]),
        ("Tab bar", 4, words(&["Bottom", "Top"]), l.bar_top, &[0, 1]),
    ];
    let w = 340.0;
    let c = pop_card(st, w, 36.0 + rows.len() as f32 * 32.0 + 8.0 + 30.0 + 10.0);
    title(st, c, "Layout");
    let mut y = c.y + 36.0;
    for (label, which, t, now, values) in rows {
        st.g.text(label, R::new(c.x + 14.0, y + 4.0, 74.0, 17.0), Font::Medium, 12.5, C::white(0.95), Align::Left);
        let cur = values.iter().position(|v| *v == now).unwrap_or(0);
        ui::choice(st, R::new(c.x + 88.0, y - 1.0, w - 102.0, 26.0), &format!("layout/{label}"), &t, cur, Rc::new(move |st, i| st.core.set(which, values[i])));
        y += 32.0;
    }
    line(st, c, y + 3.0);
    pop_item(st, R::new(c.x + 6.0, y + 8.0, w - 12.0, 30.0), "layout/all", '\u{E713}', "All settings\u{2026}", Rc::new(|st| st.open_settings("")));
}

#[cfg(test)]
mod tests {
    use super::slot;

    #[test]
    fn the_others_make_room() {
        assert_eq!((0..4).map(|i| slot(i, 0, 2)).collect::<Vec<_>>(), [2, 0, 1, 3]);
        assert_eq!((0..4).map(|i| slot(i, 3, 1)).collect::<Vec<_>>(), [0, 2, 3, 1]);
        assert_eq!((0..3).map(|i| slot(i, 1, 1)).collect::<Vec<_>>(), [0, 1, 2]);
    }
}
