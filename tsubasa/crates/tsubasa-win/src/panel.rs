//! The command panel (Ctrl+T, Ctrl+L), tsubasa_panel.mm's by its sizes: the field with its scopes,
//! the pinned sites, the results beside a card about the one picked, and the hints you wouldn't
//! guess along the bottom.

use std::rc::Rc;
use std::time::Instant;

use serde_json::json;

use crate::core::*;
use crate::draw::*;
use crate::gfx::{Align, C, Font, R};
use crate::motion::Curve;
use crate::ui::{self, Act, key};
use crate::win::{Focus, Hit, State};

const INPUT_H: f32 = 62.0;
const PINS_H: f32 = 82.0;
const ROW_H: f32 = 42.0;
const GROUP_H: f32 = 28.0;
const FOOTER_H: f32 = 30.0;
const PREVIEW_W: f32 = 300.0;
const RADIUS: f32 = 34.0;
pub const WIDTH: f32 = 840.0;
/// As tall as it gets.
pub const TALLEST: f32 = INPUT_H + 1.0 + PINS_H + 420.0 + FOOTER_H;
/// How the light on the row picked goes to another.
const PICK: Curve = (0.2, 0.9, 0.3, 1.0);

const I_RUN: char = '\u{E751}';
const I_OPEN: char = '\u{E8A7}';
const I_PEEK: char = '\u{E7C4}';
const I_NEW: char = '\u{E78B}';
const I_COPY: char = '\u{E8C8}';
const I_STACK: char = '\u{E8F4}';

fn row_glyph(kind: u32) -> char {
    match kind {
        3 => I_COMMAND,
        5 | 8 => I_SEARCH,
        6 => I_CALC,
        7 => I_HISTORY,
        9 => I_ARCHIVE,
        _ => I_OPEN,
    }
}

fn calc_text(v: f64) -> String {
    if v == v.trunc() && v.abs() < 1e15 { format!("{}", v as i64) } else { format!("{:.10}", v).trim_end_matches('0').trim_end_matches('.').to_string() }
}

/// A visit for the card: "Visited today at 14:32", "Visited Tue 3 Nov 2026 at 09:05".
fn visited(at: f64) -> String {
    use crate::sys;
    let (t, now) = (sys::local(at), sys::now());
    let day = if sys::same_day(&t, &sys::local(now)) {
        "today".to_string()
    } else if sys::same_day(&t, &sys::local(now - 86400.0)) {
        "yesterday".to_string()
    } else {
        sys::date_words(&t, if t.wYear == sys::local(now).wYear { "ddd d MMM" } else { "ddd d MMM yyyy" })
    };
    format!("Visited {day} at {}", sys::time_words(&t))
}

/// A row that shows its site's icon (a site by its name, the top hit for "github", too).
fn is_page(r: &Row) -> bool { matches!(r.kind, 1 | 2 | 7 | 9) || r.kind == 4 && !r.fav_letter.is_empty() }

fn icon_of(st: &mut State, r: &Row) -> Option<windows::Win32::Graphics::Direct2D::ID2D1Bitmap1> {
    if r.kind == 1 {
        return st.fav(r.page);
    }
    if r.detail.starts_with("http") { st.site_icon(&r.detail) } else { None }
}

impl State {
    /// Where the page picked could go, in a menu under its button (Ctrl+M).
    pub fn panel_move(&mut self) {
        let Some((id, space)) = self.rows.get(self.panel.sel as usize).filter(|r| r.kind == 1).map(|r| (r.page, r.space)) else { return };
        let at = self.hits.iter().find(|(_, h)| *h == Hit::Act(key("panel/move"))).map(|x| x.0);
        let Some(at) = at.filter(|_| !self.searching()) else {
            self.core.panel_close();
            return self.open_pop(crate::win::Pop::MoveTo(id));
        };
        let mut to = self.space_items(Some(space), move |st, i| st.core.page_move(id, i));
        to.push(ui::Item::line());
        to.push(ui::Item::new("New space", move |st| {
            let i = st.core.new_space("");
            st.core.page_move(id, i);
        }));
        self.popup_under(to, at);
    }
}

/// The window dims round where the panel is.
pub fn scrim(st: &mut State) -> (f32, f32) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    let (cx, cy) = (st.w / 2.0, st.h * 0.375);
    let reach = (cx * cx + (st.h - cy) * (st.h - cy)).sqrt();
    st.g.radial(full, cx, cy, reach, reach, &[(0.0, C::black(0.10)), (0.6, C::black(0.28)), (1.0, C::black(0.42))]);
    (cx, cy)
}

