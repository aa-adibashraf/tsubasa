//! Drawing: one D3D11 device, Direct2D for shapes, bitmaps and DirectWrite text, and two
//! DirectComposition swap chains per window: one under the page windows (the wallpaper, folder
//! boxes, shadows) and one over them (corners, the ring, grips, the tab bar, the panel). Everything
//! is drawn in DIPs (the context's DPI is the window's), so it matches the core's points.

use std::cell::RefCell;
use std::collections::HashMap;

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::DirectComposition::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::core::*;
use windows_numerics::{Matrix3x2, Vector2};

use crate::core::Rgb;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct R {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl R {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> R { R { x, y, w, h } }
    pub fn contains(&self, x: f32, y: f32) -> bool { x >= self.x && y >= self.y && x < self.x + self.w && y < self.y + self.h }
    pub fn inset(&self, dx: f32, dy: f32) -> R { R::new(self.x + dx, self.y + dy, self.w - 2.0 * dx, self.h - 2.0 * dy) }
    pub fn right(&self) -> f32 { self.x + self.w }
    pub fn bottom(&self) -> f32 { self.y + self.h }
    pub fn cx(&self) -> f32 { self.x + self.w / 2.0 }
    pub fn cy(&self) -> f32 { self.y + self.h / 2.0 }
    pub fn d2d(&self) -> D2D_RECT_F { D2D_RECT_F { left: self.x, top: self.y, right: self.x + self.w, bottom: self.y + self.h } }
    pub fn from(r: crate::core::Rect) -> R { R::new(r.x, r.y, r.w, r.h) }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct C(pub f32, pub f32, pub f32, pub f32);

impl C {
    pub const WHITE: C = C(1.0, 1.0, 1.0, 1.0);
    pub const BLACK: C = C(0.0, 0.0, 0.0, 1.0);
    pub fn rgb(c: Rgb, a: f32) -> C { C(c.r, c.g, c.b, a) }
    pub fn white(a: f32) -> C { C(1.0, 1.0, 1.0, a) }
    pub fn black(a: f32) -> C { C(0.0, 0.0, 0.0, a) }
    pub fn a(self, a: f32) -> C { C(self.0, self.1, self.2, a) }
    pub fn d2d(self) -> D2D1_COLOR_F { D2D1_COLOR_F { r: self.0, g: self.1, b: self.2, a: self.3 } }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub enum Font {
    Ui,
    /// macOS's medium weight (its labels and dock titles).
    Medium,
    Semi,
    Bold,
    Mono,
    Icon,
}

/// Text alignment in a box.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Align {
    Left,
    Center,
    Right,
}

pub struct Gfx {
    pub d3d: ID3D11Device,
    pub dxgi_factory: IDXGIFactory2,
    pub d2d_factory: ID2D1Factory1,
    pub ctx: ID2D1DeviceContext,
    pub dwrite: IDWriteFactory,
    pub dcomp: IDCompositionDevice,
    formats: RefCell<HashMap<(Font, u32), IDWriteTextFormat>>,
    ellipsis: RefCell<HashMap<(Font, u32), IDWriteInlineObject>>,
    layouts: RefCell<HashMap<(String, Font, u32, u32), IDWriteTextLayout>>,
    /// Shadows' corners by radius and blur: the mask, how many of its pixels a corner is, and their size.
    shades: RefCell<HashMap<(u32, u32), (ID2D1Bitmap1, usize, f32)>>,
    brush: ID2D1SolidColorBrush,
    /// The words drawn and where, while something reads them (access.rs).
    pub said: RefCell<Option<Vec<(R, String)>>>,
    hushed: std::cell::Cell<bool>,
    clips: RefCell<Vec<R>>,
    pub ui_family: Vec<u16>,
    pub icon_family: Vec<u16>,
}

fn w(s: &str) -> Vec<u16> { s.encode_utf16().chain(Some(0)).collect() }

/// How dark a blurred rounded rectangle is round its top left corner, 0-1: `n` rows of `n`, `step`
/// DIPs apart, from 3 `sigma` outside it to where it's even.
fn corner_shade(rad: f32, sigma: f32) -> (Vec<f32>, usize, f32) {
    let step = (sigma / 5.0).max(0.5);
    let reach = 3.0 * sigma;
    let n = ((2.0 * reach + rad) / step).ceil() as usize;
    let k = (reach / step).ceil() as i32;
    let mut weights: Vec<f32> = (-k..=k).map(|i| (-(i as f32 * step).powi(2) / (2.0 * sigma * sigma)).exp()).collect();
    let sum: f32 = weights.iter().sum();
    weights.iter_mut().for_each(|w| *w /= sum);
    // How much of the shape covers a place (its edge a step wide).
    let at = |i: i32| (i as f32 + 0.5) * step - reach;
    let covers = |x: f32, y: f32| {
        let out = if x < rad && y < rad { ((rad - x).powi(2) + (rad - y).powi(2)).sqrt() - rad } else { -x.min(y) };
        (0.5 - out / step).clamp(0.0, 1.0)
    };
    // Across, for every row the ones wanted take from; then down.
    let across: Vec<Vec<f32>> = (-k..n as i32 + k).map(|j| (0..n as i32).map(|i| weights.iter().zip(-k..).map(|(w, d)| w * covers(at(i + d), at(j))).sum()).collect()).collect();
    let rows = (0..n).flat_map(|j| { let (across, weights) = (&across, &weights); (0..n).map(move |i| weights.iter().enumerate().map(|(d, w)| w * across[j + d][i]).sum::<f32>()) }).collect();
    (rows, n, step)
}

impl Gfx {
    pub fn new() -> Result<Gfx> {
        unsafe {
            let mut d3d = None;
            let levels = [D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0];
            let flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
            if D3D11CreateDevice(None, D3D_DRIVER_TYPE_HARDWARE, HMODULE::default(), flags, Some(&levels), D3D11_SDK_VERSION, Some(&mut d3d), None, None)
                .is_err()
            {
                D3D11CreateDevice(None, D3D_DRIVER_TYPE_WARP, HMODULE::default(), flags, Some(&levels), D3D11_SDK_VERSION, Some(&mut d3d), None, None)?;
            }
            let d3d: ID3D11Device = d3d.unwrap();
            let dxgi: IDXGIDevice = d3d.cast()?;
            let dxgi_factory: IDXGIFactory2 = CreateDXGIFactory2(DXGI_CREATE_FACTORY_FLAGS(0))?;
            let d2d_factory: ID2D1Factory1 =
                D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, Some(&D2D1_FACTORY_OPTIONS { debugLevel: D2D1_DEBUG_LEVEL_NONE }))?;
            let d2d_device = d2d_factory.CreateDevice(&dxgi)?;
            let ctx = d2d_device.CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE)?;
            ctx.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            let dwrite: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let dcomp: IDCompositionDevice = DCompositionCreateDevice(&dxgi)?;
            let brush = ctx.CreateSolidColorBrush(&C::WHITE.d2d(), None)?;
            let has = |name: &str| -> bool {
                let mut col = None;
                if dwrite.GetSystemFontCollection(&mut col, false).is_err() {
                    return false;
                }
                let Some(col) = col else { return false };
                let mut idx = 0u32;
                let mut exists = BOOL(0);
                let n = w(name);
                col.FindFamilyName(PCWSTR(n.as_ptr()), &mut idx, &mut exists).is_ok() && exists.as_bool()
            };
            let ui_family = w(if has("Segoe UI Variable Text") { "Segoe UI Variable Text" } else { "Segoe UI" });
            let icon_family = w(if has("Segoe Fluent Icons") { "Segoe Fluent Icons" } else { "Segoe MDL2 Assets" });
            Ok(Gfx {
                said: RefCell::new(None),
                hushed: std::cell::Cell::new(false),
                clips: RefCell::new(vec![]),
                d3d,
                dxgi_factory,
                d2d_factory,
                ctx,
                dwrite,
                dcomp,
                formats: RefCell::default(),
                ellipsis: RefCell::default(),
                layouts: RefCell::default(),
                shades: RefCell::default(),
                brush,
                ui_family,
                icon_family,
            })
        }
    }

    fn format(&self, font: Font, size: f32) -> IDWriteTextFormat {
        let key = (font, (size * 10.0) as u32);
        if let Some(f) = self.formats.borrow().get(&key) {
            return f.clone();
        }
        let (family, weight) = match font {
            Font::Ui => (self.ui_family.clone(), DWRITE_FONT_WEIGHT_NORMAL),
            Font::Medium => (self.ui_family.clone(), DWRITE_FONT_WEIGHT_MEDIUM),
            Font::Semi => (self.ui_family.clone(), DWRITE_FONT_WEIGHT_SEMI_BOLD),
            Font::Bold => (self.ui_family.clone(), DWRITE_FONT_WEIGHT_BOLD),
            Font::Mono => (w("Cascadia Mono"), DWRITE_FONT_WEIGHT_NORMAL),
            Font::Icon => (self.icon_family.clone(), DWRITE_FONT_WEIGHT_NORMAL),
        };
        let f = unsafe {
            let f = self
                .dwrite
                .CreateTextFormat(PCWSTR(family.as_ptr()), None, weight, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, w!(""))
                .or_else(|_| {
                    self.dwrite.CreateTextFormat(w!("Segoe UI"), None, weight, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, w!(""))
                })
                .expect("a text format");
            let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
            let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            if let Ok(sign) = self.dwrite.CreateEllipsisTrimmingSign(&f) {
                let t = DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 };
                let _ = f.SetTrimming(&t, &sign);
                self.ellipsis.borrow_mut().insert(key, sign);
            }
            f
        };
        self.formats.borrow_mut().insert(key, f.clone());
        f
    }

    /// A laid-out line of text, `max` wide at most (truncated with an ellipsis), `h` tall
    /// (vertically centred in it).
    pub fn layout(&self, text: &str, font: Font, size: f32, max: f32, h: f32) -> IDWriteTextLayout {
        let key = (text.to_string(), font, (size * 10.0) as u32, ((max.max(1.0) * 4.0) as u32) << 12 | (h * 4.0) as u32);
        if let Some(l) = self.layouts.borrow().get(&key) {
            return l.clone();
        }
        let wide: Vec<u16> = text.encode_utf16().collect();
        let l = unsafe { self.dwrite.CreateTextLayout(&wide, &self.format(font, size), max.max(1.0), h.max(1.0)).expect("a text layout") };
        let mut cache = self.layouts.borrow_mut();
        if cache.len() > 2000 {
            cache.clear();
        }
        cache.insert(key, l.clone());
        l
    }

    /// The width of a line of text.
    pub fn text_w(&self, text: &str, font: Font, size: f32) -> f32 {
        if text.is_empty() {
            return 0.0;
        }
        let l = self.layout(text, font, size, 100_000.0, size * 2.0);
        let mut m = DWRITE_TEXT_METRICS::default();
        unsafe {
            let _ = l.GetMetrics(&mut m);
        }
        m.widthIncludingTrailingWhitespace
    }

    /// `text` cut to fit `max` (with "…" when cut), and its width: what `text` will draw, so a
    /// box can be sized to it exactly.
    pub fn fit(&self, text: &str, font: Font, size: f32, max: f32) -> (String, f32) {
        let w = self.text_w(text, font, size);
        if w <= max {
            return (text.to_string(), w);
        }
        let chars: Vec<char> = text.chars().collect();
        let (mut lo, mut hi) = (0usize, chars.len());
        while lo < hi {
            let mid = (lo + hi + 1) / 2;
            let s: String = chars[..mid].iter().collect::<String>().trim_end().to_string() + "…";
            if self.text_w(&s, font, size) <= max {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        let s = chars[..lo].iter().collect::<String>().trim_end().to_string() + "…";
        let w = self.text_w(&s, font, size);
        (s, w)
    }

    // --- Drawing on the current target ---

    pub fn brush(&self, c: C) -> &ID2D1SolidColorBrush {
        unsafe { self.brush.SetColor(&c.d2d()) };
        &self.brush
    }

    pub fn fill(&self, r: R, c: C) {
        if c.3 <= 0.0 {
            return;
        }
        unsafe { self.ctx.FillRectangle(&r.d2d(), self.brush(c)) }
    }

    pub fn round(&self, r: R, radius: f32, c: C) {
        if c.3 <= 0.0 || r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
        unsafe { self.ctx.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r.d2d(), radiusX: rad, radiusY: rad }, self.brush(c)) }
    }

    fn stops(&self, stops: &[(f32, C)]) -> Option<ID2D1GradientStopCollection> {
        let s: Vec<D2D1_GRADIENT_STOP> = stops.iter().map(|(p, c)| D2D1_GRADIENT_STOP { position: *p, color: c.d2d() }).collect();
        unsafe { ID2D1RenderTarget::CreateGradientStopCollection(&self.ctx, &s, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP).ok() }
    }

    /// A rounded rectangle filled top to bottom through `stops` (position 0-1, colour).
    pub fn round_vgrad(&self, r: R, radius: f32, stops: &[(f32, C)]) { self.round_grad(r, radius, (r.x, r.y), (r.x, r.bottom()), stops) }

    /// The same, from one point to another.
    pub fn round_grad(&self, r: R, radius: f32, from: (f32, f32), to: (f32, f32), stops: &[(f32, C)]) {
        if r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        let Some(sc) = self.stops(stops) else { return };
        let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
        unsafe {
            let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES { startPoint: Vector2 { X: from.0, Y: from.1 }, endPoint: Vector2 { X: to.0, Y: to.1 } };
            let Ok(b) = self.ctx.CreateLinearGradientBrush(&props, None, &sc) else { return };
            self.ctx.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r.d2d(), radiusX: rad, radiusY: rad }, &b);
        }
    }

    /// `r` filled with a radial gradient centred at (cx, cy), reaching (rx, ry).
    pub fn radial(&self, r: R, cx: f32, cy: f32, rx: f32, ry: f32, stops: &[(f32, C)]) {
        let Some(sc) = self.stops(stops) else { return };
        unsafe {
            let props = D2D1_RADIAL_GRADIENT_BRUSH_PROPERTIES {
                center: Vector2 { X: cx, Y: cy },
                gradientOriginOffset: Vector2 { X: 0.0, Y: 0.0 },
                radiusX: rx,
                radiusY: ry,
            };
            let Ok(b) = self.ctx.CreateRadialGradientBrush(&props, None, &sc) else { return };
            self.ctx.FillRectangle(&r.d2d(), &b);
        }
    }

    pub fn stroke_round(&self, r: R, radius: f32, c: C, width: f32) {
        if c.3 <= 0.0 || r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
        unsafe { self.ctx.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r.d2d(), radiusX: rad, radiusY: rad }, self.brush(c), width, None) }
    }

    pub fn circle(&self, x: f32, y: f32, radius: f32, c: C) {
        unsafe {
            self.ctx.FillEllipse(&D2D1_ELLIPSE { point: Vector2 { X: x, Y: y }, radiusX: radius, radiusY: radius }, self.brush(c));
        }
    }

    pub fn line(&self, x0: f32, y0: f32, x1: f32, y1: f32, c: C, width: f32) {
        unsafe { self.ctx.DrawLine(Vector2 { X: x0, Y: y0 }, Vector2 { X: x1, Y: y1 }, self.brush(c), width, None) }
    }

    /// One line of text in `r`, truncated, vertically centred.
    pub fn text(&self, text: &str, r: R, font: Font, size: f32, c: C, align: Align) {
        if text.is_empty() || r.w <= 1.0 || c.3 <= 0.0 {
            return;
        }
        self.say(text, r);
        let l = self.layout(text, font, size, r.w, r.h);
        unsafe {
            let _ = l.SetTextAlignment(match align {
                Align::Left => DWRITE_TEXT_ALIGNMENT_LEADING,
                Align::Center => DWRITE_TEXT_ALIGNMENT_CENTER,
                Align::Right => DWRITE_TEXT_ALIGNMENT_TRAILING,
            });
            self.ctx.DrawTextLayout(Vector2 { X: r.x, Y: r.y }, &l, self.brush(c), D2D1_DRAW_TEXT_OPTIONS_CLIP);
        }
    }

    /// Text wrapped to `r`'s width, from its top (a paragraph).
    pub fn text_wrap(&self, text: &str, r: R, font: Font, size: f32, c: C) {
        if text.is_empty() || r.w <= 1.0 {
            return;
        }
        self.say(text, r);
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            let Ok(l) = self.dwrite.CreateTextLayout(&wide, &self.format(font, size), r.w, r.h.max(1.0)) else { return };
            let _ = l.SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
            let _ = l.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
            let _ = l.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
            self.ctx.DrawTextLayout(Vector2 { X: r.x, Y: r.y }, &l, self.brush(c), D2D1_DRAW_TEXT_OPTIONS_CLIP);
        }
    }

    /// Text laid out over as many lines as `w` makes it, from its top.
    pub fn wrapped(&self, text: &str, font: Font, size: f32, w: f32) -> Option<IDWriteTextLayout> {
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            let l = self.dwrite.CreateTextLayout(&wide, &self.format(font, size), w.max(1.0), 100_000.0).ok()?;
            let _ = l.SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
            let _ = l.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
            let _ = l.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
            let _ = l.SetTrimming(&DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_NONE, delimiter: 0, delimiterCount: 0 }, None);
            Some(l)
        }
    }

    /// A paragraph from `y` down over at most so many lines (the last ends in "…"); how tall it came.
    pub fn text_lines(&self, text: &str, x: f32, y: f32, w: f32, most: u32, font: Font, size: f32, c: C) -> f32 {
        let Some(l) = self.wrapped(text, font, size, w).filter(|_| !text.is_empty()) else { return 0.0 };
        let mut m = DWRITE_TEXT_METRICS::default();
        unsafe {
            let _ = l.GetMetrics(&mut m);
            let h = (m.height / m.lineCount.max(1) as f32 * m.lineCount.min(most) as f32).ceil();
            if m.lineCount > most {
                let _ = l.SetMaxHeight(h);
                if let Some(sign) = self.ellipsis.borrow().get(&(font, (size * 10.0) as u32)) {
                    let _ = l.SetTrimming(&DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 }, sign);
                }
            }
            self.say(text, R::new(x, y, w, h));
            self.ctx.DrawTextLayout(Vector2 { X: x, Y: y }, &l, self.brush(c), D2D1_DRAW_TEXT_OPTIONS_CLIP);
            h
        }
    }

    /// How tall a paragraph is at width `w`.
    pub fn wrap_h(&self, text: &str, w: f32, font: Font, size: f32) -> f32 {
        if text.is_empty() {
            return 0.0;
        }
        let mut m = DWRITE_TEXT_METRICS::default();
        if let Some(l) = self.wrapped(text, font, size, w) {
            unsafe {
                let _ = l.GetMetrics(&mut m);
            }
        }
        m.height.ceil()
    }

    /// Part of a circle, clockwise from the top: `part` 0-1 of it.
    pub fn arc(&self, x: f32, y: f32, rad: f32, part: f32, c: C, width: f32) { self.arc_from(x, y, rad, 0.0, part, c, width) }

    /// The same, from `from` (0-1, clockwise from the top).
    pub fn arc_from(&self, x: f32, y: f32, rad: f32, from: f32, part: f32, c: C, width: f32) {
        let part = part.clamp(0.0, 0.9999);
        if part <= 0.0 {
            return;
        }
        let a0 = from * std::f32::consts::TAU;
        let a = a0 + part * std::f32::consts::TAU;
        unsafe {
            let Ok(path) = self.d2d_factory.CreatePathGeometry() else { return };
            let Ok(sink) = path.Open() else { return };
            sink.BeginFigure(Vector2 { X: x + rad * a0.sin(), Y: y - rad * a0.cos() }, D2D1_FIGURE_BEGIN_HOLLOW);
            sink.AddArc(&D2D1_ARC_SEGMENT {
                point: Vector2 { X: x + rad * a.sin(), Y: y - rad * a.cos() },
                size: D2D_SIZE_F { width: rad, height: rad },
                rotationAngle: 0.0,
                sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE,
                arcSize: if part > 0.5 { D2D1_ARC_SIZE_LARGE } else { D2D1_ARC_SIZE_SMALL },
            });
            sink.EndFigure(D2D1_FIGURE_END_OPEN);
            let _ = sink.Close();
            self.ctx.DrawGeometry(&path, self.brush(c), width, None);
        }
    }

    /// An icon from Segoe Fluent Icons, centred in `r`.
    pub fn icon(&self, glyph: char, r: R, size: f32, c: C) {
        let mut buf = [0u8; 4];
        let font = if glyph < '\u{E000}' { Font::Semi } else { Font::Icon };
        self.text(glyph.encode_utf8(&mut buf), r, font, if font == Font::Icon { size } else { size * 1.2 }, c, Align::Center);
    }

    pub fn clip(&self, r: R) {
        self.clips.borrow_mut().push(r);
        unsafe { self.ctx.PushAxisAlignedClip(&r.d2d(), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE) }
    }
    pub fn unclip(&self) {
        self.clips.borrow_mut().pop();
        unsafe { self.ctx.PopAxisAlignedClip() }
    }

    /// Words drawn, for who reads them; not ones scrolled out of sight.
    /// What's drawn from here isn't said to a screen reader (it's drawn twice), until it's off again.
    pub fn hush(&self, on: bool) { self.hushed.set(on) }

    fn say(&self, text: &str, r: R) {
        if self.hushed.get() {
            return;
        }
        if let Some(said) = self.said.borrow_mut().as_mut() {
            if self.clips.borrow().iter().all(|c| r.cy() >= c.y && r.cy() < c.y + c.h) {
                said.push((r, text.into()));
            }
        }
    }

    /// A clip to a rounded rectangle (a layer; pop with `pop_layer`).
    pub fn push_round_clip(&self, r: R, radius: f32) {
        unsafe {
            let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
            let Ok(g) = self.d2d_factory.CreateRoundedRectangleGeometry(&D2D1_ROUNDED_RECT { rect: r.d2d(), radiusX: rad, radiusY: rad }) else { return };
            self.push_clip(&g.cast().unwrap(), r);
        }
    }
    /// A clip to what of a shape is in `r` (a layer the same way).
    pub fn push_clip(&self, shape: &ID2D1Geometry, r: R) {
        unsafe {
            let params = D2D1_LAYER_PARAMETERS1 {
                contentBounds: r.d2d(),
                geometricMask: std::mem::ManuallyDrop::new(Some(shape.clone())),
                maskAntialiasMode: D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
                maskTransform: Matrix3x2::identity(),
                opacity: 1.0,
                opacityBrush: std::mem::ManuallyDrop::new(None),
                layerOptions: D2D1_LAYER_OPTIONS1_NONE,
            };
            self.ctx.PushLayer(&params, None);
            std::mem::ManuallyDrop::into_inner(params.geometricMask);
        }
    }
    pub fn pop_layer(&self) { unsafe { self.ctx.PopLayer() } }

    /// What's drawn until `pop_layer` shows through this much.
    pub fn push_fade(&self, r: R, opacity: f32) {
        unsafe {
            let params = D2D1_LAYER_PARAMETERS1 {
                contentBounds: r.d2d(),
                geometricMask: std::mem::ManuallyDrop::new(None),
                maskAntialiasMode: D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
                maskTransform: Matrix3x2::identity(),
                opacity,
                opacityBrush: std::mem::ManuallyDrop::new(None),
                layerOptions: D2D1_LAYER_OPTIONS1_NONE,
            };
            self.ctx.PushLayer(&params, None);
        }
    }

    /// What's drawn from here on is this much larger, about a point (1: as it is).
    pub fn zoom(&self, k: f32, cx: f32, cy: f32) {
        unsafe { self.ctx.SetTransform(&Matrix3x2 { M11: k, M12: 0.0, M21: 0.0, M22: k, M31: cx * (1.0 - k), M32: cy * (1.0 - k) }) }
    }

    /// The same within whatever already is: gives back what was, for `unscale`.
    pub fn scale_about(&self, k: f32, cx: f32, cy: f32) -> Matrix3x2 {
        let mut o = Matrix3x2::identity();
        let (tx, ty) = (cx * (1.0 - k), cy * (1.0 - k));
        unsafe {
            self.ctx.GetTransform(&mut o);
            self.ctx.SetTransform(&Matrix3x2 {
                M11: k * o.M11,
                M12: k * o.M12,
                M21: k * o.M21,
                M22: k * o.M22,
                M31: tx * o.M11 + ty * o.M21 + o.M31,
                M32: tx * o.M12 + ty * o.M22 + o.M32,
            });
        }
        o
    }
    /// Turned a quarter to the left about a point: words that read up a column. `unscale` undoes it.
    pub fn turn_up(&self, cx: f32, cy: f32) -> Matrix3x2 {
        let mut o = Matrix3x2::identity();
        // (x, y) goes to (cx + (y - cy), cy - (x - cx)).
        let (tx, ty) = (cx - cy, cy + cx);
        unsafe {
            self.ctx.GetTransform(&mut o);
            self.ctx.SetTransform(&Matrix3x2 {
                M11: -o.M21,
                M12: -o.M22,
                M21: o.M11,
                M22: o.M12,
                M31: tx * o.M11 + ty * o.M21 + o.M31,
                M32: tx * o.M12 + ty * o.M22 + o.M32,
            });
        }
        o
    }
    pub fn unscale(&self, was: Matrix3x2) { unsafe { self.ctx.SetTransform(&was) } }

    /// A picture made smaller with care (words in it stay readable).
    pub fn draw_fine(&self, b: &ID2D1Bitmap1, r: R, opacity: f32) {
        unsafe { self.ctx.DrawBitmap(b, Some(&r.d2d()), opacity, D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC, None, None) }
    }

    /// A paragraph with parts in another colour and heavier (`parts`: start and length in chars'
    /// UTF-16 units), cut off after what `r` has room for.
    pub fn text_parts(&self, text: &str, r: R, size: f32, c: C, parts: &[(u32, u32, C)]) {
        self.say(text, r);
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            let Ok(l) = self.dwrite.CreateTextLayout(&wide, &self.format(Font::Ui, size), r.w.max(1.0), r.h.max(1.0)) else { return };
            let _ = l.SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
            let _ = l.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
            let _ = l.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
            for (start, length, colour) in parts {
                let range = DWRITE_TEXT_RANGE { startPosition: *start, length: *length };
                let _ = l.SetFontWeight(DWRITE_FONT_WEIGHT_SEMI_BOLD, range);
                if let Ok(brush) = self.ctx.CreateSolidColorBrush(&colour.d2d(), None) {
                    let _ = l.SetDrawingEffect(&brush, range);
                }
            }
            self.ctx.DrawTextLayout(Vector2 { X: r.x, Y: r.y }, &l, self.brush(c), D2D1_DRAW_TEXT_OPTIONS_CLIP);
        }
    }

    /// A premultiplied BGRA bitmap.
    pub fn bitmap(&self, bgra: &[u8], w: u32, h: u32) -> Option<ID2D1Bitmap1> {
        unsafe {
            let props = D2D1_BITMAP_PROPERTIES1 {
                pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED },
                dpiX: 96.0,
                dpiY: 96.0,
                bitmapOptions: D2D1_BITMAP_OPTIONS_NONE,
                colorContext: std::mem::ManuallyDrop::new(None),
            };
            self.ctx.CreateBitmap(D2D_SIZE_U { width: w, height: h }, Some(bgra.as_ptr() as *const _), w * 4, &props).ok()
        }
    }

    /// A bitmap stretched into `r`.
    pub fn draw_bitmap(&self, b: &ID2D1Bitmap1, r: R, opacity: f32, nearest: bool) {
        unsafe {
            self.ctx.DrawBitmap(
                b,
                Some(&r.d2d()),
                opacity,
                if nearest { D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR } else { D2D1_INTERPOLATION_MODE_LINEAR },
                None,
                None,
            );
        }
    }

    /// Part of a bitmap that's stretched over `whole` (window DIPs), filling `geometry`.
    pub fn fill_with_bitmap(&self, geometry: &ID2D1Geometry, b: &ID2D1Bitmap1, whole: R, nearest: bool, opacity: f32) {
        unsafe {
            let size = b.GetPixelSize();
            let Ok(brush) = self.ctx.CreateBitmapBrush(
                b,
                Some(&D2D1_BITMAP_BRUSH_PROPERTIES1 {
                    extendModeX: D2D1_EXTEND_MODE_CLAMP,
                    extendModeY: D2D1_EXTEND_MODE_CLAMP,
                    interpolationMode: if nearest { D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR } else { D2D1_INTERPOLATION_MODE_LINEAR },
                }),
                Some(&D2D1_BRUSH_PROPERTIES { opacity, transform: Matrix3x2::identity() }),
            ) else {
                return;
            };
            let sx = whole.w / size.width.max(1) as f32;
            let sy = whole.h / size.height.max(1) as f32;
            brush.SetTransform(&Matrix3x2 { M11: sx, M12: 0.0, M21: 0.0, M22: sy, M31: whole.x, M32: whole.y });
            self.ctx.FillGeometry(geometry, &brush, None);
        }
    }

    /// The area of `r` outside its rounded corners (what a page's corner hides), as one geometry.
    pub fn corners_geometry(&self, r: R, radius: f32) -> Option<ID2D1Geometry> {
        unsafe {
            let rad = radius.min(r.w / 2.0).min(r.h / 2.0);
            if rad <= 0.5 {
                return None;
            }
            let path = self.d2d_factory.CreatePathGeometry().ok()?;
            let sink = path.Open().ok()?;
            let arc = |sink: &ID2D1GeometrySink, corner: Vector2, from: Vector2, to: Vector2| {
                sink.BeginFigure(corner, D2D1_FIGURE_BEGIN_FILLED);
                sink.AddLine(from);
                sink.AddArc(&D2D1_ARC_SEGMENT {
                    point: to,
                    size: D2D_SIZE_F { width: rad, height: rad },
                    rotationAngle: 0.0,
                    sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE,
                    arcSize: D2D1_ARC_SIZE_SMALL,
                });
                sink.EndFigure(D2D1_FIGURE_END_CLOSED);
            };
            let (l, t, rr, b) = (r.x, r.y, r.right(), r.bottom());
            let v = |x: f32, y: f32| Vector2 { X: x, Y: y };
            arc(&sink, v(l, t), v(l, t + rad), v(l + rad, t));
            arc(&sink, v(rr, t), v(rr - rad, t), v(rr, t + rad));
            arc(&sink, v(rr, b), v(rr, b - rad), v(rr - rad, b));
            arc(&sink, v(l, b), v(l + rad, b), v(l, b - rad));
            sink.Close().ok()?;
            path.cast().ok()
        }
    }

    /// The agents' star: four tips, its sides drawn in (TsubasaAgentStarImage); turned by `turn`.
    pub fn star(&self, cx: f32, cy: f32, size: f32, c: C, turn: f32) {
        let rad = size / 2.0 * 0.98;
        let at = |quarter: f32, r: f32| {
            let a = turn + quarter * std::f32::consts::FRAC_PI_2;
            Vector2 { X: cx + r * a.cos(), Y: cy + r * a.sin() }
        };
        unsafe {
            let Ok(path) = self.d2d_factory.CreatePathGeometry() else { return };
            let Ok(sink) = path.Open() else { return };
            sink.BeginFigure(at(0.0, rad), D2D1_FIGURE_BEGIN_FILLED);
            for i in 0..4 {
                let i = i as f32;
                sink.AddQuadraticBezier(&D2D1_QUADRATIC_BEZIER_SEGMENT { point1: at(i + 0.5, rad * 0.13 * std::f32::consts::SQRT_2), point2: at(i + 1.0, rad) });
            }
            sink.EndFigure(D2D1_FIGURE_END_CLOSED);
            if sink.Close().is_ok() {
                self.ctx.FillGeometry(&path, self.brush(c), None);
            }
        }
    }

    /// A shape through `points`: filled, its edge drawn with round joins.
    pub fn shape(&self, points: &[(f32, f32)], fill: Option<C>, edge: C, width: f32) {
        let at = |p: &(f32, f32)| Vector2 { X: p.0, Y: p.1 };
        let Some((first, rest)) = points.split_first() else { return };
        unsafe {
            let Ok(path) = self.d2d_factory.CreatePathGeometry() else { return };
            let Ok(sink) = path.Open() else { return };
            sink.BeginFigure(at(first), D2D1_FIGURE_BEGIN_FILLED);
            sink.AddLines(&rest.iter().map(at).collect::<Vec<_>>());
            sink.EndFigure(D2D1_FIGURE_END_CLOSED);
            if sink.Close().is_err() {
                return;
            }
            if let Some(c) = fill {
                self.ctx.FillGeometry(&path, self.brush(c), None);
            }
            let props = D2D1_STROKE_STYLE_PROPERTIES { lineJoin: D2D1_LINE_JOIN_ROUND, ..Default::default() };
            let style = ID2D1Factory::CreateStrokeStyle(&self.d2d_factory, &props, None).ok();
            self.ctx.DrawGeometry(&path, self.brush(edge), width, style.as_ref());
        }
    }

    pub fn round_geometry(&self, r: R, radius: f32) -> Option<ID2D1Geometry> {
        let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
        unsafe { self.d2d_factory.CreateRoundedRectangleGeometry(&D2D1_ROUNDED_RECT { rect: r.d2d(), radiusX: rad, radiusY: rad }).ok()?.cast().ok() }
    }

    /// `outer` with a rounded hole at `inner` (a scrim around a card).
    pub fn hole_geometry(&self, outer: R, inner: R, radius: f32) -> Option<ID2D1Geometry> {
        unsafe {
            let a: ID2D1Geometry = self.d2d_factory.CreateRectangleGeometry(&outer.d2d()).ok()?.cast().ok()?;
            let b = self.round_geometry(inner, radius)?;
            let path = self.d2d_factory.CreatePathGeometry().ok()?;
            let sink = path.Open().ok()?;
            a.CombineWithGeometry(&b, D2D1_COMBINE_MODE_EXCLUDE, None, 0.25, &sink).ok()?;
            sink.Close().ok()?;
            path.cast().ok()
        }
    }

    /// A bitmap repeated over `r` (grain).
    pub fn tile(&self, b: &ID2D1Bitmap1, r: R, opacity: f32) {
        unsafe {
            let Ok(brush) = self.ctx.CreateBitmapBrush(
                b,
                Some(&D2D1_BITMAP_BRUSH_PROPERTIES1 {
                    extendModeX: D2D1_EXTEND_MODE_WRAP,
                    extendModeY: D2D1_EXTEND_MODE_WRAP,
                    interpolationMode: D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR,
                }),
                Some(&D2D1_BRUSH_PROPERTIES { opacity, transform: Matrix3x2::identity() }),
            ) else {
                return;
            };
            // One tile pixel per device pixel.
            let mut dx = 0.0f32;
            let mut dy = 0.0f32;
            self.ctx.GetDpi(&mut dx, &mut dy);
            let s = 96.0 / dx.max(1.0);
            brush.SetTransform(&Matrix3x2 { M11: s, M12: 0.0, M21: 0.0, M22: s, M31: 0.0, M32: 0.0 });
            self.ctx.FillRectangle(&r.d2d(), &brush);
        }
    }

    /// The shadow of a rounded rectangle, as the Mac's layers cast them: `sigma` is its
    /// shadowRadius, `dy` how far down it falls. Drawn under what casts it. Its corners are made once
    /// for a radius and a blur and kept; the sides are their edges, stretched.
    pub fn shadow(&self, r: R, radius: f32, sigma: f32, dy: f32, c: C) {
        if c.3 <= 0.0 || r.w <= 0.0 || r.h <= 0.0 || sigma <= 0.0 {
            return;
        }
        let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
        let key = ((rad * 4.0).round() as u32, (sigma * 4.0).round() as u32);
        let kept = self.shades.borrow().get(&key).cloned();
        let (mask, n, step) = match kept {
            Some(k) => k,
            None => {
                let (rows, n, step) = corner_shade(rad, sigma);
                // The four corners, mirrored.
                let mut px = vec![0u8; 4 * n * n * 4];
                for y in 0..2 * n {
                    for x in 0..2 * n {
                        let v = rows[y.min(2 * n - 1 - y) * n + x.min(2 * n - 1 - x)];
                        px[(y * 2 * n + x) * 4..][..4].fill((v * 255.0 + 0.5) as u8);
                    }
                }
                let Some(b) = self.bitmap(&px, 2 * n as u32, 2 * n as u32) else { return };
                let mut shades = self.shades.borrow_mut();
                if shades.len() > 64 {
                    shades.clear();
                }
                shades.insert(key, (b.clone(), n, step));
                (b, n, step)
            }
        };
        let out = r.inset(-3.0 * sigma, -3.0 * sigma);
        let corner = n as f32 * step;
        let (cw, ch) = (corner.min(out.w / 2.0), corner.min(out.h / 2.0));
        let (n, all) = (n as f32, 2.0 * n as f32);
        unsafe {
            let (mut dx, mut dpi) = (0.0f32, 0.0f32);
            self.ctx.GetDpi(&mut dx, &mut dpi);
            // On whole pixels, so its nine parts meet with no seam.
            let snap = |v: f32| (v * dpi / 96.0).round() * 96.0 / dpi;
            let xs = [out.x, out.x + cw, out.right() - cw, out.right()].map(snap);
            let ys = [out.y + dy, out.y + dy + ch, out.bottom() + dy - ch, out.bottom() + dy].map(snap);
            let us = [(0.0, cw / step), (n - 0.5, n + 0.5), (all - cw / step, all)];
            let vs = [(0.0, ch / step), (n - 0.5, n + 0.5), (all - ch / step, all)];
            let was = self.ctx.GetAntialiasMode();
            self.ctx.SetAntialiasMode(D2D1_ANTIALIAS_MODE_ALIASED);
            for (j, (v0, v1)) in vs.into_iter().enumerate() {
                for (i, (u0, u1)) in us.into_iter().enumerate() {
                    let to = D2D_RECT_F { left: xs[i], top: ys[j], right: xs[i + 1], bottom: ys[j + 1] };
                    if to.right > to.left && to.bottom > to.top {
                        self.ctx.FillOpacityMask(&mask, self.brush(c), Some(&to), Some(&D2D_RECT_F { left: u0, top: v0, right: u1, bottom: v1 }));
                    }
                }
            }
            self.ctx.SetAntialiasMode(was);
        }
    }

    /// What's drawn from here until `recorded` is kept, to be drawn (again) by `replay`.
    pub fn record(&self) -> Option<Recording> {
        unsafe {
            let list = self.ctx.CreateCommandList().ok()?;
            let old = self.ctx.GetTarget().ok();
            self.ctx.SetTarget(&list);
            Some(Recording { list, old })
        }
    }

    pub fn recorded(&self, r: Recording) -> Option<ID2D1CommandList> {
        unsafe {
            self.ctx.SetTarget(r.old.as_ref());
            r.list.Close().ok()?;
        }
        Some(r.list)
    }

    /// Draws what was recorded, showing through this much, this much larger about a point, and moved down.
    pub fn replay(&self, list: &ID2D1CommandList, all: R, opacity: f32, scale: (f32, f32), about: (f32, f32), down: f32) {
        if opacity <= 0.0 {
            return;
        }
        let mut was = Matrix3x2::identity();
        let (tx, ty) = (about.0 * (1.0 - scale.0), about.1 * (1.0 - scale.1) + down);
        unsafe {
            self.ctx.GetTransform(&mut was);
            self.ctx.SetTransform(&Matrix3x2 { M11: scale.0 * was.M11, M12: 0.0, M21: 0.0, M22: scale.1 * was.M22, M31: tx * was.M11 + was.M31, M32: ty * was.M22 + was.M32 });
        }
        let fade = opacity < 1.0;
        unsafe {
            if fade {
                self.push_fade(all, opacity);
            }
            self.ctx.DrawImage(list, None, None, D2D1_INTERPOLATION_MODE_LINEAR, D2D1_COMPOSITE_MODE_SOURCE_OVER);
            if fade {
                self.pop_layer();
            }
        }
        self.unscale(was);
    }

    /// A bitmap of its own, `w` × `h` pixels, drawn by `f` in its pixels. Not while a layer is drawn.
    pub fn picture(&self, w: u32, h: u32, f: impl FnOnce()) -> Option<ID2D1Bitmap1> {
        unsafe {
            let props = D2D1_BITMAP_PROPERTIES1 {
                pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED },
                dpiX: 96.0,
                dpiY: 96.0,
                bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET,
                colorContext: std::mem::ManuallyDrop::new(None),
            };
            let out = self.ctx.CreateBitmap(D2D_SIZE_U { width: w, height: h }, None, 0, &props).ok()?;
            let old = self.ctx.GetTarget().ok();
            self.ctx.SetTarget(&out);
            self.ctx.SetDpi(96.0, 96.0);
            self.ctx.BeginDraw();
            self.ctx.SetTransform(&Matrix3x2::identity());
            self.ctx.Clear(Some(&C::BLACK.d2d()));
            f();
            let drawn = self.ctx.EndDraw(None, None);
            self.ctx.SetTarget(old.as_ref());
            drawn.ok().map(|_| out)
        }
    }

    /// A blurred copy of a bitmap, a quarter of its size (the glass's backdrop).
    pub fn blurred(&self, b: &ID2D1Bitmap1, sigma: f32) -> Option<ID2D1Bitmap1> {
        unsafe {
            let size = b.GetPixelSize();
            let (w, h) = ((size.width / 4).max(1), (size.height / 4).max(1));
            let props = D2D1_BITMAP_PROPERTIES1 {
                pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED },
                dpiX: 96.0,
                dpiY: 96.0,
                bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET,
                colorContext: std::mem::ManuallyDrop::new(None),
            };
            let out = self.ctx.CreateBitmap(D2D_SIZE_U { width: w, height: h }, None, 0, &props).ok()?;
            let effect = self.ctx.CreateEffect(&CLSID_D2D1GaussianBlur).ok()?;
            effect.SetInput(0, b, true);
            let s = (sigma / 4.0).to_le_bytes();
            effect.SetValue(D2D1_GAUSSIANBLUR_PROP_STANDARD_DEVIATION.0 as u32, D2D1_PROPERTY_TYPE_FLOAT, &s).ok()?;
            let border = (D2D1_BORDER_MODE_HARD.0 as u32).to_le_bytes();
            effect.SetValue(D2D1_GAUSSIANBLUR_PROP_BORDER_MODE.0 as u32, D2D1_PROPERTY_TYPE_ENUM, &border).ok()?;
            let old = self.ctx.GetTarget().ok();
            self.ctx.SetTarget(&out);
            // (In its pixels: what was drawn last may have been at the screen's scale.)
            self.ctx.SetDpi(96.0, 96.0);
            self.ctx.BeginDraw();
            self.ctx.SetTransform(&Matrix3x2 { M11: 0.25, M12: 0.0, M21: 0.0, M22: 0.25, M31: 0.0, M32: 0.0 });
            self.ctx.Clear(Some(&C::BLACK.d2d()));
            self.ctx.DrawImage(&effect.GetOutput().ok()?, None, None, D2D1_INTERPOLATION_MODE_LINEAR, D2D1_COMPOSITE_MODE_SOURCE_OVER);
            self.ctx.SetTransform(&Matrix3x2::identity());
            let _ = self.ctx.EndDraw(None, None);
            if let Some(old) = old {
                self.ctx.SetTarget(&old);
            }
            Some(out)
        }
    }
}

