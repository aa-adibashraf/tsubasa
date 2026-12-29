//! What the two layers show, drawn fresh each frame (immediate mode): every control registers
//! its rectangle and what it does as it's drawn, and the pointer is hit-tested against those.

use std::collections::HashMap;

use crate::core::*;
use crate::gfx::{Align, C, Font, R};
use crate::win::{Drag, Focus, Hit, Pop, State};

// Segoe Fluent Icons.
pub(crate) const I_BACK: char = '\u{E72B}';
pub(crate) const I_FORWARD: char = '\u{E72A}';
pub(crate) const I_RELOAD: char = '\u{E72C}';
pub const I_CLOSE: char = '\u{E711}';
pub(crate) const I_MIN: char = '\u{E921}';
pub(crate) const I_MAX: char = '\u{E922}';
pub(crate) const I_RESTORE: char = '\u{E923}';
pub(crate) const I_WIN_CLOSE: char = '\u{E8BB}';
pub(crate) const I_SEARCH: char = '\u{E721}';
pub(crate) const I_PIN: char = '\u{E718}';
pub(crate) const I_UNPIN: char = '\u{E77A}';
pub(crate) const I_SLEEP: char = '\u{E708}';
pub(crate) const I_DOWNLOAD: char = '\u{E896}';
pub(crate) const I_EXTENSIONS: char = '\u{EA86}';
pub(crate) const I_ADD: char = '\u{E710}';
pub(crate) const I_HISTORY: char = '\u{E81C}';
pub(crate) const I_CALC: char = '\u{E94E}';
pub(crate) const I_COMMAND: char = '\u{E765}';
pub(crate) const I_UP: char = '\u{E70E}';
pub(crate) const I_DOWN: char = '\u{E70D}';
pub(crate) const I_MEMORY: char = '\u{E9D9}';
pub(crate) const I_ARCHIVE: char = '\u{E7B8}';
pub(crate) const I_EDIT: char = '\u{E70F}';
pub(crate) const I_DELETE: char = '\u{E74D}';
pub(crate) const I_LAYOUT: char = '\u{E9E9}';
pub(crate) const I_FOLDER: char = '\u{E8B7}';
pub(crate) const I_WINDOW: char = '\u{E737}';
pub(crate) const I_MOVE: char = '\u{E8AB}';

pub use crate::icons::space_icon;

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

pub(crate) fn megabytes(mb: u32) -> String { if mb >= 1000 { format!("{:.1} GB", mb as f32 / 1024.0) } else { format!("{mb} MB") } }

fn width_label(w: u32) -> String {
    if w >= 20000 {
        return "Fit".into();
    }
    if w >= 10000 {
        return format!("{} pt", w - 10000);
    }
    if w >= 1000 {
        return format!("{}%", (w - 1000 + 5) / 10);
    }
    ["⅓", "½", "⅔", "Full"][w.min(3) as usize].to_string()
}

pub(crate) fn hit(st: &mut State, r: R, h: Hit) { st.hits.push((r, h)); }