/// Draws it; gives its middle, which it grows about.
pub fn draw(st: &mut State) -> (f32, f32) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    hit(st, full, Hit::PanelScrim);
    // In a window of its own there's room round it for its shadow, and it's as tall as it gets there.
    let out = st.searching();
    let side = if out { crate::search::MARGIN } else { 12.0 };
    let pw = (st.w - 2.0 * side).min(WIDTH);
    let top = if out { crate::search::MARGIN } else { (st.h * 0.13).min(116.0).round() };
    let rows = st.rows.clone();
    let pins = st.pins.clone();
    let info = st.panel.clone();
    let tall: f32 = 10.0 + rows.iter().map(|r| ROW_H + if r.group.is_some() { GROUP_H } else { 0.0 }).sum::<f32>();
    let fixed = INPUT_H + 1.0 + if info.show_pins { PINS_H } else { 0.0 } + FOOTER_H;
    let room = st.h - top - if out { crate::search::MARGIN } else { 24.0 };
    let ph = (fixed + tall.clamp(340.0, 420.0)).min(room).max(180.0).round();
    let pr = R::new(((st.w - pw) / 2.0).round(), top, pw, ph);
    lift(st, pr, RADIUS, if out { 0.75 } else { 1.8 }, 1.0);
    // Opaque (what's under it may be a page, not Tsubasa's to blur), with the Mac's shade: darkest at
    // the top, lighter towards the bottom.
    st.g.round_vgrad(pr, RADIUS, &[(0.0, C(0.075, 0.075, 0.085, 1.0)), (0.55, C(0.095, 0.095, 0.105, 1.0)), (1.0, C(0.145, 0.145, 0.16, 1.0))]);
    st.g.stroke_round(pr.inset(0.5, 0.5), RADIUS - 0.5, C::white(0.12), 1.0);
    hit(st, pr, Hit::PanelBody);

    input(st, pr);
    st.g.fill(R::new(pr.x + 20.0, pr.y + INPUT_H, pw - 40.0, 1.0), C::white(0.08));
    let mut y = pr.y + INPUT_H + 1.0;
    let mut pin_at = None;
    if info.show_pins {
        pin_at = pins_row(st, R::new(pr.x + 12.0, y, pw - 24.0, PINS_H), &pins, out);
        y += PINS_H;
    }

    // Results beside a card about the one picked.
    let beside = pw >= 640.0;
    let body = (pr.bottom() - FOOTER_H - y).max(0.0);
    let list = R::new(pr.x + 10.0, y, if beside { pw - PREVIEW_W - 22.0 } else { pw - 20.0 }, body);
    results(st, list, &rows);
    if beside {
        let r = R::new(pr.right() - PREVIEW_W - 12.0, y + 6.0, PREVIEW_W, (body - 8.0).max(0.0));
        st.g.round(r, 20.0, C::white(0.05));
        st.g.stroke_round(r.inset(0.25, 0.25), 19.75, C::white(0.07), 0.5);
        // Ctrl+L with the address untouched: the site.
        if info.addr != 0 && rows.first().is_some_and(|r| r.group.as_deref() == Some("This page")) {
            site(st, info.addr, r);
        } else if let Some(row) = rows.get(info.sel as usize) {
            preview(st, info.sel, row, r);
        }
    }
    footer(st, R::new(pr.x, pr.bottom() - FOOTER_H, pw, FOOTER_H));

    match (st.pin_edit, pin_at) {
        (Some(i), Some(at)) => pin_card(st, i, at),
        // (Typing took the row away.)
        (Some(_), None) => st.pin_edit = None,
        _ => {}
    }
    (pr.cx(), pr.cy())
}

