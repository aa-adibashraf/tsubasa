//! What a browser can do beyond the basics (host.rs), asked for by name: `ask` goes out with some
//! JSON, answers and news come back the same way (`answered`) and pictures as pixels (`image`). A
//! browser says up front what it can do, and what it can't simply isn't shown, so an older
//! Chromium keeps working with a newer Tsubasa.

use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;
use windows::Win32::UI::WindowsAndMessaging::SetTimer;

use crate::gfx::R;
use crate::ui::{Act, ActOn};
use crate::win::{Out, Prompt, State};

type Reply = Box<dyn FnOnce(&mut State, Value)>;
/// A picture: premultiplied BGRA, and its size.
pub type Pixels = (Vec<u8>, u32, u32);
type Pictured = Box<dyn FnOnce(&mut State, Option<Pixels>)>;

#[derive(Default)]
pub struct Extras {
    pub can: HashSet<String>,
    /// Scripts waiting for their result.
    waiting: HashMap<u64, Reply>,
    /// Pictures of pages somebody waits for: which, the page, how wide.
    pixels: Vec<(u64, u64, u32, Pictured)>,
    next: u64,
    /// Things to do in a while.
    later: Vec<(Instant, Act)>,
    fitting: HashSet<u64>,
    gave_up: HashMap<u64, String>,
    /// Each page's connection, zoom and permissions, as last told.
    pub site: HashMap<u64, Value>,
    /// How many requests the shield stopped on each page.
    pub blocked: HashMap<u64, u32>,
    pub media: Vec<Value>,
    pub downloads: Vec<Value>,
    pub extensions: Vec<Value>,
    pub engines: Value,
    pub developer: HashMap<u64, Value>,
    /// A link under the pointer in a page: its address.
    pub hover: Option<(u64, String)>,
    pub images: HashMap<String, ID2D1Bitmap1>,
    /// Pages pictured since a grip was pressed (moving.rs).
    pub pictured: std::collections::HashSet<u64>,
    /// Pinned sites whose icons were asked for.
    pub icons: HashSet<String>,
    /// The dock page whose preview shows, and since when it last did.
    pub previewed: Option<(u64, Instant)>,
    /// A permission question covered by an app's.
    pub held: HashMap<u64, Prompt>,
}

/// Measuring a page: how wide its site is built for.
enum Fit {
    No,
    Wider,
    Fill,
    Points(f32),
}

impl State {
    pub fn can(&self, what: &str) -> bool { self.ex.can.contains(what) }

    pub fn ask_host(&mut self, what: &'static str, tab: u64, v: Value) {
        if self.can(what) {
            self.out.push_back(Out::Ask(what, tab, v.to_string()));
        }
    }

    /// Runs a script in a page (Tsubasa's own world, not the page's); `done` gets what it came to,
    /// or null.
    pub fn script(&mut self, tab: u64, js: &str, done: impl FnOnce(&mut State, Value) + 'static) {
        if !self.can("script") {
            done(self, Value::Null);
            return;
        }
        self.ex.next += 1;
        let id = self.ex.next;
        self.ex.waiting.insert(id, Box::new(done));
        self.ask_host("script", tab, json!({"id": id, "script": js}));
    }

    /// The same in the browser's translator (translate.rs).
    pub fn run_in_translator(&mut self, js: &str, done: impl FnOnce(&mut State, Value) + 'static) {
        if !self.can("translator") {
            done(self, Value::Null);
            return;
        }
        self.ex.next += 1;
        let id = self.ex.next;
        self.ex.waiting.insert(id, Box::new(done));
        self.ask_host("translator", 0, json!({"id": id, "script": js}));
    }

