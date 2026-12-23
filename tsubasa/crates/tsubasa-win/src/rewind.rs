//! Rewind (tsubasa_rewind.mm; Ctrl+Alt+Y, or Ctrl+Alt and a scroll): the strip as it was. The pages
//! stand side by side as they did, with the pictures Memory took of them; scrolling flies back and
//! forth through the day, over a dial of every time the strip changed. Typing searches everything
//! read, by what it said, and a result goes to its moment. A page clicked opens again. Without
//! Memory on, it says what that is and offers to turn it on.

use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::time::Instant;

use serde_json::{Value, json};
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;
use windows::Win32::UI::Input::KeyboardAndMouse::*;

use crate::core::*;
use crate::gfx::{Align, C, Font, R};
use crate::cards::host_of;
use crate::memory::AMBER;
use crate::sys;
use crate::ui;
use crate::win::{Focus, Hit, Out, State};

const DIAL: f32 = 74.0;
const FIELD: &str = "rewind/q";
/// Under a card's picture: its title.
const UNDER: f32 = 34.0;

#[derive(Default)]
pub struct Rewind {
    opened: Option<Instant>,
    /// It's going: drawn a little longer, but nothing in it can be used.
    closing: Option<Instant>,
    /// Memory is off: what it is, and an offer to turn it on.
    intro: bool,
    loaded: bool,
    times: Vec<f64>,
    /// Where each is on the dial, whether it begins an hour (1) or a day (2), and its label.
    places: Vec<f32>,
    kinds: Vec<u8>,
    labels: Vec<String>,
    /// Where the needle is, and where it's going.
    at: f32,
    to: f32,
    scrolled: Option<Instant>,
    /// The moment on the stage.
    shown: Option<usize>,
    asking: bool,
    asked_at: Option<Instant>,
    pages: Vec<Value>,
    time: String,
    space: String,
    /// The pages before, on their way out: which way (-1 further back), since when, and whether
    /// one follows another quickly.
    old: Vec<Value>,
    way: i32,
    flying: bool,
    staged: Option<Instant>,
    /// The address a search came for.
    look: String,
    pictures: HashMap<i64, (ID2D1Bitmap1, Instant)>,
    asked: HashSet<i64>,
    hits: Option<Vec<Value>>,
    picked: usize,
    /// The pick moved: it's brought into view as it's drawn.
    reveal: bool,
    query: u64,
    from_results: bool,
}

/// What drawing found it needs, asked for once it's done.
enum Want {
    Show(usize),
    Picture(i64),
}

fn text(v: &Value) -> &str { v.as_str().unwrap_or("") }

/// The dial: a tick for every time the strip changed. Long breaks are wider, but not as wide as
/// they were.
fn dial(times: &[f64], now: f64) -> (Vec<f32>, Vec<u8>, Vec<String>) {
    let (mut places, mut kinds, mut labels) = (vec![], vec![], vec![]);
    let mut x = 0.0f32;
    let mut was: Option<(windows::Win32::Foundation::SYSTEMTIME, f64)> = None;
    for at in times {
        let t = sys::local(*at);
        let mut kind = 0;
        let mut label = String::new();
        if let Some((_, before)) = &was {
            let minutes = ((at - before) / 60.0).max(0.0) as f32;
            x += 8.0 + (9.0 * (1.0 + minutes / 6.0).log2()).min(84.0);
        }
        if was.as_ref().is_none_or(|(w, _)| !sys::same_day(w, &t)) {
            kind = 2;
            label = if sys::same_day(&t, &sys::local(now)) {
                "Today".into()
            } else if sys::same_day(&t, &sys::local(now - 86400.0)) {
                "Yesterday".into()
            } else {
                sys::date_words(&t, "d MMM yyyy")
            };
            x += if was.is_some() { 26.0 } else { 0.0 };
        } else if was.as_ref().is_some_and(|(w, _)| w.wHour != t.wHour) {
            kind = 1;
            label = sys::time_words(&t);
        }
        places.push(x);
        kinds.push(kind);
        labels.push(label);
        was = Some((t, *at));
    }
    (places, kinds, labels)
}

/// The tick nearest a place on the dial.
fn nearest(places: &[f32], x: f32) -> usize {
    let i = places.partition_point(|p| *p < x);
    match i {
        0 => 0,
        i if i >= places.len() => places.len().saturating_sub(1),
        i => if x - places[i - 1] < places[i] - x { i - 1 } else { i },
    }
}

/// Where the words of a search are in what a page said: start and length, in UTF-16 units.
fn said_words(said: &str, query: &str) -> Vec<(u32, u32)> {
    let low = |c: char| c.to_lowercase().next().unwrap_or(c);
    let chars: Vec<char> = said.chars().map(low).collect();
    let mut at = Vec::with_capacity(chars.len() + 1);
    let mut n = 0;
    for c in said.chars() {
        at.push(n);
        n += c.len_utf16() as u32;
    }
    at.push(n);
    let mut out = vec![];
    for word in query.split(|c: char| !c.is_alphanumeric()) {
        let word: Vec<char> = word.chars().map(low).collect();
        if word.len() < 2 {
            continue;
        }
        let mut i = 0;
        while i + word.len() <= chars.len() {
            if chars[i..i + word.len()] == word[..] {
                out.push((at[i], at[i + word.len()] - at[i]));
                i += word.len();
            } else {
                i += 1;
            }
        }
    }
    out
}