/// The field, with what's being searched before it and the scopes after.
fn input(st: &mut State, pr: R) {
    st.g.icon(I_SEARCH, R::new(pr.x + 22.0, pr.y + (INPUT_H - 24.0) / 2.0, 24.0, 24.0), 17.0, C::white(0.55));
    let accent = C::rgb(st.look.accent, 1.0);
    let mut x = pr.x + 56.0;
    let cy = pr.y + INPUT_H / 2.0;
    if let Some(site) = st.site.clone() {
        // Searching one site (Tab on its name): it pops in once.
        if st.panel_chip.as_ref().is_none_or(|(s, _)| *s != site) {
            st.panel_chip = Some((site.clone(), Instant::now()));
        }
        let since = st.panel_chip.as_ref().map_or_else(Instant::now, |c| c.1);
        let k = st.popped(since, 520.0, 24.0);
        let w = st.g.text_w(&site, Font::Semi, 12.5).min(200.0);
        let r = R::new(x, cy - 12.0, 25.0 + w + 10.0, 24.0);
        let z = st.g.scale_about(0.7 + 0.3 * k, r.cx(), r.cy());
        st.g.round(r, 8.0, accent.a(0.22));
        st.g.icon(I_SEARCH, R::new(r.x + 7.0, r.y, 14.0, r.h), 10.0, accent);
        st.g.text(&site, R::new(r.x + 25.0, r.y, w + 1.0, r.h), Font::Semi, 12.5, accent, Align::Left);
        st.g.unscale(z);
        x = r.right() + 10.0;
    } else {
        st.panel_chip = None;
        if st.panel.addr != 0 {
            let p = st.pages.iter().find(|p| p.id == st.panel.addr).cloned();
            let words = match p.as_ref().map(|p| p.domain.as_str()) {
                Some(d) if !d.is_empty() => format!("This page \u{b7} {d}"),
                _ => "This page".into(),
            };
            let w = st.g.text_w(&words, Font::Semi, 11.5).min(200.0);
            let r = R::new(x, cy - 12.0, 26.0 + w + 9.0, 24.0);
            st.g.round(r, 8.0, accent.a(0.16));
            if let Some(p) = p {
                let fav = st.fav(p.id);
                fav_tile(st, R::new(r.x + 7.0, r.y + 5.0, 14.0, 14.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), 1.0);
            }
            st.g.text(&words, R::new(r.x + 26.0, r.y, w + 1.0, r.h), Font::Semi, 11.5, accent, Align::Left);
            x = r.right() + 10.0;
        }
    }
    let mut right = pr.right() - 24.0;
    if st.panel.addr == 0 {
        let names: Vec<String> = ["All", "Pages", "Commands", "History", "Bookmarks"][..if st.can("bookmarks") { 5 } else { 4 }].iter().map(|s| s.to_string()).collect();
        let w = ui::choice_w(st, &names);
        let r = R::new(pr.right() - 16.0 - w, cy - 16.0, w, 32.0);
        ui::segments(st, r, "panel/scope", &names, st.panel.scope as usize, |st, i, r| {
            let h = Hit::PanelScope(i as u32);
            hit(st, r, h);
            h
        });
        right = r.x - 12.0;
    }
    let fr = R::new(x, pr.y + 8.0, (right - x).max(40.0), INPUT_H - 16.0);
    let words = match &st.site {
        Some(site) => format!("Search {site}"),
        None if st.panel.addr != 0 => "Type an address, or search".into(),
        // Next to the scopes there may not be room for all of it.
        None => ["Search pages, commands, or type an address", "Search or type an address"].into_iter().find(|w| st.g.text_w(w, Font::Ui, 22.0) <= fr.w).unwrap_or("Search").into(),
    };
    let field = st.field.clone();
    let focused = st.focus == Focus::Panel;
    draw_field(st, &field, fr, 22.0, &words, focused, Hit::PanelField);
    // The rest of the address, dim after what's typed (with the caret at its end).
    if let Some(rest) = st.completion.clone().filter(|_| !field.has_selection() && !field.chars.is_empty() && field.caret == field.chars.len()) {
        let at = st.g.text_w(&field.text(), Font::Ui, 22.0) + 2.0;
        if fr.w - at >= 24.0 {
            st.g.text(&rest, R::new(fr.x + at, fr.y, fr.w - at, fr.h), Font::Ui, 22.0, C::white(0.36), Align::Left);
        }
    }
}

/// The pinned sites (Ctrl+1 to 9), sharing the row's width, and Add. Gives where the one being edited is.
fn pins_row(st: &mut State, row: R, pins: &[Pin], out: bool) -> Option<R> {
    // (No Add in a window of its own: there's no room for its card.)
    let tiles = pins.len() + usize::from(!out && pins.len() < 9);
    let tw = row.w / tiles.max(1) as f32;
    let mut at = None;
    for i in 0..tiles {
        let r = R::new(row.x + i as f32 * tw + 2.0, row.y + 4.0, tw - 4.0, PINS_H - 8.0);
        let pin = pins.get(i);
        let h = match pin {
            Some(_) => {
                let h = Hit::PanelPin(i as u32);
                hit(st, r, h);
                h
            }
            None => {
                let h = ui::act(st, r, "panel/pin-add", |st| st.edit_pin(u32::MAX));
                ui::tip(st, h, "Pin a site here (Ctrl+1 to Ctrl+9 open them)");
                h
            }
        };
        let z = press(st, r, h, 0.92);
        wash(st, r, 14.0, h, 0.07);
        let well = R::new((r.cx() - 22.0).round(), r.y + 6.0, 44.0, 44.0);
        st.g.round(well, 13.0, C::white(if pin.is_some() { 0.10 } else { 0.04 }));
        st.g.stroke_round(well.inset(0.5, 0.5), 12.5, C::white(if pin.is_some() { 0.08 } else { 0.14 }), 1.0);
        let label = R::new(r.x + 2.0, r.y + 52.0, r.w - 4.0, 16.0);
        if let Some(p) = pin {
            match st.ex.images.get(&format!("icon/{}", p.url)).cloned() {
                Some(b) => st.g.draw_fine(&b, well.inset(10.0, 10.0), 1.0),
                None => {
                    let letter: String = p.name.chars().next().map(|c| c.to_uppercase().collect()).unwrap_or_else(|| "?".into());
                    fav_tile(st, well.inset(9.0, 9.0), &letter, p.rgb, None, 1.0);
                }
            }
            st.g.text(&(i + 1).to_string(), R::new(r.cx() + 23.0, r.y + 4.0, 12.0, 12.0), Font::Mono, 9.0, C::white(0.4), Align::Center);
            st.g.text(&p.name, label, Font::Medium, 11.0, C::white(0.68), Align::Center);
        } else {
            st.g.icon(I_ADD, well, 13.0, C::white(0.55));
            st.g.text("Add", label, Font::Medium, 11.0, C::white(0.45), Align::Center);
        }
        st.g.unscale(z);
        if st.pin_edit == Some(i as u32) {
            at = Some(r);
        }
    }
    at
}

