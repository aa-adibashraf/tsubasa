//! The card under a page's grip that asks something: a site's permissions, a link to another app,
//! an agent that needs its person. The Mac's TsubasaPromptCard (tsubasa_strip.mm) by its numbers;
//! it grows out of the grip on a spring, and goes back into it.

use crate::draw::{fav_tile, hit, lift, press, wash, I_CLOSE};
use crate::gfx::{Align, Font, C, R};
use crate::motion::{self, come_at};
use crate::ui::{self, key, Act};
use crate::win::{Hit, Prompt, State};

/// What an answer does.
pub enum Do {
    Hit(Hit),
    Act(String, Act),
}

pub struct Asked {
    /// Who asks, and what's said after the name.
    pub who: String,
    pub after: String,
    pub items: Vec<(char, String)>,
    /// Left to right, the last the one it's for.
    pub answers: Vec<(String, Do)>,
    /// The ×.
    pub close: Do,
}

fn control(st: &mut State, r: R, d: Do) -> Hit {
    match d {
        Do::Hit(h) => {
            hit(st, r, h);
            h
        }
        Do::Act(name, f) => ui::act_rc(st, r, &name, f),
    }
}

/// What a permission is about, by the browser's words for it.
fn picture(words: &str) -> char {
    let w = words.to_lowercase();
    let has = |l: &[&str]| l.iter().any(|x| w.contains(x));
    if has(&["notification"]) {
        '\u{EA8F}'
    } else if has(&["location"]) {
        '\u{E819}'
    } else if has(&["camera"]) {
        '\u{E722}'
    } else if has(&["microphone"]) {
        '\u{E720}'
    } else if has(&["clipboard"]) {
        '\u{E77F}'
    } else if has(&["midi"]) {
        '\u{E8D6}'
    } else if has(&["download"]) {
        '\u{E896}'
    } else if has(&["window", "screen", "display"]) {
        '\u{E7F4}'
    } else if has(&["virtual reality", "augmented", "hands", "3d"]) {
        '\u{F119}'
    } else {
        '\u{E8D7}'
    }
}