    pub fn answered(&mut self, what: &str, tab: u64, v: Value) {
        match what {
            "script" | "translator" => {
                if let Some(f) = v["id"].as_u64().and_then(|id| self.ex.waiting.remove(&id)) {
                    f(self, v.get("result").cloned().unwrap_or(Value::Null));
                }
            }
            "site" => {
                self.ex.site.insert(tab, v);
            }
            "pick" => self.files_asked(&v),
            "shield" => {
                self.ex.blocked.insert(tab, v["blocked"].as_u64().unwrap_or(0) as u32);
            }
            "media" => {
                // Each page's; one that has nothing playing any more says so with a null.
                self.ex.media.retain(|m| m["tab"].as_u64() != Some(tab));
                if v.is_object() {
                    let mut v = v;
                    v["tab"] = json!(tab);
                    self.ex.media.push(v);
                }
            }
            "downloads" => {
                let had = self.ex.downloads.len();
                self.ex.downloads = v.as_array().cloned().unwrap_or_default();
                if self.ex.downloads.len() > had && self.pop.is_none() && had > 0 {
                    self.toast("Downloading");
                }
            }
            "extensions" => self.ex.extensions = v.as_array().cloned().unwrap_or_default(),
            "extension-added" => {
                let name = crate::boosts::short(v["name"].as_str().unwrap_or("Extension"), 40);
                self.toast(&format!("{name} added. It\u{2019}s in Extensions"));
            }
            "engines" => self.ex.engines = v,
            "piece" => self.piece_said(&v),
            "bookmark" => self.bookmark_said(tab, &v),
            "bookmarks" => self.bookmarks_said(&v),
            "undo-close" => self.undone(v["back"] == true),
            "may-sleep" => self.may_sleep_said(&v),
            // Chrome's own New Tab, Reopen Closed Tab and Bookmark This Tab.
            "new-page" => self.core.panel_open(false),
            "reopen" => self.core.undo_close(),
            "bookmark-page" => self.toggle_bookmark(tab),
            "preload" => self.ev.preloads = v["on"].as_bool(),
            "developer" => {
                self.ex.developer.insert(tab, v);
            }
            "devtools" => self.devtools_said(tab, &v),
            "side" => self.side_said(tab, &v),
            "protocol" => self.protocol_answered(v),
            "protocol-event" => self.protocol_event(tab, v),
            "import-sources" => self.import_sources(v),
            "imported" => self.imported(&v),
            // A page wants another app to open an address (a mail link, a meeting).
            "open-app" => {
                let of = |k: &str| v[k].as_str().unwrap_or("").to_string();
                let prompt = Prompt { site: of("site"), items: vec![crate::boosts::short(&of("url"), 120)], once: false, quiet: false, app: Some((of("app"), v["always"].as_bool() == Some(true))) };
                if let Some(old) = self.prompts.insert(tab, prompt).filter(|p| p.app.is_none()) {
                    // One question at a time: a permission's comes back once this is answered.
                    self.ex.held.insert(tab, old);
                }
            }
            "hover" => self.ex.hover = v["url"].as_str().filter(|u| !u.is_empty()).map(|u| (tab, u.to_string())),
            "toast" => self.toast(v["text"].as_str().unwrap_or("")),
            _ => {}
        }
    }

    /// A page as it's seen now, `w` pixels wide: None when it can't be pictured.
    pub fn page_pixels(&mut self, tab: u64, w: u32, done: impl FnOnce(&mut State, Option<Pixels>) + 'static) {
        let Some(r) = self.pages.iter().find(|p| p.id == tab).and_then(|p| self.page_frame(p)).filter(|r| self.can("snapshot") && r.w > 1.0 && r.h > 1.0) else {
            return done(self, None);
        };
        self.ex.next += 1;
        let id = self.ex.next;
        self.ex.pixels.push((id, tab, w, Box::new(done)));
        self.ask_host("snapshot", tab, json!({"w": w, "h": (w as f32 * r.h / r.w).round().max(1.0) as u32}));
        self.after(4.0, move |st| {
            if let Some(i) = st.ex.pixels.iter().position(|p| p.0 == id) {
                (st.ex.pixels.remove(i).3)(st, None);
            }
        });
    }