fn results(st: &mut State, list: R, rows: &[Row]) {
    // Where each starts, from the list's top.
    let mut tops = vec![];
    let mut at = 4.0;
    for r in rows {
        if r.group.is_some() {
            at += GROUP_H;
        }
        tops.push(at);
        at += ROW_H;
    }
    let tall = at + 4.0;
    let sel = st.panel.sel as usize;
    let k = key("panel/rows");
    // Another one picked (the arrows, typing): it's brought into view. The wheel goes where it likes.
    let moved = st.panel_seen != Some(st.panel.sel);
    if moved {
        let first = st.panel_seen.is_none();
        st.panel_seen = Some(st.panel.sel);
        let was = if first { 0.0 } else { st.ui.scroll.get(&k).copied().unwrap_or(0.0) };
        if let Some(t) = tops.get(sel) {
            let head = if sel == 0 { *t } else { 6.0 };
            let to = was.min(t - head).max(t + ROW_H + 6.0 - list.h).clamp(0.0, (tall - list.h).max(0.0));
            st.ui.scroll.insert(k, to);
        }
        if first {
            st.unease(k);
            st.unglide(k);
        }
    }
    let at = st.ui.scroll.get(&k).copied().unwrap_or(0.0);
    st.panel_end = st.panel.scope == 3 && at + list.h > tall - 400.0;
    if moved && st.panel_end {
        st.core.panel_more();
    }
    let light = tops.get(sel).map(|t| st.glide(k, *t, 0.16, PICK));
    let rows = rows.to_vec();
    ui::scroll(st, list, "panel/rows", |st, y0| {
        if let Some(t) = light {
            let r = R::new(list.x + 4.0, y0 + t, list.w - 8.0, ROW_H);
            st.g.round(r, 12.0, C::white(0.11));
            st.g.stroke_round(r.inset(0.25, 0.25), 11.75, C::white(0.10), 0.5);
        }
        for (i, r) in rows.iter().enumerate() {
            let y = y0 + tops[i];
            if y > list.bottom() || y + ROW_H < list.y {
                continue;
            }
            if let Some(name) = &r.group {
                st.g.text(name, R::new(list.x + 14.0, y - GROUP_H + 8.0, list.w - 28.0, 18.0), Font::Semi, 12.0, C::white(0.42), Align::Left);
            }
            row(st, i as u32, r, R::new(list.x + 4.0, y, list.w - 8.0, ROW_H));
        }
        y0 + tall
    });
}