/// The cards of one moment, on a stage: the page in front in the middle.
fn places_on(stage: R, pages: &[Value], win_w: f32, win_h: f32) -> Vec<R> {
    let k = (stage.h - UNDER) / (win_h - 60.0).max(200.0);
    let gap = 16.0;
    let (mut xs, mut x, mut front) = (vec![], 0.0f32, 0.0f32);
    for p in pages {
        let w = (p["w"].as_f64().unwrap_or(0.0) as f32 * win_w * k).max(120.0).round();
        if p["focus"] == true {
            front = x + w / 2.0;
        }
        xs.push((x, w));
        x += w + gap;
    }
    let total = x - gap;
    let left = if total <= stage.w - 40.0 { (stage.w - total) / 2.0 } else { (stage.w / 2.0 - front).max(stage.w - 20.0 - total).min(20.0) };
    xs.into_iter().map(|(x, w)| R::new((stage.x + left + x).round(), stage.y, w, stage.h)).collect()
}

/// A colour for a site without an icon, by its name.
fn tint(host: &str) -> Rgb {
    let h = (ui::key(host) % 360) as f32 / 60.0;
    let f = |n: f32| {
        let k = (n + h) % 6.0;
        0.7 - 0.35 * k.min(4.0 - k).clamp(0.0, 1.0)
    };
    Rgb { r: f(5.0), g: f(3.0), b: f(1.0) }
}

impl State {
    /// It's up, and takes what's done.
    pub fn rewind_shown(&self) -> bool { self.rewind.as_ref().is_some_and(|r| r.closing.is_none()) }

    pub fn toggle_rewind(&mut self) {
        if self.rewind_shown() {
            return self.close_rewind();
        }
        if !self.memory_there() || self.fullscreen.is_some() {
            return self.beep();
        }
        self.close_pop();
        self.core.panel_close();
        self.overview = false;
        self.switcher = None;
        if self.sheet.is_some() {
            self.close_settings();
        }
        self.ui.set_text(FIELD, "");
        self.rewind = Some(Box::new(Rewind { opened: Some(Instant::now()), intro: !self.memory_on(), ..Rewind::default() }));
        self.rewind_load();
        // The keys come here, not to the page behind.
        unsafe {
            let _ = SetFocus(Some(self.hwnd));
        }
    }

    pub fn close_rewind(&mut self) {
        self.ui_blur();
        if let Some(r) = self.rewind.as_mut().filter(|r| r.closing.is_none()) {
            r.closing = Some(Instant::now());
            r.query += 1;
            self.focus = Focus::Page;
            if let Some(id) = self.focused_id() {
                self.out.push_back(Out::Activate(id, false));
            }
        }
    }

    fn rewind_load(&mut self) {
        if self.rewind.as_ref().is_none_or(|r| r.intro) {
            return;
        }
        self.memory_ask("timeline", Value::Null, |st, times| {
            let Some(r) = st.rewind.as_mut() else { return };
            r.loaded = true;
            r.times = times.as_array().map(|a| a.iter().filter_map(Value::as_f64).collect()).unwrap_or_default();
            (r.places, r.kinds, r.labels) = dial(&r.times, sys::now());
            r.at = r.places.last().copied().unwrap_or(0.0);
            r.to = r.at;
            if r.times.is_empty() {
                r.time = "Just now".into();
            }
        });
    }

    fn rewind_show(&mut self, i: usize) {
        let Some(r) = self.rewind.as_mut() else { return };
        let Some(at) = r.times.get(i).copied() else { return };
        r.asking = true;
        r.asked_at = Some(Instant::now());
        let way = r.shown.map_or(0, |s| if i < s { -1 } else { 1 });
        self.memory_ask("at", json!({"at": at}), move |st, was| {
            let Some(r) = st.rewind.as_mut() else { return };
            r.asking = false;
            r.shown = Some(i);
            if r.hits.is_some() || !was.is_object() {
                return;
            }
            // One after another, quickly: each takes the last one's place at once, with a small step.
            r.flying = r.staged.is_some_and(|t| t.elapsed().as_secs_f32() < 0.3);
            r.old = if way == 0 || r.flying || sys::calm() { vec![] } else { std::mem::take(&mut r.pages) };
            r.way = if sys::calm() { 0 } else { way };
            r.staged = Some(Instant::now());
            r.pages = was["pages"].as_array().cloned().unwrap_or_default();
            let at = was["at"].as_f64().unwrap_or(0.0);
            let when = sys::when(at);
            let mut c = when.chars();
            r.time = c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default();
            // A day further back says its time as well.
            if sys::now() - at >= 6.0 * 86400.0 {
                r.time = format!("{}, {}", r.time, sys::time_words(&sys::local(at)));
            }
            r.space = text(&was["space"]).into();
        });
    }

    // --- Moving through time ---

    pub fn rewind_move(&mut self, dx: f32) {
        let Some(r) = self.rewind.as_mut().filter(|r| r.hits.is_none()) else { return };
        let Some(last) = r.places.last() else { return };
        r.at = (r.at + dx).clamp(-30.0, last + 30.0);
        r.to = r.at;
        r.scrolled = Some(Instant::now());
        r.look.clear();
    }