/// The shadow of a card over whatever's under it: a soft one that falls below it, and a close one
/// along its edge. `high` is how far off it is (1 a popover, more for a panel).
pub fn lift(st: &State, r: R, rad: f32, high: f32, a: f32) {
    st.g.shadow(r.inset(4.0, 4.0), rad, 17.0 * high, 10.0 * high, C::black(0.46 * a));
    st.g.shadow(r, rad, 1.5, 1.0, C::black(0.22 * a));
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

/// A control's light under the pointer (white at `a`), fading in and out.
pub fn wash(st: &mut State, r: R, radius: f32, h: Hit, a: f32) {
    let k = st.lit(h);
    if k > 0.0 {
        st.g.round(r, radius, C::white(a * k));
    }
}

/// What's drawn until `st.g.unscale` gives a little under a press, about the middle of `r`.
pub fn press(st: &mut State, r: R, h: Hit, by: f32) -> windows_numerics::Matrix3x2 {
    let k = st.held(h);
    st.g.scale_about(1.0 - (1.0 - by) * k, r.cx(), r.cy())
}

fn button_fill(st: &mut State, r: R, h: Hit, radius: f32) { wash(st, r, radius, h, 0.12) }

pub fn fav_tile(st: &State, r: R, letter: &str, rgb: Rgb, favicon: Option<&windows::Win32::Graphics::Direct2D::ID2D1Bitmap1>, alpha: f32) {
    let g = &st.g;
    // The icon as it is; its site's letter on its colour until there's one (the Mac's TsubasaFavicon).
    if let Some(b) = favicon {
        g.draw_fine(b, r, alpha);
        return;
    }
    g.round(r, r.w * 0.26, C::rgb(rgb, alpha));
    g.text(letter, r, Font::Bold, (r.w * 0.56).max(7.0), C::white(alpha), Align::Center);
}

/// A shortcut's keys, each on its cap, ending at `right` (the Mac's TsubasaKeycaps); how wide they came.
pub fn keycaps(st: &State, keys: &[String], right: f32, cy: f32, h: f32, alpha: f32) -> f32 { keycaps_in(st, keys, right, cy, h, C::white(alpha)) }

/// The same in another ink.
pub fn keycaps_in(st: &State, keys: &[String], right: f32, cy: f32, h: f32, ink: C) -> f32 {
    let g = &st.g;
    let mut x = right;
    for k in keys.iter().rev() {
        let w = cap_w(st, k, h);
        x -= w;
        let r = R::new(x, cy - h / 2.0, w, h);
        g.round(r, 4.0, ink.a(0.08 * ink.3));
        g.stroke_round(r.inset(0.25, 0.25), 3.75, ink.a(0.12 * ink.3), 0.5);
        g.text(k, r, Font::Medium, h * 0.6, ink.a(0.66 * ink.3), Align::Center);
        x -= 3.0;
    }
    right - x - 3.0
}

fn cap_w(st: &State, k: &str, h: f32) -> f32 { (st.g.text_w(k, Font::Medium, h * 0.6) + 8.0).max(h).ceil() }

pub fn keys_w_h(st: &State, keys: &[String], h: f32) -> f32 { keys.iter().map(|k| cap_w(st, k, h) + 3.0).sum::<f32>() - 3.0 }

// --- Under the pages ---

/// A folder's corners (tsubasa_strip.mm's TsubasaFoldRadius): smaller than a page's with the
/// folder's padding, never sharper than 8.
fn fold_radius(look: &crate::core::Look) -> f32 { (look.radius * 0.6 + look.fold_pad * 0.25).max(8.0).round() }

/// How wide an open folder's spine is tinted: on under its first page's corners, so it runs into the page.
fn fold_fill(look: &crate::core::Look, f: &crate::core::Fold, w: f32) -> f32 {
    if f.collapsed { w } else { w.min(look.spine + 2.0 * look.fold_pad + look.radius) }
}

/// The spine's button that puts a folder's pages to sleep, while any is awake.
fn fold_sleep(st: &State, f: &crate::core::Fold, r: R) -> Option<(R, usize)> {
    let awake = st.pages.iter().filter(|p| p.folder == f.id && !p.has(PAGE_ASLEEP)).count();
    let s = (st.look.spine - 6.0).min(22.0);
    (st.look.folders == 0 && !f.collapsed && awake > 0 && s > 8.0).then(|| (R::new(r.x + ((st.look.spine - s) / 2.0).round(), r.bottom() - 30.0 - s, s, s), awake))
}

/// A folder on the strip: a tinted box behind its pages whose spine, at the left, carries its name
/// (read upwards), its pages' number and a way to put them to sleep. Closed, a column of its pages'
/// icons. Settings can make it an outline alone.
fn fold(st: &mut State, f: &crate::core::Fold, r: R) {
    let look = st.look;
    let rad = fold_radius(&look);
    let spine = look.folders == 0;
    let ink = |a: f32| C::rgb(f.rgb, a);
    st.g.round(r, rad, ink(if spine { 0.16 } else { 0.08 }));
    if spine {
        let k = st.lit(Hit::Fold(f.id));
        st.g.push_round_clip(r, rad);
        st.g.fill(R::new(r.x, r.y, fold_fill(&look, f, r.w), r.h), ink(0.22 + 0.12 * k));
        st.g.pop_layer();
    }
    let line = if spine { 1.0 } else { 1.5 };
    st.g.stroke_round(r.inset(line / 2.0, line / 2.0), rad - line / 2.0, ink(if spine { 0.42 } else { 0.6 }), line);
    if !spine && !f.collapsed {
        return;
    }
    let w = if f.collapsed { r.w } else { look.spine };
    let z = press(st, R::new(r.x, r.y, w, r.h), Hit::Fold(f.id), 0.97);
    let cx = r.x + w / 2.0;
    st.g.icon(if f.collapsed { '\u{E76C}' } else { I_DOWN }, R::new(cx - 6.0, r.y + 11.0, 12.0, 12.0), 8.0, ink(1.0));
    // The name runs up the column, ending under the chevron; closed, its pages' icons follow under it.
    let icons: Vec<Page> = if f.collapsed {
        st.pages.iter().filter(|p| p.folder == f.id && !p.has(PAGE_CLOSING) && !p.has(PAGE_PEEK) && !p.has(PAGE_MINI)).take(8).cloned().collect()
    } else {
        vec![]
    };
    let icons_h = if f.collapsed { icons.len() as f32 * 24.0 + 8.0 } else { 0.0 };
    let (name, nw) = st.g.fit(&f.name, Font::Semi, 13.5, (r.h - 68.0 - icons_h).max(0.0));
    let mid = r.y + 30.0 + nw / 2.0;
    if nw > 0.0 {
        let t = st.g.turn_up(cx, mid);
        st.g.text(&name, R::new(cx - nw / 2.0 - 2.0, mid - 10.0, nw + 4.0, 20.0), Font::Semi, 13.5, ink(1.0), Align::Center);
        st.g.unscale(t);
    }
    st.g.text(&f.count.to_string(), R::new(cx - 14.0, r.bottom() - 24.0, 28.0, 14.0), Font::Medium, 10.0, ink(0.8), Align::Center);
    let mut y = r.y + 30.0 + nw + 12.0;
    for p in &icons {
        let fv = st.fav(p.id);
        fav_tile(st, R::new((cx - 8.0).round(), y, 16.0, 16.0), &p.fav_letter, p.fav_rgb, fv.as_ref(), 1.0);
        y += 24.0;
    }
    st.g.unscale(z);
    if let Some((s, _)) = fold_sleep(st, f, r) {
        let h = Hit::Act(crate::ui::key(&format!("fold/{}/sleep", f.id)));
        let z = press(st, s, h, 0.9);
        let k = st.lit(h);
        st.g.round(s, 7.0, ink(0.3 * k));
        st.g.icon(I_SLEEP, s, 10.0, ink(0.85));
        st.g.unscale(z);
    }
}

pub fn back(st: &mut State) {
    let g = &st.g;
    let full = R::new(0.0, 0.0, st.w, st.h);
    if st.fullscreen.is_some() {
        g.fill(full, C::BLACK);
        return;
    }
    match &st.wall {
        Some(b) => g.draw_bitmap(b, full, 1.0, true),
        None => g.fill(full, C::rgb(st.look.swatch, 1.0)),
    }
    let rad = st.look.radius;
    for f in st.folds.clone() {
        let r = R::from(f.rect);
        if r.w > 0.0 {
            fold(st, &f, r);
        }
    }
    let pages: Vec<(u64, bool, R)> =
        st.pages.iter().filter(|p| !p.has(PAGE_PEEK) && !p.has(PAGE_MINI)).filter_map(|p| Some((p.id, p.has(PAGE_FOCUSED), st.page_frame(p)?))).collect();
    // The one in front last: its shadow falls over its neighbours'.
    for front in [false, true] {
        for (id, focused, r) in &pages {
            if *focused == front {
                st.ease(id ^ IN_FRONT, if front { 1.0 } else { 0.0 }, 12.0);
                page_shadow(st, *id, *r, rad);
            }
        }
    }
}

/// How much a page is the one in front, eased: its key.
const IN_FRONT: u64 = 0x5ade_0000_0000_0000;

/// A page's shadows, the Mac's four (tsubasa_strip.mm's TsubasaShadow): one close along its edge, a
/// deep one below it, and for the page in front a long one and the accent's glow.
fn page_shadow(st: &State, id: u64, r: R, rad: f32) {
    let on = st.eased(id ^ IN_FRONT);
    let glow = if matches!(st.look.ring, 0 | 2) { on } else { 0.0 };
    let k = st.pages.iter().find(|p| p.id == id).map_or(1.0, |p| crate::aurora::solid(st, p));
    let accent = C::rgb(st.look.accent, 0.45 * glow * k);
    let g = &st.g;
    let inner = |d: f32| r.inset(d.min(r.w / 3.0), d.min(r.h / 3.0));
    g.shadow(inner(13.0), rad, 45.0, 44.0, C::black(0.55 * on * k));
    g.shadow(inner(13.0), rad, 16.0, 16.0, C::black(0.46 * k));
    g.shadow(inner(6.0), rad, 18.0, 14.0, accent);
    g.shadow(r, rad, 1.5, 1.5, C::black(0.13 * k));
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

    // A folder's spine (closed, all of it) opens and closes it; right-click names it.
    let folds = st.folds.clone();
    for f in &folds {
        let r = R::from(f.rect);
        if r.w > 0.0 && (f.collapsed || look.folders == 0) {
            hit(st, R::new(r.x, r.y, if f.collapsed { r.w } else { look.spine }, r.h), Hit::Fold(f.id));
        }
        if let Some((s, awake)) = fold_sleep(st, f, r) {
            let id = f.id;
            let h = crate::ui::act(st, s, &format!("fold/{id}/sleep"), move |st| {
                for p in st.pages.iter().filter(|p| p.folder == id && !p.has(PAGE_ASLEEP)).map(|p| p.id).collect::<Vec<_>>() {
                    st.core.sleep(p);
                }
            });
            crate::ui::tip(st, h, format!("Sleep {awake} page{} in {}", if awake == 1 { "" } else { "s" }, f.name));
        }
    }

    // The pages' corners (the wallpaper over what the column doesn't round), sleeping pages,
    // loading lines.
    let pages = st.pages.clone();
    st.toward(crate::ui::key("pages/veil"), pages.iter().any(|p| p.alpha < 1.0), 14.0, 14.0);
    for p in &pages {
        let Some(r) = st.page_frame(p) else { continue };
        // (Peek's card has round corners of its own.)
        if !p.has(PAGE_PEEK) {
            corners(st, p, r, rad);
        }
        if p.has(PAGE_ASLEEP) && !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) {
            asleep_cover(st, p, r, rad);
        }
        // Loading shows in the page's grip; a page too narrow for one has a line along its top.
        if p.loading >= 0.0 && p.loading < 1.0 && (r.w <= 120.0 || p.has(PAGE_PEEK)) {
            let w = (r.w - 2.0 * rad).max(0.0) * p.loading.max(0.08);
            st.g.round(R::new(r.x + rad, r.y + 1.0, w, 2.5), 1.25, C::rgb(look.accent, 0.95));
        }
        crate::aurora::over(st, p, r, rad);
    }

    crate::devtools::drawers(st);

    // A page Peek shows is over the strip's: nothing of theirs is drawn over it (nor takes a press).
    let peeked = st.peeked().filter(|_| !st.peek_coming()).and_then(|_| st.g.hole_geometry(full, st.peek_rect(), crate::peek::BODY_RAD));
    if let Some(shape) = &peeked {
        st.g.push_clip(shape, full);
    }

    // The focus ring: a line a point clear of the page and a halo outside it. When the focus moves it
    // grows out from under the new page into its place, fading in.
    let settled = st.ring_since.map_or(1.0, |t| t.elapsed().as_secs_f32());
    if let Some(r) = st.ring.filter(|_| look.ring != 3 && !st.overview && st.moving.is_none()) {
        let (w, halo) = if look.ring == 1 { (1.5, false) } else { (2.5, true) };
        let a = C::rgb(look.accent, (settled / 0.14).min(1.0));
        let out = 1.0 + w;
        // The spring's: stiffness 340, damping 26.
        let t = settled.min(1.0);
        let wd = (340.0f32 - 169.0).sqrt();
        let s = if t >= 0.6 { 0.0 } else { (-13.0 * t).exp() * ((wd * t).cos() + 13.0 / wd * (wd * t).sin()) };
        let inner = (out + 6.0) * s;
        let ring = r.inset(inner - 1.0 - w / 2.0, inner - 1.0 - w / 2.0);
        let rr = (rad + 1.0 + w / 2.0 - inner.max(0.0)).max(2.0);
        let clip = if s != 0.0 { st.g.hole_geometry(full, r, rad) } else { None };
        if let Some(c) = &clip {
            st.g.push_clip(c, full);
            st.drew_moving = true;
        }
        if halo {
            st.g.stroke_round(ring.inset(-w / 2.0 - 1.5, -w / 2.0 - 1.5), rr + w / 2.0 + 1.5, a.a(0.2 * a.3), 3.0);
        }
        st.g.stroke_round(ring, rr, a, w);
        if clip.is_some() {
            st.g.pop_layer();
        }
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
        if let Some(r) = st.page_frame(p) {
            crate::aurora::pointer(st, p.id, r);
            let asked = st.prompts.get(&p.id).map(|a| crate::prompts::site(p.id, a)).or_else(|| crate::agents::asked(st, p.id));
            crate::prompts::card(st, p.id, r, asked);
        }
    }

    if peeked.is_some() {
        st.g.pop_layer();
        st.hits.clear();
        st.over_pages.clear();
    }
    // Peek (the mini window draws itself: mini.rs).
    crate::peek::draw(st, &pages);

    crate::moving::draw(st);
    crate::overview::draw(st);
    bar(st);
    crate::cards::hover_link(st);
    crate::pictures::preview(st);

    // What comes and goes over them.
    use crate::motion::{self, come};
    come(st, "pop", st.pop.is_some(), st.pop.map_or(0, |p| crate::ui::key(&format!("{p:?}"))), motion::POPOVER, |st| {
        popover(st);
        // From its button.
        let c = st.pop_card;
        (st.pop_anchor.clamp(c.x + 12.0, (c.right() - 12.0).max(c.x + 12.0)), if st.pop_below { c.y } else { c.bottom() })
    });
    come(st, "switcher", st.switcher.is_some(), 0, motion::SWITCHER, |st| {
        switcher(st);
        (0.0, 0.0)
    });
    let panel = st.panel.open && !st.searching();
    come(st, "scrim", panel, 0, motion::SCRIM, crate::panel::scrim);
    come(st, "panel", panel, 0, motion::PANEL, crate::panel::draw);
    come(st, "settings/scrim", st.sheet.is_some(), 0, motion::SCRIM, crate::settings::scrim);
    come(st, "settings", st.sheet.is_some(), 0, motion::PANEL, |st| {
        crate::settings::draw(st);
        (st.w / 2.0, st.h / 2.0)
    });
    crate::chat::note(st);
    come(st, "chat/scrim", st.chat.shown, 0, motion::SCRIM, crate::chat::scrim);
    come(st, "chat", st.chat.shown, 0, motion::CHAT, |st| {
        crate::chat::draw(st);
        (st.w / 2.0, st.h * 0.4)
    });
    crate::boosts::draw_editor(st);
    come(st, "import/scrim", st.import.is_some(), 0, motion::SCRIM, crate::ui::ask_scrim);
    come(st, "import", st.import.is_some(), 0, motion::PANEL, |st| {
        crate::import::draw(st);
        (st.w / 2.0, st.h * 0.4)
    });
    crate::cuttings::draw_landing(st);
    crate::rewind::draw(st);
    crate::files::draw(st);
    come(st, "ask/scrim", st.ui.ask.is_some(), 0, motion::SCRIM, crate::ui::ask_scrim);
    come(st, "ask", st.ui.ask.is_some(), 0, motion::PANEL, |st| {
        crate::ui::ask_card(st);
        (st.w / 2.0, st.h * 0.4)
    });
    let words = st.toast.as_ref().map(|t| t.0.clone()).unwrap_or_default();
    come(st, "toast", !words.is_empty(), 0, motion::TOAST, |st| {
        let w = st.g.text_w(&words, Font::Semi, 12.5) + 30.0;
        let y = if look.bar_top != 0 { look.band + 14.0 } else { st.h - look.band - 46.0 };
        let r = R::new(((st.w - w) / 2.0).round(), y, w, 32.0);
        lift(st, r, 16.0, 0.6, 1.0);
        st.g.round(r, 16.0, C(0.09, 0.09, 0.10, 0.96));
        st.g.stroke_round(r.inset(0.5, 0.5), 15.5, C::white(0.10), 1.0);
        st.g.text(&words, r, Font::Semi, 12.5, C::white(0.95), Align::Center);
        (r.cx(), r.cy())
    });
    crate::cards::tooltip(st);
    let _ = full;
}

