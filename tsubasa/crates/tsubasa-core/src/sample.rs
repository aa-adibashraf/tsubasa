//! The prototype's three spaces, for tsubasa-dev and tests until Helium supplies real tabs.

use crate::model::*;
use crate::theme::hsl;

fn fav(letter: &str, hex: u32) -> Fav {
    let c = |s: u32| ((hex >> s) & 0xff) as f32 / 255.0;
    Fav { letter: letter.into(), rgb: [c(16), c(8), c(0)] }
}

struct P<'a>(&'a str, &'a str, Fav, Width, u32, f64);

fn page(id: u64, p: P, now: f64) -> Page {
    Page {
        id,
        uid: crate::sync::uid(),
        title: p.0.into(),
        url: format!("https://{}", p.1),
        fav: p.2,
        width: p.3,
        pinned: false,
        folder: None,
        state: PageState::Awake,
        audio: Audio::Silent,
        loading: None,
        mem_mb: p.4,
        last_used: now - p.5 * 3600.0,
        closing: false,
        float: Float::None,
        partition: Some(0),
        devtools: 0.0,
        side: 0.0,
        unread: 0,
        unread_seen: 0,
        pin_url: String::new(),
        name: String::new(),
    }
}

fn dither(on: bool, pattern: DitherPattern, palette: DitherPalette, contrast: f32, exposure: f32) -> Dither {
    Dither { on, pattern, palette, cell: 2.0, contrast, exposure }
}