    /// A wheel's notches: up, or to the left, goes back.
    pub fn rewind_wheel(&mut self, dy: f32, dx: f32) {
        let d = if dx.abs() >= dy.abs() { dx } else { -dy };
        self.rewind_move(d * 42.0);
    }

    fn rewind_go(&mut self, i: usize) {
        let Some(r) = self.rewind.as_mut() else { return };
        let Some(p) = r.places.get(i) else { return };
        (r.to, r.scrolled) = (*p, None);
        if sys::calm() {
            r.at = r.to;
        }
    }

    /// The dial was let go, or clicked `dx` from its needle.
    pub fn rewind_dial(&mut self, dx: f32) {
        if let Some(i) = self.rewind.as_ref().filter(|r| !r.places.is_empty()).map(|r| nearest(&r.places, r.at + dx)) {
            self.rewind_go(i);
        }
    }

    // --- Opening ---

    /// The page if it's still in a space, else its address in a new one.
    fn rewind_open(&mut self, url: &str) {
        if url.is_empty() {
            return;
        }
        match self.core.pages(true).into_iter().find(|p| p.url == url && !p.has(PAGE_CLOSING)) {
            Some(p) => {
                self.core.switch_space(p.space);
                self.core.focus(p.id);
            }
            None => self.core.open_text(url),
        }
        self.close_rewind();
    }

    fn rewind_open_all(&mut self) {
        let open: HashSet<String> = self.core.pages(true).into_iter().filter(|p| !p.has(PAGE_CLOSING)).map(|p| p.url).collect();
        let urls: Vec<String> = self.rewind.as_ref().map(|r| r.pages.iter().map(|p| text(&p["url"]).to_string()).collect()).unwrap_or_default();
        for u in urls.iter().filter(|u| !u.is_empty() && !open.contains(*u)) {
            self.core.open_text(u);
        }
        self.close_rewind();
    }

    // --- Searching ---

    fn rewind_typed(&mut self, words: String) {
        let q = words.trim().to_string();
        let Some(r) = self.rewind.as_mut() else { return };
        r.query += 1;
        let mine = r.query;
        if q.is_empty() {
            return self.rewind_leave_results();
        }
        self.after(0.11, move |st| {
            if st.rewind.as_ref().is_none_or(|r| r.query != mine) {
                return;
            }
            st.memory_ask("search", json!({"q": q, "at": sys::now(), "limit": 24}), move |st, hits| {
                let Some(r) = st.rewind.as_mut().filter(|r| r.query == mine) else { return };
                r.hits = Some(hits.as_array().cloned().unwrap_or_default());
                (r.picked, r.reveal) = (0, true);
            });
        });
    }

    fn rewind_leave_results(&mut self) {
        let Some(r) = self.rewind.as_mut() else { return };
        if r.hits.take().is_some() {
            // (Its moment is staged again.)
            r.shown = None;
            r.staged = None;
        }
    }

    /// To the moment a page was read.
    fn rewind_to_hit(&mut self, i: usize) {
        let Some(r) = self.rewind.as_mut() else { return };
        let Some(hit) = r.hits.as_ref().and_then(|h| h.get(i)).cloned() else { return };
        if r.times.is_empty() {
            return self.rewind_open(text(&hit["url"]));
        }
        let at = hit["at"].as_f64().unwrap_or(0.0);
        let moment = r.times.partition_point(|t| *t <= at + 2.0).saturating_sub(1);
        r.look = text(&hit["url"]).into();
        r.from_results = true;
        r.at = r.places[moment];
        (r.to, r.scrolled) = (r.at, None);
        self.rewind_leave_results();
        self.ui_blur();
    }

