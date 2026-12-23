//! What the two layers show, drawn fresh each frame (immediate mode): every control registers
//! its rectangle and what it does as it's drawn, and the pointer is hit-tested against those.

use std::collections::HashMap;

use crate::core::*;
use crate::gfx::{Align, C, Font, R};
use crate::win::{Drag, Focus, Hit, Pop, Prompt, State};

// Segoe Fluent Icons.
const I_BACK: char = '\u{E72B}';
const I_FORWARD: char = '\u{E72A}';
const I_RELOAD: char = '\u{E72C}';
pub const I_CLOSE: char = '\u{E711}';
const I_MIN: char = '\u{E921}';
const I_MAX: char = '\u{E922}';
const I_RESTORE: char = '\u{E923}';
const I_WIN_CLOSE: char = '\u{E8BB}';
const I_SEARCH: char = '\u{E721}';
const I_PIN: char = '\u{E718}';
const I_UNPIN: char = '\u{E77A}';
const I_SLEEP: char = '\u{E708}';
const I_DOWNLOAD: char = '\u{E896}';
const I_EXTENSIONS: char = '\u{EA86}';
const I_ADD: char = '\u{E710}';
const I_HISTORY: char = '\u{E81C}';
const I_CALC: char = '\u{E8EF}';
const I_LINK: char = '\u{E71B}';
const I_COMMAND: char = '\u{E765}';
const I_VOLUME: char = '\u{E767}';
const I_MUTE: char = '\u{E74F}';
const I_CHECK: char = '\u{E73E}';
const I_UP: char = '\u{E70E}';
const I_DOWN: char = '\u{E70D}';
const I_MEMORY: char = '\u{E9D9}';
const I_ARCHIVE: char = '\u{E7B8}';
const I_EDIT: char = '\u{E70F}';
const I_DELETE: char = '\u{E74D}';
const I_SHIELD: char = '\u{E83D}';
const I_LAYOUT: char = '\u{E9E9}';
const I_FOLDER: char = '\u{E8B7}';
const I_MOVE: char = '\u{E8AB}';

/// The macOS host's icon catalogue (tsubasa_theme.mm: General, Work, Making), index for index.
pub const SPACE_ICONS: [char; 48] = [
    // General: code, house, book, layers, star, heart, bolt, flag, bookmark, tag, folder, tray,
    // archive, paper plane, bell, pin.
    '\u{E943}', '\u{E80F}', '\u{E82D}', '\u{E81E}', '\u{E734}', '\u{EB51}', '\u{E945}', '\u{E7C1}', '\u{E8A4}', '\u{E8EC}', '\u{E8B7}', '\u{E8F1}',
    '\u{E7B8}', '\u{E724}', '\u{EA8F}', '\u{E718}',
    // Work: briefcase, building, bar chart, pie, document, calendar, checklist, list, mail,
    // phone, people, person, money, card, cart, clock.
    '\u{E821}', '\u{E825}', '\u{E9D2}', '\u{EB05}', '\u{E8A5}', '\u{E787}', '\u{E9D5}', '\u{E8FD}', '\u{E715}', '\u{E717}', '\u{E716}', '\u{E77B}',
    '\u{E8C7}', '\u{E8C7}', '\u{E7BF}', '\u{E823}',
    // Making: hammer, wrench, brush, palette, pencil, scissors, camera, photo, film, music, mic,
    // headphones, game, puzzle, cube, terminal.
    '\u{E90F}', '\u{E90F}', '\u{E771}', '\u{E790}', '\u{E70F}', '\u{E8C6}', '\u{E722}', '\u{E91B}', '\u{E714}', '\u{E8D6}', '\u{E720}', '\u{E7F6}',
    '\u{E7FC}', '\u{EA86}', '\u{E81E}', '\u{E756}',
];

pub fn space_icon(i: u32) -> char { SPACE_ICONS[i as usize % SPACE_ICONS.len()] }

/// macOS key symbols as Windows names ("⌘ ⌥ S" → ["Ctrl", "Alt", "S"]).
pub fn win_keys(keys: &str) -> Vec<String> {
    let toks: Vec<&str> = keys.split_whitespace().collect();
    let mut out = vec![];
    for (i, t) in toks.iter().enumerate() {
        let next = toks.get(i + 1).copied().unwrap_or("");
        out.push(
            match *t {
                "⌘" => "Ctrl",
                "⌥" => "Alt",
                "⇧" => "Shift",
                "⌃" => {
                    if next == "⇥" {
                        "Ctrl"
                    } else {
                        "Alt"
                    }
                }
                "⇥" => "Tab",
                "↵" => "Enter",
                "⌫" => "Backspace",
                "⎋" => "Esc",
                other => other,
            }
            .to_string(),
        );
    }
    out
}

fn megabytes(mb: u32) -> String { if mb >= 1000 { format!("{:.1} GB", mb as f32 / 1024.0) } else { format!("{mb} MB") } }

fn width_label(w: u32) -> String {
    if w >= 10000 {
        return format!("{} pt", w - 10000);
    }
    if w >= 1000 {
        return format!("{}%", (w - 1000 + 5) / 10);
    }
    ["⅓", "½", "⅔", "Full"][w.min(3) as usize].to_string()
}

fn hit(st: &mut State, r: R, h: Hit) { st.hits.push((r, h)); }

/// A hue at full colour (0-360), for the hue strip.
fn hue_rgb(h: f32, s: f32, v: f32) -> C {
    let h = (h.rem_euclid(360.0)) / 60.0;
    let c = v * s;
    let x = c * (1.0 - (h % 2.0 - 1.0).abs());
    let (r, g, b) = match h as u32 {
        0 => (c, x, 0.0),
        1 => (x, c, 0.0),
        2 => (0.0, c, x),
        3 => (0.0, x, c),
        4 => (x, 0.0, c),
        _ => (c, 0.0, x),
    };
    let m = v - c;
    C(r + m, g + m, b + m, 1.0)
}

/// A choice of a few, sharing `r`'s width: the one picked filled with the accent.
fn segments(st: &mut State, r: R, labels: &[&str], cur: usize, hits: impl Fn(usize) -> Hit) {
    st.g.round(r, r.h / 2.0, C::white(0.07));
    let w = r.w / labels.len().max(1) as f32;
    for (i, label) in labels.iter().enumerate() {
        let sr = R::new(r.x + i as f32 * w + 2.0, r.y + 2.0, w - 4.0, r.h - 4.0);
        let h = hits(i);
        hit(st, sr, h);
        if i == cur {
            st.g.round(sr, sr.h / 2.0, C::rgb(st.look.accent, 1.0));
        } else {
            button_fill(st, sr, h, sr.h / 2.0);
        }
        let fg = if i == cur { C::rgb(st.look.on_accent, 1.0) } else { C::white(0.8) };
        st.g.text(label, sr, Font::Semi, 11.5, fg, Align::Center);
    }
}

/// A labelled slider (0-1), dragged or clicked; the hue one shows the wheel.
fn slider(st: &mut State, x: f32, y: f32, w: f32, label: &str, v: f32, kind: u32) {
    st.g.text(label, R::new(x, y, 96.0, 24.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
    let track = R::new(x + 100.0, y + 8.0, w - 100.0, 8.0);
    if kind == 0 {
        let n = 36;
        let sw = track.w / n as f32;
        st.g.push_round_clip(track, 4.0);
        for i in 0..n {
            st.g.fill(R::new(track.x + i as f32 * sw, track.y, sw + 0.6, track.h), hue_rgb(i as f32 * 10.0 + 5.0, 0.8, 0.95));
        }
        st.g.pop_layer();
    } else {
        st.g.round(track, 4.0, C::white(0.12));
        st.g.round(R::new(track.x, track.y, track.w * v.clamp(0.0, 1.0), track.h), 4.0, C::rgb(st.look.accent, 0.9));
    }
    let kx = track.x + track.w * v.clamp(0.0, 1.0);
    st.g.circle(kx, track.cy(), 8.0, C::WHITE);
    st.g.circle(kx, track.cy(), 8.5, C::black(0.0));
    hit(st, R::new(track.x - 8.0, y, track.w + 16.0, 24.0), Hit::Slider(kind));
}

/// Glass: the blurred wallpaper under a dark tint (over the wallpaper), or a darker tint alone
/// over pages (what's under them isn't Tsubasa's to blur).
pub fn glass(st: &State, r: R, radius: f32, over_pages: bool, strength: f32) {
    let g = &st.g;
    if !over_pages {
        if let (Some(b), Some(geom)) = (&st.wall_blur, g.round_geometry(r, radius)) {
            g.fill_with_bitmap(&geom, b, R::new(0.0, 0.0, st.w, st.h), false, 1.0);
        }
        // tsubasa_bar.mm: white 0.05 at 30% over white 0.02 at 50%.
        let s = 0.4 * strength;
        g.round_vgrad(r, radius, &[(0.0, C(0.05, 0.05, 0.05, 0.30 + s)), (1.0, C(0.02, 0.02, 0.02, 0.50 + s))]);
    } else {
        g.round(r, radius, C(0.06, 0.06, 0.07, 0.62 + 0.3 * strength));
    }
    // Glass's edge: a light rim, brighter along the top.
    g.stroke_round(r.inset(0.5, 0.5), radius - 0.5, C::white(0.09), 1.0);
    if radius > 2.0 && r.w > 2.0 * radius {
        g.fill(R::new(r.x + radius, r.y + 0.5, r.w - 2.0 * radius, 0.75), C::white(0.06));
    }
}

fn button_fill(st: &State, r: R, h: Hit, radius: f32) {
    if st.hover == h {
        st.g.round(r, radius, C::white(if st.pressed == h { 0.22 } else { 0.13 }));
    }
}

pub fn fav_tile(st: &State, r: R, letter: &str, rgb: Rgb, favicon: Option<&windows::Win32::Graphics::Direct2D::ID2D1Bitmap1>, alpha: f32) {
    let g = &st.g;
    if let Some(b) = favicon {
        g.round(r, r.w * 0.24, C::white(0.92 * alpha));
        let s = r.w * 0.72;
        g.draw_bitmap(b, R::new(r.cx() - s / 2.0, r.cy() - s / 2.0, s, s), alpha, false);
        return;
    }
    g.round(r, r.w * 0.26, C::rgb(rgb, alpha));
    g.text(letter, r, Font::Bold, r.w * 0.52, C::white(alpha), Align::Center);
}

pub fn keycaps(st: &State, keys: &[String], right: f32, cy: f32, h: f32, alpha: f32) -> f32 {
    let g = &st.g;
    let mut x = right;
    for k in keys.iter().rev() {
        let w = (g.text_w(k, Font::Ui, 11.0) + 10.0).max(h);
        x -= w;
        let r = R::new(x, cy - h / 2.0, w, h);
        g.round(r, 5.0, C::white(0.08 * alpha));
        g.stroke_round(r.inset(0.5, 0.5), 4.5, C::white(0.18 * alpha), 1.0);
        g.text(k, r, Font::Ui, 11.0, C::white(0.75 * alpha), Align::Center);
        x -= 4.0;
    }
    right - x
}

// --- Under the pages ---

pub fn back(st: &mut State) {
    let g = &st.g;
    let full = R::new(0.0, 0.0, st.w, st.h);
    if st.fullscreen.is_some() {
        g.fill(full, C::BLACK);
        return;
    }
    match &st.wall {
        Some(b) => g.draw_bitmap(b, full, 1.0, st.wall_nearest),
        None => g.fill(full, C::rgb(st.look.swatch, 1.0)),
    }
    if st.grain_amount > 0.0 {
        if let Some(t) = &st.grain {
            g.tile(t, full, (st.grain_amount * 0.55).min(0.3));
        }
    }
    let rad = st.look.radius;
    for f in &st.folds {
        let r = R::from(f.rect);
        if r.w <= 0.0 {
            continue;
        }
        if f.collapsed {
            // A deck: the folder's pages stacked.
            for i in (1..3).rev() {
                let o = i as f32 * 5.0;
                g.round(R::new(r.x + o, r.y + o, r.w, r.h), rad, C::rgb(f.rgb, 0.25));
            }
            g.round(r, rad, C::rgb(f.rgb, 0.85));
            g.text(&f.name, R::new(r.x + 14.0, r.y + 12.0, r.w - 28.0, 22.0), Font::Semi, 14.0, C::WHITE, Align::Left);
            g.text(
                &format!("{} {}", f.count, if f.count == 1 { "page" } else { "pages" }),
                R::new(r.x + 14.0, r.y + 34.0, r.w - 28.0, 18.0),
                Font::Ui,
                12.0,
                C::white(0.8),
                Align::Left,
            );
        } else if st.look.folders == 1 {
            g.stroke_round(r, rad + st.look.fold_pad, C::rgb(f.rgb, 0.85), 2.0);
        } else {
            g.round(r, rad + st.look.fold_pad, C::rgb(f.rgb, 0.22));
            let spine = st.look.spine.max(3.0);
            g.round(R::new(r.x + rad, r.y + 1.0, r.w - 2.0 * rad, spine), spine / 2.0, C::rgb(f.rgb, 0.9));
        }
    }
    for p in &st.pages {
        if p.has(PAGE_PEEK) || p.has(PAGE_MINI) {
            continue;
        }
        if let Some(r) = st.page_frame(p) {
            shadow(st, r, rad);
        }
    }
}

fn shadow(st: &State, r: R, rad: f32) {
    for i in 1..=7 {
        let f = i as f32;
        let rr = R::new(r.x - f * 1.1, r.y - f * 0.4 + f * 1.3, r.w + f * 2.2, r.h + f * 2.2);
        st.g.round(rr, rad + f, C::black(0.028));
    }
}

// --- Over the pages ---

pub fn front(st: &mut State) {
    let look = st.look;
    let rad = look.radius;
    st.modal = st.panel.open && !st.searching() || st.pop.is_some() || st.switcher.is_some() || st.overview || st.sheet.is_some() || st.import.is_some() || st.chat.shown || st.rewind_shown() || st.files_shown() || st.ui.ask.is_some() || st.boosts.editor.is_some() || st.moving.is_some();
    let full = R::new(0.0, 0.0, st.w, st.h);
    if st.fullscreen.is_some() {
        st.modal = false;
        return;
    }

    crate::cuttings::draw(st);

    // Folder boxes take clicks where pages don't cover them (collapse, expand; right-click names
    // them).
    let folds = st.folds.clone();
    for f in &folds {
        let r = R::from(f.rect);
        if r.w > 0.0 {
            hit(st, r, Hit::Fold(f.id));
        }
    }

    // The pages' corners (the wallpaper over what the column doesn't round), sleeping pages,
    // loading lines.
    let pages = st.pages.clone();
    for p in &pages {
        let Some(r) = st.page_frame(p) else { continue };
        corners(st, p, r, rad);
        if p.has(PAGE_ASLEEP) && !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) {
            asleep_cover(st, p, r, rad);
        }
        if p.loading >= 0.0 && p.loading < 1.0 {
            let w = (r.w - 2.0 * rad).max(0.0) * p.loading.max(0.08);
            st.g.round(R::new(r.x + rad, r.y + 1.0, w, 2.5), 1.25, C::rgb(look.accent, 0.95));
        }
    }

    crate::devtools::drawers(st);

    // The focus ring.
    if let Some(r) = st.ring.filter(|_| look.ring != 3 && !st.modal) {
        let a = C::rgb(look.accent, 1.0);
        match look.ring {
            1 => st.g.stroke_round(r.inset(-1.5, -1.5), rad + 1.5, a.a(0.95), 1.0),
            2 => {
                st.g.stroke_round(r.inset(-2.0, -2.0), rad + 2.0, a.a(0.9), 2.5);
                st.g.stroke_round(r.inset(-4.0, -4.0), rad + 4.0, C::white(0.35), 1.0);
            }
            _ => {
                st.g.stroke_round(r.inset(-4.0, -4.0), rad + 4.0, a.a(0.22), 5.0);
                st.g.stroke_round(r.inset(-2.0, -2.0), rad + 2.0, a.a(0.95), 2.0);
            }
        }
    }

    // Folder names, in the box's top edge.
    for f in &folds {
        let r = R::from(f.rect);
        if f.collapsed || r.w <= 0.0 || f.name.is_empty() {
            continue;
        }
        let w = st.g.text_w(&f.name, Font::Semi, 11.0).min(r.w - 40.0) + 18.0;
        let lr = R::new(r.x + rad + 6.0, (r.y - 9.0).max(st.strip_top() + 2.0), w, 18.0);
        st.g.round(lr, 9.0, C::rgb(f.rgb, 0.95));
        st.g.text(&f.name, lr, Font::Semi, 11.0, C::WHITE, Align::Center);
        hit(st, lr, Hit::Fold(f.id));
    }

    // Each page's right edge, in the gap after it: drag to resize.
    if !st.modal {
        let gap = look.gap.max(6.0);
        for p in &pages {
            if p.has(PAGE_PEEK) || p.has(PAGE_MINI) || p.has(PAGE_CLOSING) || p.has(PAGE_FOLDED) {
                continue;
            }
            let Some(r) = st.page_frame(p) else { continue };
            // With its developer tools beside it there's no gap: a narrow line over both.
            let tools = st.drawer(crate::devtools::Kind::Tools, p).is_some() || st.drawer(crate::devtools::Kind::Side, p).is_some();
            let er = if tools { R::new(r.right() - 3.0, r.y + 48.0, 6.0, (r.h - 96.0).max(10.0)) } else { R::new(r.right(), r.y + 24.0, gap, (r.h - 48.0).max(10.0)) };
            if tools {
                st.over_pages.push(er);
            }
            hit(st, er, Hit::Edge(p.id));
            let active = st.hover == Hit::Edge(p.id) || st.drag == Some(Drag::Edge(p.id, r.x));
            if active {
                let hr = R::new(if tools { r.right() - 2.0 } else { r.right() + gap / 2.0 - 2.0 }, r.cy() - 30.0, 4.0, 60.0);
                st.g.round(hr, 2.0, C::white(0.85));
            }
        }
    }

    // Grips.
    for p in &pages {
        if p.has(PAGE_PEEK) || p.has(PAGE_MINI) || p.has(PAGE_CLOSING) {
            continue;
        }
        if let Some(r) = st.page_frame(p) {
            if r.w > 120.0 {
                grip(st, p, r);
            }
        }
    }

    // Sites asking for permissions: a card under the page's grip.
    for p in &pages {
        if let (Some(prompt), Some(r)) = (st.prompts.get(&p.id).cloned(), st.page_frame(p)) {
            permission_card(st, p.id, &prompt, r);
        }
        if let Some(r) = st.page_frame(p) {
            crate::agents::pointer(st, p.id, r);
            crate::agents::page_card(st, p.id, r);
        }
    }

    // Peek (the mini window draws itself: mini.rs).
    for p in &pages {
        if p.has(PAGE_PEEK) {
            peek(st, p, rad);
        }
    }

    crate::moving::draw(st);
    bar(st);
    crate::cards::hover_link(st);
    crate::pictures::preview(st);

    if st.overview {
        overview(st);
    }
    if st.pop.is_some() {
        popover(st);
    }
    if st.switcher.is_some() {
        switcher(st);
    }
    if st.panel.open && !st.searching() {
        panel(st);
    }
    crate::settings::draw(st);
    crate::chat::draw(st);
    crate::boosts::draw_editor(st);
    crate::import::draw(st);
    crate::cuttings::draw_landing(st);
    crate::rewind::draw(st);
    crate::files::draw(st);
    crate::ui::ask_card(st);
    if let Some((text, _)) = st.toast.clone() {
        let w = st.g.text_w(&text, Font::Semi, 13.0) + 32.0;
        let y = if look.bar_top != 0 { look.band + 16.0 } else { st.h - look.band - 52.0 };
        let r = R::new((st.w - w) / 2.0, y, w, 34.0);
        st.g.round(r, 17.0, C(0.08, 0.08, 0.09, 0.92));
        st.g.text(&text, r, Font::Semi, 13.0, C::WHITE, Align::Center);
    }
    crate::cards::tooltip(st);
    let _ = full;
}

pub fn corners(st: &State, p: &Page, r: R, rad: f32) {
    let g = &st.g;
    let Some(geom) = g.corners_geometry(r, rad) else { return };
    match &st.wall {
        Some(b) => g.fill_with_bitmap(&geom, b, R::new(0.0, 0.0, st.w, st.h), st.wall_nearest, 1.0),
        None => unsafe { g.ctx.FillGeometry(&geom, g.brush(C::rgb(st.look.swatch, 1.0)), None) },
    }
    if p.folder != 0 && !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) {
        if let Some(f) = st.folds.iter().find(|f| f.id == p.folder && !f.collapsed) {
            if st.look.folders == 0 {
                unsafe { g.ctx.FillGeometry(&geom, g.brush(C::rgb(f.rgb, 0.22)), None) };
            }
        }
    }
}