/// The card, or its going, under the page `tab`'s grip.
pub fn card(st: &mut State, tab: u64, r: R, asked: Option<Asked>) {
    let k = key("prompt") ^ tab;
    let Some(a) = asked.filter(|_| r.w > 200.0) else {
        return come_at(st, k, false, 0, motion::PROMPT, |_| (0.0, 0.0));
    };
    let which = key(&format!("{}{}{:?}", a.who, a.after, a.items));
    come_at(st, k, true, which, motion::PROMPT, move |st| {
        let ui = st.look.ui.max(1.0);
        let s = |v: f32| (v * ui).round();
        let w = s(320.0).min(r.w - 16.0);
        let pad = s(16.0);
        // Words too long for their line go on to the next.
        let tw = w - 2.0 * pad - s(38.0);
        let tall: Vec<f32> = a.items.iter().map(|(_, t)| st.g.wrap_h(t, tw, Font::Medium, 13.0 * ui).min(s(96.0)).max(s(28.0))).collect();
        let h = pad + s(30.0) + tall.iter().map(|t| t + s(6.0)).sum::<f32>() + s(8.0) + s(30.0) + pad;
        let c = R::new((r.cx() - w / 2.0).round().max(r.x + 8.0), r.y + s(7.0) + s(20.0) + s(10.0), w, h);
        let rad = s(20.0);
        lift(st, c, rad, 1.0, 1.0);
        // Opaque: under it is a page, which isn't Tsubasa's to blur.
        st.g.round(c, rad, C(0.10, 0.10, 0.11, 1.0));
        st.g.stroke_round(c.inset(0.5, 0.5), rad - 0.5, C::white(0.12), 1.0);
        hit(st, c, Hit::PopBody);
        st.over_pages.push(c);
        let mut y = c.y + pad;
        // Who asks.
        let page = st.pages.iter().find(|p| p.id == tab).cloned();
        let icon = st.fav(tab);
        if let Some(p) = &page {
            fav_tile(st, R::new(c.x + pad, y, s(18.0), s(18.0)), &p.fav_letter, p.fav_rgb, icon.as_ref(), 1.0);
        }
        let (x, end) = (c.x + pad + s(26.0), c.right() - pad - s(22.0));
        let aw = st.g.text_w(&a.after, Font::Ui, 13.5 * ui).ceil() + 1.0;
        let ww = (st.g.text_w(&a.who, Font::Semi, 13.5 * ui).ceil() + 1.0).min((end - x - aw).max(40.0));
        st.g.text(&a.who, R::new(x, y, ww, s(18.0)), Font::Semi, 13.5 * ui, C::white(0.95), Align::Left);
        st.g.text(&a.after, R::new(x + ww, y, (end - x - ww).max(0.0), s(18.0)), Font::Ui, 13.5 * ui, C::white(0.6), Align::Left);
        let xr = R::new(c.right() - pad - s(18.0), y - 1.0, s(20.0), s(20.0));
        let h = control(st, xr, a.close);
        ui::tip(st, h, "Not now");
        let z = press(st, xr, h, 0.94);
        wash(st, xr, s(10.0), h, 0.14);
        st.g.icon(I_CLOSE, xr, 9.0 * ui, C::white(0.6));
        st.g.unscale(z);
        y += s(30.0);
        // What it asks for.
        for ((glyph, words), th) in a.items.iter().zip(tall) {
            let well = R::new(c.x + pad, y, s(28.0), s(28.0));
            st.g.round(well, s(8.0), C::rgb(st.look.accent, 0.28));
            st.g.icon(*glyph, well, 13.0 * ui, C::WHITE);
            let x = c.x + pad + s(38.0);
            if th > s(28.0) {
                st.g.text_lines(words, x, y + s(5.0), tw, 5, Font::Medium, 13.0 * ui, C::white(0.9));
            } else {
                st.g.text(words, R::new(x, y, tw, s(28.0)), Font::Medium, 13.0 * ui, C::white(0.9), Align::Left);
            }
            y += th + s(6.0);
        }
        y += s(8.0);
        // The answers share the width.
        let gap = s(8.0);
        let n = a.answers.len();
        let bw = (w - 2.0 * pad - gap * (n as f32 - 1.0)) / n as f32;
        for (i, (label, d)) in a.answers.into_iter().enumerate() {
            let br = R::new(c.x + pad + i as f32 * (bw + gap), y, bw, s(30.0));
            let h = control(st, br, d);
            let z = press(st, br, h, 0.95);
            let k = st.lit(h);
            let main = i + 1 == n;
            st.g.round(br, br.h / 2.0, if main { C::rgb(st.look.accent, 1.0) } else { C::white(0.12 + 0.08 * k) });
            if main {
                wash(st, br, br.h / 2.0, h, 0.15);
            }
            st.g.text(&label, br, Font::Semi, 12.5 * ui, if main { C::rgb(st.look.on_accent, 1.0) } else { C::white(0.9) }, Align::Center);
            st.g.unscale(z);
        }
        (c.cx(), c.y)
    });
}

/// What a site's prompt says on its card.
pub fn site(tab: u64, p: &Prompt) -> Asked {
    let h = |a: u32| Do::Hit(Hit::Prompt(tab, a));
    if let Some((app, always)) = &p.app {
        let mut answers = vec![("Cancel".to_string(), h(0))];
        if *always {
            answers.push(("Always".into(), h(2)));
        }
        answers.push(("Open".into(), h(1)));
        let items = if p.items.is_empty() { vec![('\u{E8A7}', app.clone())] } else { p.items.iter().map(|t| ('\u{E8A7}', t.clone())).collect() };
        return Asked { who: p.site.clone(), after: format!(" wants to open {app}"), items, answers, close: h(3) };
    }
    let mut answers = vec![("Block".to_string(), h(0))];
    if p.once {
        answers.push(("This Time".into(), h(2)));
    }
    answers.push(("Allow".into(), h(1)));
    Asked { who: p.site.clone(), after: " wants to".into(), items: p.items.iter().map(|t| (picture(t), t.clone())).collect(), answers, close: h(3) }
}