/// Drawing being kept (`Gfx::record`): what to, and where it went before.
pub struct Recording {
    list: ID2D1CommandList,
    old: Option<ID2D1Image>,
}

/// A DirectComposition swap chain covering a window's client area, under or over its children.
pub struct Layer {
    pub swap: IDXGISwapChain1,
    target_bitmap: Option<ID2D1Bitmap1>,
    _visual: IDCompositionVisual,
    _target: IDCompositionTarget,
    pub size: (u32, u32),
}

impl Layer {
    pub fn new(g: &Gfx, hwnd: HWND, topmost: bool, w: u32, h: u32) -> Result<Layer> {
        unsafe {
            let desc = DXGI_SWAP_CHAIN_DESC1 {
                Width: w.max(1),
                Height: h.max(1),
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                Stereo: false.into(),
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: 2,
                Scaling: DXGI_SCALING_STRETCH,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
                AlphaMode: DXGI_ALPHA_MODE_PREMULTIPLIED,
                Flags: 0,
            };
            let swap = g.dxgi_factory.CreateSwapChainForComposition(&g.d3d, &desc, None)?;
            let target = g.dcomp.CreateTargetForHwnd(hwnd, topmost)?;
            let visual = g.dcomp.CreateVisual()?;
            visual.SetContent(&swap)?;
            target.SetRoot(&visual)?;
            Ok(Layer { swap, target_bitmap: None, _visual: visual, _target: target, size: (w.max(1), h.max(1)) })
        }
    }

