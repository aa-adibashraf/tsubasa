//! The built-in wallpapers, rendered once on the CPU (off the main thread) when a space's theme or
//! the window's size changes. Ported from the prototype's fragment shader
//! (`design/prototype-v2.html`, `FS`). Dither, halftone and grain are applied on the GPU over
//! this (see `fx.rs`), so these stay smooth.

use std::hash::{Hash, Hasher};

use crate::model::{Source, Theme};
use crate::theme::{self, Rgb};

fn fract(x: f32) -> f32 { x - x.floor() }

fn hash(px: f32, py: f32) -> f32 {
    let mut p3 = [fract(px * 0.1031), fract(py * 0.1031), fract(px * 0.1031)];
    let d = p3[0] * (p3[1] + 33.33) + p3[1] * (p3[2] + 33.33) + p3[2] * (p3[0] + 33.33);
    for v in &mut p3 {
        *v += d;
    }
    fract((p3[0] + p3[1]) * p3[2])
}

fn vnoise(x: f32, y: f32) -> f32 {
    let (ix, iy) = (x.floor(), y.floor());
    let (fx, fy) = (x - ix, y - iy);
    let (ux, uy) = (fx * fx * (3.0 - 2.0 * fx), fy * fy * (3.0 - 2.0 * fy));
    let a = hash(ix, iy);
    let b = hash(ix + 1.0, iy);
    let c = hash(ix, iy + 1.0);
    let d = hash(ix + 1.0, iy + 1.0);
    let ab = a + (b - a) * ux;
    let cd = c + (d - c) * ux;
    ab + (cd - ab) * uy
}

fn fbm(mut x: f32, mut y: f32) -> f32 {
    let (mut v, mut a) = (0.0, 0.5);
    for _ in 0..6 {
        v += a * vnoise(x, y);
        x = x * 2.02 + 13.7;
        y = y * 2.02 + 7.3;
        a *= 0.5;
    }
    v
}