    /// A key while it's up: all of them are its.
    pub fn rewind_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool, alt: bool) -> bool {
        let typing = self.ui.field == Some(ui::key(FIELD));
        let Some(r) = self.rewind.as_ref() else { return false };
        let (results, count) = (r.hits.is_some(), r.hits.as_ref().map_or(0, Vec::len));
        match v {
            // A step back at a time.
            VK_ESCAPE => {
                if results {
                    self.ui_blur();
                    self.ui.set_text(FIELD, "");
                    if let Some(r) = self.rewind.as_mut() {
                        r.query += 1;
                    }
                    self.rewind_leave_results();
                } else if r.from_results && !self.ui.text(FIELD).is_empty() {
                    if let Some(r) = self.rewind.as_mut() {
                        r.from_results = false;
                    }
                    self.ui_focus(ui::key(FIELD));
                    self.rewind_typed(self.ui.text(FIELD));
                } else {
                    self.close_rewind();
                }
            }
            VK_RETURN => {
                if count > 0 {
                    let i = r.picked;
                    let url = text(&r.hits.as_ref().unwrap()[i]["url"]).to_string();
                    if ctrl { self.rewind_open(&url) } else { self.rewind_to_hit(i) }
                } else if !results && !r.intro {
                    let front = r.pages.iter().find(|p| if r.look.is_empty() { p["focus"] == true } else { p["url"] == r.look.as_str() }).map(|p| text(&p["url"]).to_string());
                    self.rewind_open(&front.unwrap_or_default());
                }
            }
            VK_LEFT | VK_RIGHT if typing && (ctrl || shift) => {
                self.ui_key(v, ctrl, shift);
            }
            VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN => {
                let step: isize = if v == VK_LEFT || v == VK_UP { -1 } else { 1 };
                if count > 0 {
                    if let Some(r) = self.rewind.as_mut() {
                        r.picked = r.picked.saturating_add_signed(step).min(count - 1);
                        r.reveal = true;
                    }
                } else if !results && !r.times.is_empty() {
                    let last = r.times.len() as isize - 1;
                    let from = nearest(&r.places, r.to);
                    let mut to = from as isize + step;
                    // Alt: a day at a time.
                    if alt {
                        let day = sys::local(r.times[from]);
                        while to > 0 && to < last && sys::same_day(&day, &sys::local(r.times[to as usize])) {
                            to += step;
                        }
                    }
                    if let Some(r) = self.rewind.as_mut() {
                        r.look.clear();
                    }
                    self.rewind_go(to.clamp(0, last) as usize);
                }
            }
            VK_Y if ctrl && alt => self.close_rewind(),
            VK_F if ctrl => {
                if !self.rewind.as_ref().is_some_and(|r| r.intro) {
                    self.ui_focus(ui::key(FIELD));
                }
            }
            // Alt+F4 closes the window.
            VK_F4 if alt => return false,
            _ if typing && !alt => {
                self.ui_key(v, ctrl, shift);
            }
            _ => {}
        }
        true
    }

    /// Typing starts a search.
    pub fn rewind_type(&mut self, s: &str) {
        if self.rewind.as_ref().is_some_and(|r| r.intro) {
            return;
        }
        self.ui_focus(ui::key(FIELD));
        if let Some(f) = self.ui.fields.get_mut(&ui::key(FIELD)) {
            f.end(false);
        }
        self.ui_char(s);
        // (Its field may not have been drawn yet: then nothing hears the letter.)
        self.rewind_typed(self.ui.text(FIELD));
    }

    /// For the tests.
    pub fn rewind_test(&self) -> String {
        match &self.rewind {
            Some(r) if r.intro => "intro".into(),
            Some(r) => format!(
                "moment {} of {}, \"{}\", {} cards, {} pictures, {} results",
                r.shown.map_or(-1, |s| s as i64),
                r.times.len(),
                r.time,
                r.pages.len(),
                r.pictures.len(),
                r.hits.as_ref().map_or(-1, |h| h.len() as i64)
            ),
            None => "closed".into(),
        }
    }
}

// --- Drawing ---

pub fn draw(st: &mut State) {
    let Some(mut r) = st.rewind.take() else { return };
    // Calmer without its movement: a short fade.
    let fade_in = r.opened.map_or(1.0, |t| t.elapsed().as_secs_f32() / if sys::calm() { 0.1 } else { 0.26 }).min(1.0);
    let fade_out = r.closing.map_or(0.0, |t| t.elapsed().as_secs_f32() / 0.18);
    if fade_out >= 1.0 {
        return;
    }
    let alpha = (1.0 - (1.0 - fade_in).powi(2)) * (1.0 - fade_out);
    st.drew_moving |= alpha < 1.0;
    let full = R::new(0.0, 0.0, st.w, st.h);
    let first = st.hits.len();
    if alpha < 1.0 {
        st.g.push_fade(full, alpha);
    }
    // Dark above, a little dusk at the dial.
    st.g.round_vgrad(full, 0.0, &[(0.0, C(0.05, 0.05, 0.09, 1.0)), (0.5, C(0.09, 0.07, 0.12, 1.0)), (1.0, C(0.17, 0.11, 0.10, 1.0))]);
    st.hits.push((full, Hit::RewindBack));
    let mut wants = vec![];
    if r.intro { intro(st) } else { view(st, &mut r, &mut wants) }
    if alpha < 1.0 {
        st.g.pop_layer();
    }
    if r.closing.is_some() {
        st.hits.truncate(first);
        wants.clear();
    }
    st.rewind = Some(r);
    for w in wants {
        match w {
            Want::Show(i) => st.rewind_show(i),
            Want::Picture(visit) => {
                if st.rewind.as_mut().is_some_and(|r| r.asked.insert(visit)) {
                    st.memory_picture(visit, move |st, p| {
                        let Some(b) = p.and_then(|(px, w, h)| st.g.bitmap(&px, w, h)) else { return };
                        let Some(r) = st.rewind.as_mut() else { return };
                        // Only so many are kept: those on the stage, and the latest.
                        if r.pictures.len() > 60 {
                            let on: HashSet<i64> = r.pages.iter().filter_map(|p| p["visit"].as_i64()).chain(r.hits.iter().flatten().filter_map(|h| h["id"].as_i64())).collect();
                            r.pictures.retain(|v, _| on.contains(v));
                            r.asked.retain(|v| on.contains(v));
                        }
                        r.pictures.insert(visit, (b, Instant::now()));
                    });
                }
            }
        }
    }
}