    pub fn image_in(&mut self, what: &str, key: &str, bgra: &[u8], w: u32, h: u32) {
        if let ("piece", Ok(id)) = (what, key.parse()) {
            return self.piece_pictured(id, bgra, w, h);
        }
        let k = format!("{what}/{key}");
        if let ("snapshot", Ok(id)) = (what, key.parse()) {
            // One somebody waits for goes to them (by its width: a page's others are smaller).
            if let Some(i) = self.ex.pixels.iter().position(|p| p.1 == id && !bgra.is_empty() && p.2 == w) {
                return (self.ex.pixels.remove(i).3)(self, Some((bgra.to_vec(), w, h)));
            }
            self.ex.pictured.insert(id);
        }
        match if bgra.is_empty() { None } else { self.g.bitmap(bgra, w, h) } {
            Some(b) => self.ex.images.insert(k, b),
            None => self.ex.images.remove(&k),
        };
    }

    /// A page went: what was known of it goes too.
    pub fn forget_page(&mut self, tab: u64) {
        self.ex.site.remove(&tab);
        self.ev.marks.remove(&tab);
        self.ev.marked_at.remove(&tab);
        self.ev.reading.remove(&tab);
        self.ev.translated.remove(&tab);
        self.ex.held.remove(&tab);
        self.ex.blocked.remove(&tab);
        self.ex.developer.remove(&tab);
        self.ex.gave_up.remove(&tab);
        self.ex.fitting.remove(&tab);
        self.ex.media.retain(|m| m["tab"].as_u64() != Some(tab));
        self.ex.images.remove(&format!("snapshot/{tab}"));
        if self.ex.hover.as_ref().is_some_and(|h| h.0 == tab) {
            self.ex.hover = None;
        }
    }

    // --- In a while ---

    pub fn after(&mut self, secs: f32, f: impl Fn(&mut State) + 'static) {
        self.ex.later.push((Instant::now() + Duration::from_secs_f32(secs), Rc::new(f)));
        self.arm();
    }

    /// The timer for the next of them.
    fn arm(&self) {
        if let Some(at) = self.ex.later.iter().map(|l| l.0).min() {
            let ms = at.saturating_duration_since(Instant::now()).as_millis() as u32 + 1;
            unsafe {
                SetTimer(Some(self.hwnd), crate::win::TIMER_LATER, ms, None);
            }
        }
    }

    pub fn run_later(&mut self) {
        let now = Instant::now();
        let due: Vec<Act>;
        (due, self.ex.later) = {
            let (d, l): (Vec<_>, Vec<_>) = std::mem::take(&mut self.ex.later).into_iter().partition(|(t, _)| *t <= now);
            (d.into_iter().map(|x| x.1).collect(), l)
        };
        for f in due {
            f(self);
        }
        self.arm();
    }

    // --- Pages as wide as their sites (tsubasa_window.mm's fitTab) ---

    /// A page has loaded: one that's to be as wide as its site is measured once it has settled.
    pub fn page_loaded(&mut self, tab: u64) {
        let url = self.url_of(tab);
        if self.core.page_fit_wanted(tab) && self.ex.gave_up.get(&tab) != Some(&url) {
            self.fit_settled(tab, 2);
        }
    }

    pub fn url_of(&self, tab: u64) -> String { self.core.pages(true).into_iter().find(|p| p.id == tab).map(|p| p.url).unwrap_or_default() }

    fn fit_settled(&mut self, tab: u64, tries: u32) {
        if !self.can("script") || !self.ex.fitting.insert(tab) {
            return;
        }
        self.after(if tries == 2 { 0.6 } else { 1.5 }, move |st| {
            if !st.core.page_fit_wanted(tab) {
                st.ex.fitting.remove(&tab);
                return;
            }
            st.measure(
                tab,
                false,
                Rc::new(move |st, fitted| {
                    st.ex.fitting.remove(&tab);
                    if !fitted && tries > 1 {
                        st.fit_settled(tab, tries - 1);
                    } else if !fitted {
                        let url = st.url_of(tab);
                        st.ex.gave_up.insert(tab, url);
                    }
                }),
            );
        });
    }