fn asleep_cover(st: &mut State, p: &Page, r: R, rad: f32) {
    // The Mac's cover (tsubasa_strip.mm): the page's last picture under an even dim, a soft round
    // shade behind the words, the title and address in the middle and a capsule saying how to wake it.
    st.g.round(r, rad, C(0.09, 0.09, 0.09, 1.0));
    if crate::pictures::fill(st, p.id, r, rad, 0.8) {
        st.g.round(r, rad, C(0.03, 0.03, 0.03, 0.5));
    }
    let g = &st.g;
    g.push_round_clip(r, rad);
    g.radial(r, r.cx(), r.cy(), r.w * 0.71, r.h * 0.71, &[(0.0, C::black(0.36)), (0.5, C::black(0.2)), (1.0, C::black(0.06))]);
    g.pop_layer();
    let w = (r.w - 56.0).clamp(0.0, 640.0);
    let x = r.x + ((r.w - w) / 2.0).round();
    let size = if r.w < 360.0 { 20.0 } else { 26.0 };
    let title = if p.title.is_empty() { if p.domain.is_empty() { "Asleep" } else { &p.domain } } else { &p.title };
    let (title, _) = st.g.fit(title, Font::Semi, size, w);
    let th = size * 1.35;
    let ch = 26.0;
    let hint = "Asleep \u{b7} click or press Enter to wake";
    let hw = st.g.text_w(hint, Font::Medium, 12.0).min((w - 40.0).max(0.0));
    let cw = 12.0 + 14.0 + 6.0 + hw + 13.0;
    let capsule = r.h >= th + 22.0 + ch + 120.0 && r.w >= cw + 24.0;
    let total = th + 6.0 + 18.0 + if capsule { 16.0 + ch } else { 0.0 };
    let mut y = r.y + ((r.h - total) / 2.0).round();
    let g = &st.g;
    g.text(&title, R::new(x, y, w, th), Font::Semi, size, C::WHITE, Align::Center);
    y += th + 6.0;
    g.text(&p.domain, R::new(x, y, w, 18.0), Font::Medium, 13.0, C::white(0.62), Align::Center);
    y += 18.0 + 16.0;
    if capsule {
        let hover = st.hover == Hit::Asleep(p.id);
        let c = R::new(r.x + ((r.w - cw) / 2.0).round(), y, cw, ch);
        g.round(c, ch / 2.0, C::white(if hover { 0.16 } else { 0.10 }));
        g.stroke_round(c.inset(0.25, 0.25), ch / 2.0 - 0.25, C::white(0.14), 0.5);
        g.icon(I_SLEEP, R::new(c.x + 12.0, c.y, 14.0, c.h), 11.0, C::white(0.78));
        g.text(hint, R::new(c.x + 32.0, c.y, hw + 1.0, c.h), Font::Medium, 12.0, C::white(0.78), Align::Left);
    }
    // The grip's strip stays the grip's.
    let take = R::new(r.x, r.y + 40.0, r.w, r.h - 40.0);
    hit(st, take, Hit::Asleep(p.id));
    st.over_pages.push(take);
}

fn grip(st: &mut State, p: &Page, r: R) {
    let o = st.grips.get(&p.id).copied().unwrap_or(0.0);
    let ease = 1.0 - (1.0 - o) * (1.0 - o);
    let (cw, ch) = (46.0, 18.0);
    let ow = (r.w - 16.0).clamp(60.0, 440.0);
    let oh = 32.0;
    let w = cw + (ow - cw) * ease;
    let h = ch + (oh - ch) * ease;
    let gr = R::new(r.cx() - w / 2.0, r.y + 7.0, w, h);
    let id = p.id;
    let take = gr.inset(-6.0, -5.0);
    hit(st, take, Hit::Grip(id));
    st.over_pages.push(take);
    glass(st, gr, h / 2.0, true, ease * 0.6);
    if ease < 0.35 {
        let a = 1.0 - ease / 0.35;
        if let Some(n) = st.ev.note.clone().filter(|n| n.tab == id) {
            return note(st, gr, &n, a);
        }
        let g = &st.g;
        for i in -1..=1 {
            g.circle(gr.cx() + i as f32 * 6.0, gr.cy(), 1.6, C::white(0.85 * a));
        }
        // Something on it is new since it was last read: a glowing dot.
        if st.news(id) > 0 {
            let (x, y) = (gr.right() - 2.0, gr.y + 2.0);
            g.circle(x, y, 6.5, crate::memory::AMBER.a(0.22 * a));
            g.circle(x, y, 3.5, crate::memory::AMBER.a(a));
        }
        // Its developer tools are open: </> beside the pill, and its console's errors.
        if p.has(PAGE_DEVELOPER) {
            let errors = st.ex.developer.get(&id).and_then(|v| v["errors"].as_u64()).unwrap_or(0);
            let text = if errors > 99 { "99+".to_string() } else { errors.to_string() };
            let tw = if errors > 0 { g.text_w(&text, Font::Semi, 10.0) + 5.0 } else { 0.0 };
            let m = R::new(gr.right() + 5.0, gr.y, 26.0 + tw, gr.h);
            g.round(m, m.h / 2.0, C(0.10, 0.10, 0.11, 0.86 * a));
            g.icon('\u{E943}', R::new(m.x, m.y, 26.0, m.h), 10.0, crate::devtools::COLOUR.a(a));
            if errors > 0 {
                g.text(&text, R::new(m.x + 23.0, m.y, tw, m.h), Font::Semi, 10.0, C(1.0, 0.50, 0.45, a), Align::Left);
            }
        }
        return;
    }
    let a = ((ease - 0.35) / 0.65).clamp(0.0, 1.0);
    let finding = st.find.as_ref().is_some_and(|f| f.tab == id);
    let b = 28.0;
    let cy = gr.y;
    let mut x = gr.x + 6.0;
    let btn = |st: &mut State, x: f32, glyph: char, h: Hit, size: f32| {
        let br = R::new(x, cy + 2.0, b, oh - 4.0);
        hit(st, br, h);
        button_fill(st, br, h, 12.0);
        st.g.icon(glyph, br, size, C::white(0.9 * a));
    };
    if finding {
        find_bar(st, gr, a);
        return;
    }
    // Six dots to drag the page by.
    let handle = R::new(x, cy + 2.0, 18.0, oh - 4.0);
    hit(st, handle, Hit::GripMove(id));
    let ink = C::white(if st.hover == Hit::GripMove(id) { 0.9 } else { 0.55 } * a);
    for i in 0..6 {
        let (cx, cy) = ((i % 2) as f32 - 0.5, (i / 2) as f32 - 1.0);
        st.g.circle(handle.cx() + cx * 5.2, handle.cy() + cy * 5.2, 1.35, ink);
    }
    x += 18.0;
    btn(st, x, I_BACK, Hit::GripBack(id), 12.0);
    x += b;
    btn(st, x, I_FORWARD, Hit::GripForward(id), 12.0);
    x += b;
    btn(st, x, I_RELOAD, Hit::GripReload(id), 12.0);
    x += b + 6.0;
    let right = gr.right() - 4.0;
    let mut rx = right - b;
    btn(st, rx, I_CLOSE, Hit::GripClose(id), 11.0);
    if !p.has(PAGE_FOCUSED) && !p.has(PAGE_ASLEEP) {
        rx -= b;
        btn(st, rx, I_SLEEP, Hit::GripSleep(id), 12.0);
    }
    rx -= b;
    btn(st, rx, if p.has(PAGE_PINNED) { I_UNPIN } else { I_PIN }, Hit::GripPin(id), 12.0);
    let wl = width_label(p.width);
    let ww = st.g.text_w(&wl, Font::Semi, 12.0) + 16.0;
    rx -= ww;
    let wr = R::new(rx, cy + 2.0, ww, oh - 4.0);
    hit(st, wr, Hit::GripWidth(id));
    button_fill(st, wr, Hit::GripWidth(id), 12.0);
    st.g.text(&wl, wr, Font::Semi, 12.0, C::white(0.9 * a), Align::Center);
    // The person's boosts on this page: a wand (red when one no longer works).
    if let Some((_, broken, peeking)) = st.boosts.on_tab(id) {
        rx -= b;
        let br = R::new(rx, cy + 2.0, b, oh - 4.0);
        hit(st, br, Hit::GripBoosts(id));
        button_fill(st, br, Hit::GripBoosts(id), 12.0);
        let ink = if broken { C(1.0, 0.42, 0.38, a) } else { C::white(if peeking { 0.4 } else { 0.9 } * a) };
        st.g.icon('\u{E790}', br, 12.0, ink);
    }
    // How much is new since the page was last read; a click goes to the next.
    let news = st.news(id);
    if news > 0 {
        let count = news.to_string();
        let nw = b + st.g.text_w(&count, Font::Semi, 11.0) + 3.0;
        rx -= nw;
        let nr = R::new(rx, cy + 2.0, nw, oh - 4.0);
        let h = crate::ui::act(st, nr, &format!("news/{id}"), move |st| st.memory_next(id));
        crate::ui::tip(st, h, format!("{news} new since you were last here: click for the next"));
        button_fill(st, nr, h, 12.0);
        st.g.icon('\u{E945}', R::new(nr.x, nr.y, b - 2.0, nr.h), 12.0, crate::memory::AMBER.a(a));
        st.g.text(&count, R::new(nr.x + b - 5.0, nr.y, nw - b + 6.0, nr.h), Font::Semi, 11.0, C::white(0.85 * a), Align::Left);
    }
    let tr = R::new(x, cy, (rx - x - 6.0).max(0.0), oh);
    // The site's name opens its card.
    let sr = R::new(tr.x - 6.0, cy + 2.0, tr.w + 6.0, oh - 4.0);
    hit(st, sr, Hit::GripSite(id));
    button_fill(st, sr, Hit::GripSite(id), 12.0);
    let label = if p.title.is_empty() { p.domain.clone() } else { p.title.clone() };
    let dw = st.g.text_w(&p.domain, Font::Semi, 12.0);
    if !p.domain.is_empty() && dw + 40.0 < tr.w {
        st.g.text(&p.domain, R::new(tr.x, tr.y, dw + 1.0, tr.h), Font::Semi, 12.0, C::white(0.95 * a), Align::Left);
        if label != p.domain {
            st.g.text(&label, R::new(tr.x + dw + 8.0, tr.y, tr.w - dw - 8.0, tr.h), Font::Ui, 12.0, C::white(0.55 * a), Align::Left);
        }
    } else {
        st.g.text(&label, tr, Font::Ui, 12.0, C::white(0.9 * a), Align::Left);
    }
    if p.audio != 0 {
        let _ = (I_VOLUME, I_MUTE);
    }
}