pub fn corners(st: &State, p: &Page, r: R, rad: f32) {
    let g = &st.g;
    let Some(geom) = g.corners_geometry(r, rad) else { return };
    match &st.wall {
        Some(b) => g.fill_with_bitmap(&geom, b, R::new(0.0, 0.0, st.w, st.h), true, 1.0),
        None => unsafe { g.ctx.FillGeometry(&geom, g.brush(C::rgb(st.look.swatch, 1.0)), None) },
    }
    if p.folder != 0 && !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) {
        if let Some(f) = st.folds.iter().find(|f| f.id == p.folder && !f.collapsed) {
            let spine = st.look.folders == 0;
            unsafe { g.ctx.FillGeometry(&geom, g.brush(C::rgb(f.rgb, if spine { 0.16 } else { 0.08 })), None) };
            let fr = R::from(f.rect);
            let end = fr.x + fold_fill(&st.look, f, fr.w);
            if spine && r.x < end {
                let k = st.lit_now(Hit::Fold(f.id));
                g.clip(R::new(fr.x, r.y, end - fr.x, r.h));
                unsafe { g.ctx.FillGeometry(&geom, g.brush(C::rgb(f.rgb, 0.22 + 0.12 * k)), None) };
                g.unclip();
            }
        }
    }
    // And the page's own shadow, as it is round them.
    if !p.has(PAGE_PEEK) && !p.has(PAGE_MINI) {
        let d = rad.min(r.w / 2.0).min(r.h / 2.0);
        for (x, y) in [(r.x, r.y), (r.right() - d, r.y), (r.x, r.bottom() - d), (r.right() - d, r.bottom() - d)] {
            let c = R::new(x, y, d, d);
            g.push_clip(&geom, c);
            page_shadow(st, p.id, r, rad);
            g.pop_layer();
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

/// A page's grip, tsubasa_strip.mm's by its sizes: a 40 by 20 pill of three dots (with its pin, its
/// developer mark, a ring while it loads), that opens to 28 tall round the page's controls.
fn grip(st: &mut State, p: &Page, r: R) {
    let id = p.id;
    let ui = st.look.ui.max(1.0);
    let o = st.grips.get(&id).copied().unwrap_or(0.0);
    let finding = st.find.as_ref().is_some_and(|f| f.tab == id);
    let (ch, oh) = (20.0 * ui, 28.0 * ui);
    let room = (r.w - 16.0).max(60.0);

    // The closed pill's parts.
    let dev = p.has(PAGE_DEVELOPER);
    let errors = if dev { st.ex.developer.get(&id).and_then(|v| v["errors"].as_u64()).unwrap_or(0) } else { 0 };
    let err = if errors > 99 { "99+".to_string() } else { errors.to_string() };
    let mark = (13.0 * ui).round();
    let err_w = if errors > 0 { (st.g.text_w(&err, Font::Semi, 9.5 * ui).ceil() + (10.0 * ui).round()).max((14.0 * ui).round()) } else { 0.0 };
    let lead = if dev { mark + if err_w > 0.0 { err_w + 4.0 } else { 0.0 } + 6.0 } else { 0.0 };
    let load = st.toward(id ^ LOADING, p.loading >= 0.0 && !p.has(PAGE_ASLEEP), 16.0, 9.0);
    let ring = ch - (6.0 * ui).round();
    let trail = (ring - (3.0 * ui).round()) * load;
    let dot = 3.5 * ui;
    let (pin_box, pin_gap) = ((12.0 * ui).round(), (dot * 1.6).round());
    let pinned = p.has(PAGE_PINNED);
    let pin_extra = if pinned { pin_gap + pin_box - ui.round() } else { 0.0 };
    let cw = 40.0 * ui + pin_extra + lead + trail;

    // The open one's, left to right.
    let h = oh - 6.0;
    let fs = (14.0 * ui).round();
    let handle_w = (16.0 * ui).round();
    let width_w = (34.0 * ui).round();
    let boost = st.boosts.on_tab(id);
    let news = st.news(id);
    let count = news.to_string();
    let news_w = if news > 0 { h + st.g.text_w(&count, Font::Semi, 9.5 * ui).ceil() + 4.0 } else { 0.0 };
    let rest = 3.0 + handle_w + 8.0 + fs + 6.0 + 8.0 + h + 2.0 + 3.0 * h + if boost.is_some() { h } else { 0.0 } + news_w + 2.0 + width_w + 3.0 * h + 3.0;
    let domain = if p.domain.is_empty() { "New page" } else { p.domain.as_str() };
    let (domain, dw) = st.g.fit(domain, Font::Medium, 11.5 * ui, (180.0 * ui).min((room - rest).max(0.0)));
    let ow = if finding { find_width(ui) } else { rest + dw }.min(room);

    let (w, hh) = (cw + (ow - cw) * o, ch + (oh - ch) * o);
    let gr = R::new((r.cx() - w / 2.0).round(), r.y + 7.0, w, hh);
    let take = gr.inset(-4.0, -4.0);
    hit(st, take, Hit::Grip(id));
    st.over_pages.push(take);
    if !finding && note(st, id, gr) {
        return;
    }
    glass(st, gr, hh / 2.0, true, o * 0.6);

    if o < 1.0 {
        let a = 1.0 - o;
        let dots_w = lead + 5.0 * dot + pin_extra;
        let x = (gr.cx() - dots_w / 2.0 - trail / 2.0).round();
        let cy = gr.y + ch / 2.0;
        if dev {
            // Its developer tools are open: </>, and its console's errors.
            st.g.icon('\u{E943}', R::new(x, cy - mark / 2.0, mark, mark), 9.0 * ui, crate::devtools::COLOUR.a(a));
            if errors > 0 {
                let bh = (14.0 * ui).round();
                let b = R::new(x + mark + 4.0, cy - bh / 2.0, err_w, bh);
                st.g.round(b, bh / 2.0, C(1.0, 0.27, 0.23, 0.40 * a));
                st.g.stroke_round(b.inset(0.25, 0.25), bh / 2.0 - 0.25, C(1.0, 0.45, 0.40, 0.65 * a), 0.5);
                st.g.text(&err, b, Font::Semi, 9.5 * ui, C(1.0, 0.80, 0.77, a), Align::Center);
            }
        }
        for i in 0..3 {
            st.g.circle(x + lead + (i as f32 * 2.0 + 0.5) * dot, cy, dot / 2.0, C::white(0.7 * a));
        }
        if pinned {
            st.g.icon('\u{E840}', R::new(x + lead + 5.0 * dot + pin_gap - ui.round(), cy - pin_box / 2.0, pin_box, pin_box), 10.0 * ui, C::white(0.75 * a));
        }
        if load > 0.0 {
            // At least a sliver, so it reads as working before the first progress.
            let part = st.ease(id ^ LOADED, if p.loading >= 0.0 { p.loading.clamp(0.12, 1.0) } else { 1.0 }, 10.0);
            let turn = if p.loading >= 0.0 { (st.started.elapsed().as_secs_f32() / 0.9).fract() } else { 0.0 };
            let (cx, rad) = (gr.right() - ch / 2.0, ring / 2.0 - 1.0);
            st.g.arc(cx, cy, rad, 1.0, C::white(0.18 * a * load), 1.6);
            st.g.arc_from(cx, cy, rad, turn, part, C::white(0.95 * a * load), 1.6);
            st.drew_moving = true;
        } else {
            st.unease(id ^ LOADED);
        }
        // Something on it is new since it was last read: a glowing dot.
        if news > 0 {
            let d = (7.0 * ui).round() / 2.0;
            let (x, y) = (gr.right() - d + 2.0, gr.y + d - 2.0);
            st.g.radial(R::new(x - 9.0, y - 9.0, 18.0, 18.0), x, y, 9.0, 9.0, &[(0.0, crate::memory::AMBER.a(0.55 * a)), (0.4, crate::memory::AMBER.a(0.35 * a)), (1.0, crate::memory::AMBER.a(0.0))]);
            st.g.circle(x, y, d, crate::memory::AMBER.a(a));
        }
    }
    if o < 0.2 {
        return;
    }
    let a = o;
    if o < 1.0 {
        st.g.push_round_clip(gr, hh / 2.0);
    }
    if finding {
        find_bar(st, gr, a);
    } else {
        let ink = C::white(0.75 * a);
        let y = gr.y + 3.0;
        let mut x = (gr.cx() - ow / 2.0).round() + 3.0;
        // Six dots to drag the page by.
        let handle = R::new(x, y, handle_w, h);
        hit(st, handle, Hit::GripMove(id));
        let k = st.lit(Hit::GripMove(id));
        let u = h / 22.0;
        for i in 0..6 {
            let (cx, cy) = ((i % 2) as f32 - 0.5, (i / 2) as f32 - 1.0);
            st.g.circle(handle.cx() + cx * 4.6 * u, handle.cy() + cy * 4.6 * u, 1.2 * u, C::white((0.55 + 0.25 * k) * a));
        }
        x += handle_w;
        // Whose page it is: its address in the panel.
        let ar = R::new(x, y, 8.0 + fs + 6.0 + dw + 8.0, h);
        let ah = Hit::GripAddress(id);
        hit(st, ar, ah);
        let z = press(st, ar, ah, 0.94);
        wash(st, ar, 7.0, ah, 0.10 * a);
        let fv = st.fav(id);
        fav_tile(st, R::new(ar.x + 8.0, ar.y + (h - fs) / 2.0, fs, fs), &p.fav_letter, p.fav_rgb, fv.as_ref(), a);
        st.g.text(&domain, R::new(ar.x + 14.0 + fs, ar.y, dw + 1.0, h), Font::Medium, 11.5 * ui, C::white(0.9 * a), Align::Left);
        st.g.unscale(z);
        x = ar.right();
        let mut btn = |st: &mut State, w: f32, glyph: char, h_: Hit, ink: C| {
            let br = R::new(x, y, w, h);
            if h_ == Hit::None {
                x += w;
                return br;
            }
            hit(st, br, h_);
            let z = press(st, br, h_, 0.94);
            wash(st, br, 7.0, h_, 0.10 * a);
            if glyph != ' ' {
                st.g.icon(glyph, R::new(br.x, br.y, h, h), 11.0 * ui, ink);
            }
            st.g.unscale(z);
            x += w;
            br
        };
        btn(st, h, '\u{E9E9}', Hit::GripSite(id), ink);
        btn(st, 2.0, ' ', Hit::None, ink);
        btn(st, h, I_BACK, Hit::GripBack(id), ink);
        btn(st, h, I_FORWARD, Hit::GripForward(id), ink);
        btn(st, h, I_RELOAD, Hit::GripReload(id), ink);
        // The person's boosts on this page: a wand (red when one no longer works).
        if let Some((_, broken, peeking)) = boost {
            btn(st, h, if peeking { '\u{E7B3}' } else { '\u{E790}' }, Hit::GripBoosts(id), if broken { C(1.0, 0.27, 0.23, a) } else { ink });
        }
        // How much is new since the page was last read; a click goes to the next.
        if news > 0 {
            let hk = Hit::Act(crate::ui::key(&format!("news/{id}")));
            let nr = btn(st, news_w, '\u{E945}', hk, ink);
            let hk = crate::ui::act(st, nr, &format!("news/{id}"), move |st| st.memory_next(id));
            crate::ui::tip(st, hk, format!("{news} new since you were last here: click for the next"));
            st.g.text(&count, R::new(nr.x + h - 5.0, nr.y, nr.w - h + 5.0, h), Font::Semi, 9.5 * ui, C::white(0.8 * a), Align::Left);
        }
        btn(st, 2.0, ' ', Hit::None, ink);
        let wr = btn(st, width_w, ' ', Hit::GripWidth(id), ink);
        st.g.text(&width_label(p.width), wr, Font::Semi, 10.5 * ui, C::white(0.8 * a), Align::Center);
        btn(st, h, if pinned { I_UNPIN } else { I_PIN }, Hit::GripPin(id), ink);
        btn(st, h, '\u{E943}', Hit::GripDev(id), if dev { crate::devtools::COLOUR.a(a) } else { ink });
        btn(st, h, I_CLOSE, Hit::GripClose(id), ink);
    }
    if o < 1.0 {
        st.g.pop_layer();
    }
}

/// Eased values of a page's loading ring: whether it shows, and how far it's filled.
const LOADING: u64 = 0x10ad_0000_0000_0000;
const LOADED: u64 = 0x10ae_0000_0000_0000;

/// Words in the grip for a moment ("Bookmarked"): the pill opens out to them, and closes again on
/// their going. True while they have it.
fn note(st: &mut State, id: u64, grip: R) -> bool {
    let now = st.ev.note.clone().filter(|n| n.tab == id);
    // The grip opened (the pointer on it) has its controls, unless a click on the words does something.
    let open = st.grips.get(&id).copied().unwrap_or(0.0) > 0.0;
    let on = now.is_some();
    let Some(n) = now.or_else(|| st.ev.note_gone.clone().filter(|n| n.tab == id)) else { return false };
    if open && n.act.is_none() {
        return false;
    }
    let ui = st.look.ui.max(1.0);
    let k = st.toward(crate::ui::key("note"), on, 9.0, 12.0);
    if !on && k <= 0.0 {
        st.ev.note_gone = None;
        return false;
    }
    let (pad, icon) = ((12.0 * ui).round(), (13.0 * ui).round());
    let tw = st.g.text_w(&n.text, Font::Semi, 11.5 * ui).ceil();
    let full = pad + icon + (6.0 * ui).round() + tw + pad;
    let (w, h) = (grip.w + (full - grip.w) * k, grip.h + (28.0 * ui - grip.h) * k);
    let r = R::new(grip.cx() - w / 2.0, grip.y, w, h);
    st.over_pages.push(r);
    glass(st, r, h / 2.0, true, 0.6 * k);
    if let Some(f) = &n.act {
        let hh = crate::ui::act_rc(st, r, "note/act", f.clone());
        wash(st, r, h / 2.0, hh, 0.08);
    }
    // The words once there's room for them, the picture with a small pop.
    let ink = ((k - 0.45) / 0.5).clamp(0.0, 1.0);
    st.g.push_round_clip(r, h / 2.0);
    let x = r.cx() - full / 2.0 + pad;
    let ir = R::new(x, r.y, icon, h);
    let z = st.g.scale_about(0.6 + 0.4 * ink, ir.cx(), ir.cy());
    st.g.icon(n.glyph, ir, 11.0 * ui, C::white(ink));
    st.g.unscale(z);
    st.g.text(&n.text, R::new(x + icon + (6.0 * ui).round(), r.y, tw + 2.0, h), Font::Semi, 11.5 * ui, C::white(ink), Align::Left);
    st.g.pop_layer();
    true
}

/// How wide the find bar is: a glass, a field of 190, how many of 72, three buttons.
fn find_width(ui: f32) -> f32 { 11.0 + (14.0 * ui).round() + 6.0 + (190.0 * ui).round() + 6.0 + (72.0 * ui).round() + 6.0 + 3.0 * (28.0 * ui - 6.0) + 3.0 }

/// The find field's letters.
pub const FIND_SIZE: f32 = 12.0;

pub fn find_bar(st: &mut State, gr: R, a: f32) {
    let Some(f) = st.find.as_ref() else { return };
    let ui = st.look.ui.max(1.0);
    let (text, count, ordinal) = (f.field.text(), f.count, f.ordinal);
    let field = f.field.clone();
    let b = gr.h.min(28.0 * ui) - 6.0;
    let y = gr.y + (gr.h - b) / 2.0;
    let fs = (14.0 * ui).round();
    st.g.icon(I_SEARCH, R::new(gr.x + 11.0, y, fs, b), 11.0 * ui, C::white(0.6 * a));
    let mut rx = gr.right() - 3.0 - b;
    let any = count > 0;
    for (glyph, h) in [(I_CLOSE, Hit::FindClose), (I_DOWN, Hit::FindNext), (I_UP, Hit::FindPrev)] {
        let br = R::new(rx, y, b, b);
        hit(st, br, h);
        let z = press(st, br, h, 0.94);
        wash(st, br, 7.0, h, 0.10 * a);
        let ink = if any || h == Hit::FindClose { 0.75 } else { 0.35 };
        st.g.icon(glyph, br, if h == Hit::FindClose { 11.0 } else { 10.0 } * ui, C::white(ink * a));
        st.g.unscale(z);
        rx -= b;
    }
    let cw = (72.0 * ui).round();
    let cr = R::new(rx + b - 6.0 - cw, y, cw, b);
    let (label, ink) = if text.is_empty() {
        (String::new(), C::white(0.55 * a))
    } else if any {
        (format!("{} of {count}", ordinal.max(1)), C::white(0.55 * a))
    } else {
        ("No matches".to_string(), C(1.0, 0.27, 0.23, a))
    };
    st.g.text(&label, cr, Font::Medium, 11.0 * ui, ink, Align::Right);
    let fx = gr.x + 11.0 + fs + 6.0;
    let fr = R::new(fx, y, (cr.x - 6.0 - fx).max(10.0), b);
    draw_field(st, &field, fr, FIND_SIZE * ui, "Find in page", true, Hit::FindField);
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

/// Whether dark letters read better on a colour.
pub fn is_light(c: Rgb) -> bool { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b > 0.62 }

// --- The tab bar ---

// The macOS bar's sizes (tsubasa_bar.mm), at the chrome's scale: glass groups 32 pt tall with
// 11 pt corners, 28 pt controls 2 pt inside them with 9 pt corners (concentric).
const GROUP_H: f32 = 32.0;
const GROUP_R: f32 = 11.0;
const ITEM: f32 = 28.0;
const ITEM_R: f32 = 9.0;

/// A control in a bar group: the macOS controls' hover fill (the chrome's foreground at 10%).
fn item_fill(st: &mut State, r: R, h: Hit) { wash(st, r, (ITEM_R * st.look.ui.max(1.0)).round(), h, 0.10) }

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

    // The window's own buttons at the far right, in a group like the others (the pointer over one
    // fills it as it does the bar's other controls). Each takes the bar's whole height, and Close to
    // the window's corner, so throwing the pointer there finds them.
    let bw = (38.0 * ui).round();
    let wg = R::new(st.w - pad - 3.0 * (bw + 2.0) - 2.0, gy, 3.0 * (bw + 2.0) + 2.0, gh);
    glass(st, wg, gr, false, 0.0);
    let mut wx = wg.x + 2.0;
    for (glyph, h) in [(I_MIN, Hit::Min), (if st.maximized { I_RESTORE } else { I_MAX }, Hit::Max), (I_WIN_CLOSE, Hit::Close)] {
        let r = R::new(wx, iy, bw, it);
        let all = R::new(wx - if h == Hit::Min { 2.0 } else { 1.0 }, y0, if h == Hit::Close { st.w - wx + 1.0 } else { bw + 2.0 }, band);
        hit(st, all, h);
        if h == Hit::Close && st.hover == h {
            st.g.round(r, ir, if st.pressed == h { C(0.62, 0.09, 0.09, 1.0) } else { C(0.77, 0.11, 0.11, 1.0) });
        } else {
            item_fill(st, r, h);
        }
        st.g.icon(glyph, r, 9.5 * ui, C::white(if st.hover == h { 1.0 } else { 0.85 }));
        wx += bw + 2.0;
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
    let rg = R::new(wg.x - 8.0 - right_w, gy, right_w, gh);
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
        let z = press(st, r, h, 0.94);
        item_fill(st, r, h);
        let s = (16.0 * ui).round();
        crate::cards::extension_icon(st, e, R::new(r.cx() - s / 2.0, r.cy() - s / 2.0, s, s));
        st.g.unscale(z);
        crate::ui::tip(st, h, e["name"].as_str().unwrap_or(""));
        x += it + 2.0;
    }
    for (w, h) in widths {
        let r = R::new(x, iy, w, it);
        hit(st, r, h);
        let z = press(st, r, h, 0.94);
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
        st.g.unscale(z);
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
    let z = press(st, sb, Hit::Space, 0.94);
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
    st.g.unscale(z);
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
    let slash_w = (12.0 * ui).round();
    enum Slot {
        Rule,
        Gap,
        Chip(u64, String, f32),
        Tab(usize, Option<(String, f32)>, bool),
    }
    let avail = (hi - lo).max(0.0);
    // Every tab with its title (Settings › Layout): the most of it that lets every tab fit, in
    // steps; when even the smallest doesn't, the tabs furthest from the one in front fold to their
    // icons one by one, so the titles near it stay (tsubasa_bar.mm).
    let named = |p: &Page| -> String {
        let t = if !p.title.is_empty() { p.title.as_str() } else if !p.domain.is_empty() { p.domain.as_str() } else { "New page" };
        if look.tab_titles != 0 { crate::titles::tidy(t, &p.domain) } else { t.to_string() }
    };
    let mut caps: HashMap<u64, f32> = HashMap::new();
    if look.tab_titles != 0 {
        let shown: Vec<&Page> = pages.iter().filter(|p| !fold_of(p.folder).is_some_and(|f| f.collapsed)).collect();
        let front = shown.iter().position(|p| p.has(PAGE_FOCUSED)).unwrap_or(0);
        let others: Vec<(usize, u64, f32)> =
            shown.iter().enumerate().filter(|(_, p)| !p.has(PAGE_FOCUSED)).map(|(i, p)| (i, p.id, st.g.text_w(&named(p), Font::Medium, 12.0 * ui).ceil() + 2.0)).collect();
        let labels = folds.iter().filter(|f| pages.iter().any(|p| p.folder == f.id)).count() as f32 * (120.0 * ui).round();
        let own = shown.get(front).map_or(0.0, |p| 14.0 + st.g.text_w(&named(p), Font::Medium, 12.0 * ui).min(150.0) + slash_w);
        let fixed = 2.0 + 8.0 + (it + 2.0) * (shown.len() as f32 + 1.0) + labels + own;
        let need = |c: f32| fixed + others.iter().map(|(_, _, w)| 12.0 + w.min(c)).sum::<f32>();
        if let Some(c) = [130.0, 104.0, 80.0, 56.0].iter().map(|s| (s * ui).round()).find(|c| need(*c) <= avail) {
            caps.extend(others.iter().map(|(_, id, _)| (*id, c)));
        } else {
            let c = (80.0 * ui).round();
            let mut left = need(c);
            let mut order = others.clone();
            order.sort_by(|a, b| (b.0.abs_diff(front), b.0).cmp(&(a.0.abs_diff(front), a.0)));
            for (_, id, w) in order {
                if left <= avail {
                    caps.insert(id, c);
                } else {
                    left -= 12.0 + w.min(c);
                }
            }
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
        let cap = if focused { Some(150.0) } else { caps.get(&p.id).copied() };
        let label = cap.map(|c| st.g.fit(&named(p), Font::Medium, 12.0 * ui, c));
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
    // Where everything goes: one after another, or making room for a tab being dragged.
    st.dock_row = (dg.x + 2.0, slots[a..b].iter().map(|(w, s)| (if let Slot::Tab(i, ..) = s { pages[*i].id } else { 0 }, *w)).collect());
    let dragged = if let Some(Drag::Tab(id)) = st.drag { pages.iter().any(|p| p.id == id).then_some(id) } else { None };
    let places: Vec<f32> = match dragged {
        Some(id) => st.dock_way(id, st.pointer.0).2,
        None => slots[a..b].iter().scan(dg.x + 2.0, |x, (w, _)| Some(std::mem::replace(x, *x + w))).collect(),
    };
    // The folders' capsules first, under their pages (not while a tab is dragged).
    if dragged.is_none() {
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
        for ((w, slot), x) in slots[a..b].iter().zip(places.iter().copied()) {
            if let Slot::Tab(i, ..) = slot {
                let p = &pages[*i];
                let (mut px, mut pw) = st.dock_at.get(&p.id).copied().unwrap_or((x, w - 2.0));
                px += (x - px) * if dragged == Some(p.id) { 1.0 } else { k };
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
        }
        for id in st.dock_at.keys().filter(|id| !at.contains_key(id)).copied().collect::<Vec<_>>() {
            st.unease(id ^ BORN);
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
    let mut drawn = 0;
    let agent = st.agent_in_use();
    // The one being dragged last: it goes over the others.
    let mut order: Vec<usize> = (0..b - a).collect();
    if let Some(id) = dragged {
        order.sort_by_key(|n| matches!(&slots[a + n].1, Slot::Tab(i, ..) if pages[*i].id == id));
    }
    for n in order {
        let (sw_, slot) = &slots[a + n];
        let x = places[n];
        match slot {
            Slot::Rule if dragged.is_none() => st.g.fill(R::new(x + 3.0, gy + 8.0, 1.0, gh - 16.0), C::white(0.18)),
            Slot::Rule | Slot::Gap => {}
            Slot::Chip(fid, label, lw) => {
                let Some(f) = fold_of(*fid) else { continue };
                let r = R::new(x, iy, sw_ - 2.0, it);
                let h = Hit::DockFold(*fid);
                hit(st, r, h);
                let z = press(st, r, h, 0.94);
                let a = if fold_asleep(*fid) { 0.5 } else { 1.0 };
                let k = st.lit(h);
                st.g.round(r, ir, C::rgb(f.rgb, 0.3 * a * k));
                let glyph = if f.collapsed { '\u{E8D5}' } else { I_FOLDER };
                st.g.icon(glyph, R::new(r.x + (6.0 * ui).round(), r.y, (16.0 * ui).round(), r.h), 11.0 * ui, C::rgb(f.rgb, a));
                // Closed, the name is in the bar's own colour (only the icon keeps the folder's).
                let (font, ink) = if f.collapsed { (Font::Medium, C::white(0.72 * a)) } else { (Font::Semi, C::rgb(f.rgb, a)) };
                st.g.text(label, R::new(r.x + (25.0 * ui).round(), r.y, lw + 1.0, r.h), font, 11.5 * ui, ink, Align::Left);
                st.g.unscale(z);
            }
            Slot::Tab(i, label, away) => {
                let p = &pages[*i];
                drawn += 1;
                let r = R::new(x, iy, sw_ - 2.0, it);
                let (ax, aw) = st.dock_at.get(&p.id).copied().unwrap_or((r.x, r.w));
                let t = DockTab {
                    r: R::new(ax, r.y, aw, r.h),
                    at: r,
                    label: label.as_ref().map(|(t, _)| t.as_str()),
                    full: named(p),
                    away: *away,
                    dragged: dragged == Some(p.id),
                    agent: agent == Some(p.id),
                };
                dock_tab(st, p, t);
            }
        }
    }
    let mut x = dg.x + 2.0 + slots[a..b].iter().map(|s| s.0).sum::<f32>();
    let total_tabs = slots.iter().filter(|s| matches!(s.1, Slot::Tab(..))).count();
    let left = total_tabs - drawn;
    if left > 0 {
        let r = R::new(x, iy, more_w - 2.0, it);
        hit(st, r, Hit::DockMore);
        let z = press(st, r, Hit::DockMore, 0.94);
        item_fill(st, r, Hit::DockMore);
        st.g.text(&format!("+{left}"), r, Font::Semi, 12.0 * ui, C::white(0.85), Align::Center);
        st.g.unscale(z);
        x += more_w;
    }
    // + : a new page (Ctrl+T).
    let r = R::new(x, iy, it, it);
    hit(st, r, Hit::DockPlus);
    let z = press(st, r, Hit::DockPlus, 0.94);
    item_fill(st, r, Hit::DockPlus);
    st.g.icon(I_ADD, r, 12.0 * ui, C::white(0.7));
    st.g.unscale(z);
    if !st.picked.is_empty() {
        pick_bar(st, dg);
    }
    if let Some(r) = playing {
        crate::cards::player_card(st, r);
    }
}

/// Eased values of a tab in the dock: how much it has come in, its title, its cross.
const BORN: u64 = 0xd0c0_0000_0000_0000;
const TITLED: u64 = 0xd0c1_0000_0000_0000;
const CROSS: u64 = 0xd0c2_0000_0000_0000;

/// A tab in the dock, as TsubasaDockItem draws it.
struct DockTab<'a> {
    /// Where it's drawn (gliding), and where it's going.
    r: R,
    at: R,
    /// Its title as it fits, if it shows one, and all of it.
    label: Option<&'a str>,
    full: String,
    away: bool,
    dragged: bool,
    /// An agent is working on its page.
    agent: bool,
}

fn dock_tab(st: &mut State, p: &Page, t: DockTab) {
    let look = st.look;
    let ui = look.ui.max(1.0);
    let id = p.id;
    let (it, fav, slash_w, ir) = ((ITEM * ui).round(), (16.0 * ui).round(), (12.0 * ui).round(), (ITEM_R * ui).round());
    let r = t.r;
    let h = Hit::Dock(id);
    hit(st, t.at, h);
    let focused = p.has(PAGE_FOCUSED);
    let picked = st.picked.contains(&id);
    let icon_only = t.label.is_none();
    // Its cross shows while the pointer is on it: at the title's end, or on the icon's corner.
    let over = matches!(st.hover, Hit::Dock(t) | Hit::DockClose(t) | Hit::PinBack(t) if t == id) && st.drag.is_none();
    let cross = st.toward(id ^ CROSS, over, 24.0, 28.0);
    let born = st.toward(id ^ BORN, true, 14.0, 14.0);
    let lit = st.lit(h).max(st.lit(Hit::DockClose(id))).max(st.lit(Hit::PinBack(id)));
    let alpha = born * if p.has(PAGE_ASLEEP) { 0.5 } else { 1.0 };
    let z = press(st, r, h, 0.94);
    if t.dragged {
        st.g.shadow(r, ir, 6.0, 2.0, C::black(0.35));
        st.g.round(r, ir, C(0.22, 0.22, 0.23, 0.92));
    }
    if picked {
        st.g.round(r, ir, C::rgb(look.accent, 0.22));
    } else if lit > 0.0 {
        st.g.round(r, ir, C::white(if focused { 0.06 } else { 0.10 } * lit * alpha));
    }
    // One border, by what matters most: picked, then the agent's (breathing), then developer tools.
    if picked {
        st.g.stroke_round(r.inset(1.0, 1.0), ir - 1.0, C::rgb(look.accent, 1.0), 2.0);
    } else if t.agent {
        let a = 0.675 + 0.325 * (st.started.elapsed().as_secs_f32() / 1.4 * std::f32::consts::PI).cos();
        st.g.stroke_round(r.inset(0.75, 0.75), ir - 0.75, C(0.66, 0.52, 1.0, a), 1.5);
        st.drew_moving = true;
    } else if p.has(PAGE_DEVELOPER) {
        st.g.stroke_round(r.inset(0.75, 0.75), ir - 0.75, crate::devtools::COLOUR.a(0.9 * alpha), 1.5);
    }
    // Pinned and away from its address: "icon /" is a button back to it.
    let mut tx = r.x + it;
    if t.away {
        let pb = R::new(r.x + 2.0, r.y + 2.0, it - 4.0 + slash_w, r.h - 4.0);
        hit(st, pb, Hit::PinBack(id));
        wash(st, pb, ir - 2.0, Hit::PinBack(id), 0.14);
        st.g.text("/", R::new(r.x + it - 4.0, r.y, slash_w, r.h), Font::Medium, 13.0 * ui, C::white(0.45 * alpha), Align::Center);
        tx += slash_w;
    }
    let fv = st.fav(id);
    let fr = R::new(r.x + (it - fav) / 2.0, r.cy() - fav / 2.0, fav, fav);
    fav_tile(st, fr, &p.fav_letter, p.fav_rgb, fv.as_ref(), alpha);
    // A watch on its page: a dot on its icon, the eye's colour while it watches and teal once it happened.
    if let Some(fired) = st.watch_on(&p.url) {
        let b = (7.0 * ui).round() / 2.0;
        let (cx, cy) = (fr.x - 2.0 + b, fr.y - 2.0 + b);
        st.g.circle(cx, cy, b, if fired { C(0.3, 0.9, 0.75, alpha) } else { C(0.74, 0.64, 1.0, alpha) });
        st.g.stroke_round(R::new(cx - b + 0.5, cy - b + 0.5, 2.0 * b - 1.0, 2.0 * b - 1.0), b - 0.5, C::black(0.35 * alpha), 1.0);
    }
    if p.has(PAGE_DEVELOPER) {
        let b = (11.0 * ui).round();
        let br = R::new(fr.right() - b / 2.0 - 1.0, fr.y - 3.0, b, b);
        st.g.round(br, b / 2.0, crate::devtools::COLOUR.a(alpha));
        st.g.icon('\u{E943}', br, 7.0 * ui, C::black(alpha));
    }
    let b = ((if icon_only { 13.0 } else { 18.0 }) * ui).round();
    if let Some(label) = t.label {
        // The title comes in as the tab opens to it, and makes room for the cross.
        let shown = st.toward(id ^ TITLED, true, 13.0, 13.0);
        let room = if cross > 0.0 && over { b + (2.0 * ui).round() } else { 0.0 };
        let tw = (r.right() - tx - 6.0 - room).max(0.0);
        let ink = C::white(if focused { 0.9 } else { 0.72 } * alpha * shown);
        st.g.clip(R::new(tx, r.y, (r.right() - tx).max(0.0), r.h));
        if room > 0.0 {
            let (short, _) = st.g.fit(&t.full, Font::Medium, 12.0 * ui, tw);
            st.g.text(&short, R::new(tx, r.y, tw + 2.0, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
        } else {
            st.g.text(label, R::new(tx, r.y, (r.w - it).max(0.0) + 2.0, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
        }
        st.g.unclip();
    } else {
        st.unease(id ^ TITLED);
    }
    if cross > 0.0 {
        let c = if icon_only { R::new(r.right() - b, r.y, b, b) } else { R::new(r.right() - b - (5.0 * ui).round(), r.cy() - b / 2.0, b, b) };
        let ch = Hit::DockClose(id);
        if over {
            hit(st, c, ch);
        }
        let z = st.g.scale_about(0.6 + 0.4 * cross, c.cx(), c.cy());
        let z2 = press(st, c, ch, 0.85);
        if icon_only {
            st.g.round(c, b / 2.0, C(0.22, 0.22, 0.22, cross));
            st.g.stroke_round(c.inset(0.25, 0.25), b / 2.0 - 0.25, C::black(0.25 * cross), 0.5);
        }
        wash(st, c, b / 2.0, ch, 0.18 * cross);
        st.g.icon(I_CLOSE, c, (if icon_only { 6.5 } else { 8.5 }) * ui, C::white(0.8 * cross));
        st.g.unscale(z2);
        st.g.unscale(z);
    }
    st.g.unscale(z);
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
        crate::draw::wash(st, r, (10.0 * ui).round(), hh, 0.12);
        let gc = if *what == 3 { C(1.0, 0.55, 0.5, 1.0) } else { ink };
        st.g.icon(*glyph, R::new(r.x + (8.0 * ui).round(), r.y, (16.0 * ui).round(), r.h), 11.5 * ui, gc);
        st.g.text(title, R::new(r.x + (28.0 * ui).round(), r.y, bw, r.h), Font::Medium, 12.0 * ui, ink, Align::Left);
        x += bw + 2.0;
    }
    let d = R::new(x + (4.0 * ui).round(), y0 + pad, bh, bh);
    hit(st, d, Hit::PickDone);
    crate::draw::wash(st, d, bh / 2.0, Hit::PickDone, 0.12);
    st.g.icon(I_CLOSE, d, 10.0 * ui, C::white(0.5));
}


// --- Popovers ---

pub fn pop_card(st: &mut State, w: f32, h: f32) -> R {
    let top = st.look.bar_top != 0;
    let y = if top { st.look.band + 8.0 } else { st.h - st.look.band - 8.0 - h };
    let r = pop_card_at(st, st.pop_anchor, y, w, h);
    st.pop_below = top;
    r
}

/// The same centred on `cx`, its top at `y` (kept in the window).
pub fn pop_card_at(st: &mut State, cx: f32, y: f32, w: f32, h: f32) -> R {
    let full = R::new(0.0, 0.0, st.w, st.h);
    hit(st, full, Hit::PopScrim);
    let x = (cx - w / 2.0).clamp(10.0, (st.w - w - 10.0).max(10.0));
    let y = y.clamp(8.0, (st.h - h - 8.0).max(8.0));
    let r = R::new(x, y, w, h);
    (st.pop_card, st.pop_below) = (r, true);
    // Opaque: what's under it may be a page, whose words would show through (they aren't
    // Tsubasa's to blur).
    lift(st, r, 18.0, 1.0, 1.0);
    st.g.round(r, 18.0, C(0.09, 0.09, 0.10, 1.0));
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
        Pop::Spaces => crate::pops::spaces(st),
        Pop::Settings => crate::pops::layout(st),
        Pop::Site(tab) => crate::cards::site_card(st, tab),
        Pop::Downloads => crate::cards::downloads(st),
        Pop::Extensions => crate::cards::extensions(st),
        Pop::Memory => crate::pops::memory(st),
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
            let k = st.lit(Hit::AskNo);
            st.g.round(nr, 17.0, C::white(0.1 + 0.08 * k));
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
            let k = st.lit(Hit::ConfirmYes);
            st.g.round(yes, 17.0, C::rgb(st.look.accent, 1.0 - 0.15 * k));
            st.g.text("Move", yes, Font::Semi, 13.0, C::rgb(st.look.on_accent, 1.0), Align::Center);
            let k = st.lit(Hit::ConfirmNo);
            st.g.round(no, 17.0, C::white(0.1 + 0.08 * k));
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
    let fav = st.fav(p.id);
    let asleep = if p.has(PAGE_ASLEEP) { 0.5 } else { 1.0 };
    st.g.round(r, rad, C(0.07, 0.07, 0.075, 1.0));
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

// --- A space's name, icon and colours ---

/// How wide the popover is.
pub const THEME_W: f32 = 344.0;

/// Where the colour pad's colours are, in its frame.
pub fn pad_grid(r: R) -> R { r.inset(14.0, 14.0) }

/// Where a colour is on the pad: its hue across, how strong it is up.
pub fn pad_point(g: R, hue: f32, sat: f32) -> (f32, f32) { (g.x + hue / 360.0 * g.w, g.y + (1.0 - sat) * g.h) }

fn hsl(h: f32, s: f32, l: f32) -> C {
    let [r, g, b] = tsubasa_core::theme::hsl(h, s, l);
    C(r, g, b, 1.0)
}

/// Colours to start from: their hues, how strong, how light, and the chrome's mode (0 light, 1
/// dark, 2 auto). The Mac's (tsubasa_theme.mm's kPresets).
type Preset = (&'static str, &'static [(f32, f32)], f32, u32);
const PRESETS: [Preset; 18] = [
    ("Ocean", &[(214.0, 0.8), (190.0, 0.7)], 0.5, 1),
    ("Lilac", &[(270.0, 0.55), (300.0, 0.5)], 0.62, 0),
    ("Ember", &[(14.0, 0.85), (40.0, 0.8)], 0.5, 1),
    ("Moss", &[(110.0, 0.45), (150.0, 0.5)], 0.45, 1),
    ("Sand", &[(38.0, 0.45), (25.0, 0.4)], 0.72, 0),
    ("Rose", &[(340.0, 0.65), (10.0, 0.6)], 0.6, 0),
    ("Ink", &[(230.0, 0.25)], 0.25, 1),
    ("Mint", &[(160.0, 0.55), (180.0, 0.5)], 0.65, 0),
    ("Dusk", &[(260.0, 0.6), (320.0, 0.6), (20.0, 0.7)], 0.45, 1),
    ("Citrus", &[(50.0, 0.85), (90.0, 0.7)], 0.62, 0),
    ("Glacier", &[(195.0, 0.35), (220.0, 0.4)], 0.75, 0),
    ("Neon", &[(300.0, 0.9), (190.0, 0.9), (60.0, 0.9)], 0.5, 1),
    ("Clay", &[(20.0, 0.4), (350.0, 0.35)], 0.55, 0),
    ("Forest", &[(140.0, 0.6), (90.0, 0.5)], 0.32, 1),
    ("Steel", &[(210.0, 0.12)], 0.5, 2),
    ("Peach", &[(25.0, 0.75), (350.0, 0.6)], 0.72, 0),
    ("Aurora", &[(150.0, 0.7), (200.0, 0.7), (280.0, 0.7)], 0.4, 1),
    ("Night", &[(240.0, 0.5), (260.0, 0.4)], 0.2, 1),
];

/// A space's name, icon, colours and wallpaper, laid out as the Mac's (tsubasa_theme.mm).
fn theme_popover(st: &mut State, space: u32) {
    use crate::ui;
    use std::rc::Rc;
    if st.theme_icons {
        return crate::icons::picker(st, space);
    }
    let th = st.core.space_theme(space);
    let info = st.spaces.get(space as usize).cloned().unwrap_or_default();
    let words = |l: &[&str]| l.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let clear = if info.isolated { 34.0 } else { 0.0 };
    // As tall as it is, or as the window has room for: what's between its name and Done scrolls.
    let (head, foot) = (64.0f32, 52.0f32);
    let body = 40.0 + 172.0 + 32.0 + 74.0 + 90.0 + 12.0 + 34.0 + 22.0 + 36.0 + 30.0 + 90.0 + 12.0 + 34.0 + clear;
    let tall = (head + body + foot).min((st.h - st.look.band - 24.0).max(260.0));
    let c = pop_card(st, THEME_W, tall);
    let (x, inner) = (c.x + 14.0, c.w - 28.0);

    // Its icon (a click shows the others) and its name; Delete.
    let ir = R::new(x, c.y + 14.0, 38.0, 38.0);
    let h = ui::act(st, ir, "theme/icon", |st| st.show_icons(true));
    ui::tip(st, h, "Choose an icon");
    let swatch = hsl(th.hue[0], th.sat[0], th.light.clamp(0.3, 0.65));
    st.g.circle(ir.cx(), ir.cy(), 19.0, swatch);
    if ui::hover(st, h) {
        st.g.circle(ir.cx(), ir.cy(), 19.0, C::white(0.12));
    }
    st.g.icon(space_icon(info.icon), ir, 16.0, C::WHITE);
    let badge = R::new(ir.x + 25.0, ir.y + 25.0, 15.0, 15.0);
    st.g.circle(badge.cx(), badge.cy(), 7.5, C(0.15, 0.15, 0.15, 1.0));
    st.g.stroke_round(badge.inset(0.5, 0.5), 7.0, C::white(0.25), 1.0);
    st.g.icon(I_EDIT, badge, 7.0, C::white(0.9));
    let many = st.spaces.len() > 1;
    let fr = R::new(x + 48.0, c.y + 16.0, inner - 48.0 - if many { 42.0 } else { 0.0 }, 34.0);
    st.g.round(fr, 10.0, C::white(0.07));
    let field = st.pop_field.clone();
    let focused = st.focus == Focus::Pop;
    draw_field(st, &field, fr.inset(10.0, 0.0), 14.0, "Name", focused, Hit::PopField);
    if many {
        let dr = R::new(c.right() - 14.0 - 34.0, fr.y, 34.0, 34.0);
        hit(st, dr, Hit::PopDeleteSpace);
        let on = st.hover == Hit::PopDeleteSpace;
        st.g.round(dr, 10.0, if on { C(0.77, 0.11, 0.11, 1.0) } else { C::white(0.05) });
        st.g.icon(I_DELETE, dr, 12.0, C::white(if on { 1.0 } else { 0.7 }));
    }

    let view = R::new(c.x, c.y + head, c.w, c.h - head - foot);
    ui::scroll(st, view, "theme/body", |st, y0| {
        let mut y = y0;
        let label = |st: &State, y: f32, t: &str, a: f32| st.g.text(t, R::new(x + 2.0, y, 90.0, 22.0), Font::Medium, 12.0, C::white(0.62 * a), Align::Left);
        // A slider from `lo` to `hi`.
        let slide = |st: &mut State, y: f32, t: &str, v: f32, (lo, hi): (f32, f32), usable: bool, set: fn(&mut Theme, f32)| {
            label(st, y, t, if usable { 1.0 } else { 0.35 });
            let r = R::new(x + 80.0, y, inner - 78.0, 22.0);
            if usable {
                ui::slider(st, r, &format!("theme/{t}"), (v - lo) / (hi - lo), Rc::new(move |st, v| st.edit_space_theme(space, |t| set(t, lo + v * (hi - lo)))));
            } else {
                let at = r.x + 8.0 + (r.w - 16.0) * ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
                st.g.round(R::new(r.x + 8.0, r.cy() - 2.0, r.w - 16.0, 4.0), 2.0, C::white(0.06));
                st.g.circle(at, r.cy(), 7.5, C(0.38, 0.38, 0.39, 1.0));
            }
        };

        let modes = [2u32, 0, 1];
        let cur = modes.iter().position(|m| *m == th.mode.min(2)).unwrap_or(0);
        ui::choice(st, R::new(x, y, inner, 28.0), "theme/mode", &words(&["Auto", "Light", "Dark"]), cur, Rc::new(move |st, i| st.edit_space_theme(space, |t| t.mode = modes[i])));
        y += 40.0;

        // The pad: every hue across, from strong to grey down; a handle for each of its colours.
        let pad = R::new(x, y, inner, 164.0);
        st.g.round(pad, 18.0, C::white(0.04));
        let g = pad_grid(pad);
        for row in 0..15 {
            let s = 1.0 - row as f32 / 14.0 * 0.92;
            for col in 0..25 {
                let h = 360.0 * col as f32 / 24.0;
                st.g.circle(g.x + g.w * col as f32 / 24.0, g.y + g.h * row as f32 / 14.0, 1.7, hsl(h, s, th.light.clamp(0.35, 0.7)).a(0.85));
            }
        }
        for i in (0..th.dots.clamp(1, 3) as usize).rev() {
            let (dx, dy) = pad_point(g, th.hue[i], th.sat[i]);
            let r = if i == 0 { 15.0 } else { 11.0 };
            st.g.shadow(R::new(dx - r, dy - r, 2.0 * r, 2.0 * r), r, 3.0, 2.0, C::black(0.5));
            st.g.circle(dx, dy, r + 1.5, C::WHITE);
            st.g.circle(dx, dy, r - 1.5, hsl(th.hue[i], th.sat[i], th.light));
        }
        hit(st, pad, Hit::Pad);
        st.pad_at = pad;
        y += 172.0;

        label(st, y + 1.0, "Colours", 1.0);
        for (k, (glyph, by, usable)) in [('\u{E738}', -1i32, th.dots > 1), (I_ADD, 1, th.dots < 3)].into_iter().enumerate() {
            let r = R::new(x + inner - 60.0 + 32.0 * k as f32, y, 28.0, 24.0);
            let mut on = false;
            if usable {
                let h = ui::act(st, r, &format!("theme/colours/{k}"), move |st| st.theme_dots(space, by));
                on = ui::hover(st, h);
            }
            st.g.round(r, 12.0, C::white(if on { 0.14 } else { 0.06 }));
            st.g.icon(glyph, r, 9.5, C::white(if usable { 0.85 } else { 0.3 }));
        }
        y += 32.0;
        let step = inner / 9.0;
        for (i, (name, dots, light, mode)) in PRESETS.into_iter().enumerate() {
            let r = R::new((x + (i % 9) as f32 * step + (step - 26.0) / 2.0).round(), y + (i / 9) as f32 * 34.0, 26.0, 26.0);
            let h = ui::act(st, r, &format!("theme/preset/{i}"), move |st| {
                st.edit_space_theme(space, |t| {
                    for (k, (h, s)) in dots.iter().enumerate() {
                        (t.hue[k], t.sat[k]) = (*h, *s);
                    }
                    (t.dots, t.light, t.mode) = (dots.len() as u32, light, mode);
                })
            });
            ui::tip(st, h, name);
            let at = if ui::hover(st, h) { r.inset(-1.5, -1.5) } else { r };
            let (a, b) = (dots[0], dots[dots.len() - 1]);
            st.g.round_grad(at, at.h / 2.0, (at.x, at.y), (at.right(), at.bottom()), &[(0.0, hsl(a.0, a.1, light)), (1.0, hsl(b.0, b.1, light))]);
            st.g.stroke_round(at.inset(0.5, 0.5), at.h / 2.0 - 0.5, C::white(0.2), 1.0);
        }
        y += 74.0;

        slide(st, y, "Intensity", th.light, (0.15, 0.85), true, |t, v| t.light = v);
        slide(st, y + 28.0, "Grain", th.grain, (0.0, 0.6), true, |t, v| t.grain = v);
        slide(st, y + 56.0, "Darkness", th.darkness, (0.0, 1.0), true, |t, v| t.darkness = v);
        y += 90.0;
        st.g.fill(R::new(x + 2.0, y, inner - 4.0, 1.0), C::white(0.08));
        y += 12.0;

        let sky = th.source == 4 && th.image == tsubasa_core::model::BUILTIN_SKY;
        label(st, y + 1.0, "Wallpaper", 1.0);
        let mut pictures = words(&["Gradient", "Cumulus", "Aurora", "Dusk", "Sky", "Your own image\u{2026}"]);
        let cur = if sky { 4 } else { [0, 1, 2, 3, 5][th.source.min(4) as usize] };
        if cur == 5 {
            let name = std::path::Path::new(&th.image).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            pictures[5] = if name.is_empty() { "Your own image\u{2026}".into() } else { format!("{name}\u{2026}") };
        }
        let w = ui::picker_w(st, &pictures, cur).clamp(120.0, inner - 84.0);
        ui::picker(st, R::new(x + inner - w - 2.0, y, w, 26.0), "theme/picture", &pictures, cur, true, Rc::new(move |st, v| st.space_picture(space, v)));
        y += 34.0;

        label(st, y - 3.0, "Dither", 1.0);
        if th.source == 0 && th.dither != 0 {
            st.g.text("Not on Gradient", R::new(x + 100.0, y - 3.0, inner - 102.0, 22.0), Font::Medium, 11.0, C::white(0.42), Align::Right);
        }
        y += 22.0;
        ui::choice(st, R::new(x, y, inner, 28.0), "theme/dither", &words(&["None", "Halftone", "Bayer", "Noise"]), th.dither.min(3) as usize, Rc::new(move |st, i| st.edit_space_theme(space, |t| t.dither = i as u32)));
        y += 36.0;
        let on = th.dither != 0;
        label(st, y, "Two-tone", if on { 1.0 } else { 0.35 });
        ui::switch(st, R::new(x + inner - 2.0 - ui::SWITCH_W, y + 1.0, ui::SWITCH_W, ui::SWITCH_H), "theme/two-tone", th.two_tone, on, Rc::new(move |st, v| st.edit_space_theme(space, |t| t.two_tone = v)));
        y += 30.0;
        slide(st, y, "Size", th.cell, (1.0, 6.0), on, |t, v| t.cell = v);
        slide(st, y + 28.0, "Contrast", th.contrast, (0.5, 2.5), on, |t, v| t.contrast = v);
        slide(st, y + 56.0, "Exposure", th.exposure, (-0.5, 0.5), on, |t, v| t.exposure = v);
        y += 90.0;
        st.g.fill(R::new(x + 2.0, y, inner - 4.0, 1.0), C::white(0.08));
        y += 12.0;

        // Its logins: the shared ones or its own (the Mac has these in Settings › Spaces).
        label(st, y + 3.0, "Logins", 1.0);
        let r = R::new(x + inner - 170.0, y, 170.0, 28.0);
        st.g.round(r, 14.0, C::white(0.07));
        for (i, t) in ["Shared", "Its own"].into_iter().enumerate() {
            let s = R::new(r.x + 3.0 + i as f32 * 82.0, r.y + 3.0, 82.0, 22.0);
            let (h, on) = (Hit::PopLogins(i as u32), usize::from(info.isolated) == i);
            hit(st, s, h);
            if on {
                st.g.round(s, 11.0, C::white(0.17));
                st.g.stroke_round(s.inset(0.25, 0.25), 11.0, C::white(0.16), 0.5);
            }
            st.g.text(t, s, Font::Medium, 12.0, C::white(if on { 1.0 } else if st.hover == h { 0.85 } else { 0.62 }), Align::Center);
        }
        y += 34.0;
        if info.isolated {
            let r = R::new(x + inner - 170.0, y, 170.0, 26.0);
            hit(st, r, Hit::PopClearLogins);
            let k = st.lit(Hit::PopClearLogins);
            st.g.round(r, 13.0, C::white(0.10 + 0.08 * k));
            st.g.text("Clear its own logins\u{2026}", r, Font::Medium, 12.0, C::white(0.95), Align::Center);
            y += clear;
        }
        y
    });

    st.g.fill(R::new(c.x + 0.5, view.bottom(), c.w - 1.0, 1.0), C::white(0.06));
    let done = R::new(x, c.bottom() - 42.0, inner, 32.0);
    hit(st, done, Hit::PopDone);
    let k = st.lit(Hit::PopDone);
    st.g.round(done, 16.0, C::rgb(st.look.accent, 0.88 + 0.12 * k));
    st.g.text("Done", done, Font::Semi, 13.0, C::rgb(st.look.on_accent, 1.0), Align::Center);
}