/// A round button, as wide as its word: the one to press filled.
fn pill(st: &mut State, r: R, name: &str, word: &str, strong: bool, act: ui::Act) {
    let h = ui::act_rc(st, r, name, act);
    let on = ui::hover(st, h);
    let (fill, ink) = if strong { (if on { C(1.0, 0.835, 0.51, 1.0) } else { AMBER }, C(0.08, 0.08, 0.08, 1.0)) } else { (C::white(if on { 0.18 } else { 0.10 }), C::white(0.85)) };
    st.g.round(r, r.h / 2.0, fill);
    st.g.text(word, r, Font::Semi, 13.0, ink, Align::Center);
}
fn pill_w(st: &State, word: &str) -> f32 { (st.g.text_w(word, Font::Semi, 13.0) + 34.0).round() }

/// Without Memory.
fn intro(st: &mut State) {
    let w = 460.0f32.min(st.w - 60.0);
    let what = "With Memory on, Tsubasa keeps the text and a picture of the pages you read. You can go back to any moment, find a page by what it said, see what changed since you were last on it, and know where you left off in a feed.";
    let kept = "It stays on this PC, encrypted with a key only your Windows account can use. Private windows, sign-in and payment pages and banks Tsubasa recognises are left out, and Settings \u{203A} Memory forgets a site, a day or everything.";
    let (h1, h2) = (centred_h(st, what, w, 14.0), centred_h(st, kept, w, 12.5));
    let all = 72.0 + 36.0 + 10.0 + h1 + 14.0 + h2 + 24.0 + 34.0;
    let (x, mut y) = (((st.w - w) / 2.0).round(), ((st.h - all) / 2.0).round());
    st.g.icon('\u{E81C}', R::new(x, y, w, 56.0), 42.0, AMBER);
    y += 72.0;
    st.g.text("Rewind needs Memory", R::new(x, y, w, 36.0), Font::Bold, 26.0, C::white(0.96), Align::Center);
    y += 46.0;
    centred(st, what, R::new(x, y, w, h1), 14.0, C::white(0.75));
    y += h1 + 14.0;
    centred(st, kept, R::new(x, y, w, h2), 12.5, C::white(0.5));
    y += h2 + 24.0;
    let (no, on) = (pill_w(st, "Not Now"), pill_w(st, "Turn On Memory"));
    let left = ((st.w - no - on - 10.0) / 2.0).round();
    pill(st, R::new(left, y, no, 34.0), "rewind/no", "Not Now", false, Rc::new(|st| st.close_rewind()));
    pill(st, R::new(left + no + 10.0, y, on, 34.0), "rewind/on", "Turn On Memory", true, Rc::new(|st| {
        if !st.set_memory(true) {
            st.beep();
            return st.toast("What\u{2019}s remembered here can\u{2019}t be opened by this Windows account");
        }
        if let Some(r) = st.rewind.as_mut() {
            r.intro = false;
        }
        st.rewind_load();
    }));
}

/// A paragraph's lines, each in the middle.
fn lines_of(st: &State, words: &str, w: f32, size: f32) -> Vec<String> {
    let mut out = vec![String::new()];
    for word in words.split(' ') {
        let line = out.last_mut().unwrap();
        let longer = if line.is_empty() { word.to_string() } else { format!("{line} {word}") };
        if line.is_empty() || st.g.text_w(&longer, Font::Ui, size) <= w { *line = longer } else { out.push(word.into()) }
    }
    out
}
fn centred_h(st: &State, words: &str, w: f32, size: f32) -> f32 { lines_of(st, words, w, size).len() as f32 * (size * 1.42).round() }
fn centred(st: &State, words: &str, r: R, size: f32, c: C) {
    let h = (size * 1.42).round();
    for (i, l) in lines_of(st, words, r.w, size).iter().enumerate() {
        st.g.text(l, R::new(r.x - 4.0, r.y + i as f32 * h, r.w + 8.0, h), Font::Ui, size, c, Align::Center);
    }
}