/// Words in the grip for a moment ("Bookmarked"): it opens out to them.
fn note(st: &mut State, grip: R, n: &crate::everyday::Note, a: f32) {
    let k = st.ease(crate::ui::key("note"), 1.0, 14.0);
    let full = st.g.text_w(&n.text, Font::Semi, 12.0) + 46.0;
    let (w, h) = (grip.w + (full - grip.w) * k, grip.h + (30.0 - grip.h) * k);
    let r = R::new(grip.cx() - w / 2.0, grip.y, w, h);
    st.over_pages.push(r);
    st.g.round(r, h / 2.0, C(0.08, 0.08, 0.09, 0.94 * a));
    st.g.stroke_round(r.inset(0.5, 0.5), h / 2.0 - 0.5, C::white(0.12 * a), 1.0);
    if let Some(f) = &n.act {
        let hh = crate::ui::act_rc(st, r, "note/act", f.clone());
        if crate::ui::hover(st, hh) {
            st.g.round(r, h / 2.0, C::white(0.08));
        }
    }
    st.g.clip(r);
    let ink = ((k - 0.4) / 0.6).clamp(0.0, 1.0) * a;
    st.g.icon(n.glyph, R::new(r.cx() - full / 2.0 + 12.0, r.y, 18.0, h), 12.0, C::white(0.8 * ink));
    st.g.text(&n.text, R::new(r.cx() - full / 2.0 + 34.0, r.y, full - 40.0, h), Font::Semi, 12.0, C::white(0.96 * ink), Align::Left);
    st.g.unclip();
}

pub fn find_bar(st: &mut State, gr: R, a: f32) {
    let Some(f) = st.find.as_ref() else { return };
    let (text, count, ordinal) = (f.field.text(), f.count, f.ordinal);
    let field = f.field.clone();
    let b = 28.0;
    let cy = gr.y;
    st.g.icon(I_SEARCH, R::new(gr.x + 6.0, cy, 22.0, gr.h), 11.0, C::white(0.7 * a));
    let right = gr.right() - 4.0;
    let mut rx = right - b;
    for (glyph, h) in [(I_CLOSE, Hit::FindClose), (I_DOWN, Hit::FindNext), (I_UP, Hit::FindPrev)] {
        let br = R::new(rx, cy + 2.0, b, gr.h - 4.0);
        hit(st, br, h);
        button_fill(st, br, h, 12.0);
        st.g.icon(glyph, br, 11.0, C::white(0.9 * a));
        rx -= b;
    }
    let label = if text.is_empty() { String::new() } else { format!("{ordinal}/{count}") };
    let lw = st.g.text_w(&label, Font::Ui, 12.0) + 10.0;
    st.g.text(&label, R::new(rx + b - lw, cy, lw, gr.h), Font::Ui, 12.0, C::white(0.6 * a), Align::Right);
    let fr = R::new(gr.x + 30.0, cy, (rx + b - lw - gr.x - 34.0).max(10.0), gr.h);
    draw_field(st, &field, fr, 13.0, "Find in page", true, Hit::FindField);
}

/// A text field's text, selection and caret in `r`.
pub fn draw_field(st: &mut State, f: &Field_, r: R, size: f32, placeholder: &str, focused: bool, h: Hit) {
    hit(st, r, h);
    let g = &st.g;
    g.clip(r);
    if f.chars.is_empty() {
        g.text(placeholder, r, Font::Ui, size, C::white(0.38), Align::Left);
    }
    let text = f.text();
    let l = g.layout(&text, Font::Ui, size, 100_000.0, r.h);
    let pos = |i: usize| -> f32 {
        let (mut x, mut y) = (0.0f32, 0.0f32);
        let mut m = windows::Win32::Graphics::DirectWrite::DWRITE_HIT_TEST_METRICS::default();
        unsafe {
            let _ = l.HitTestTextPosition(f.utf16_at(i), false, &mut x, &mut y, &mut m);
        }
        x
    };
    let caret_x = pos(f.caret);
    // Keep the caret in view.
    let scroll = crate::win::field_scroll(g, f, r.w, size);
    let x0 = r.x - scroll;
    if f.has_selection() {
        let (a, b) = f.selection();
        let (xa, xb) = (pos(a), pos(b));
        g.round(R::new(x0 + xa, r.cy() - size * 0.7, xb - xa, size * 1.4), 3.0, C(0.35, 0.55, 1.0, 0.45));
    }
    unsafe {
        let _ = l.SetTextAlignment(windows::Win32::Graphics::DirectWrite::DWRITE_TEXT_ALIGNMENT_LEADING);
        g.ctx.DrawTextLayout(windows_numerics::Vector2 { X: x0, Y: r.y }, &l, g.brush(C::WHITE), windows::Win32::Graphics::Direct2D::D2D1_DRAW_TEXT_OPTIONS_NONE);
    }
    if focused {
        g.fill(R::new(x0 + caret_x, r.cy() - size * 0.62, 1.6, size * 1.24), C::white(0.95));
    }
    g.unclip();
    if focused {
        st.place_ime(x0 + caret_x, r.cy() - size * 0.62, size * 1.24);
    }
}

type Field_ = crate::field::Field;

fn peek(st: &mut State, p: &Page, rad: f32) {
    let r = st.peek_rect();
    let id = p.id;
    {
        let full = R::new(0.0, 0.0, st.w, st.h);
        if let Some(geom) = st.g.hole_geometry(full, r, rad) {
            unsafe { st.g.ctx.FillGeometry(&geom, st.g.brush(C::black(0.42)), None) };
        }
        // The scrim takes clicks (it closes the card); the card stays the page's.
        let parts = [
            R::new(0.0, 0.0, st.w, r.y),
            R::new(0.0, r.bottom(), st.w, st.h - r.bottom()),
            R::new(0.0, r.y, r.x, r.h),
            R::new(r.right(), r.y, st.w - r.right(), r.h),
        ];
        for part in parts {
            if part.w > 0.0 && part.h > 0.0 {
                hit(st, part, Hit::PeekScrim(id));
                st.over_pages.push(part);
            }
        }
    }
    // Lifted off what's behind: a soft shadow outside the card and a hairline round it (the card
    // itself is the page's window, under this layer).
    for i in 0..10 {
        let f = 1.25 + i as f32 * 2.5;
        st.g.stroke_round(r.inset(-f, -f), rad + f, C::black(0.16 * (1.0 - i as f32 / 10.0).powi(2)), 2.5);
    }
    st.g.stroke_round(r.inset(-0.5, -0.5), rad + 0.5, C::white(0.22), 1.0);
    // Its header: the title, Open in the space shown (or another), Mini window, Close.
    let cur = st.spaces.iter().position(|s| s.current).unwrap_or(0) as u32;
    let label = st.spaces.get(cur as usize).filter(|s| !s.name.is_empty()).map_or("Open as page".to_string(), |s| format!("Open in {}", s.name));
    let ow = st.g.text_w(&label, Font::Semi, 11.5).min(170.0) + 20.0;
    let mw = st.g.text_w("Mini window", Font::Semi, 11.5) + 20.0;
    let many = st.spaces.len() > 1;
    let title = if p.title.is_empty() { p.domain.clone() } else { p.title.clone() };
    let tw = st.g.text_w(&title, Font::Semi, 12.5).clamp(60.0, 230.0);
    let hw = (14.0 + tw + 14.0 + ow + if many { 24.0 } else { 0.0 } + mw + 36.0).min(st.w - 24.0);
    let hr = R::new((r.x + (r.w - hw) / 2.0).round(), r.y - 36.0, hw, 30.0);
    glass(st, hr, 15.0, true, 0.6);
    let mut x = hr.right() - 32.0;
    let close = R::new(x, hr.y + 3.0, 28.0, hr.h - 6.0);
    hit(st, close, Hit::PeekClose(id));
    button_fill(st, close, Hit::PeekClose(id), 12.0);
    st.g.icon(I_CLOSE, close, 10.0, C::WHITE);
    x -= mw + 2.0;
    let mini = R::new(x, hr.y + 3.0, mw, hr.h - 6.0);
    let h = crate::ui::act(st, mini, "peek/mini", move |st| st.core.tab_float(id, 2));
    crate::ui::tip(st, h, "Keep it in a small window over every app (Alt+Enter)");
    button_fill(st, mini, h, 12.0);
    st.g.text("Mini window", mini, Font::Semi, 11.5, C::WHITE, Align::Center);
    if many {
        x -= 22.0;
        let more = R::new(x, hr.y + 3.0, 22.0, hr.h - 6.0);
        let h = crate::ui::act(st, more, "peek/spaces", move |st| {
            let items = st.space_items(Some(cur), move |st, i| st.core.unfloat_into(id, i));
            st.popup_under(items, more);
        });
        crate::ui::tip(st, h, "Open in another space");
        button_fill(st, more, h, 12.0);
        st.g.icon('\u{E70D}', more, 8.0, C::WHITE);
    }
    x -= ow;
    let open = R::new(x, hr.y + 3.0, ow, hr.h - 6.0);
    hit(st, open, Hit::PeekOpen(id));
    button_fill(st, open, Hit::PeekOpen(id), 12.0);
    st.g.text(&label, open, Font::Semi, 11.5, C::WHITE, Align::Center);
    st.g.text(&title, R::new(hr.x + 14.0, hr.y, (x - hr.x - 22.0).max(10.0), hr.h), Font::Semi, 12.5, C::WHITE, Align::Left);
}

/// Whether dark letters read better on a colour.
pub fn is_light(c: Rgb) -> bool { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b > 0.62 }

// --- The tab bar ---

// The macOS bar's sizes (tsubasa_bar.mm), at the chrome's scale: glass groups 32 pt tall with
// 11 pt corners, 28 pt controls 2 pt inside them with 9 pt corners (concentric).
const GROUP_H: f32 = 32.0;
const GROUP_R: f32 = 11.0;
const ITEM: f32 = 28.0;
const ITEM_R: f32 = 9.0;

/// A control in a bar group: the macOS controls' hover fill (the chrome's foreground at 10%), a
/// little more pressed.
fn item_fill(st: &State, r: R, h: Hit) {
    if st.hover == h {
        st.g.round(r, ITEM_R * st.look.ui, C::white(if st.pressed == h { 0.16 } else { 0.10 }));
    }
}