fn row(st: &mut State, i: u32, r: &Row, rr: R) {
    let h = Hit::PanelRow(i);
    hit(st, rr, h);
    let z = press(st, rr, h, 0.985);
    let icon = R::new(rr.x + 13.0, rr.cy() - 9.0, 18.0, 18.0);
    if is_page(r) {
        let fav = icon_of(st, r);
        let letter = if r.fav_letter.is_empty() { "\u{b7}" } else { &r.fav_letter };
        fav_tile(st, icon, letter, r.fav_rgb, fav.as_ref(), 1.0);
    } else {
        st.g.icon(row_glyph(r.kind), icon, 13.0, C::white(0.7));
    }
    // At its end: a command's shortcut (on the row picked), the space it's in, or that it's in front.
    let mut right = rr.right() - 12.0;
    let keys = win_keys(&r.keys);
    let end = if !keys.is_empty() && i == st.panel.sel {
        right -= keycaps(st, &keys, right, rr.cy(), 18.0, 1.0) + 10.0;
        None
    } else if r.other_space && !r.space_name.is_empty() {
        Some((r.space_name.as_str(), C::rgb(r.space_rgb, 1.0)))
    } else if r.focused {
        Some(("Focused", C::white(0.38)))
    } else {
        None
    };
    if let Some((words, ink)) = end {
        let w = st.g.text_w(words, Font::Medium, 11.0).ceil() + 1.0;
        st.g.text(words, R::new(right - w, rr.y, w, rr.h), Font::Medium, 11.0, ink, Align::Left);
        right -= w + 10.0;
    }
    let title = if r.kind == 6 { format!("{} = {}", r.title, calc_text(r.value)) } else { r.title.clone() };
    let tx = rr.x + 44.0;
    let tw = (st.g.text_w(&title, Font::Medium, 13.5).ceil() + 1.0).min((right - tx).max(0.0));
    st.g.text(&title, R::new(tx, rr.y, tw, rr.h), Font::Medium, 13.5, C::white(0.95), Align::Left);
    let mut sub = if r.kind == 3 { r.detail.clone() } else { r.sub.clone() };
    if r.asleep {
        sub.push_str(" \u{b7} asleep");
    }
    if r.kind == 7 && r.value > 0.0 {
        sub = format!("{sub} \u{b7} {}", crate::sys::time_words(&crate::sys::local(r.value)));
    }
    let sx = tx + tw + 8.0;
    if right - sx > 12.0 {
        st.g.text(&sub, R::new(sx, rr.y + 0.5, right - sx, rr.h), Font::Ui, 12.0, C::white(0.48), Align::Left);
    }
    st.g.unscale(z);
}

/// One thing to do with the row picked: its icon, its words, its shortcut, whether it's the main one.
struct Do {
    glyph: char,
    words: &'static str,
    keys: &'static str,
    name: &'static str,
    act: Act,
}

fn what(glyph: char, words: &'static str, keys: &'static str, name: &'static str, act: impl Fn(&mut State) + 'static) -> Do { Do { glyph, words, keys, name, act: Rc::new(act) } }

fn preview(st: &mut State, i: u32, r: &Row, c: R) {
    let mut acts: Vec<Do> = vec![];
    let go = move |st: &mut State| st.core.panel_choose(i, false);
    let page = st.all_pages.iter().chain(&st.pages).find(|p| r.kind == 1 && p.id == r.page).cloned();
    match r.kind {
        6 => {
            let v = calc_text(r.value);
            acts.push(what(I_COPY, "Copy", "\u{21b5}", "panel/copy", move |st| {
                crate::sys::set_clipboard_text(st.hwnd, &v);
                st.core.panel_close();
            }));
        }
        3 => acts.push(what(I_RUN, "Run", "\u{21b5}", "panel/run", go)),
        1 => {
            let id = r.page;
            let pinned = page.as_ref().is_some_and(|p| p.has(PAGE_PINNED));
            acts.push(what(I_FORWARD, if r.asleep { "Wake" } else { "Go" }, "\u{21b5}", "panel/go", go));
            acts.push(what(if pinned { I_UNPIN } else { I_PIN }, if pinned { "Unpin" } else { "Pin" }, "Ctrl P", "panel/pin", move |st| st.core.page_do(id, 0)));
            if !r.asleep && !r.focused {
                acts.push(what(I_SLEEP, "Sleep", "Ctrl S", "panel/sleep", move |st| st.core.sleep(id)));
            }
            acts.push(what(I_CLOSE, "Close", "Ctrl \u{232b}", "panel/close", move |st| st.core.page(id, 3)));
            acts.push(what(I_STACK, "Move to\u{2026}", "Ctrl M", "panel/move", |st| st.panel_move()));
        }
        _ => {
            let search = matches!(r.kind, 5 | 8);
            acts.push(what(if search { I_SEARCH } else { I_OPEN }, if r.kind == 9 { "Restore" } else if search { "Search" } else { "Open" }, "\u{21b5}", "panel/open", go));
            // Ctrl+L opens in its page, so a new page is the other way there; Ctrl+T always opens one.
            if r.kind != 9 && st.panel.addr != 0 {
                acts.push(what(I_NEW, "New page", "Ctrl \u{21b5}", "panel/new", move |st| st.core.panel_choose(i, true)));
            }
            if !search {
                acts.push(what(I_PEEK, "Peek", "Shift \u{21b5}", "panel/peek", move |st| drop(st.core.panel_peek(i))));
            }
            if r.kind == 7 {
                acts.push(what(I_DELETE, if st.panel.scope == 4 { "Remove" } else { "Delete" }, "Ctrl \u{232b}", "panel/delete", move |st| st.core.panel_delete(i)));
            }
        }
    }
    // They sit along the bottom, in as many rows as they take; the rest has what's above them.
    let widths: Vec<f32> = acts.iter().map(|a| 30.0 + st.g.text_w(a.words, Font::Semi, 12.0).ceil() + 7.0 + keys_w_h(st, &caps(a.keys), 16.0) + 8.0).collect();
    let mut places = vec![];
    let (mut ax, mut line) = (12.0, 0.0);
    for w in &widths {
        if ax + w > c.w - 12.0 && ax > 12.0 {
            ax = 12.0;
            line += 1.0;
        }
        places.push((ax, line));
        ax += w + 6.0;
    }
    let acts_h = (line + 1.0) * 36.0 - 6.0;
    let floor = c.bottom() - 12.0 - acts_h;
    let clip = R::new(c.x, c.y, c.w, (floor - 4.0 - c.y).max(0.0));
    st.g.clip(clip);
    about(st, r, page.as_ref(), c, acts_h);
    st.g.unclip();
    for ((a, w), (x, line)) in acts.into_iter().zip(widths).zip(places) {
        action(st, a, R::new(c.x + x, floor + line * 36.0, w, 30.0));
    }
}

