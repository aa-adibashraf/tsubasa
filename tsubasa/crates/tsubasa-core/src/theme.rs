//! Colour maths for a space's theme, matching the prototype (`design/prototype-v2.html`): the
//! theme's colours, its resolved light or dark mode, and the chrome colours derived from them.

use crate::model::{Mode, Source, Theme};

pub type Rgb = [f32; 3];

pub fn hsl(h: f32, s: f32, l: f32) -> Rgb {
    let h = (h.rem_euclid(360.0)) / 360.0;
    let q = if l < 0.5 { l * (1.0 + s) } else { l + s - l * s };
    let p = 2.0 * l - q;
    let f = |t: f32| {
        let t = t.rem_euclid(1.0);
        if t < 1.0 / 6.0 {
            p + (q - p) * 6.0 * t
        } else if t < 0.5 {
            q
        } else if t < 2.0 / 3.0 {
            p + (q - p) * (2.0 / 3.0 - t) * 6.0
        } else {
            p
        }
    };
    [f(h + 1.0 / 3.0), f(h), f(h - 1.0 / 3.0)]
}

pub fn lum(c: Rgb) -> f32 { 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }

pub fn mix(a: Rgb, b: Rgb, t: f32) -> Rgb { [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t] }

fn raw_mode(t: &Theme) -> Mode {
    match t.mode {
        Mode::Auto if t.light > 0.55 => Mode::Light,
        Mode::Auto => Mode::Dark,
        m => m,
    }
}

/// Light or dark, for the chrome drawn over this theme.
pub fn mode(t: &Theme) -> Mode {
    if t.mode != Mode::Auto {
        return t.mode;
    }
    match t.source {
        Source::Gradient => raw_mode(t),
        Source::Dusk if lum(colours(t)[1]) > 0.55 => Mode::Light,
        _ => Mode::Dark,
    }
}

/// The theme's three colours (one or two dots are filled out with neighbours).
pub fn colours(t: &Theme) -> [Rgb; 3] {
    let dark = t.source == Source::Gradient && raw_mode(t) == Mode::Dark;
    let l = if dark { t.light * 0.42 } else { t.light };
    let c: Vec<Rgb> = t.dots.iter().map(|d| hsl(d.h, d.s, l)).collect();
    match c.len() {
        0 => [[0.1; 3]; 3],
        1 => {
            let d = t.dots[0];
            [c[0], hsl(d.h + 22.0, d.s * 0.9, (l + 0.14).min(0.92)), hsl(d.h - 16.0, d.s, (l - 0.12).max(0.06))]
        }
        2 => [c[0], c[1], mix(c[0], c[1], 0.5).map(|v| (v * 1.08).min(1.0))],
        _ => [c[0], c[1], c[2]],
    }
}

/// Two-tone dither's ink and paper: the first colour, on a pale paper of the second.
pub fn ink_paper(t: &Theme) -> (Rgb, Rgb) {
    let d0 = t.dots[0];
    let d1 = *t.dots.get(1).unwrap_or(&d0);
    (hsl(d0.h, d0.s, t.light.min(0.6)), hsl(d1.h, d1.s * 0.55, 0.935))
}

/// The colours the chrome is drawn in over a space.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Chrome {
    pub dark: bool,
    pub fg: Rgb,
    pub accent: Rgb,
    /// Text on the accent.
    pub on_accent: Rgb,
    /// A space's swatch in the space button.
    pub swatch: Rgb,
}

pub fn chrome(t: &Theme) -> Chrome {
    let dark = mode(t) == Mode::Dark;
    let d = t.dots[0];
    let accent = hsl(d.h, d.s.max(0.62), if dark { 0.7 } else { 0.48 });
    Chrome {
        dark,
        fg: if dark { [0.953, 0.949, 0.969] } else { [0.086, 0.082, 0.106] },
        accent,
        on_accent: if lum(accent) > 0.5 { [0.06, 0.07, 0.09] } else { [1.0; 3] },
        swatch: hsl(d.h, d.s.max(0.55), 0.58),
    }
}

/// A folder's colour in this mode.
pub fn folder_colour(hue: f32, dark: bool) -> Rgb { hsl(hue, 0.75, if dark { 0.66 } else { 0.45 }) }

/// The colours a folder can be given (its menu's Colour), by name and hue.
pub const FOLDER_COLOURS: [(&std::ffi::CStr, f32); 8] = [
    (c"Red", 355.0),
    (c"Orange", 25.0),
    (c"Yellow", 45.0),
    (c"Green", 135.0),
    (c"Teal", 175.0),
    (c"Blue", 215.0),
    (c"Purple", 270.0),
    (c"Pink", 325.0),
];

/// A new folder's hue: the next of the folder colours, by its id.
pub fn new_folder_hue(id: u64) -> f32 { FOLDER_COLOURS[(id % FOLDER_COLOURS.len() as u64) as usize].1 }

/// The folder colour a hue is (an older folder's own hue may be none of them).
pub fn folder_colour_index(hue: f32) -> Option<usize> {
    FOLDER_COLOURS.iter().position(|&(_, h)| ((h - hue).rem_euclid(360.0)).min((hue - h).rem_euclid(360.0)) < 0.5)
}