    /// As wide as the site is built for; one with nothing to measure goes to the nearest preset
    /// (a double-click on its edge), or stays.
    pub fn fit_page(&mut self, tab: u64, else_preset: bool) {
        let now = self.pages.iter().find(|p| p.id == tab).map_or(0.5, |p| p.rect.w / (self.w - 2.0 * self.look.pad).max(1.0));
        self.measure(
            tab,
            false,
            Rc::new(move |st, fitted| {
                if !fitted && else_preset {
                    let presets = [1.0 / 3.0, 0.5, 2.0 / 3.0, 1.0f32];
                    let best = (0..4).min_by(|a, b| (presets[*a] - now).abs().total_cmp(&(presets[*b] - now).abs())).unwrap_or(1);
                    st.core.page_width(tab, best as u32);
                }
            }),
        );
    }

    fn measure(&mut self, tab: u64, last: bool, done: ActOn<bool>) {
        let wide = self.pages.iter().find(|p| p.id == tab).is_some_and(|p| p.rect.w >= self.w - 2.0 * self.look.pad - 2.0);
        let scale = self.scale as f64;
        self.script(tab, include_str!("fit.js"), move |st, v| match read_fit(&v, last || wide, scale) {
            Fit::No => done(st, false),
            Fit::Wider => {
                // The whole strip, then measured again there.
                st.core.page_width(tab, 20000);
                st.after(0.8, move |st| st.measure(tab, true, done.clone()));
            }
            Fit::Fill => {
                st.core.page_fit(tab, 100_000.0);
                done(st, true);
            }
            Fit::Points(p) => {
                st.core.page_fit(tab, p);
                done(st, true);
            }
        });
    }

    /// Where a page's window is on the screen, for a host that anchors something to it.
    pub fn page_rect(&self, tab: u64) -> Option<R> { self.pages.iter().find(|p| p.id == tab).and_then(|p| self.page_frame(p)) }
}

fn read_fit(v: &Value, last: bool, backing: f64) -> Fit {
    let n = |k: &str| v[k].as_f64().unwrap_or(0.0);
    let (w, held, vw, dpr) = (n("w"), n("held"), n("vw"), n("dpr"));
    if !v.is_object() || w <= 0.0 {
        return Fit::No;
    }
    let fill = v["fill"].as_bool().unwrap_or(false);
    if !last && (fill || w >= vw * 0.85 || held > 0.0) {
        return Fit::Wider;
    }
    if fill {
        return Fit::Fill;
    }
    let zoom = if dpr > 0.0 && backing > 0.0 { dpr / backing } else { 1.0 };
    Fit::Points((w.max(held) * zoom).ceil() as f32)
}

/// Whether an address is a web page's (what boosts, agents and measuring work on).
pub fn is_web(url: &str) -> bool { url.starts_with("http://") || url.starts_with("https://") }

#[allow(unused)]

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_page_that_fills_its_width_is_measured_again_wider() {
        let v = json!({"w": 900.0, "held": 0.0, "fill": true, "vw": 900.0, "dpr": 1.0});
        assert!(matches!(read_fit(&v, false, 1.0), Fit::Wider));
        assert!(matches!(read_fit(&v, true, 1.0), Fit::Fill));
        let v = json!({"w": 700.0, "held": 0.0, "fill": false, "vw": 1400.0, "dpr": 1.5});
        assert!(matches!(read_fit(&v, false, 1.0), Fit::Points(p) if p == 1050.0));
        assert!(matches!(read_fit(&Value::Null, true, 1.0), Fit::No));
    }
}