fn caps(keys: &str) -> Vec<String> { keys.split(' ').map(String::from).collect() }

fn action(st: &mut State, a: Do, r: R) {
    let main = a.keys == "\u{21b5}";
    let h = ui::act_rc(st, r, a.name, a.act);
    let k = st.lit(h);
    let z = press(st, r, h, 0.95);
    let (fill, ink) = if main { (C::rgb(st.look.accent, 0.9 + 0.1 * k), C::rgb(st.look.on_accent, 0.95)) } else { (C::white(0.08 + 0.07 * k), C::white(0.95)) };
    st.g.round(r, 12.0, fill);
    st.g.icon(a.glyph, R::new(r.x + 10.0, r.y + 7.0, 16.0, 16.0), 12.0, ink);
    st.g.text(a.words, R::new(r.x + 30.0, r.y, r.w - 34.0, r.h), Font::Semi, 12.0, ink, Align::Left);
    keycaps_in(st, &caps(a.keys), r.right() - 8.0, r.cy(), 16.0, if main { ink } else { C::white(0.8) });
    st.g.unscale(z);
}

/// What the card says of a row, down to its actions.
fn about(st: &mut State, r: &Row, page: Option<&Page>, c: R, acts_h: f32) {
    let (x, w) = (c.x + 16.0, c.w - 32.0);
    let mut y = c.y + 16.0;
    match r.kind {
        6 => {
            st.g.text(&calc_text(r.value), R::new(x, y + 8.0, w, 50.0), Font::Semi, 40.0, C::white(0.96), Align::Left);
            st.g.text(&r.title, R::new(x, y + 62.0, w, 18.0), Font::Mono, 13.0, C::white(0.5), Align::Left);
        }
        3 => {
            st.g.icon(row_glyph(3), R::new(x, y, 44.0, 44.0), 24.0, C::white(0.75));
            y = words(st, &r.title, &r.detail, x, y + 56.0, w, false);
            let keys = win_keys(&r.keys);
            if !keys.is_empty() {
                let kw = keys_w_h(st, &keys, 26.0);
                keycaps(st, &keys, x + kw, y + 4.0 + 13.0, 26.0, 1.0);
            }
        }
        1 => {
            // The page itself: its last picture (or a fresh one), then how it's doing.
            let shot = R::new(c.x + 10.0, c.y + 10.0, c.w - 20.0, (c.h - 10.0 - 118.0 - acts_h - 24.0).clamp(80.0, 170.0));
            if st.panel_shot != r.page {
                st.panel_shot = r.page;
                if !r.asleep {
                    st.refresh_picture(r.page);
                }
            }
            st.g.round(shot, 14.0, C::white(0.06));
            if !crate::pictures::fill(st, r.page, shot, 14.0, 1.0) {
                let fav = icon_of(st, r);
                fav_tile(st, R::new(shot.cx() - 20.0, shot.cy() - 20.0, 40.0, 40.0), &r.fav_letter, r.fav_rgb, fav.as_ref(), 1.0);
            }
            y = words(st, &r.title, &r.detail, x, shot.bottom() + 12.0, w, true);
            let mut facts = vec![];
            if !r.space_name.is_empty() {
                facts.push(format!("In {}", r.space_name));
            }
            if r.focused {
                facts.push("Focused".into());
            } else if let Some(idle) = page.map(|p| p.idle_s).filter(|s| *s >= 1.0) {
                let m = idle / 60.0;
                facts.push(if m < 1.0 { "Used just now".into() } else if m < 60.0 { format!("Used {} min ago", m as i32) } else { format!("Used {} h ago", (m / 60.0) as i32) });
            }
            if r.asleep {
                facts.push("Asleep".into());
            } else if let Some(mb) = page.map(|p| p.mem_mb).filter(|m| *m > 0) {
                facts.push(format!("{mb} MB"));
            }
            let ink = if r.space_name.is_empty() { C::white(0.5) } else { C::rgb(r.space_rgb, 1.0) };
            st.g.text(&facts.join(" \u{b7} "), R::new(x, y, w, 16.0), Font::Medium, 11.5, ink, Align::Left);
        }
        // A link, a search, a page from history, a pinned site, an archived page.
        _ => {
            let site = matches!(r.kind, 2 | 4 | 7 | 9);
            if site {
                let fav = icon_of(st, r);
                fav_tile(st, R::new(x, y, 44.0, 44.0), if r.fav_letter.is_empty() { "\u{b7}" } else { &r.fav_letter }, r.fav_rgb, fav.as_ref(), 1.0);
            } else {
                st.g.icon(row_glyph(r.kind), R::new(x, y, 44.0, 44.0), 24.0, C::white(0.75));
            }
            y = words(st, &r.title, if r.detail.is_empty() { &r.sub } else { &r.detail }, x, y + 56.0, w, site);
            let fact = R::new(x, y, w, 16.0);
            if r.kind == 9 && !r.space_name.is_empty() {
                st.g.text(&format!("Archived from {}", r.space_name), fact, Font::Medium, 11.5, C::rgb(r.space_rgb, 1.0), Align::Left);
            } else if r.kind == 7 && r.value > 0.0 {
                let mut when = visited(r.value);
                if r.index > 1 {
                    when.push_str(&format!(" \u{b7} {} visits", r.index));
                }
                st.g.text(&when, fact, Font::Medium, 11.5, C::white(0.5), Align::Left);
            }
        }
    }
}