fn view(st: &mut State, r: &mut Rewind, wants: &mut Vec<Want>) {
    let (w, h) = (st.w, st.h);
    // The needle, on its way.
    if let Some(t) = r.scrolled {
        if t.elapsed().as_secs_f32() < 0.12 {
            st.drew_moving = true;
        } else {
            // Let go: to the nearest moment.
            r.scrolled = None;
            if !r.places.is_empty() {
                r.to = r.places[nearest(&r.places, r.at)];
            }
        }
    }
    if r.scrolled.is_none() && r.at != r.to {
        let left = r.to - r.at;
        r.at = if left.abs() < 0.4 { r.to } else { r.at + left * (1.0 - (-13.0 * st.dt).exp()) };
        st.drew_moving = true;
    }
    if r.hits.is_none() && !r.places.is_empty() && !r.asking {
        let i = nearest(&r.places, r.at);
        if r.shown != Some(i) {
            // Flying past: not every one of them.
            if r.shown.is_none() || r.asked_at.is_none_or(|t| t.elapsed().as_secs_f32() >= 0.05) { wants.push(Want::Show(i)) } else { st.drew_moving = true }
        }
    }

    let stage = R::new(0.0, 142.0, w, (h - 142.0 - DIAL - 40.0).max(80.0));
    let results = r.hits.as_ref().map(Vec::len);
    let (time, sub) = match results {
        Some(0) => (String::new(), ""),
        Some(n) => (format!("{n} page{}", if n == 1 { "" } else { "s" }), "Enter goes to when you read it  \u{B7}  Ctrl+Enter opens it"),
        None => (r.time.clone(), r.space.as_str()),
    };
    st.g.text(&time, R::new(0.0, 72.0, w, 38.0), Font::Bold, 30.0, C::white(0.96), Align::Center);
    st.g.text(sub, R::new(0.0, 110.0, w, 18.0), Font::Medium, 13.0, C::white(0.5), Align::Center);
    let empty = R::new(0.0, stage.cy() - 12.0, w, 24.0);
    if results == Some(0) {
        st.g.text("Nothing you\u{2019}ve read says that.", empty, Font::Medium, 15.0, C::white(0.55), Align::Center);
    } else if results.is_none() && r.loaded && r.times.is_empty() {
        st.g.text("Nothing to go back to yet. Read a few pages, and they\u{2019}ll be here.", empty, Font::Medium, 15.0, C::white(0.55), Align::Center);
    }
    if results.is_some() {
        found(st, r, R::new(0.0, stage.y, w, h - stage.y - 34.0), wants);
    } else {
        moments(st, r, stage, wants);
        draw_dial(st, r, R::new(0.0, h - DIAL - 26.0, w, DIAL));
    }
    st.g.text("Scroll through time  \u{B7}  type to search  \u{B7}  click a page to open it  \u{B7}  Esc", R::new(0.0, h - 26.0, w, 16.0), Font::Ui, 11.5, C::white(0.36), Align::Center);

    // The field, Now, and all of the moment's pages.
    let fw = 460.0f32.min(w - 260.0);
    let f = R::new(((w - fw) / 2.0).round(), 18.0, fw, 40.0);
    st.g.round(f, 20.0, C::white(0.08));
    st.g.stroke_round(f.inset(0.5, 0.5), 19.5, C::white(if st.ui.field == Some(ui::key(FIELD)) { 0.28 } else { 0.12 }), 1.0);
    st.g.icon('\u{E721}', R::new(f.x + 14.0, f.y, 18.0, f.h), 13.0, C::white(0.6));
    ui::bare_edit(st, R::new(f.x + 40.0, f.y + 5.0, fw - 56.0, 30.0), FIELD, None, "Search everything you\u{2019}ve read", 14.0, Some(Rc::new(|st, t| st.rewind_typed(t))), None);
    let nw = pill_w(st, "Now");
    pill(st, R::new(18.0, 21.0, nw, 34.0), "rewind/now", "Now", false, Rc::new(|st| st.close_rewind()));
    if results.is_none() && r.pages.iter().any(|p| !text(&p["url"]).is_empty()) {
        let ow = pill_w(st, "Open These Pages");
        pill(st, R::new(w - 18.0 - ow, 21.0, ow, 34.0), "rewind/all", "Open These Pages", false, Rc::new(|st| st.rewind_open_all()));
    }
}

/// The moment on the stage, and the one before it on its way out.
fn moments(st: &mut State, r: &mut Rewind, stage: R, wants: &mut Vec<Want>) {
    let since = r.staged.map_or(9.0, |t| t.elapsed().as_secs_f32());
    let time = if r.flying { 0.14 } else { 0.32 };
    let p = (since / time).min(1.0);
    let ease = |p: f32| 1.0 - (1.0 - p).powi(4);
    // Going back, the pages there pass by and the older ones come up from behind them.
    let out = (since / (time * 0.8)).min(1.0);
    if !r.old.is_empty() && out < 1.0 {
        let e = ease(out);
        let to = if r.way < 0 { 1.06 } else { 0.94 };
        st.g.push_fade(R::new(0.0, 0.0, st.w, st.h), 1.0 - e);
        st.g.zoom(1.0 + (to - 1.0) * e, stage.cx(), stage.cy());
        let old = std::mem::take(&mut r.old);
        cards(st, r, stage, &old, false, wants);
        r.old = old;
        st.g.zoom(1.0, 0.0, 0.0);
        st.g.pop_layer();
    } else {
        r.old.clear();
    }
    let pages = std::mem::take(&mut r.pages);
    if r.way != 0 && p < 1.0 {
        st.drew_moving = true;
        let e = ease(p);
        let from = match (r.flying, r.way < 0) {
            (true, true) => 0.985,
            (true, false) => 1.015,
            (false, true) => 0.93,
            (false, false) => 1.05,
        };
        let least = if r.flying { 0.75 } else { 0.0 };
        st.g.push_fade(R::new(0.0, 0.0, st.w, st.h), least + (1.0 - least) * e);
        st.g.zoom(from + (1.0 - from) * e, stage.cx(), stage.cy());
        cards(st, r, stage, &pages, true, wants);
        st.g.zoom(1.0, 0.0, 0.0);
        st.g.pop_layer();
    } else {
        cards(st, r, stage, &pages, true, wants);
    }
    r.pages = pages;
}