fn smoothstep(e0: f32, e1: f32, x: f32) -> f32 {
    let t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn lerp(a: Rgb, b: Rgb, t: f32) -> Rgb { theme::mix(a, b, t) }
fn scale(c: Rgb, k: f32) -> Rgb { [c[0] * k, c[1] * k, c[2] * k] }
fn add(a: Rgb, b: Rgb) -> Rgb { [a[0] + b[0], a[1] + b[1], a[2] + b[2]] }

/// `uv` with y = 1 at the top, like the shader.
fn colours(c: &[Rgb; 3], u: f32, v: f32, asp: f32) -> Rgb {
    let (px, py) = (u * asp, v);
    let wx = fbm(px * 1.4 + 2.0, py * 1.4 + 2.0) - 0.5;
    let wy = fbm(px * 1.4 + 9.0, py * 1.4 + 9.0) - 0.5;
    let (qx, qy) = (u + wx * 0.24, v + wy * 0.24);
    let w = |ax: f32, ay: f32| 1.0 / (0.035 + (qx - ax).powi(2) + (qy - ay).powi(2));
    let (a, b, cc) = (w(0.06, 0.94), w(0.96, 0.06), w(0.92, 0.96));
    let s = a + b + cc;
    add(add(scale(c[0], a / s), scale(c[1], b / s)), scale(c[2], cc / s))
}

fn cumulus(c: &[Rgb; 3], u: f32, v: f32, asp: f32) -> Rgb {
    // Noise runs top-down so the clouds' flat bases sit low and they billow upward.
    let (px, py) = (u * asp, 1.0 - v);
    let sky = lerp(scale(c[0], 1.05), scale(c[0], 0.8), v);
    let wx = fbm(px * 1.7 + 4.1, py * 1.7 + 4.1);
    let wy = fbm(px * 1.7 + 1.3, py * 1.7 + 1.3);
    let n = fbm(px * 2.3 + wx * 1.8, py * 2.3 + wy * 1.8);
    let mound = 1.0 - smoothstep(0.04, 0.5, (v - 0.46 - 0.1 * (u * 3.1 + 0.6).sin()).abs());
    let d = n + mound * 0.44 - 0.8;
    let cloud = smoothstep(0.0, 0.2, d);
    let mut shade = 0.6 + 0.4 * smoothstep(0.25, 0.8, fbm(px * 4.6 + wx * 2.0 + 3.0, py * 4.6 + wy * 2.0 + 3.0));
    shade *= 0.86 + 0.14 * v;
    let cl = lerp(lerp(c[0], [1.0; 3], 0.5), [1.0; 3], shade);
    lerp(sky, cl, cloud)
}

fn aurora(c: &[Rgb; 3], u: f32, v: f32, asp: f32) -> Rgb {
    let (px, py) = (u * asp, v);
    let l = (1.0f32 + 0.62 * 0.62).sqrt();
    let (dx, dy) = (1.0 / l, 0.62 / l);
    let (ox, oy) = (asp * 0.3, 0.1);
    let along = (px - ox) * dx + (py - oy) * dy;
    let mut t = (px - ox) * -dy + (py - oy) * dx;
    t += (fbm(along * 2.2 + 3.0, t * 3.0 + 3.0) - 0.5) * 0.12;
    let edge = smoothstep(-0.035, 0.004, t);
    let fall = (-t.max(0.0) * 4.4).exp();
    let band = if t < 0.05 {
        lerp(scale(c[0], 1.15), scale(c[1], 1.1), smoothstep(0.0, 0.05, t))
    } else {
        lerp(c[1], c[2], smoothstep(0.05, 0.2, t))
    };
    let streak = 0.72 + 0.28 * fbm(along * 9.0, t * 40.0);
    add(add(scale(c[2], 0.05), [0.012; 3]), scale(band, edge * fall * streak))
}

fn dusk(c: &[Rgb; 3], u: f32, v: f32, asp: f32) -> Rgb {
    let (px, py) = (u * asp, v);
    let y = v + (fbm(px * 1.2 + 2.0, py * 5.0 + 2.0) - 0.5) * 0.08;
    let col = if y > 0.45 { lerp(c[1], c[0], smoothstep(0.45, 1.0, y)) } else { lerp(c[2], c[1], smoothstep(0.0, 0.45, y)) };
    let (sx, sy) = (px - asp * 0.68, py - 0.42);
    add(col, scale(lerp(c[1], [1.0; 3], 0.5), (-(sx * sx + sy * sy) * 18.0).exp() * 0.55))
}

/// Straight-alpha sRGB RGBA, `w` × `h`.
pub fn render(t: &Theme, w: u32, h: u32) -> Vec<u8> {
    let c = theme::colours(t);
    let asp = w as f32 / h as f32;
    let f: fn(&[Rgb; 3], f32, f32, f32) -> Rgb = match t.source {
        Source::Gradient | Source::Image(_) => colours,
        Source::Cumulus => cumulus,
        Source::Aurora => aurora,
        Source::Dusk => dusk,
    };
    let mut out = vec![0u8; (w * h * 4) as usize];
    for y in 0..h {
        let v = 1.0 - (y as f32 + 0.5) / h as f32;
        for x in 0..w {
            let u = (x as f32 + 0.5) / w as f32;
            let p = f(&c, u, v, asp);
            let i = ((y * w + x) * 4) as usize;
            for k in 0..3 {
                out[i + k] = (p[k].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
            }
            out[i + 3] = 255;
        }
    }
    out
}

/// What a wallpaper depends on: the source and colours, and the window's size in coarse steps.
pub fn key(t: &Theme, w: u32, h: u32) -> u64 {
    let mut s = std::collections::hash_map::DefaultHasher::new();
    format!("{:?}{:?}{}{:?}", t.source, t.dots, t.light, t.mode).hash(&mut s);
    (w, h).hash(&mut s);
    s.finish()
}

/// The finished wallpaper at device size `w` × `h`: the smooth source (rendered at half size and
/// scaled up), then the theme's dither or halftone at full size, then grain. Ported from the
/// prototype's shader. Straight-alpha sRGB RGBA. Run it off the main thread.
pub fn render_final(t: &Theme, w: u32, h: u32) -> Vec<u8> {
    let (sw, sh) = ((w / 2).max(2), (h / 2).max(2));
    let src = render(t, sw, sh);
    render_final_from(t, w, h, &src, sw, sh)
}

/// The same over a given source at `sw` × `sh` (the person's own image, scaled to fill by the
/// view layer): their dither or halftone and grain on top.
pub fn render_final_from(t: &Theme, w: u32, h: u32, src: &[u8], sw: u32, sh: u32) -> Vec<u8> {
    let (sw, sh) = (sw.max(1), sh.max(1));
    assert!(src.len() >= (sw * sh * 4) as usize);
    let d = &t.dither;
    let dither = d.on && t.source != Source::Gradient;
    let (ink, paper) = theme::ink_paper(t);
    let mut out = vec![0u8; (w * h * 4) as usize];
    let cell = d.cell.max(1.0);
    let sample = |x: f32, y: f32| -> Rgb {
        // Bilinear from the (smaller) source.
        let fx = (x * sw as f32 / w as f32 - 0.5).clamp(0.0, (sw - 1) as f32);
        let fy = (y * sh as f32 / h as f32 - 0.5).clamp(0.0, (sh - 1) as f32);
        let (x0, y0) = (fx.floor() as u32, fy.floor() as u32);
        let (x1, y1) = ((x0 + 1).min(sw - 1), (y0 + 1).min(sh - 1));
        let (tx, ty) = (fx - x0 as f32, fy - y0 as f32);
        let px = |x: u32, y: u32| -> Rgb {
            let i = ((y * sw + x) * 4) as usize;
            [src[i] as f32 / 255.0, src[i + 1] as f32 / 255.0, src[i + 2] as f32 / 255.0]
        };
        lerp(lerp(px(x0, y0), px(x1, y0), tx), lerp(px(x0, y1), px(x1, y1), tx), ty)
    };
    let bayer2 = |x: f32, y: f32| fract(x.floor() / 2.0 + y.floor() * y.floor() * 0.75);
    let bayer8 = |x: f32, y: f32| {
        let b4 = |x: f32, y: f32| bayer2(0.5 * x, 0.5 * y) * 0.25 + bayer2(x, y);
        b4(0.5 * x, 0.5 * y) * 0.25 + bayer2(x, y)
    };
    for y in 0..h {
        for x in 0..w {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            let mut c = if dither && d.pattern != crate::model::DitherPattern::Halftone {
                // Bayer and noise sample once per cell, so cells are flat.
                sample((x as f32 / cell).floor() * cell + cell / 2.0, (y as f32 / cell).floor() * cell + cell / 2.0)
            } else {
                sample(fx, fy)
            };
            if dither {
                let cc = c.map(|v| ((v - 0.5) * d.contrast + 0.5 + d.exposure).clamp(0.0, 1.0));
                let t = match d.pattern {
                    crate::model::DitherPattern::Halftone => {
                        // A dot screen at 45°, three cells to a dot.
                        let p = cell * 3.0;
                        let (rx, ry) = ((fx * 0.7071 + fy * 0.7071) / p, (-fx * 0.7071 + fy * 0.7071) / p);
                        0.5 + 0.25 * ((std::f32::consts::TAU * rx).cos() + (std::f32::consts::TAU * ry).cos())
                    }
                    crate::model::DitherPattern::Bayer => bayer8(fx / cell, fy / cell),
                    crate::model::DitherPattern::Noise => {
                        let (cx, cy) = ((fx / cell).floor(), (fy / cell).floor());
                        fract(52.982_918 * fract(cx * 0.067_110_56 + cy * 0.005_837_15))
                    }
                }
                .clamp(0.015, 0.985);
                c = match d.palette {
                    crate::model::DitherPalette::TwoTone => if theme::lum(cc) > t { paper } else { ink },
                    // Two levels per channel, like the prototype's colour mode.
                    crate::model::DitherPalette::Colour => cc.map(|v| (v + t).floor().min(1.0)),
                };
            }
            if t.grain > 0.0 {
                let g = (hash(fx + 17.0, fy + 17.0) - 0.5) * t.grain * 0.14;
                c = c.map(|v| v + g);
            }
            let i = ((y * w + x) * 4) as usize;
            for k in 0..3 {
                out[i + k] = (c[k].clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
            }
            out[i + 3] = 255;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sample;

    #[test]
    fn two_tone_halftone_uses_only_ink_and_paper() {
        let s = &sample::spaces(0.0)[0];
        let px = render_final(&s.theme, 64, 40);
        let (ink, paper) = theme::ink_paper(&s.theme);
        let q = |c: Rgb| c.map(|v| (v * 255.0 + 0.5) as u8);
        assert!(px.chunks(4).all(|p| p[..3] == q(ink) || p[..3] == q(paper)));
    }

    #[test]
    fn an_image_source_takes_the_spaces_texture() {
        let mut t = sample::spaces(0.0)[0].theme.clone();
        t.source = Source::Image("/nowhere.png".into());
        // A 4 × 2 picture, half dark and half light, scaled up to 40 × 20.
        let src: Vec<u8> = (0..8).flat_map(|i| if i % 4 < 2 { [20, 30, 40, 255] } else { [230, 220, 210, 255] }).collect();
        let px = render_final_from(&t, 40, 20, &src, 4, 2);
        assert_eq!(px.len(), 40 * 20 * 4);
        let (ink, paper) = theme::ink_paper(&t);
        let q = |c: Rgb| c.map(|v| (v * 255.0 + 0.5) as u8);
        // Two-tone halftone over the picture: only ink and paper, and both appear.
        assert!(px.chunks(4).all(|p| p[..3] == q(ink) || p[..3] == q(paper)));
        assert!(px.chunks(4).any(|p| p[..3] == q(ink)) && px.chunks(4).any(|p| p[..3] == q(paper)));
    }

    #[test]
    fn every_source_renders_opaque_pixels() {
        for s in sample::spaces(0.0) {
            let px = render(&s.theme, 32, 20);
            assert_eq!(px.len(), 32 * 20 * 4);
            assert!(px.chunks(4).all(|p| p[3] == 255));
            assert!(px.chunks(4).any(|p| p[0] != px[0] || p[1] != px[1] || p[2] != px[2]), "{} is flat", s.name);
        }
    }
}