/// A card's title (up to three lines) and detail (up to four, an address two); where the next part goes.
fn words(st: &mut State, title: &str, detail: &str, x: f32, y: f32, w: f32, mono: bool) -> f32 {
    let mut y = y + st.g.text_lines(title, x, y, w, 3, Font::Semi, 16.0, C::white(0.96)) + 6.0;
    if !detail.is_empty() {
        y += if mono { st.g.text_lines(detail, x, y, w, 2, Font::Mono, 11.5, C::white(0.55)) } else { st.g.text_lines(detail, x, y, w, 4, Font::Ui, 12.5, C::white(0.55)) } + 10.0;
    }
    y
}

/// The page's site: its connection, zoom and permissions, changed in place.
fn site(st: &mut State, tab: u64, c: R) {
    let Some(p) = st.pages.iter().find(|p| p.id == tab).cloned() else { return };
    let info = st.ex.site.get(&tab).cloned().unwrap_or_default();
    let (x, w) = (c.x + 16.0, c.w - 32.0);
    let mut y = c.y + 18.0;
    let fav = st.fav(tab);
    fav_tile(st, R::new(x, y, 32.0, 32.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), 1.0);
    st.g.text(if p.domain.is_empty() { "This page" } else { &p.domain }, R::new(c.x + 58.0, y - 1.0, w - 42.0, 20.0), Font::Semi, 15.0, C::white(0.95), Align::Left);
    let secure = info["secure"].as_u64().unwrap_or(if p.url.starts_with("https://") { 1 } else if p.url.starts_with("http://") { 0 } else { 2 });
    let (glyph, said, ink) = match secure {
        1 => ('\u{E72E}', "Secure connection", C::white(0.55)),
        2 => ('\u{E946}', "Tsubasa\u{2019}s own page", C::white(0.55)),
        _ => ('\u{E7BA}', "Not secure", crate::cards::ORANGE),
    };
    st.g.icon(glyph, R::new(c.x + 58.0, y + 20.0, 12.0, 15.0), 10.0, ink);
    st.g.text(said, R::new(c.x + 74.0, y + 19.0, w - 58.0, 16.0), Font::Ui, 11.5, C::white(0.55), Align::Left);
    y += 52.0;
    if st.can("zoom") {
        let z = info["zoom"].as_f64().unwrap_or(100.0).round() as i64;
        st.g.text("Zoom", R::new(x, y, 80.0, 26.0), Font::Medium, 12.5, C::white(0.95), Align::Left);
        let step = |n: i64| -> Act { Rc::new(move |st: &mut State| st.ask_host("zoom", tab, json!({"step": n}))) };
        let mut at = x + w - 28.0;
        small(st, R::new(at, y, 28.0, 26.0), "panel/zoom+", "+", step(1));
        at -= 48.0;
        st.g.text(&format!("{z}%"), R::new(at, y, 48.0, 26.0), Font::Mono, 12.0, C::white(0.95), Align::Center);
        at -= 28.0;
        small(st, R::new(at, y, 28.0, 26.0), "panel/zoom-", "\u{2212}", step(-1));
        if z != 100 {
            small(st, R::new(at - 56.0, y, 50.0, 26.0), "panel/zoom0", "Reset", step(0));
        }
        y += 38.0;
    }
    let perms = info["permissions"].as_array().cloned().unwrap_or_default();
    if perms.is_empty() {
        return;
    }
    st.g.text("PERMISSIONS", R::new(x, y, w, 14.0), Font::Semi, 10.5, C::white(0.28), Align::Left);
    y += 20.0;
    for q in perms {
        if y + 26.0 > c.bottom() - 6.0 {
            break;
        }
        let k = q["key"].as_str().unwrap_or("").to_string();
        st.g.text(q["name"].as_str().unwrap_or(""), R::new(x, y, 92.0, 26.0), Font::Ui, 12.0, C::white(0.95), Align::Left);
        let labels = ["Ask", "Allow", "Block"].map(String::from);
        let now = q["setting"].as_u64().unwrap_or(0) as usize;
        ui::choice(st, R::new(x + 96.0, y, w - 96.0, 26.0), &format!("panel/site/{k}"), &labels, now, Rc::new(move |st, i| st.permit(tab, &k, i)));
        y += 32.0;
    }
}