fn cards(st: &mut State, r: &Rewind, stage: R, pages: &[Value], live: bool, wants: &mut Vec<Want>) {
    for (i, (p, f)) in pages.iter().zip(places_on(stage, pages, st.w, st.h)).enumerate() {
        if f.right() < -40.0 || f.x > st.w + 40.0 {
            continue;
        }
        if p["hidden"] == true {
            let paper = R::new(f.x, f.y, f.w, f.h - UNDER);
            sheet_of(st, paper, false);
            st.g.icon('\u{ED1A}', R::new(f.x, paper.cy() - 30.0, f.w, 28.0), 20.0, C::white(0.3));
            st.g.text("Not remembered", R::new(f.x, paper.cy() + 4.0, f.w, 16.0), Font::Medium, 12.0, C::white(0.35), Align::Center);
            continue;
        }
        let url = text(&p["url"]).to_string();
        let glow = !r.look.is_empty() && r.look == url;
        let visit = p["visit"].as_i64().unwrap_or(0);
        let open: Option<ui::Act> = live.then(|| {
            let url = url.clone();
            Rc::new(move |st: &mut State| st.rewind_open(&url)) as ui::Act
        });
        card(st, r, f, &format!("rewind/card/{i}"), &url, text(&p["title"]), visit, glow, open, wants);
    }
}

/// A page's sheet with its shadow; the one a search came for glows.
fn sheet_of(st: &State, r: R, glow: bool) {
    for i in 1..=8 {
        let f = i as f32 * 3.0;
        let c = if glow { AMBER.a(0.035) } else { C::black(0.045) };
        st.g.round(R::new(r.x - f, r.y - f + if glow { 0.0 } else { 8.0 }, r.w + 2.0 * f, r.h + 2.0 * f), 12.0 + f, c);
    }
    st.g.round(r, 12.0, C(0.15, 0.14, 0.17, 1.0));
}

/// A page as it was: its picture from the top, its icon and title under it.
#[allow(clippy::too_many_arguments)]
fn card(st: &mut State, r: &Rewind, f: R, name: &str, url: &str, title: &str, visit: i64, glow: bool, act: Option<ui::Act>, wants: &mut Vec<Want>) {
    let host = host_of(url);
    let paper = R::new(f.x, f.y, f.w, f.h - UNDER);
    let hit = act.map(|a| {
        let h = ui::act_rc(st, f, name, a);
        ui::tip(st, h, format!("Open {host}"));
        h
    });
    sheet_of(st, paper, glow);
    if let Some((b, since)) = r.pictures.get(&visit) {
        let a = (since.elapsed().as_secs_f32() / 0.18).min(1.0);
        st.drew_moving |= a < 1.0;
        let s = unsafe { b.GetPixelSize() };
        let (iw, ih) = (s.width as f32, s.height as f32);
        // The page's top, as wide as the card (or as tall, if it's a wide one).
        let k = (paper.w / iw.max(1.0)).max(paper.h * 0.98 / ih.max(1.0));
        st.g.push_round_clip(paper, 12.0);
        st.g.draw_fine(b, R::new(paper.x + (paper.w - iw * k) / 2.0, paper.y, iw * k, ih * k), a);
        st.g.pop_layer();
    } else if visit != 0 && !r.asked.contains(&visit) {
        wants.push(Want::Picture(visit));
    }
    let on = hit.is_some_and(|h| ui::hover(st, h));
    if glow {
        st.g.stroke_round(paper.inset(1.0, 1.0), 11.0, AMBER, 2.0);
    } else {
        st.g.stroke_round(paper.inset(0.5, 0.5), 11.5, C::white(if on { 0.45 } else { 0.18 }), 1.0);
    }
    let y = paper.bottom() + 10.0;
    let icon = st.site_icon(url);
    let letter = host.chars().next().map(|c| c.to_uppercase().to_string()).unwrap_or_default();
    crate::draw::fav_tile(st, R::new(f.x + 2.0, y, 16.0, 16.0), &letter, tint(&host), icon.as_ref(), 1.0);
    st.g.text(if title.is_empty() { &host } else { title }, R::new(f.x + 24.0, y, (f.w - 26.0).max(0.0), 16.0), Font::Medium, 12.0, C::white(if on { 1.0 } else { 0.8 }), Align::Left);
}