fn bar(st: &mut State) {
    let look = st.look;
    let ui = look.ui.max(1.0);
    let band = look.band;
    let y0 = st.bar_y();
    let br = R::new(0.0, y0, st.w, band);
    hit(st, br, Hit::Caption);
    let gh = (GROUP_H * ui).round();
    let it = (ITEM * ui).round();
    let gr = (GROUP_R * ui).round();
    let ir = (ITEM_R * ui).round();
    let gy = y0 + ((band - gh) / 2.0).round();
    let iy = gy + 2.0;
    let pad = look.pad;
    let ink = C::white(0.82);

    // Windows' own window buttons, bare at the far right (the macOS bar has its traffic lights
    // bare, outside the groups, too).
    let bw = 46.0;
    let mut wx = st.w - 3.0 * bw;
    // On a light wallpaper they get the groups' glass, or they'd be white on white.
    if st.wall_light[usize::from(look.bar_top == 0)] > 0.55 {
        glass(st, R::new(wx + 2.0, gy, 3.0 * bw - 6.0, gh), gr, false, 0.0);
    }
    for (glyph, h) in [(I_MIN, Hit::Min), (if st.maximized { I_RESTORE } else { I_MAX }, Hit::Max), (I_WIN_CLOSE, Hit::Close)] {
        let r = R::new(wx, y0, bw, band);
        hit(st, r, h);
        if st.hover == h {
            st.g.fill(r, if h == Hit::Close { C(0.77, 0.11, 0.11, 1.0) } else { C::white(0.10) });
        }
        st.g.icon(glyph, r, 10.0, C::white(0.9));
        wx += bw;
    }

    // The right group: extensions, downloads, memory, Search ⌘T, layout.
    let mem = if st.memory_total > 0 { st.memory_total } else { st.core.memory_mb() };
    let mem_label = if mem > 0 { megabytes(mem) } else { String::new() };
    let search_keys = vec!["Ctrl".to_string(), "T".to_string()];
    let caps_h = (17.0 * ui).round();
    let search_w = it + st.g.text_w("Search", Font::Medium, 12.0 * ui) + 8.0 + keys_w_h(st, &search_keys, caps_h) + 6.0;
    let mem_w = if mem_label.is_empty() { 0.0 } else { it + st.g.text_w(&mem_label, Font::Medium, 11.5 * ui) + 10.0 };
    let words = st.bar_shows("searchWords");
    let pins = crate::cards::pinned(st);
    let widths: Vec<(f32, Hit)> = [
        ("extensions", it, Hit::Extensions),
        ("downloads", it, Hit::Downloads),
        ("memory", mem_w, Hit::Memory),
        ("search", if words { search_w } else { it }, Hit::Search),
        ("layout", it, Hit::Settings),
    ]
    .into_iter()
    .filter(|(k, w, _)| *w > 0.0 && st.bar_shows(k))
    .map(|(_, w, h)| (w, h))
    .collect();
    let crash_w = if st.crash.is_some() { it + st.g.text_w("Crash Report", Font::Medium, 12.0 * ui) + 10.0 } else { 0.0 };
    let right_w = 2.0 + if crash_w > 0.0 { crash_w + 2.0 } else { 0.0 } + pins.len() as f32 * (it + 2.0) + widths.iter().map(|(w, _)| w + 2.0).sum::<f32>();
    let rg = R::new(st.w - 3.0 * bw - 8.0 - right_w, gy, right_w, gh);
    if right_w > 4.0 {
        glass(st, rg, gr, false, 0.0);
    }
    let mut x = rg.x + 2.0;
    if crash_w > 0.0 {
        let r = R::new(x, iy, crash_w, it);
        let h = crate::ui::act(st, r, "bar/crash", |st| st.show_crash());
        let orange = C(1.0, 0.62, 0.25, 1.0);
        st.g.round(r, (it / 2.0).min(gr), orange.a(0.2));
        item_fill(st, r, h);
        st.g.icon('\u{E7BA}', R::new(r.x + (8.0 * ui).round(), r.y, (16.0 * ui).round(), r.h), 12.0 * ui, orange);
        st.g.text("Crash Report", R::new(r.x + it, r.y, r.w - it, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
        crate::ui::tip(st, h, "Tsubasa quit unexpectedly: see the report, and send it if you like");
        x += crash_w + 2.0;
    }
    for e in &pins {
        let id = e["id"].as_str().unwrap_or("").to_string();
        let r = R::new(x, iy, it, it);
        let name = format!("pin/{id}");
        let h = crate::ui::act(st, r, &name, move |st| st.extension(&id, 0));
        item_fill(st, r, h);
        let s = (16.0 * ui).round();
        crate::cards::extension_icon(st, e, R::new(r.cx() - s / 2.0, r.cy() - s / 2.0, s, s));
        crate::ui::tip(st, h, e["name"].as_str().unwrap_or(""));
        x += it + 2.0;
    }
    for (w, h) in widths {
        let r = R::new(x, iy, w, it);
        hit(st, r, h);
        item_fill(st, r, h);
        match h {
            Hit::Extensions => st.g.icon(I_EXTENSIONS, r, 13.0 * ui, ink),
            Hit::Downloads => {
                // While something comes down, a ring round the arrow fills with it.
                let going: Vec<f32> = st.ex.downloads.iter().filter(|d| d["state"] == 0).map(|d| d["progress"].as_f64().unwrap_or(0.0).max(0.0) as f32).collect();
                if going.is_empty() {
                    st.g.icon(I_DOWNLOAD, r, 13.0 * ui, ink);
                } else {
                    let part = st.ease(crate::ui::key("downloads/ring"), going.iter().sum::<f32>() / going.len() as f32, 6.0);
                    st.g.arc(r.cx(), r.cy(), 9.5 * ui, 1.0, C::white(0.16), 2.0);
                    st.g.arc(r.cx(), r.cy(), 9.5 * ui, part.max(0.03), C::rgb(look.accent, 1.0), 2.0);
                    st.g.icon(I_DOWNLOAD, r, 8.5 * ui, ink);
                }
            }
            Hit::Settings => st.g.icon(I_LAYOUT, r, 13.0 * ui, ink),
            Hit::Memory => {
                st.g.icon(I_MEMORY, R::new(r.x + (8.0 * ui).round(), r.y, (16.0 * ui).round(), r.h), 12.0 * ui, ink);
                st.g.text(&mem_label, R::new(r.x + it, r.y, r.w - it, r.h), Font::Medium, 11.5 * ui, ink, Align::Left);
            }
            _ if !words => st.g.icon(I_SEARCH, r, 12.0 * ui, ink),
            _ => {
                st.g.icon(I_SEARCH, R::new(r.x + (9.0 * ui).round(), r.y, (14.0 * ui).round(), r.h), 12.0 * ui, ink);
                let lw = st.g.text_w("Search", Font::Medium, 12.0 * ui);
                st.g.text("Search", R::new(r.x + it, r.y, lw + 2.0, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
                let caps_w = keys_w_h(st, &search_keys, caps_h);
                keycaps(st, &search_keys, r.x + it + lw + 8.0 + caps_w, r.cy(), caps_h, 0.9);
            }
        }
        x += w + 2.0;
    }
    let hi = rg.x - 10.0;

    // The space group: its colour with its icon, its name, a chevron.
    let space = st.spaces.iter().find(|s| s.current).cloned().unwrap_or_default();
    let (name, nw) = st.g.fit(&space.name, Font::Semi, 12.5 * ui, 140.0);
    let sbw = it + 2.0 + nw + 6.0 + (14.0 * ui).round();
    let sg = R::new(pad, gy, sbw + 4.0, gh);
    glass(st, sg, gr, false, 0.0);
    let sb = R::new(sg.x + 2.0, iy, sbw, it);
    hit(st, sb, Hit::Space);
    item_fill(st, sb, Hit::Space);
    let sw = (20.0 * ui).round();
    st.g.circle(sb.x + it / 2.0, sb.cy(), sw / 2.0, C::rgb(space.swatch, 1.0));
    st.g.icon(space_icon(space.icon), R::new(sb.x + (it - sw) / 2.0, sb.cy() - sw / 2.0, sw, sw), 9.0 * ui, C::WHITE);
    st.g.text(&name, R::new(sb.x + it + 2.0, sb.y, nw + 2.0, it), Font::Semi, 12.5 * ui, C::white(0.9), Align::Left);
    let cx = sb.x + it + 2.0 + nw + 6.0 - 2.0;
    let chev = C::white(0.55);
    st.g.icon(I_UP, R::new(cx, sb.cy() - 7.5 * ui, (12.0 * ui).round(), 8.0 * ui), 6.5 * ui, chev);
    st.g.icon(I_DOWN, R::new(cx, sb.cy() - 0.5 * ui, (12.0 * ui).round(), 8.0 * ui), 6.5 * ui, chev);
    // Something new in another space: a small dot in its colour on the swatch's shoulder,
    // rimmed so it reads on it.
    if let Some(u) = st.spaces.iter().find(|s| s.unread && !s.current) {
        let d = (7.0 * ui).round();
        let (cx, cy) = (sb.x + (it + sw) / 2.0 - d / 2.0 + 1.5, sb.cy() - sw / 2.0 + d / 2.0 - 1.5);
        st.g.circle(cx, cy, d / 2.0 + 1.5, C(0.1, 0.1, 0.1, 0.9));
        st.g.circle(cx, cy, d / 2.0, C::rgb(u.swatch, 1.0));
    }
    let mut lo = sg.right() + 10.0;
    // What agents are doing, then what plays, right of the space.
    let aw = crate::agents::pill(st, None);
    if aw > 0.0 {
        let r = R::new(lo - 2.0, gy, aw, gh);
        glass(st, r, gr, false, 0.0);
        crate::agents::pill(st, Some(r));
        lo = r.right() + 10.0;
    }
    let pw = crate::cards::player(st, None, st.w < 1000.0);
    let playing = (pw > 0.0).then(|| R::new(lo - 2.0, gy, pw, gh));
    if let Some(r) = playing {
        glass(st, r, gr, false, 0.0);
        crate::cards::player(st, Some(r), st.w < 1000.0);
        lo = r.right() + 10.0;
    }
    let lo = lo;

    // The dock: a favicon per page, the focused one with its title; folders as a label leading
    // their pages in a capsule of the folder's colour (closed: the label alone); a + at the end.
    // Centred in the window between the other groups.
    let pages: Vec<Page> = st.pages.iter().filter(|p| !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) && !p.has(PAGE_CLOSING)).cloned().collect();
    let folds = st.folds.clone();
    let fold_of = |id: u64| folds.iter().find(|f| f.id == id);
    // Folders whose every page is asleep dim like asleep tabs.
    let fold_asleep = |id: u64| pages.iter().filter(|p| p.folder == id).all(|p| p.has(PAGE_ASLEEP));
    let fav = (16.0 * ui).round();
    let slash_w = (12.0 * ui).round();
    enum Slot {
        Rule,
        Gap,
        Chip(u64, String, f32),
        Tab(usize, Option<(String, f32)>, bool),
    }
    let avail = (hi - lo).max(0.0);
    // Every tab with its title (Settings › Layout): as wide as the bar has room for, all of them
    // giving way together; with none left, icons.
    let mut other_max = if look.tab_titles != 0 { 150.0 * ui } else { 0.0 };
    let named = |p: &Page| -> String {
        let t = if !p.title.is_empty() { p.title.as_str() } else if !p.domain.is_empty() { p.domain.as_str() } else { "New page" };
        if look.tab_titles != 0 { crate::titles::tidy(t, &p.domain) } else { t.to_string() }
    };
    if other_max > 0.0 {
        let shown: Vec<f32> = pages
            .iter()
            .filter(|p| !p.has(PAGE_FOCUSED) && !fold_of(p.folder).is_some_and(|f| f.collapsed))
            .map(|p| st.g.text_w(&named(p), Font::Medium, 12.0 * ui))
            .collect();
        let fixed = (it + 2.0) * (pages.len() as f32 + 1.0) + 170.0 * ui + folds.iter().filter(|f| pages.iter().any(|p| p.folder == f.id)).count() as f32 * 90.0 * ui;
        let room = (avail - fixed - 12.0 * shown.len() as f32).max(0.0);
        while other_max >= 24.0 * ui && shown.iter().map(|w| w.min(other_max)).sum::<f32>() > room {
            other_max -= 6.0;
        }
        if other_max < 24.0 * ui {
            other_max = 0.0;
        }
    }
    let mut slots: Vec<(f32, Slot)> = vec![];
    let mut was_pinned = false;
    let mut run = 0u64;
    for (i, p) in pages.iter().enumerate() {
        let pinned = p.has(PAGE_PINNED);
        if was_pinned && !pinned {
            run = 0;
            slots.push((8.0, Slot::Rule));
        }
        was_pinned = pinned;
        if p.folder != run {
            if run != 0 {
                // A gap after a folder's capsule, so the next one's outline doesn't touch it.
                slots.push((2.0, Slot::Gap));
            }
            run = 0;
            if let Some(f) = fold_of(p.folder) {
                run = f.id;
                let name = if f.name.is_empty() { "Folder".to_string() } else { f.name.clone() };
                let (label, lw) = st.g.fit(&name, if f.collapsed { Font::Medium } else { Font::Semi }, 11.5 * ui, (90.0 * ui).round());
                let w = (25.0 * ui).round() + lw + (7.0 * ui).round();
                slots.push((2.0, Slot::Gap));
                slots.push((w + 2.0, Slot::Chip(f.id, label, lw)));
            }
        }
        if fold_of(p.folder).is_some_and(|f| f.collapsed) {
            continue;
        }
        let focused = p.has(PAGE_FOCUSED);
        let away = focused && p.has(PAGE_PIN_AWAY);
        let label = (focused || other_max > 0.0).then(|| st.g.fit(&named(p), Font::Medium, 12.0 * ui, if focused { 150.0 } else { other_max }));
        let w = label.as_ref().map_or(it, |(_, tw)| it + if away { slash_w } else { 0.0 } + 6.0 + tw + 6.0);
        slots.push((w + 2.0, Slot::Tab(i, label, away)));
    }
    let more_w = it + 8.0;
    let plus_w = it + 2.0;
    let width = |a: usize, b: usize, more: bool| 2.0 + slots[a..b].iter().map(|s| s.0).sum::<f32>() + if more { more_w } else { 0.0 } + plus_w;
    // Too many to show: a run of them that keeps the page in front (the Mac's dock scrolls to it),
    // giving up the side farther from it first; "+N" for the rest.
    let front = slots.iter().position(|s| matches!(&s.1, Slot::Tab(i, ..) if pages[*i].has(PAGE_FOCUSED))).unwrap_or(0);
    let (mut a, mut b) = (0, slots.len());
    let mut total = width(a, b, false);
    while total > avail && b - a > 1 {
        if b - 1 > front { b -= 1 } else { a += 1 }
        total = width(a, b, true);
    }
    let dx = ((st.w - total) / 2.0).round().clamp(lo, (hi - total).max(lo));
    let dg = R::new(dx, gy, total, gh);
    glass(st, dg, gr, false, 0.0);
    // The folders' capsules first, under their pages.
    {
        let mut x = dg.x + 2.0;
        let mut open: Option<(u64, f32)> = None;
        let close = |st: &mut State, open: &mut Option<(u64, f32)>, end: f32| {
            if let Some((fid, start)) = open.take() {
                if let Some(f) = folds.iter().find(|f| f.id == fid) {
                    let a = if fold_asleep(fid) { 0.5 } else { 1.0 };
                    let r = R::new(start, iy, end - start, it);
                    st.g.round(r, ir, C::rgb(f.rgb, (if f.collapsed { 0.08 } else { 0.3 }) * a));
                    st.g.stroke_round(r.inset(0.5, 0.5), ir - 0.5, C::rgb(f.rgb, (if f.collapsed { 0.3 } else { 0.65 }) * a), 1.0);
                }
            }
        };
        for (w, slot) in &slots[a..b] {
            match slot {
                Slot::Rule | Slot::Gap => close(st, &mut open, x),
                Slot::Chip(fid, ..) => {
                    close(st, &mut open, x);
                    open = Some((*fid, x - 2.0));
                }
                Slot::Tab(i, ..) => {
                    if open.is_some_and(|(f, _)| f != pages[*i].folder) {
                        close(st, &mut open, x);
                    }
                }
            }
            x += w;
        }
        close(st, &mut open, x);
    }
    // The lens under the page in front's tab, gliding from the last one; tabs ease to their places.
    {
        let (dt, k) = (st.dt, 1.0 - (-st.dt * 22.0).exp());
        let mut at = HashMap::new();
        let mut to = None;
        let mut x = dg.x + 2.0;
        for (w, slot) in &slots[a..b] {
            if let Slot::Tab(i, ..) = slot {
                let p = &pages[*i];
                let (mut px, mut pw) = st.dock_at.get(&p.id).copied().unwrap_or((x, w - 2.0));
                px += (x - px) * k;
                pw += (w - 2.0 - pw) * k;
                if (px - x).abs() < 0.3 && (pw - w + 2.0).abs() < 0.3 {
                    (px, pw) = (x, w - 2.0);
                } else {
                    st.drew_moving = true;
                }
                at.insert(p.id, (px, pw));
                if p.has(PAGE_FOCUSED) {
                    to = Some((p.id, px, px + pw));
                }
            }
            x += w;
        }
        st.dock_at = at;
        let mut lens = st.lens;
        if lens.step(to, dt) {
            st.drew_moving = true;
        }
        st.lens = lens;
        if lens.alpha > 0.0 {
            let base = to.map_or(lens.r - lens.l, |(_, l, r)| r - l);
            let squash = ((lens.r - lens.l - base).max(0.0) * 0.025).min(2.5);
            let r = R::new(lens.l, iy + squash, lens.r - lens.l, it - 2.0 * squash);
            // Lit from above: brighter at its top, a hairline rim, a little shadow under it.
            st.g.stroke_round(r.inset(-0.5, -0.5), ir + 0.5, C::black(0.14 * lens.alpha), 1.5);
            st.g.round_vgrad(r, ir, &[(0.0, C::white(0.25 * lens.alpha)), (1.0, C::white(0.14 * lens.alpha))]);
            st.g.stroke_round(r.inset(0.25, 0.25), ir - 0.25, C::white(0.22 * lens.alpha), 0.5);
        }
    }
    let mut x = dg.x + 2.0;
    let mut drawn = 0;
    for (sw_, slot) in &slots[a..b] {
        match slot {
            Slot::Rule => st.g.fill(R::new(x + 3.0, gy + 8.0, 1.0, gh - 16.0), C::white(0.18)),
            Slot::Gap => {}
            Slot::Chip(fid, label, lw) => {
                let Some(f) = fold_of(*fid) else { continue };
                let r = R::new(x, iy, sw_ - 2.0, it);
                let h = Hit::DockFold(*fid);
                hit(st, r, h);
                let a = if fold_asleep(*fid) { 0.5 } else { 1.0 };
                if st.hover == h {
                    st.g.round(r, ir, C::rgb(f.rgb, 0.3 * a));
                }
                let glyph = I_FOLDER;
                st.g.icon(glyph, R::new(r.x + (6.0 * ui).round(), r.y, (16.0 * ui).round(), r.h), 11.0 * ui, C::rgb(f.rgb, a));
                // Closed, the name is in the bar's own colour (only the icon keeps the folder's).
                let (font, ink) = if f.collapsed { (Font::Medium, C::white(0.72 * a)) } else { (Font::Semi, C::rgb(f.rgb, a)) };
                st.g.text(label, R::new(r.x + (25.0 * ui).round(), r.y, lw + 1.0, r.h), font, 11.5 * ui, ink, Align::Left);
            }
            Slot::Tab(i, label, away) => {
                let p = &pages[*i];
                drawn += 1;
                let r = R::new(x, iy, sw_ - 2.0, it);
                let h = Hit::Dock(p.id);
                hit(st, r, h);
                let (ax, aw) = st.dock_at.get(&p.id).copied().unwrap_or((r.x, r.w));
                let r = R::new(ax, r.y, aw, r.h);
                let focused = p.has(PAGE_FOCUSED);
                if st.picked.contains(&p.id) {
                    st.g.round(r, ir, C::rgb(look.accent, 0.22));
                    st.g.stroke_round(r.inset(1.0, 1.0), ir - 1.0, C::rgb(look.accent, 1.0), 2.0);
                } else if st.hover == h || st.hover == Hit::PinBack(p.id) {
                    st.g.round(r, ir, C::white(if focused { 0.04 } else { 0.10 }));
                }
                if p.has(PAGE_DEVELOPER) && !st.picked.contains(&p.id) {
                    st.g.stroke_round(r.inset(0.75, 0.75), ir - 0.75, crate::devtools::COLOUR.a(0.9), 1.5);
                }
                let alpha = if p.has(PAGE_ASLEEP) { 0.5 } else { 1.0 };
                // Pinned and away from its address: "icon /" is a button back to it.
                let mut tx = r.x + it;
                if *away {
                    let pb = R::new(r.x + 2.0, r.y + 2.0, it - 4.0 + slash_w, r.h - 4.0);
                    hit(st, pb, Hit::PinBack(p.id));
                    if st.hover == Hit::PinBack(p.id) {
                        st.g.round(pb, (7.0 * ui).round(), C::white(0.14));
                    }
                    st.g.text("/", R::new(r.x + it - 4.0, r.y, slash_w, r.h), Font::Medium, 13.0 * ui, C::white(0.45), Align::Center);
                    tx += slash_w;
                }
                let fv = st.tabs.get(&p.id).and_then(|t| t.favicon.clone());
                fav_tile(st, R::new(r.x + (it - fav) / 2.0, r.cy() - fav / 2.0, fav, fav), &p.fav_letter, p.fav_rgb, fv.as_ref(), alpha);
                if p.audio == 1 {
                    st.g.circle(r.x + it - 6.0, r.y + 6.0, 2.5, C::rgb(look.accent, alpha));
                }
                if let Some((t, tw)) = label {
                    let ink = C::white(if focused { 0.9 } else { 0.72 } * alpha);
                    st.g.clip(R::new(tx, r.y, (r.right() - tx).max(0.0), r.h));
                    st.g.text(t, R::new(tx, r.y, tw + 1.0, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
                    st.g.unclip();
                }
            }
        }
        x += sw_;
    }
    if let Some(Drag::Tab(id)) = st.drag {
        let before = st.drop_before(id, st.pointer.0);
        let cx = if before == 0 {
            x - 1.0
        } else {
            st.hits.iter().find(|(_, h)| *h == Hit::Dock(before)).map_or(x, |(r, _)| r.x - 1.0)
        };
        st.g.round(R::new(cx - 1.5, iy + 4.0, 3.0, it - 8.0), 1.5, C::rgb(look.accent, 1.0));
        if let Some(p) = pages.iter().find(|p| p.id == id) {
            let ts = 22.0;
            let fv = st.tabs.get(&p.id).and_then(|t| t.favicon.clone());
            fav_tile(st, R::new(st.pointer.0 - ts / 2.0, gy + (gh - ts) / 2.0 - 4.0, ts, ts), &p.fav_letter, p.fav_rgb, fv.as_ref(), 0.85);
        }
    }
    let total_tabs = slots.iter().filter(|s| matches!(s.1, Slot::Tab(..))).count();
    let left = total_tabs - drawn;
    if left > 0 {
        let r = R::new(x, iy, more_w - 2.0, it);
        hit(st, r, Hit::DockMore);
        item_fill(st, r, Hit::DockMore);
        st.g.text(&format!("+{left}"), r, Font::Semi, 12.0 * ui, C::white(0.85), Align::Center);
        x += more_w;
    }
    // + : a new page (Ctrl+T).
    let r = R::new(x, iy, it, it);
    hit(st, r, Hit::DockPlus);
    item_fill(st, r, Hit::DockPlus);
    st.g.icon(I_ADD, r, 11.0 * ui, C::white(0.7));
    if !st.picked.is_empty() {
        pick_bar(st, dg);
    }
    if let Some(r) = playing {
        crate::cards::player_card(st, r);
    }
}

/// A glass bar over the dock while pages are picked: how many, and what to do with them all.
fn pick_bar(st: &mut State, dock: R) {
    let ui = st.look.ui.max(1.0);
    let h = (36.0 * ui).round();
    let pad = (6.0 * ui).round();
    let ink = C::white(0.85);
    let count = format!("{} picked", st.picked.len());
    let cw = st.g.text_w(&count, Font::Semi, 12.0 * ui) + 2.0;
    let acts: [(char, &str, u32); 5] = [(I_FOLDER, "Folder", 0), (I_SLEEP, "Sleep", 1), (I_ARCHIVE, "Archive", 2), (I_MOVE, "Move", 4), (I_CLOSE, "Close", 3)];
    let widths: Vec<f32> = acts.iter().map(|(_, t, _)| (28.0 * ui).round() + st.g.text_w(t, Font::Medium, 12.0 * ui) + 2.0 + (9.0 * ui).round()).collect();
    let bh = h - 2.0 * pad;
    let w = (14.0 * ui).round() + cw + (8.0 * ui).round() + widths.iter().map(|w| w + 2.0).sum::<f32>() + (4.0 * ui).round() + bh + pad;
    let x0 = (dock.cx() - w / 2.0).clamp(8.0, st.w - w - 8.0);
    let y0 = if st.look.bar_top != 0 { dock.bottom() + 10.0 } else { dock.y - 10.0 - h };
    let bar = R::new(x0, y0, w, h);
    glass(st, bar, h / 2.0, true, 0.3);
    hit(st, bar, Hit::PopBody);
    st.over_pages.push(bar);
    let mut x = x0 + (14.0 * ui).round();
    st.g.text(&count, R::new(x, y0, cw, h), Font::Semi, 12.0 * ui, C::white(0.9), Align::Left);
    x += cw + (8.0 * ui).round();
    for ((glyph, title, what), bw) in acts.iter().zip(widths) {
        let r = R::new(x, y0 + pad, bw, bh);
        let hh = Hit::PickDo(*what);
        hit(st, r, hh);
        if st.hover == hh {
            st.g.round(r, (10.0 * ui).round(), C::white(0.12));
        }
        let gc = if *what == 3 { C(1.0, 0.55, 0.5, 1.0) } else { ink };
        st.g.icon(*glyph, R::new(r.x + (8.0 * ui).round(), r.y, (16.0 * ui).round(), r.h), 11.5 * ui, gc);
        st.g.text(title, R::new(r.x + (28.0 * ui).round(), r.y, bw, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
        x += bw + 2.0;
    }
    let d = R::new(x + (4.0 * ui).round(), y0 + pad, bh, bh);
    hit(st, d, Hit::PickDone);
    if st.hover == Hit::PickDone {
        st.g.round(d, bh / 2.0, C::white(0.12));
    }
    st.g.icon(I_CLOSE, d, 10.0 * ui, C::white(0.5));
}

pub fn keys_w_h(st: &State, keys: &[String], h: f32) -> f32 {
    keys.iter().map(|k| (st.g.text_w(k, Font::Ui, 11.0) + 10.0).max(h) + 4.0).sum::<f32>() - 4.0
}


// --- Popovers ---

pub fn pop_card(st: &mut State, w: f32, h: f32) -> R {
    let y = if st.look.bar_top != 0 { st.look.band + 8.0 } else { st.h - st.look.band - 8.0 - h };
    pop_card_at(st, st.pop_anchor, y, w, h)
}

/// The same centred on `cx`, its top at `y` (kept in the window).
pub fn pop_card_at(st: &mut State, cx: f32, y: f32, w: f32, h: f32) -> R {
    let full = R::new(0.0, 0.0, st.w, st.h);
    hit(st, full, Hit::PopScrim);
    let x = (cx - w / 2.0).clamp(10.0, (st.w - w - 10.0).max(10.0));
    let y = y.clamp(8.0, (st.h - h - 8.0).max(8.0));
    let r = R::new(x, y, w, h);
    // A soft shadow, then glass.
    for i in 1..=6 {
        let f = i as f32 * 2.0;
        st.g.round(r.inset(-f, -f), 18.0 + f, C::black(0.03));
    }
    st.g.round(r, 18.0, C(0.09, 0.09, 0.10, 0.97));
    st.g.stroke_round(r.inset(0.5, 0.5), 17.5, C::white(0.10), 1.0);
    hit(st, r, Hit::PopBody);
    r
}

fn pop_row(st: &mut State, r: R, h: Hit) {
    hit(st, r, h);
    button_fill(st, r, h, 10.0);
}

fn popover(st: &mut State) {
    let Some(pop) = st.pop else { return };
    match pop {
        Pop::Spaces => {
            let spaces = st.spaces.clone();
            let rows = spaces.len() as f32 + 1.0;
            let c = pop_card(st, 300.0, 44.0 + rows * 40.0 + 10.0);
            st.g.text("Spaces", R::new(c.x + 18.0, c.y + 10.0, 200.0, 26.0), Font::Semi, 13.5, C::WHITE, Align::Left);
            let mut y = c.y + 42.0;
            for (i, s) in spaces.iter().enumerate() {
                let r = R::new(c.x + 8.0, y, c.w - 16.0, 38.0);
                pop_row(st, r, Hit::PopSpace(i as u32));
                st.g.circle(r.x + 20.0, r.cy(), 11.0, C::rgb(s.swatch, 1.0));
                st.g.icon(space_icon(s.icon), R::new(r.x + 9.0, r.y, 22.0, r.h), 10.0, C::WHITE);
                if s.unread {
                    // Something new there: a dot on the swatch's shoulder.
                    st.g.circle(r.x + 28.0, r.cy() - 8.5, 3.5, C::rgb(st.look.accent, 1.0));
                }
                st.g.text(&s.name, R::new(r.x + 40.0, r.y, r.w - 150.0, r.h), Font::Semi, 13.0, C::WHITE, Align::Left);
                let detail = if s.asleep > 0 { format!("{} · {} asleep", s.pages, s.asleep) } else { format!("{} {}", s.pages, if s.pages == 1 { "page" } else { "pages" }) };
                st.g.text(&detail, R::new(r.right() - 160.0, r.y, 96.0, r.h), Font::Ui, 12.0, C::white(0.5), Align::Right);
                if s.current {
                    st.g.icon(I_CHECK, R::new(r.right() - 58.0, r.y, 24.0, r.h), 12.0, C::rgb(st.look.accent, 1.0));
                }
                let er = R::new(r.right() - 32.0, r.y + 5.0, 28.0, r.h - 10.0);
                hit(st, er, Hit::PopEditSpace(i as u32));
                button_fill(st, er, Hit::PopEditSpace(i as u32), 8.0);
                st.g.icon(I_EDIT, er, 11.0, C::white(if st.hover == Hit::PopEditSpace(i as u32) { 0.95 } else { 0.55 }));
                y += 40.0;
            }
            let r = R::new(c.x + 8.0, y, c.w - 16.0, 38.0);
            pop_row(st, r, Hit::PopNewSpace);
            st.g.icon(I_ADD, R::new(r.x + 9.0, r.y, 22.0, r.h), 12.0, C::white(0.85));
            st.g.text("New space", R::new(r.x + 40.0, r.y, r.w - 60.0, r.h), Font::Semi, 13.0, C::white(0.85), Align::Left);
        }
        Pop::Settings => crate::settings::layout_pop(st),
        Pop::Site(tab) => crate::cards::site_card(st, tab),
        Pop::Downloads => crate::cards::downloads(st),
        Pop::Extensions => crate::cards::extensions(st),
        Pop::Memory => {
            let spaces = st.spaces.clone();
            let mem = if st.memory_total > 0 { st.memory_total } else { st.core.memory_mb() };
            let c = pop_card(st, 320.0, 92.0 + spaces.len() as f32 * 32.0 + 2.0 * 40.0 + 12.0);
            st.g.text("Memory", R::new(c.x + 18.0, c.y + 10.0, 200.0, 26.0), Font::Semi, 13.5, C::WHITE, Align::Left);
            st.g.text(
                &if mem > 0 { format!("Tsubasa uses {}", megabytes(mem)) } else { "Measuring…".into() },
                R::new(c.x + 18.0, c.y + 38.0, c.w - 36.0, 40.0),
                Font::Bold,
                20.0,
                C::WHITE,
                Align::Left,
            );
            let mut y = c.y + 86.0;
            for s in &spaces {
                st.g.circle(c.x + 24.0, y + 16.0, 5.0, C::rgb(s.swatch, 1.0));
                st.g.text(&s.name, R::new(c.x + 38.0, y, 150.0, 32.0), Font::Ui, 12.5, C::white(0.85), Align::Left);
                let d = if s.awake_mb > 0 { megabytes(s.awake_mb) } else { format!("{} asleep", s.asleep) };
                st.g.text(&d, R::new(c.right() - 140.0, y, 122.0, 32.0), Font::Ui, 12.0, C::white(0.55), Align::Right);
                y += 32.0;
            }
            y += 6.0;
            for (label, h) in [("Sleep idle pages", Hit::PopSleepIdle), ("Sleep this space's other pages", Hit::PopSleepSpace)] {
                let r = R::new(c.x + 8.0, y, c.w - 16.0, 36.0);
                pop_row(st, r, h);
                st.g.icon(I_SLEEP, R::new(r.x + 8.0, r.y, 22.0, r.h), 12.0, C::white(0.8));
                st.g.text(label, R::new(r.x + 36.0, r.y, r.w - 50.0, r.h), Font::Semi, 12.5, C::white(0.85), Align::Left);
                y += 40.0;
            }
        }
        Pop::MoveTo(id) => {
            let spaces = st.spaces.clone();
            let here = st.all_pages.iter().find(|p| p.id == id).map(|p| p.space);
            st.pop_anchor = st.w / 2.0;
            let c = pop_card(st, 300.0, 44.0 + spaces.len() as f32 * 40.0 + 8.0);
            st.g.text("Move to", R::new(c.x + 18.0, c.y + 10.0, 200.0, 26.0), Font::Semi, 13.5, C::WHITE, Align::Left);
            let mut y = c.y + 42.0;
            for (i, s) in spaces.iter().enumerate() {
                if Some(i as u32) == here {
                    continue;
                }
                let r = R::new(c.x + 8.0, y, c.w - 16.0, 38.0);
                pop_row(st, r, Hit::PopMove(id, i as u32));
                st.g.circle(r.x + 20.0, r.cy(), 11.0, C::rgb(s.swatch, 1.0));
                st.g.icon(space_icon(s.icon), R::new(r.x + 9.0, r.y, 22.0, r.h), 10.0, C::WHITE);
                st.g.text(&s.name, R::new(r.x + 40.0, r.y, r.w - 60.0, r.h), Font::Semi, 13.0, C::WHITE, Align::Left);
                y += 40.0;
            }
        }
        Pop::Theme(space) => theme_popover(st, space),
        Pop::Folder(_) | Pop::Rename(_) => {
            let rename = matches!(pop, Pop::Rename(_));
            let c = pop_card(st, 320.0, 104.0);
            st.g.text(if rename { "Page name" } else { "Folder name" }, R::new(c.x + 18.0, c.y + 10.0, 200.0, 24.0), Font::Semi, 13.0, C::WHITE, Align::Left);
            let fr = R::new(c.x + 16.0, c.y + 40.0, c.w - 32.0, 32.0);
            st.g.round(fr, 9.0, C::white(0.08));
            let field = st.pop_field.clone();
            let focused = st.focus == Focus::Pop;
            draw_field(st, &field, fr.inset(10.0, 0.0), 14.0, "Name", focused, Hit::PopField);
            st.g.text(if rename { "Enter to rename (empty: its own title), Esc to leave it" } else { "Enter to rename, Esc to leave it" }, R::new(c.x + 18.0, c.y + 76.0, c.w - 36.0, 20.0), Font::Ui, 11.5, C::white(0.45), Align::Left);
        }
        Pop::Logins(..) | Pop::ClearLogins(_) => {
            let (space, title, detail, yes, danger) = match pop {
                Pop::Logins(s, on) => {
                    let sp = st.spaces.get(s as usize).cloned().unwrap_or_default();
                    let pages = if sp.pages == 1 { "Its page reloads".to_string() } else { format!("Its {} pages reload", sp.pages) };
                    if on {
                        (sp.name.clone(), format!("Give {} its own logins?", sp.name), format!("{pages}, signed out of the sites in it until you sign in there."), "Turn On", false)
                    } else {
                        (
                            sp.name.clone(),
                            format!("Use the shared logins in {}?", sp.name),
                            format!("{pages} with the shared logins. This space\u{2019}s own logins are kept for when you turn this on again."),
                            "Turn Off",
                            false,
                        )
                    }
                }
                Pop::ClearLogins(s) => {
                    let sp = st.spaces.get(s as usize).cloned().unwrap_or_default();
                    (
                        sp.name.clone(),
                        format!("Clear {}\u{2019}s own logins?", sp.name),
                        "This signs the space out of every site and deletes the cookies and site data it keeps apart. It can\u{2019}t be undone. The shared logins aren\u{2019}t touched.".to_string(),
                        "Clear",
                        true,
                    )
                }
                _ => unreachable!(),
            };
            let _ = space;
            st.pop_anchor = st.w / 2.0;
            let c = pop_card(st, 420.0, 156.0);
            st.g.text(&title, R::new(c.x + 20.0, c.y + 14.0, c.w - 40.0, 26.0), Font::Semi, 14.0, C::WHITE, Align::Left);
            st.g.text_wrap(&detail, R::new(c.x + 20.0, c.y + 46.0, c.w - 40.0, 60.0), Font::Ui, 12.5, C::white(0.62));
            let yes_w = st.g.text_w(yes, Font::Semi, 13.0) + 36.0;
            let yr = R::new(c.right() - 16.0 - yes_w, c.bottom() - 50.0, yes_w, 34.0);
            let nr = R::new(yr.x - 96.0, yr.y, 88.0, 34.0);
            hit(st, yr, Hit::AskYes);
            hit(st, nr, Hit::AskNo);
            let fill = if danger { C(0.86, 0.2, 0.2, 1.0) } else { C::rgb(st.look.accent, 1.0) };
            st.g.round(yr, 17.0, if st.hover == Hit::AskYes { fill.a(0.85) } else { fill });
            st.g.text(yes, yr, Font::Semi, 13.0, if danger { C::WHITE } else { C::rgb(st.look.on_accent, 1.0) }, Align::Center);
            st.g.round(nr, 17.0, C::white(if st.hover == Hit::AskNo { 0.18 } else { 0.1 }));
            st.g.text("Cancel", nr, Font::Semi, 13.0, C::WHITE, Align::Center);
        }
        Pop::Confirm => {
            let Some((title, space, into_own)) = st.core.pending_move() else {
                st.pop = None;
                return;
            };
            st.pop_anchor = st.w / 2.0;
            let c = pop_card(st, 380.0, 150.0);
            st.g.text(&format!("Move “{title}” to {space}?"), R::new(c.x + 20.0, c.y + 14.0, c.w - 40.0, 26.0), Font::Semi, 14.0, C::WHITE, Align::Left);
            let why = if into_own { "It reloads with that space's own logins." } else { "It reloads with your shared logins." };
            st.g.text(why, R::new(c.x + 20.0, c.y + 44.0, c.w - 40.0, 22.0), Font::Ui, 12.5, C::white(0.6), Align::Left);
            let yes = R::new(c.right() - 104.0, c.bottom() - 50.0, 88.0, 34.0);
            let no = R::new(c.right() - 200.0, c.bottom() - 50.0, 88.0, 34.0);
            hit(st, yes, Hit::ConfirmYes);
            hit(st, no, Hit::ConfirmNo);
            st.g.round(yes, 17.0, C::rgb(st.look.accent, if st.hover == Hit::ConfirmYes { 0.85 } else { 1.0 }));
            st.g.text("Move", yes, Font::Semi, 13.0, C::rgb(st.look.on_accent, 1.0), Align::Center);
            st.g.round(no, 17.0, C::white(if st.hover == Hit::ConfirmNo { 0.18 } else { 0.1 }));
            st.g.text("Cancel", no, Font::Semi, 13.0, C::WHITE, Align::Center);
        }
    }
}

// --- The switcher (Ctrl+Tab) ---

fn switcher(st: &mut State) {
    // The Mac's: a card a page (its picture, top-aligned, its name underneath), on a soft shade
    // over the window (tsubasa_overlays.mm's buildSwitcher).
    let Some(sw) = &st.switcher else { return };
    let (ids, idx) = (sw.ids.clone(), sw.idx);
    let full = R::new(0.0, 0.0, st.w, st.h);
    hit(st, full, Hit::PopScrim);
    st.g.radial(full, st.w / 2.0, st.h / 2.0, st.w * 0.72, st.h * 0.72, &[(0.0, C::black(0.72)), (0.6, C::black(0.5)), (1.0, C::black(0.3))]);
    let gap = 22.0;
    let cw = 286.0f32.min(st.w - 40.0);
    let (ph, lh) = (186.0, 36.0);
    let fit = (((st.w - 80.0 + gap) / (cw + gap)) as usize).max(1);
    let n = ids.len();
    let count = n.min(fit);
    let start = if idx >= count { idx + 1 - count } else { 0 };
    let total = count as f32 * (cw + gap) - gap;
    let (mut x, y) = (((st.w - total) / 2.0).round(), ((st.h - ph - lh) / 2.0).round());
    for (i, id) in ids.iter().enumerate().skip(start).take(count) {
        let Some(p) = st.all_pages.iter().find(|p| p.id == *id).cloned() else { continue };
        let r = R::new(x, y, cw, ph);
        hit(st, R::new(x, y, cw, ph + lh), Hit::Switch(i));
        page_card(st, &p, r, i == idx, if i == idx { 1.0 } else { 0.82 });
        x += cw + gap;
    }
}

/// A page as a card: its picture (or its icon until there's one) in a frame, its name under it.
fn page_card(st: &mut State, p: &Page, r: R, sel: bool, alpha: f32) {
    let rad = 16.0;
    let fav = st.tabs.get(&p.id).and_then(|t| t.favicon.clone());
    let asleep = if p.has(PAGE_ASLEEP) { 0.5 } else { 1.0 };
    st.g.round(r, rad, C(0.16, 0.16, 0.17, 0.9 * alpha));
    if !crate::pictures::fill(st, p.id, r, rad, alpha * asleep) {
        fav_tile(st, R::new(r.cx() - 26.0, r.cy() - 26.0, 52.0, 52.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), asleep);
    }
    if sel {
        st.g.stroke_round(r.inset(1.5, 1.5), rad - 1.5, C::rgb(st.look.accent, 1.0), 3.0);
    } else {
        st.g.stroke_round(r.inset(0.25, 0.25), rad, C::white(0.18), 0.5);
    }
    let title = if !p.title.is_empty() { &p.title } else if !p.domain.is_empty() { &p.domain } else { "New page" };
    let tw = st.g.text_w(title, Font::Semi, 13.0).min(r.w - 26.0);
    let x0 = (r.cx() - (tw + 24.0) / 2.0).round();
    fav_tile(st, R::new(x0, r.bottom() + 9.0, 18.0, 18.0), &p.fav_letter, p.fav_rgb, fav.as_ref(), asleep);
    st.g.text(title, R::new(x0 + 24.0, r.bottom() + 8.0, tw + 2.0, 20.0), Font::Semi, 13.0, C::white(if sel { 1.0 } else { 0.7 }), Align::Left);
}

// --- The command panel (Ctrl+T, Ctrl+L) ---

fn row_glyph(kind: u32) -> Option<char> {
    match kind {
        3 => Some(I_COMMAND),
        4 => Some(I_LINK),
        5 | 8 => Some(I_SEARCH),
        6 => Some(I_CALC),
        7 => Some(I_HISTORY),
        9 => Some(I_ARCHIVE),
        _ => None,
    }
}

fn calc_text(v: f64) -> String {
    if v == v.trunc() && v.abs() < 1e15 { format!("{}", v as i64) } else { format!("{:.10}", v).trim_end_matches('0').trim_end_matches('.').to_string() }
}

pub fn panel(st: &mut State) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    hit(st, full, Hit::PanelScrim);
    // In a window of its own the app under it stays as it is.
    let out = st.searching();
    if !out {
        let reach = (st.w * st.w + st.h * st.h).sqrt() * 0.62;
        st.g.radial(full, st.w / 2.0, st.h * 0.25, reach, reach, &[(0.0, C::black(0.10)), (0.6, C::black(0.28)), (1.0, C::black(0.42))]);
    }
    let pw = (st.w - 48.0).min(800.0);
    let px = (st.w - pw) / 2.0;
    let (top, tall) = if out { (0.0, st.h) } else { (st.strip_top(), st.strip_h()) };
    let py = if out { crate::search::MARGIN } else { top + (tall * 0.11).max(28.0) };
    let input_h = 62.0;
    let pins = st.pins.clone();
    let pins_h = if !pins.is_empty() { 82.0 } else { 0.0 };
    let row_h = 42.0;
    let group_h = 28.0;
    let footer_h = 30.0;
    let rows = st.rows.clone();
    let content_h: f32 = rows.iter().map(|r| row_h + if r.group.is_some() { group_h } else { 0.0 }).sum();
    let max_list = (tall - (py - top) - input_h - pins_h - footer_h - 40.0).max(row_h * 3.0);
    let preview_w = if pw >= 700.0 { 300.0 } else { 0.0 };
    // Room for the preview's actions even with a result or two.
    let min_list = if rows.is_empty() { 0.0 } else if preview_w > 0.0 { (if st.panel.scope >= 3 { 262.0_f32 } else { 230.0 }).min(max_list) } else { row_h };
    let list_h = content_h.min(max_list).max(min_list);
    let ph = input_h + pins_h + list_h + footer_h + if rows.is_empty() { 0.0 } else { 8.0 };
    let pr = R::new(px, py, pw, ph);
    let rad = 34.0;
    for i in 1..=10 {
        let f = i as f32 * 3.0;
        st.g.round(R::new(pr.x - f, pr.y - f + f * 0.5, pr.w + 2.0 * f, pr.h + 2.0 * f), rad + f, C::black(0.026));
    }
    // Opaque (what's under it may be a page, not Tsubasa's to blur), with macOS's shade: darkest at
    // the top, lighter towards the bottom.
    st.g.round_vgrad(pr, rad, &[(0.0, C(0.075, 0.075, 0.085, 1.0)), (0.55, C(0.095, 0.095, 0.105, 1.0)), (1.0, C(0.145, 0.145, 0.16, 1.0))]);
    st.g.stroke_round(pr.inset(0.5, 0.5), rad - 0.5, C::white(0.12), 1.0);
    hit(st, pr, Hit::PanelBody);

    // The field, with the site being searched and the scopes.
    st.g.icon(I_SEARCH, R::new(px + 20.0, py, 26.0, input_h), 17.0, C::white(0.55));
    let mut fx = px + 56.0;
    if let Some(site) = st.site.clone() {
        let w = st.g.text_w(&site, Font::Semi, 13.0) + 22.0;
        let r = R::new(fx, py + (input_h - 28.0) / 2.0, w, 28.0);
        st.g.round(r, 8.0, C::rgb(st.look.accent, 1.0));
        st.g.text(&site, r, Font::Semi, 13.0, C::rgb(st.look.on_accent, 1.0), Align::Center);
        fx += w + 8.0;
    }
    let scopes = ["All", "Pages", "Commands", "History", "Bookmarks"];
    let scopes = &scopes[..if st.can("bookmarks") { 5 } else { 4 }];
    let mut scope_x = pr.right() - 18.0;
    if st.panel.addr == 0 {
        let seg: Vec<f32> = scopes.iter().map(|s| st.g.text_w(s, Font::Semi, 12.0) + 20.0).collect();
        let total: f32 = seg.iter().sum();
        scope_x = pr.right() - 18.0 - total;
        let track = R::new(scope_x - 3.0, py + (input_h - 32.0) / 2.0, total + 6.0, 32.0);
        st.g.round(track, 16.0, C::white(0.06));
        let mut x = scope_x;
        for (i, s) in scopes.iter().enumerate() {
            let r = R::new(x, track.y + 3.0, seg[i], 26.0);
            let h = Hit::PanelScope(i as u32);
            hit(st, r, h);
            if st.panel.scope == i as u32 {
                // The glass lens on the one picked.
                st.g.round(r, 13.0, C::white(0.16));
                st.g.stroke_round(r.inset(0.5, 0.5), 12.5, C::white(0.14), 1.0);
            } else {
                button_fill(st, r, h, 13.0);
            }
            st.g.text(s, r, Font::Semi, 12.0, C::white(if st.panel.scope == i as u32 { 1.0 } else { 0.6 }), Align::Center);
            x += seg[i];
        }
    }
    let field = st.field.clone();
    let placeholder = if st.panel.addr != 0 { "Enter an address" } else if st.site.is_some() { "Search the site" } else { "Search pages, commands, or type an address" };
    // Next to the scopes there may not be room for all of it.
    let placeholder = if placeholder.starts_with("Search pages") && st.g.text_w(placeholder, Font::Ui, 22.0) > scope_x - fx - 14.0 { "Search or type an address" } else { placeholder };
    let focused = st.focus == crate::win::Focus::Panel;
    let fr = R::new(fx, py + 8.0, (scope_x - fx - 14.0).max(40.0), input_h - 16.0);
    draw_field(st, &field, fr, 22.0, placeholder, focused, Hit::PanelField);
    // The rest of the address, dim after what's typed.
    if let Some(rest) = st.completion.as_ref().filter(|_| !field.has_selection()) {
        let tw = st.g.text_w(&field.text(), Font::Ui, 22.0);
        if tw + 30.0 < fr.w {
            st.g.text(rest, R::new(fr.x + tw + 2.0, fr.y, fr.w - tw - 2.0, fr.h), Font::Ui, 22.0, C::white(0.32), Align::Left);
        }
    }
    st.g.fill(R::new(px + 22.0, py + input_h - 0.5, pw - 44.0, 1.0), C::white(0.08));

    // Pinned sites.
    let mut y = py + input_h;
    if !pins.is_empty() {
        let mut x = px + 18.0;
        for (i, p) in pins.iter().enumerate() {
            let r = R::new(x, y + 8.0, 64.0, 68.0);
            let h = Hit::PanelPin(i as u32);
            hit(st, r, h);
            button_fill(st, r, h, 12.0);
            let letter: String = p.name.chars().next().map(|c| c.to_uppercase().collect()).unwrap_or_default();
            let icon = st.ex.images.get(&format!("icon/{}", p.url)).cloned();
            fav_tile(st, R::new(r.cx() - 18.0, r.y + 6.0, 36.0, 36.0), &letter, p.rgb, icon.as_ref(), 1.0);
            st.g.text(&p.name, R::new(r.x + 2.0, r.y + 46.0, r.w - 4.0, 18.0), Font::Ui, 11.0, C::white(0.75), Align::Center);
            x += 68.0;
        }
        y += pins_h;
    }

    // Results beside a preview of the selected one.
    let list = R::new(px + 8.0, y + 4.0, pw - 16.0 - preview_w, list_h);
    // Keep the selection in view.
    let mut sel_top = 0.0;
    let mut acc = 0.0;
    for (i, r) in rows.iter().enumerate() {
        if r.group.is_some() {
            acc += group_h;
        }
        if i as u32 == st.panel.sel {
            sel_top = acc;
        }
        acc += row_h;
    }
    if sel_top < st.panel_scroll {
        st.panel_scroll = sel_top - if st.panel.sel == 0 { group_h } else { 0.0 };
    }
    if sel_top + row_h > st.panel_scroll + list_h {
        st.panel_scroll = sel_top + row_h - list_h;
    }
    st.panel_scroll = st.panel_scroll.clamp(0.0, (content_h - list_h).max(0.0));
    st.g.clip(list);
    let mut ry = list.y - st.panel_scroll;
    for (i, r) in rows.iter().enumerate() {
        if let Some(gname) = &r.group {
            if ry + group_h > list.y - group_h && ry < list.bottom() {
                st.g.text(gname, R::new(list.x + 14.0, ry + 4.0, list.w - 28.0, group_h - 4.0), Font::Semi, 11.5, C::white(0.42), Align::Left);
            }
            ry += group_h;
        }
        if ry + row_h > list.y && ry < list.bottom() {
            let rr = R::new(list.x, ry, list.w, row_h);
            let visible = R::new(rr.x, rr.y.max(list.y), rr.w, (rr.bottom().min(list.bottom()) - rr.y.max(list.y)).max(0.0));
            hit(st, visible, Hit::PanelRow(i as u32));
            let hovered = st.hover == Hit::PanelRow(i as u32);
            panel_row(st, r, rr, i as u32 == st.panel.sel, hovered);
        }
        ry += row_h;
    }
    st.g.unclip();

    if preview_w > 0.0 {
        if let Some(r) = rows.get(st.panel.sel as usize).cloned() {
            let pv = R::new(pr.right() - preview_w - 8.0, y + 4.0, preview_w, list_h.max(row_h));
            preview(st, &r, pv);
        }
    }

    // The hints you wouldn't guess.
    let fy = pr.bottom() - footer_h;
    st.g.fill(R::new(px + 18.0, fy, pw - 36.0, 1.0), C::white(0.06));
    let hints = if st.panel.addr != 0 { "Enter to go  ·  Ctrl+Enter in a new page  ·  Esc to close" } else { "↑↓ to move  ·  Enter to open  ·  Ctrl+Enter in a new page  ·  Tab for scopes  ·  Esc to close" };
    let hints = if st.completion.is_some() { "Tab to complete  ·  Enter to open  ·  Ctrl+Enter in a new page  ·  Esc to close" } else { hints };
    // From anywhere: where links and searches open.
    let hints = match st.panel.anywhere {
        1 => "Enter in the mini window  ·  Ctrl+Enter in the browser  ·  Tab for scopes  ·  Esc to close",
        2 => "Enter in the browser  ·  Ctrl+Enter in the mini window  ·  Tab for scopes  ·  Esc to close",
        _ => hints,
    };
    st.g.text(hints, R::new(px + 22.0, fy, pw - 44.0, footer_h), Font::Ui, 11.5, C::white(0.38), Align::Left);
}

fn panel_row(st: &mut State, r: &Row, rr: R, sel: bool, hovered: bool) {
    let g = &st.g;
    if sel {
        let s = rr.inset(2.0, 1.0);
        g.round(s, 12.0, C::white(0.11));
        g.stroke_round(s.inset(0.25, 0.25), 11.75, C::white(0.10), 0.5);
    } else if hovered {
        g.round(rr.inset(2.0, 1.0), 10.0, C::white(0.05));
    }
    let icon = R::new(rr.x + 12.0, rr.cy() - 13.0, 26.0, 26.0);
    match row_glyph(r.kind) {
        Some(glyph) if r.kind != 7 || r.fav_letter.is_empty() => {
            g.round(icon, 7.0, C::white(0.08));
            g.icon(glyph, icon, 12.5, C::white(0.85));
        }
        _ => {
            let fav = st.tabs.get(&r.page).and_then(|t| t.favicon.clone());
            fav_tile(st, icon, &r.fav_letter, r.fav_rgb, fav.as_ref(), if r.asleep { 0.5 } else { 1.0 });
        }
    }
    let g = &st.g;
    let tx = icon.right() + 12.0;
    let keys = win_keys(&r.keys);
    let mut right = rr.right() - 12.0;
    if !keys.is_empty() {
        right -= keycaps(st, &keys, right, rr.cy(), 20.0, 1.0) + 8.0;
    } else if r.other_space && !r.space_name.is_empty() {
        let w = g.text_w(&r.space_name, Font::Semi, 11.0) + 26.0;
        let chip = R::new(right - w, rr.cy() - 11.0, w, 22.0);
        g.round(chip, 11.0, C::white(0.08));
        g.circle(chip.x + 11.0, chip.cy(), 4.0, C::rgb(r.space_rgb, 1.0));
        g.text(&r.space_name, R::new(chip.x + 19.0, chip.y, chip.w - 22.0, chip.h), Font::Semi, 11.0, C::white(0.75), Align::Left);
        right -= w + 8.0;
    }
    let g = &st.g;
    if r.asleep {
        g.text("asleep", R::new(right - 50.0, rr.y, 46.0, rr.h), Font::Ui, 11.5, C::white(0.4), Align::Right);
        right -= 56.0;
    }
    let title = if r.kind == 6 { format!("= {}", calc_text(r.value)) } else { r.title.clone() };
    let tw = g.text_w(&title, Font::Medium, 13.5).min((right - tx) * 0.7);
    g.text(&title, R::new(tx, rr.y, tw + 2.0, rr.h), Font::Medium, 13.5, C::white(0.96), Align::Left);
    let sub = if !r.detail.is_empty() { &r.detail } else { &r.sub };
    if !sub.is_empty() && tx + tw + 30.0 < right {
        g.text(sub, R::new(tx + tw + 10.0, rr.y, right - tx - tw - 10.0, rr.h), Font::Ui, 12.0, C::white(0.5), Align::Left);
    }
}

fn preview(st: &mut State, r: &Row, pv: R) {
    let g = &st.g;
    g.round(pv, 20.0, C::white(0.045));
    g.stroke_round(pv.inset(0.5, 0.5), 19.5, C::white(0.06), 1.0);
    let fav = st.tabs.get(&r.page).and_then(|t| t.favicon.clone());
    let tile = R::new(pv.x + 18.0, pv.y + 18.0, 44.0, 44.0);
    match row_glyph(r.kind) {
        Some(glyph) if r.kind != 7 || r.fav_letter.is_empty() => {
            g.round(tile, 12.0, C::white(0.08));
            g.icon(glyph, tile, 18.0, C::white(0.85));
        }
        _ => fav_tile(st, tile, &r.fav_letter, r.fav_rgb, fav.as_ref(), 1.0),
    }
    let g = &st.g;
    let title = if r.kind == 6 { calc_text(r.value) } else { r.title.clone() };
    g.text(&title, R::new(pv.x + 18.0, tile.bottom() + 12.0, pv.w - 36.0, 24.0), Font::Semi, 15.0, C::WHITE, Align::Left);
    let sub = if !r.detail.is_empty() { &r.detail } else { &r.sub };
    g.text(sub, R::new(pv.x + 18.0, tile.bottom() + 36.0, pv.w - 36.0, 20.0), Font::Ui, 12.0, C::white(0.5), Align::Left);
    let actions: Vec<(&str, &str)> = match r.kind {
        1 => {
            let mut a = vec![("Go", "Enter"), (if r.asleep { "Wake" } else { "Pin" }, "Ctrl P"), ("Move to…", "Ctrl M"), ("Close", "Ctrl Backspace")];
            if !r.asleep && !r.focused {
                a.insert(2, ("Sleep", "Ctrl S"));
            }
            a
        }
        3 => vec![("Run", "Enter")],
        6 => vec![("Copy", "Enter")],
        7 | 8 => {
            let mut a = vec![("Open", "Enter"), ("In a new page", "Ctrl Enter"), ("In Peek", "Shift Enter")];
            if r.kind == 7 && st.panel.scope >= 3 {
                a.push((if st.panel.scope == 4 { "Remove" } else { "Delete" }, "Ctrl Backspace"));
            }
            a
        }
        _ => vec![("Open", "Enter"), ("In a new page", "Ctrl Enter")],
    };
    let mut y = tile.bottom() + 70.0;
    for (label, keys) in actions {
        if y + 28.0 > pv.bottom() {
            break;
        }
        st.g.text(label, R::new(pv.x + 18.0, y, pv.w - 120.0, 26.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
        let ks: Vec<String> = keys.split(' ').map(String::from).collect();
        keycaps(st, &ks, pv.right() - 16.0, y + 13.0, 20.0, 0.9);
        y += 30.0;
    }
}

// --- Overview (Ctrl+Alt+O) ---

fn overview(st: &mut State) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    hit(st, full, Hit::OverviewScrim);
    // The blurred wallpaper over the whole window (the pages are windows under this layer: a tint
    // alone left them showing through), darkened.
    if let Some(b) = &st.wall_blur {
        if let Some(geom) = st.g.round_geometry(full, 0.0) {
            st.g.fill_with_bitmap(&geom, b, full, false, 1.0);
        }
        st.g.fill(full, C(0.02, 0.02, 0.03, 0.55));
    } else {
        st.g.fill(full, C(0.05, 0.05, 0.06, 1.0));
    }
    // The spaces, to look at another.
    let spaces = st.spaces.clone();
    let mut x = 28.0;
    let y = st.strip_top() + 22.0;
    for (i, s) in spaces.iter().enumerate() {
        let w = st.g.text_w(&s.name, Font::Semi, 12.5) + 44.0;
        let r = R::new(x, y, w, 32.0);
        hit(st, r, Hit::OverviewSpace(i as u32));
        st.g.round(r, 16.0, if s.current { C::white(0.16) } else { C::white(0.05) });
        button_fill(st, r, Hit::OverviewSpace(i as u32), 16.0);
        st.g.circle(r.x + 16.0, r.cy(), 8.0, C::rgb(s.swatch, 1.0));
        st.g.icon(space_icon(s.icon), R::new(r.x + 8.0, r.y, 16.0, r.h), 8.0, C::WHITE);
        st.g.text(&s.name, R::new(r.x + 30.0, r.y, w - 34.0, r.h), Font::Semi, 12.5, C::WHITE, Align::Left);
        x += w + 8.0;
    }
    let pages: Vec<Page> = st.pages.iter().filter(|p| !p.has(PAGE_CLOSING)).cloned().collect();
    let (cw, ch, gap) = (252.0, 200.0, 18.0);
    let top = y + 56.0;
    let cols = (((st.w - 56.0 + gap) / (cw + gap)) as usize).max(1);
    let rows = (((st.h - top - 24.0 + gap) / (ch + gap)) as usize).max(1);
    let fit = cols * rows;
    let used = cols.min(pages.len().max(1));
    let x0 = (st.w - (used as f32 * (cw + gap) - gap)) / 2.0;
    if pages.is_empty() {
        st.g.text("No pages in this space", R::new(0.0, top + 40.0, st.w, 30.0), Font::Semi, 15.0, C::white(0.6), Align::Center);
    }
    for (i, p) in pages.iter().enumerate().take(fit) {
        let (cx, cy) = (i % cols, i / cols);
        let r = R::new(x0 + cx as f32 * (cw + gap), top + cy as f32 * (ch + gap), cw, ch);
        let h = Hit::Overview(p.id);
        hit(st, r, h);
        let pic = R::new(r.x, r.y, cw, ch - 36.0);
        page_card(st, p, pic, p.has(PAGE_FOCUSED), if st.hover == h || p.has(PAGE_FOCUSED) { 1.0 } else { 0.86 });
        // In the picture's corners: a pin, and what it costs.
        let state = if p.has(PAGE_ASLEEP) { "Asleep".to_string() } else if p.mem_mb > 0 { megabytes(p.mem_mb) } else { String::new() };
        if !state.is_empty() {
            let w = st.g.text_w(&state, Font::Medium, 10.5) + 14.0;
            let c = R::new(pic.right() - w - 8.0, pic.bottom() - 28.0, w, 20.0);
            st.g.round(c, 10.0, C::black(0.55));
            st.g.text(&state, c, Font::Medium, 10.5, C::white(0.85), Align::Center);
        }
        if p.has(PAGE_PINNED) {
            let c = R::new(pic.right() - 32.0, pic.y + 8.0, 24.0, 24.0);
            st.g.round(c, 12.0, C::black(0.55));
            st.g.icon(I_PIN, c, 10.5, C::white(0.9));
        }
    }
    if pages.len() > fit {
        st.g.text(&format!("{} more in Ctrl+T", pages.len() - fit), R::new(0.0, st.h - 34.0, st.w, 20.0), Font::Ui, 12.0, C::white(0.5), Align::Center);
    }
}

// --- A space's name, icon and colours ---

fn theme_popover(st: &mut State, space: u32) {
    let th = st.core.space_theme(space);
    let info = st.spaces.get(space as usize).cloned().unwrap_or_default();
    let w = 468.0;
    let c = pop_card(st, w, 592.0);
    let (x, inner) = (c.x + 18.0, c.w - 36.0);
    let mut y = c.y + 16.0;

    // The name, and Delete.
    let many = st.spaces.len() > 1;
    let fr = R::new(x, y, inner - if many { 44.0 } else { 0.0 }, 34.0);
    st.g.round(fr, 10.0, C::white(0.08));
    st.g.circle(fr.x + 18.0, fr.cy(), 10.0, C::rgb(info.swatch, 1.0));
    st.g.icon(space_icon(info.icon), R::new(fr.x + 8.0, fr.y, 20.0, fr.h), 9.0, C::WHITE);
    let field = st.pop_field.clone();
    let focused = st.focus == Focus::Pop;
    draw_field(st, &field, R::new(fr.x + 36.0, fr.y, fr.w - 44.0, fr.h), 14.0, "Space name", focused, Hit::PopField);
    if many {
        let dr = R::new(c.right() - 18.0 - 36.0, y, 36.0, 34.0);
        hit(st, dr, Hit::PopDeleteSpace);
        if st.hover == Hit::PopDeleteSpace {
            st.g.round(dr, 10.0, C(0.77, 0.11, 0.11, 0.9));
        }
        st.g.icon(I_DELETE, dr, 12.0, C::white(0.85));
    }
    y += 48.0;

    // Icons.
    let cell = (inner / 16.0).floor();
    for (i, g) in SPACE_ICONS.iter().enumerate() {
        let r = R::new(x + (i % 16) as f32 * cell, y + (i / 16) as f32 * cell, cell, cell);
        let h = Hit::PopIcon(i as u32);
        hit(st, r, h);
        if info.icon == i as u32 {
            st.g.round(r.inset(1.0, 1.0), 7.0, C::rgb(st.look.accent, 1.0));
        } else {
            button_fill(st, r.inset(1.0, 1.0), h, 7.0);
        }
        st.g.icon(*g, r, 12.0, if info.icon == i as u32 { C::rgb(st.look.on_accent, 1.0) } else { C::white(0.8) });
    }
    y += cell * 3.0 + 16.0;

    // The wallpaper.
    st.g.text("Wallpaper", R::new(x, y, 120.0, 20.0), Font::Semi, 12.0, C::white(0.5), Align::Left);
    y += 24.0;
    let sky = th.source == 4 && th.image == tsubasa_core::model::BUILTIN_SKY;
    let order = [0u32, 1, 2, 3, 5, 4];
    let src = order.iter().position(|v| *v == if sky { 5 } else { th.source.min(4) }).unwrap_or(0);
    segments(st, R::new(x, y, inner, 30.0), &["Gradient", "Cumulus", "Aurora", "Dusk", "Sky", "Image\u{2026}"], src, |i| Hit::PopSource(order[i]));
    y += 40.0;
    slider(st, x, y, inner, "Colour", th.hue[0] / 360.0, 0);
    y += 30.0;
    slider(st, x, y, inner, "Vividness", th.sat[0], 1);
    y += 30.0;
    slider(st, x, y, inner, "Lightness", th.light, 2);
    y += 34.0;
    st.g.text("Colours", R::new(x, y + 4.0, 96.0, 22.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
    segments(st, R::new(x + 100.0, y, 150.0, 28.0), &["1", "2", "3"], (th.dots.clamp(1, 3) - 1) as usize, |i| Hit::PopDots(i as u32 + 1));
    for i in 1..th.dots.clamp(1, 3) as usize {
        st.g.circle(x + 270.0 + (i - 1) as f32 * 26.0, y + 14.0, 9.0, hue_rgb(th.hue[i], th.sat[i].max(0.2), 0.9));
    }
    y += 38.0;
    st.g.text("Chrome", R::new(x, y + 4.0, 96.0, 22.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
    segments(st, R::new(x + 100.0, y, inner - 100.0, 28.0), &["Light", "Dark", "Auto"], th.mode.min(2) as usize, |i| Hit::PopMode(i as u32));
    y += 38.0;
    st.g.text("Dither", R::new(x, y + 4.0, 96.0, 22.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
    segments(st, R::new(x + 100.0, y, inner - 100.0, 28.0), &["Off", "Halftone", "Bayer", "Noise"], th.dither.min(3) as usize, |i| Hit::PopDither(i as u32));
    y += 40.0;
    slider(st, x, y, inner, "Grain", (th.grain / 0.5).clamp(0.0, 1.0), 3);
    y += 30.0;
    slider(st, x, y, inner, "Darkness", th.darkness, 4);
    y += 34.0;
    // Separate logins (macOS: Settings › Spaces): the shared ones or its own; Clear… its own.
    st.g.text("Logins", R::new(x, y + 4.0, 96.0, 22.0), Font::Ui, 12.5, C::white(0.8), Align::Left);
    let clear_w = if info.isolated { 74.0 } else { 0.0 };
    segments(st, R::new(x + 100.0, y, inner - 100.0 - clear_w - if info.isolated { 8.0 } else { 0.0 }, 28.0), &["Shared", "Its own"], usize::from(info.isolated), |i| Hit::PopLogins(i as u32));
    if info.isolated {
        let cr = R::new(c.right() - 18.0 - clear_w, y, clear_w, 28.0);
        hit(st, cr, Hit::PopClearLogins);
        st.g.round(cr, 14.0, C::white(if st.hover == Hit::PopClearLogins { 0.16 } else { 0.08 }));
        st.g.text("Clear\u{2026}", cr, Font::Semi, 12.0, C::white(0.9), Align::Center);
    }
    y += 40.0;
    if th.source == 4 && !th.image.is_empty() && !sky {
        let name = th.image.rsplit(['\\', '/']).next().unwrap_or("").to_string();
        st.g.text(&name, R::new(x, y + 6.0, inner - 110.0, 22.0), Font::Ui, 12.0, C::white(0.55), Align::Left);
    }
    let done = R::new(c.right() - 18.0 - 96.0, y, 96.0, 32.0);
    hit(st, done, Hit::PopDone);
    st.g.round(done, 16.0, C::rgb(st.look.accent, if st.hover == Hit::PopDone { 0.85 } else { 1.0 }));
    st.g.text("Done", done, Font::Semi, 13.0, C::rgb(st.look.on_accent, 1.0), Align::Center);
}

// --- Permission prompts ---

fn permission_card(st: &mut State, tab: u64, prompt: &Prompt, r: R) {
    let w = (r.w - 24.0).min(400.0);
    if w < 200.0 {
        return;
    }
    let n = prompt.items.len().max(1) as f32;
    let h = 54.0 + n * 22.0 + 48.0;
    let card = R::new(r.cx() - w / 2.0, r.y + 44.0, w, h);
    for i in 1..=5 {
        let f = i as f32 * 2.0;
        st.g.round(card.inset(-f, -f), 18.0 + f, C::black(0.04));
    }
    st.g.round(card, 18.0, C(0.08, 0.08, 0.09, 0.97));
    st.g.stroke_round(card.inset(0.5, 0.5), 17.5, C::white(0.1), 1.0);
    hit(st, card, Hit::PopBody);
    st.over_pages.push(card);
    let app = prompt.app.as_ref();
    st.g.icon(if app.is_some() { '\u{E8A7}' } else { I_SHIELD }, R::new(card.x + 14.0, card.y + 14.0, 22.0, 22.0), 13.0, C::rgb(st.look.accent, 1.0));
    st.g.text(&app.map_or_else(|| format!("{} wants to", prompt.site), |(a, _)| format!("{} wants to open {a}", prompt.site)), R::new(card.x + 42.0, card.y + 14.0, w - 56.0, 22.0), Font::Semi, 13.5, C::WHITE, Align::Left);
    let mut y = card.y + 44.0;
    for item in &prompt.items {
        st.g.circle(card.x + 48.0, y + 11.0, 2.5, C::white(0.7));
        st.g.text(item, R::new(card.x + 58.0, y, w - 72.0, 22.0), Font::Ui, 12.5, C::white(0.85), Align::Left);
        y += 22.0;
    }
    let by = card.bottom() - 44.0;
    let mut bx = card.right() - 14.0;
    let mut buttons: Vec<(&str, u32)> = vec![(if app.is_some() { "Open" } else { "Allow" }, 1)];
    if app.is_some_and(|(_, always)| *always) {
        buttons.push(("Always", 2));
    }
    if prompt.once {
        buttons.push(("Allow this time", 2));
    }
    buttons.push((if app.is_some() { "Cancel" } else { "Block" }, 0));
    for (label, answer) in buttons {
        let bw = st.g.text_w(label, Font::Semi, 12.5) + 28.0;
        bx -= bw;
        let br = R::new(bx, by, bw, 30.0);
        let hh = Hit::Prompt(tab, answer);
        hit(st, br, hh);
        if answer == 1 {
            st.g.round(br, 15.0, C::rgb(st.look.accent, if st.hover == hh { 0.85 } else { 1.0 }));
            st.g.text(label, br, Font::Semi, 12.5, C::rgb(st.look.on_accent, 1.0), Align::Center);
        } else {
            st.g.round(br, 15.0, C::white(if st.hover == hh { 0.18 } else { 0.09 }));
            st.g.text(label, br, Font::Semi, 12.5, C::WHITE, Align::Center);
        }
        bx -= 8.0;
    }
    let _ = prompt.quiet;
}