fn small(st: &mut State, r: R, name: &str, words: &str, act: Act) {
    let h = ui::act_rc(st, r, name, act);
    let k = st.lit(h);
    let z = press(st, r, h, 0.94);
    st.g.round(r, 8.0, C::white(0.07 + 0.07 * k));
    st.g.text(words, r, Font::Medium, 11.5, C::white(0.95), Align::Center);
    st.g.unscale(z);
}

/// The keys you wouldn't guess (no arrows, Enter or Esc), and what they do.
fn footer(st: &mut State, r: R) {
    let tab = ("Tab", if st.completion.is_some() { "complete" } else { "next scope" });
    let mini = st.panel.anywhere == 1;
    let hints: Vec<(&str, &str)> = match (st.panel.anywhere, st.panel.addr) {
        // From anywhere: where links and searches open.
        (1 | 2, _) => vec![("\u{21b5}", if mini { "mini window" } else { "browser" }), ("Ctrl \u{21b5}", if mini { "browser" } else { "mini window" }), ("Alt 1\u{2013}9", "a space"), ("Ctrl 1\u{2013}9", "pinned sites")],
        (_, 0) => vec![tab, ("Ctrl 1\u{2013}9", "pinned sites")],
        _ if st.completion.is_some() => vec![tab, ("Ctrl \u{21b5}", "in a new page")],
        _ => vec![("Ctrl \u{21b5}", "in a new page")],
    };
    let mut x = r.x + 20.0;
    for (keys, words) in hints {
        let keys = caps(keys);
        let kw = keys_w_h(st, &keys, 16.0);
        keycaps(st, &keys, x + kw, r.cy() - 2.0, 16.0, 0.8);
        x += kw + 5.0;
        let w = st.g.text_w(words, Font::Ui, 11.0).ceil() + 1.0;
        st.g.text(words, R::new(x, r.y - 2.0, w, r.h), Font::Ui, 11.0, C::white(0.36), Align::Left);
        x += w + 18.0;
    }
}

/// A pinned site's address and name, on a card under its tile.
fn pin_card(st: &mut State, i: u32, at: R) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    ui::act(st, full, "pin/out", |st| st.pin_done(false));
    let (w, h) = (308.0, 160.0);
    let c = R::new((at.cx() - w / 2.0).clamp(10.0, (st.w - w - 10.0).max(10.0)).round(), at.bottom().min(st.h - h - 10.0).max(10.0), w, h);
    ui::card(st, c, 18.0);
    let new = i as usize >= st.pins.len();
    st.g.text(if new { "Pin a site" } else { "Edit pinned site" }, R::new(c.x + 16.0, c.y + 11.0, w - 32.0, 22.0), Font::Semi, 13.0, C::WHITE, Align::Left);
    ui::edit(st, R::new(c.x + 14.0, c.y + 40.0, w - 28.0, 30.0), "pin/url", None, "Address (github.com)", 13.0, None, None);
    ui::edit(st, R::new(c.x + 14.0, c.y + 76.0, w - 28.0, 30.0), "pin/name", None, "Name (from the address if empty)", 13.0, None, None);
    let r = R::new(c.right() - 14.0 - 84.0, c.bottom() - 42.0, 84.0, 28.0);
    ui::primary(st, r, "pin/save", if new { "Pin" } else { "Save" }, false, Rc::new(|st| st.pin_done(true)));
    ui::button(st, R::new(r.x - 92.0, r.y, 84.0, 28.0), "pin/cancel", "Cancel", true, Rc::new(|st| st.pin_done(false)));
}