/// What a search found.
fn found(st: &mut State, r: &mut Rewind, area: R, wants: &mut Vec<Want>) {
    let hits = r.hits.clone().unwrap_or_default();
    let n = hits.len();
    if n == 0 {
        return;
    }
    let gap = 20.0;
    let across = (((area.w - 80.0 + gap) / (270.0 + gap)) as usize).clamp(1, n.min(4));
    let w = 330.0f32.min(((area.w - 80.0 - gap * (across as f32 - 1.0)) / across as f32).floor());
    let ph = (w * 0.6).round();
    let h = ph + UNDER + 70.0;
    let left = ((area.w - (w * across as f32 + gap * (across as f32 - 1.0))) / 2.0).round();
    let query = st.ui.text(FIELD);
    let top = |i: usize| 6.0 + (i / across) as f32 * (h + gap);
    if std::mem::take(&mut r.reveal) {
        let y = st.ui.scroll.entry(ui::key("rewind/results")).or_insert(0.0);
        *y = if r.picked < across { 0.0 } else { y.min(top(r.picked) - 10.0).max(top(r.picked) + h + 10.0 - area.h).max(0.0) };
    }
    let r = &*r;
    ui::scroll(st, area, "rewind/results", |st, y0| {
        for (i, hit) in hits.iter().enumerate() {
            let f = R::new(left + (i % across) as f32 * (w + gap), y0 + top(i), w, ph + UNDER);
            if f.y > area.bottom() || f.y + h < area.y {
                continue;
            }
            let url = text(&hit["url"]).to_string();
            let act: ui::Act = {
                let url = url.clone();
                Rc::new(move |st| if unsafe { GetKeyState(VK_CONTROL.0 as i32) } < 0 { st.rewind_open(&url) } else { st.rewind_to_hit(i) })
            };
            card(st, r, f, &format!("rewind/hit/{i}"), &url, text(&hit["title"]), hit["id"].as_i64().unwrap_or(0), i == r.picked, Some(act), wants);
            // When, and what it said, the words looked for brighter.
            let when = sys::when(hit["at"].as_f64().unwrap_or(0.0));
            let snippet = text(&hit["snippet"]);
            let from = when.encode_utf16().count() as u32;
            let mut parts = vec![(0, from, AMBER)];
            parts.extend(said_words(snippet, &query).into_iter().map(|(a, n)| (from + 2 + a, n, C::white(0.98))));
            st.g.text_parts(&format!("{when}  {snippet}"), R::new(f.x + 2.0, f.bottom() - 2.0, w - 4.0, 62.0), 11.5, C::white(0.52), &parts);
        }
        y0 + n.div_ceil(across) as f32 * (h + gap) + 20.0
    });
}

fn draw_dial(st: &mut State, r: &Rewind, d: R) {
    if r.places.is_empty() {
        return;
    }
    st.hits.push((d, Hit::RewindDial));
    let (mid, base) = (d.w / 2.0, d.y + 44.0);
    let here = nearest(&r.places, r.at);
    let mut free = f32::MIN;
    for i in r.places.partition_point(|p| *p < r.at - mid - 120.0)..r.places.len() {
        let x = mid + r.places[i] - r.at;
        if x > d.w + 20.0 {
            break;
        }
        let off = (x - mid).abs() / mid;
        let fade = (1.0 - off * off).max(0.0);
        let h = [11.0, 18.0, 26.0][r.kinds[i] as usize];
        // The ones by the needle stand up to it.
        let lift = 12.0 * (-((x - mid) / 26.0).powi(2)).exp();
        let c = if i == here { AMBER } else { C::white(if r.kinds[i] > 0 { 0.75 } else { 0.38 } * fade) };
        st.g.round(R::new(d.x + x - 1.0, base - h - lift, 2.0, h + lift), 1.0, c);
        if !r.labels[i].is_empty() && x > free {
            let day = r.kinds[i] == 2;
            let font = if day { Font::Semi } else { Font::Ui };
            let lw = st.g.text_w(&r.labels[i], font, 10.5);
            let lx = x - if day { 1.0 } else { lw / 2.0 };
            st.g.text(&r.labels[i], R::new(d.x + lx, base + 7.0, lw + 4.0, 15.0), font, 10.5, C::white(if day { 0.85 } else { 0.5 } * fade), Align::Left);
            free = x + lw + 16.0;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_dial_keeps_its_order_and_finds_the_nearest() {
        // Two an hour apart, one the next day.
        // (From midday: just after midnight, an hour ago was yesterday.)
        let t = sys::local(sys::now());
        let now = sys::now() + (12.0 - t.wHour as f64) * 3600.0;
        let times = [now - 90000.0, now - 3600.0, now - 60.0, now];
        let (places, kinds, labels) = dial(&times, now);
        assert_eq!(kinds[0], 2);
        assert!(places.windows(2).all(|w| w[1] > w[0]));
        assert!(places[1] - places[0] <= 8.0 + 84.0 + 26.0);
        assert_eq!(labels[1], "Today");
        for (i, p) in places.iter().enumerate() {
            assert_eq!(nearest(&places, *p + 0.1), i);
        }
        assert_eq!((nearest(&places, -500.0), nearest(&places, 1e6)), (0, 3));
        assert_eq!(nearest(&[], 3.0), 0);
    }

    #[test]
    fn words_are_found_whatever_their_case() {
        assert_eq!(said_words("The \u{1F4DA} Tea of teas", "tea, a"), vec![(7, 3), (14, 3)]);
        assert!(said_words("Nothing", "zebra").is_empty());
    }

    #[test]
    fn the_page_in_front_stands_in_the_middle() {
        let stage = R::new(0.0, 142.0, 1000.0, 434.0);
        let one = places_on(stage, &[json!({"w": 0.5, "focus": true})], 1000.0, 860.0);
        assert!((one[0].cx() - 500.0).abs() <= 1.0);
        let many: Vec<Value> = (0..9).map(|i| json!({"w": 1.0, "focus": i == 4})).collect();
        let at = places_on(stage, &many, 1000.0, 860.0);
        assert!((at[4].cx() - 500.0).abs() <= 1.0);
        // At an end, no empty stage beyond it.
        let first: Vec<Value> = (0..9).map(|i| json!({"w": 1.0, "focus": i == 0})).collect();
        assert_eq!(places_on(stage, &first, 1000.0, 860.0)[0].x, 20.0);
    }
}