    pub fn resize(&mut self, w: u32, h: u32) {
        let (w, h) = (w.max(1), h.max(1));
        if (w, h) == self.size {
            return;
        }
        self.target_bitmap = None;
        unsafe {
            let _ = self.swap.ResizeBuffers(2, w, h, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SWAP_CHAIN_FLAG(0));
        }
        self.size = (w, h);
    }

    /// Starts drawing into the layer (cleared), at `dpi`.
    pub fn begin(&mut self, g: &Gfx, dpi: f32) -> bool {
        unsafe {
            if self.target_bitmap.is_none() {
                let Ok(surface) = self.swap.GetBuffer::<IDXGISurface>(0) else { return false };
                let props = D2D1_BITMAP_PROPERTIES1 {
                    pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED },
                    dpiX: 96.0,
                    dpiY: 96.0,
                    bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                    colorContext: std::mem::ManuallyDrop::new(None),
                };
                self.target_bitmap = g.ctx.CreateBitmapFromDxgiSurface(&surface, Some(&props)).ok();
            }
            let Some(t) = &self.target_bitmap else { return false };
            g.ctx.SetTarget(t);
            g.ctx.SetDpi(dpi, dpi);
            g.ctx.BeginDraw();
            g.ctx.SetTransform(&Matrix3x2::identity());
            g.ctx.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
            true
        }
    }

    pub fn end(&mut self, g: &Gfx) {
        unsafe {
            if g.ctx.EndDraw(None, None).is_err() {
                self.target_bitmap = None;
            }
            g.ctx.SetTarget(None::<&ID2D1Image>);
            let _ = self.swap.Present(0, DXGI_PRESENT(0));
        }
    }
}