pub fn spaces(now: f64) -> Vec<Space> {
    let mut id = 0u64;
    let mut next = || {
        id += 1;
        id
    };
    let tsubasa_f1 = 1000;
    let tsubasa_f2 = 1001;
    let mut tsubasa = Space {
        uid: crate::sync::uid(),
        id: next(),
        name: "Tsubasa".into(),
        icon: 0,
        theme: Theme {
            source: Source::Cumulus,
            dots: vec![Dot { h: 226.0, s: 0.82 }],
            light: 0.5,
            mode: Mode::Dark,
            grain: 0.0,
            darkness: 0.0,
            dither: dither(true, DitherPattern::Halftone, DitherPalette::TwoTone, 1.35, -0.08),
        },
        folders: vec![
            Folder { uid: crate::sync::uid(), id: tsubasa_f1, name: "Chromium".into(), hue: 200.0, collapsed: false },
            Folder { uid: crate::sync::uid(), id: tsubasa_f2, name: "Rune".into(), hue: 32.0, collapsed: false },
        ],
        pages: vec![],
        focus: None,
        isolated: false,
        board: false,
    };
    let mut pr = page(next(), P("Pages as a Chrome browser’s tabs · Pull request #42", "github.com/tsubasa/tsubasa/pull/42", fav("G", 0x24292f), Width::Half, 142, 1.0), now);
    pr.pinned = true;
    let mut src = page(next(), P("render_widget_host_view_mac.mm", "source.chromium.org/chromium/src/+/main:content/browser/renderer_host/render_widget_host_view_mac.mm", fav("C", 0x4285f4), Width::Half, 118, 2.0), now);
    src.folder = Some(tsubasa_f1);
    let mut doc = page(next(), P("Mac compositing: CALayerHost and the GPU process", "chromium.googlesource.com/chromium/src/+/main/docs/mac", fav("C", 0x4285f4), Width::Third, 96, 30.0), now);
    doc.folder = Some(tsubasa_f1);
    doc.state = PageState::Asleep;
    let mut lh = page(next(), P("LayerHost · rune::embed", "github.com/anomalyco/rune/blob/main/crates/rune/src/embed", fav("R", 0xe8833a), Width::Third, 64, 3.0), now);
    lh.folder = Some(tsubasa_f2);
    let mut ap = page(next(), P("presentsWithTransaction · CAMetalLayer", "developer.apple.com/documentation/quartzcore/cametallayer", fav("", 0x1d1d1f), Width::Third, 88, 52.0), now);
    ap.folder = Some(tsubasa_f2);
    ap.state = PageState::Asleep;
    tsubasa.pages = vec![pr, src, doc, lh, ap];

    let home_f = 1002;
    let mut home = Space {
        uid: crate::sync::uid(),
        id: next(),
        name: "Home".into(),
        icon: 1,
        theme: Theme {
            source: Source::Gradient,
            dots: vec![Dot { h: 16.0, s: 0.95 }, Dot { h: 338.0, s: 0.82 }, Dot { h: 42.0, s: 0.96 }],
            light: 0.62,
            mode: Mode::Light,
            grain: 0.45,
            darkness: 0.0,
            dither: dither(false, DitherPattern::Bayer, DitherPalette::Colour, 1.2, 0.0),
        },
        folders: vec![Folder { uid: crate::sync::uid(), id: home_f, name: "Japan trip".into(), hue: 340.0, collapsed: false }],
        pages: vec![],
        focus: None,
        isolated: false,
        board: false,
    };
    let mut vid = page(next(), P("Night train from Kyoto — 3 hours of rain", "youtube.com/watch?v=r41n", fav("▶", 0xe62117), Width::Half, 212, 0.2), now);
    vid.audio = Audio::Playing;
    let rec = page(next(), P("Nasu dengaku (miso-glazed aubergine)", "justonecookbook.com/nasu-dengaku", fav("J", 0xc0504d), Width::Third, 92, 6.0), now);
    let mut jis = page(next(), P("夕焼け · Jisho", "jisho.org/search/夕焼け", fav("J", 0x56a34a), Width::Third, 58, 20.0), now);
    jis.folder = Some(home_f);
    let mut fl = page(next(), P("Tokyo → Osaka · Fri 12 Dec", "google.com/travel/flights", fav("F", 0x1a73e8), Width::Third, 104, 50.0), now);
    fl.folder = Some(home_f);
    fl.state = PageState::Asleep;
    let mut ry = page(next(), P("A ryokan by the river, Arashiyama", "booking.com/hotel/jp/arashiyama-river", fav("B", 0x003580), Width::Third, 120, 80.0), now);
    ry.folder = Some(home_f);
    ry.state = PageState::Asleep;
    home.pages = vec![vid, rec, jis, fl, ry];

    let mut read = Space {
        uid: crate::sync::uid(),
        id: next(),
        name: "Reading".into(),
        icon: 2,
        theme: Theme {
            source: Source::Aurora,
            dots: vec![Dot { h: 8.0, s: 0.96 }, Dot { h: 30.0, s: 0.95 }, Dot { h: 218.0, s: 0.92 }],
            light: 0.56,
            mode: Mode::Dark,
            grain: 0.15,
            darkness: 0.0,
            dither: dither(true, DitherPattern::Bayer, DitherPalette::Colour, 1.1, 0.0),
        },
        folders: vec![],
        pages: vec![],
        focus: None,
        isolated: false,
        board: false,
    };
    let mut hn = page(next(), P("Hacker News", "news.ycombinator.com", fav("Y", 0xff6600), Width::Third, 48, 1.0), now);
    hn.pinned = true;
    let a1 = page(next(), P("The quiet craft of frame pacing", "blog.mira.dev/frame-pacing", fav("M", 0x7a5af8), Width::Half, 84, 4.0), now);
    let mut a2 = page(next(), P("A short history of the halftone", "halftone.press/history", fav("H", 0x2350e6), Width::Third, 76, 26.0), now);
    a2.state = PageState::Asleep;
    let mut a3 = page(next(), P("What a compositor does between two frames", "notes.kai.computer/compositor", fav("K", 0x0f8a62), Width::Third, 70, 200.0), now);
    a3.state = PageState::Asleep;
    read.pages = vec![hn, a1, a2, a3];

    let mut v = vec![tsubasa, home, read];
    for s in &mut v {
        s.focus = s.pages.first().map(|p| p.id);
    }
    let _ = hsl; // colours for pages come from their favicons
    v
}

pub fn model(size: (f32, f32)) -> Model { Model::new(spaces(1_000_000.0), size, 2.0) }
