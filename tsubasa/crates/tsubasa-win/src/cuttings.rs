//! Cuttings (tsubasa_cuttings.mm): pieces cut out of pages (bus times, a chart, a score), kept on
//! their space's board. The board is on the space's wallpaper, before its first page: there only
//! once the space has a cutting, and seen only when it's gone to. A cutting is a picture. Looking at
//! the board brings the ones older than a minute up to date: each one's page is loaded out of
//! sight, with the space's logins, the piece found in it and pictured, and the page let go
//! (chrome/browser/tsubasa/cuttings_win.cc).
//!
//! Kept in the profile, in Tsubasa Cuttings/: cuttings.json (the Mac's keys) and a picture each. The
//! page's side is the Mac's cuttings.js. Settings › Layout › Cuttings turns all of it off (what's
//! there is kept).

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Instant;

use serde_json::{Value, json};
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;

use crate::cards::host_of;
use crate::core::*;
use crate::extras::{Pixels, is_web};
use crate::gfx::{Align, C, Font, R};
use crate::settings::{Control, Group, group, row};
use crate::sys;
use crate::ui::{self, Item};
use crate::win::{Hit, Out, State};

const LIBRARY: &str = include_str!("../../../host/cuttings/cuttings.js");

/// Seconds a picture is as good as new, and while the board stays on the screen.
const FRESH: f64 = 60.0;
const AGAIN_WHILE: f64 = 300.0;
/// Pages loaded at a time.
const AT_ONCE: usize = 2;
const CAPTION: f32 = 28.0;
/// Around what was cut tight.
const ROOM: f32 = 16.0;
/// Under the board's name.
const TOP: f32 = 52.0;
const RENAME: &str = "cut/name";
const SCISSORS: char = '\u{E8C6}';

type Said = Rc<dyn Fn(&mut State, Result<String, String>)>;
type Pictured = Box<dyn FnOnce(&mut State, Result<Piece, String>)>;

/// A piece's picture, and its size in points.
struct Piece {
    pixels: Pixels,
    w: f64,
    h: f64,
}

struct Picture {
    now: ID2D1Bitmap1,
    /// The one before it, fading into it.
    was: Option<ID2D1Bitmap1>,
    since: Instant,
}

/// A card in the hand.
struct Held {
    id: String,
    corner: bool,
    /// Where it was, on the board.
    was: R,
    moved: bool,
}

/// A piece just cut, on its way from the page to its place on the board.
struct Landing {
    id: String,
    from: R,
    since: Instant,
    gone: bool,
}

#[derive(Default)]
pub struct Cuttings {
    folder: Option<PathBuf>,
    all: Vec<Value>,
    pictures: HashMap<String, Picture>,
    /// Pictures that couldn't be read.
    missing: HashSet<String>,
    /// Being brought up to date, waiting to be, and when each was last tried.
    busy: HashSet<String>,
    queue: VecDeque<String>,
    tried: HashMap<String, f64>,
    /// Pieces the browser was asked for, and the picture of one whose answer is on its way.
    waiting: HashMap<u64, (Pictured, Option<Pixels>)>,
    next: u64,
    /// The strip is at the board; a timer of an earlier visit stops.
    at: bool,
    turn: u64,
    /// The last one taken away, for Undo.
    removed: Option<(Value, Instant)>,
    saving: bool,
    held: Option<Held>,
    landing: Option<Landing>,
    renaming: String,
    settling: u64,
}

fn text(v: &Value) -> &str { v.as_str().unwrap_or("") }
fn num(v: &Value) -> f32 { v.as_f64().unwrap_or(0.0) as f32 }
fn id_of(c: &Value) -> String { text(&c["id"]).to_string() }
fn key_of(id: &str) -> u64 { ui::key(id) }

fn ago(at: f64) -> String {
    let s = sys::now() - at;
    if s < 60.0 {
        "just now".into()
    } else if s < 3600.0 {
        format!("{} min ago", (s / 60.0) as u32)
    } else if s < 86400.0 {
        format!("{} h ago", (s / 3600.0) as u32)
    } else {
        sys::when(at)
    }
}

/// A card's picture for its width: where it goes (from the card's top left), and how tall that makes
/// the card above its caption.
fn laid(c: &Value, width: f32) -> (R, f32) {
    let (w, h) = (num(&c["w"]).max(1.0), num(&c["h"]).max(1.0));
    let e = &c["edge"];
    let room = |k: &str, most: f32, by: f32| if e.is_object() { (most - num(&e[k]) * by).max(0.0) } else { 0.0 };
    let x = room("x", ROOM, width / w);
    let k = (width - 2.0 * x) / w;
    let (t, b) = (room("t", ROOM, k), room("b", ROOM - 2.0, k));
    (R::new(x, t, width - 2.0 * x, h * k), (t + h * k + b).round())
}

/// Where a cutting is on a board of this size.
fn frame_of(c: &Value, (bw, bh): (f32, f32)) -> R {
    let mut w = num(&c["size"]).clamp(120.0, (bw - 24.0).max(120.0));
    // Never taller than the board has room for.
    let most = (bh - TOP - CAPTION - 12.0).max(60.0);
    for _ in 0..8 {
        let tall = laid(c, w).1;
        if w <= 120.0 || tall <= most {
            break;
        }
        w = (w * (most / tall).min(0.99)).max(120.0);
    }
    let h = laid(c, w).1 + CAPTION;
    let x = num(&c["x"]).clamp(12.0, (bw - 12.0 - w).max(12.0));
    let y = num(&c["y"]).clamp(TOP, (bh - 8.0 - h).max(TOP));
    R::new(x.round(), y.round(), w.round(), h)
}

/// Room for a new one: the first place free, from the top left.
fn find_place(c: &mut Value, others: &[Value], board: (f32, f32)) {
    let taken: Vec<R> = others.iter().map(|o| frame_of(o, board).inset(-14.0, -10.0)).collect();
    // A little smaller if that's what it takes, rather than on top of another.
    let full = num(&c["size"]);
    for part in [1.0, 0.88, 0.76, 0.64] {
        c["size"] = json!((full * part).round().max(160.0));
        let mut y = TOP;
        while y < board.1 - 80.0 {
            let mut x = 16.0;
            while x < board.0 - 80.0 {
                (c["x"], c["y"]) = (json!(x), json!(y));
                let f = frame_of(c, board);
                let apart = |t: &R| t.right() <= f.x || f.right() <= t.x || t.bottom() <= f.y || f.bottom() <= t.y;
                if f.x == x && f.y == y && taken.iter().all(apart) {
                    return;
                }
                x += 16.0;
            }
            y += 16.0;
        }
    }
    // Full: over the others, a little lower than the last.
    let n = (taken.len() % 6) as f32 * 28.0;
    (c["size"], c["x"], c["y"]) = (json!(full), json!(24.0 + n), json!(TOP + 12.0 + n));
}

/// How a picture's edges are: the colour that's most of them, and how far in from each side something
/// else begins (points, up to 24). So what was cut tight gets some of its page's own colour around
/// it, and what has room already, or runs to its edges (a photo), gets none (0).
fn edges((px, pw, ph): &Pixels, w: f64, h: f64) -> Value {
    let (w, h) = (w as i32, h as i32);
    if *pw == 0 || *ph == 0 || w < 40 || h < 24 || w > 4000 || h > 4000 {
        return json!(0);
    }
    let at = |x: i32, y: i32| -> [i32; 3] {
        let (x, y) = (((x as i64 * 2 + 1) * *pw as i64 / (2 * w as i64)) as usize, ((y as i64 * 2 + 1) * *ph as i64 / (2 * h as i64)) as usize);
        let i = (y.min(*ph as usize - 1) * *pw as usize + x.min(*pw as usize - 1)) * 4;
        [px[i + 2] as i32, px[i + 1] as i32, px[i] as i32]
    };
    // The commonest colour of the ring `d` points in, and its share of it.
    let ring = |d: i32| -> ([i32; 3], f64) {
        let mut seen: HashMap<[i32; 3], [i64; 4]> = HashMap::new();
        let mut n = 0i64;
        let mut add = |x, y| {
            let p = at(x, y);
            let s = seen.entry(p.map(|v| v >> 4)).or_default();
            for i in 0..3 {
                s[i] += p[i] as i64;
            }
            s[3] += 1;
            n += 1;
        };
        for x in d..w - d {
            add(x, d);
            add(x, h - 1 - d);
        }
        for y in d + 1..h - 1 - d {
            add(d, y);
            add(w - 1 - d, y);
        }
        let Some((_, m)) = seen.iter().max_by_key(|(k, s)| (s[3], **k)) else { return ([0; 3], 0.0) };
        ([0, 1, 2].map(|i| (m[i] / m[3]) as i32), m[3] as f64 / n as f64)
    };
    let apart = |a: [i32; 3], b: [i32; 3]| (0..3).map(|i| (a[i] - b[i]).abs()).sum::<i32>();
    let (mut bg, mut share) = ring(0);
    let mut from = 0;
    // A line around it: what counts is inside that.
    let (inside, inner) = ring(5);
    if share > 0.8 && inner > 0.5 && apart(bg, inside) > 14 {
        (bg, share, from) = (inside, inner, 5);
    }
    if share < 0.45 {
        return json!(0);
    }
    // How much of a line isn't the colour.
    let line = |across: bool, k: i32| {
        let n = if across { w } else { h };
        let other = (from..n - from).filter(|i| apart(if across { at(*i, k) } else { at(k, *i) }, bg) > 40).count();
        other as f64 / (n - 2 * from).max(1) as f64
    };
    // None: it runs to the edge all along it.
    let room = |across: bool, far: bool| -> Option<i32> {
        let n = if across { h } else { w };
        for k in from..24.min(n / 2) {
            let o = line(across, if far { n - 1 - k } else { k });
            if o > 0.9 && k < from + 3 {
                return None;
            }
            if o > 0.004 {
                return Some(k);
            }
        }
        Some(24)
    };
    match (room(true, false), room(true, true), room(false, false), room(false, true)) {
        (Some(t), Some(b), Some(l), Some(r)) => json!({"bg": bg, "t": t, "b": b, "x": l.min(r)}),
        _ => json!(0),
    }
}

/// A part of a picture, in its pixels.
fn part_of((px, w, h): &Pixels, x: f32, y: f32, pw: f32, ph: f32) -> Option<Pixels> {
    let (x0, y0) = (x.round().max(0.0) as u32, y.round().max(0.0) as u32);
    let (x1, y1) = (((x + pw).round() as u32).min(*w), ((y + ph).round() as u32).min(*h));
    if x1 <= x0 || y1 <= y0 {
        return None;
    }
    let mut out = Vec::with_capacity(((x1 - x0) * (y1 - y0) * 4) as usize);
    for row in y0..y1 {
        out.extend_from_slice(&px[((row * w + x0) * 4) as usize..((row * w + x1) * 4) as usize]);
    }
    Some((out, x1 - x0, y1 - y0))
}

impl State {
    pub fn cuttings_on(&self) -> bool {
        self.cuttings_there()
            && match std::env::var("TSUBASA_CUTTINGS") {
                Ok(v) => v != "0",
                Err(_) => !self.prefs.on("cuttings.off", false),
            }
    }
    /// This browser can load a page out of sight and picture a piece of it.
    pub fn cuttings_there(&self) -> bool { self.can("script") && self.can("snapshot") && self.can("piece") && !self.ev.private }

    /// The profile's folder and what the browser can do are known.
    pub fn cuttings_ready(&mut self) {
        if self.cut.folder.is_some() || !self.cuttings_there() {
            return;
        }
        let Some(folder) = self.prefs.folder().map(|f| f.join("Tsubasa Cuttings")) else { return };
        let list = std::fs::read(folder.join("cuttings.json")).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok());
        let Some(list) = list.or((!folder.join("cuttings.json").exists()).then(|| json!([]))) else {
            // Its list can't be read: kept as it is, not written over.
            return;
        };
        self.cut.all = list.as_array().cloned().unwrap_or_default();
        self.cut.all.retain(|c| !text(&c["id"]).is_empty() && !text(&c["url"]).is_empty() && c["find"].is_object());
        self.cut.folder = Some(folder);
        self.boards();
    }

    /// Which spaces have a board.
    fn boards(&mut self) {
        let mut with: HashSet<u64> = HashSet::new();
        if self.cuttings_on() {
            // (The last one just went: the board stays for its Undo.)
            with.extend(self.cut.all.iter().chain(self.cut.removed.iter().map(|r| &r.0)).filter_map(|c| c["space"].as_u64()));
        }
        for i in 0..self.core.spaces().len() as u32 {
            let id = self.core.space_partition(i);
            self.core.set_board(id, with.contains(&id));
        }
    }

    fn cut_save(&mut self) {
        if !std::mem::replace(&mut self.cut.saving, true) {
            self.after(0.4, |st| st.cuttings_save());
        }
    }
    /// Writes them down, if they changed.
    pub fn cuttings_save(&mut self) {
        if let Some(f) = self.cut.folder.as_ref().filter(|_| self.cut.saving) {
            self.cut.saving = !crate::prefs::write_whole(&f.join("cuttings.json"), &serde_json::to_vec_pretty(&self.cut.all).unwrap_or_default());
        }
    }

    fn cutting(&self, id: &str) -> Option<&Value> { self.cut.all.iter().find(|c| c["id"] == id) }
    fn cutting_mut(&mut self, id: &str) -> Option<&mut Value> { self.cut.all.iter_mut().find(|c| c["id"] == id) }
    fn cut_file(&self, id: &str) -> Option<PathBuf> { self.cut.folder.as_ref().map(|f| f.join(format!("{id}.png"))) }

    fn cut_picture(&mut self, id: &str) -> bool {
        if self.cut.pictures.contains_key(id) {
            return true;
        }
        if self.cut.missing.contains(id) {
            return false;
        }
        let read = self.cut_file(id).and_then(|p| std::fs::read(p).ok()).and_then(|b| sys::decode_bytes_bgra(&b, 4000));
        match read.and_then(|(px, w, h)| self.g.bitmap(&px, w, h)) {
            Some(now) => {
                self.cut.pictures.insert(id.into(), Picture { now, was: None, since: Instant::now() });
                true
            }
            None => {
                self.cut.missing.insert(id.into());
                false
            }
        }
    }

    fn keep_picture(&mut self, id: &str, p: Piece, fade: bool) {
        let edge = edges(&p.pixels, p.w, p.h);
        if let Some(c) = self.cutting_mut(id) {
            (c["edge"], c["w"], c["h"]) = (edge, json!(p.w), json!(p.h));
        }
        let (px, w, h) = p.pixels;
        if let Some(now) = self.g.bitmap(&px, w, h) {
            let was = self.cut.pictures.remove(id).map(|p| p.now).filter(|_| fade && !sys::calm());
            self.cut.pictures.insert(id.into(), Picture { now, was, since: Instant::now() });
            self.cut.missing.remove(id);
        }
        if let Some(path) = self.cut_file(id) {
            std::thread::spawn(move || {
                if let Some(png) = sys::encode_image(&px, w, h, u32::MAX, None) {
                    crate::prefs::write_whole(&path, &png);
                }
            });
        }
    }

    fn cut_forget_files(&mut self, id: &str) {
        self.cut.pictures.remove(id);
        if let Some(p) = self.cut_file(id) {
            let _ = std::fs::remove_file(p);
        }
    }

    // --- The board ---

    /// The board's size, or what it will be before there is one.
    fn cut_room(&self) -> (f32, f32) { self.core.board().map(|(r, _)| (r.w, r.h)).filter(|r| r.0 > 100.0).unwrap_or((self.w * 0.66, self.h - 60.0)) }

    /// The current space's id.
    fn cut_space(&self) -> u64 { self.core.space_partition(self.current_space()) }

    fn cuttings_at(&mut self, at: bool) {
        if at == self.cut.at {
            return;
        }
        self.cut.at = at;
        self.cut.turn += 1;
        if !at {
            // Not looked at: those loading finish, the rest wait.
            self.cut.queue.clear();
            return;
        }
        self.bring_up_to_date(std::env::var("TSUBASA_TEST_CUTTINGS_FRESH").ok().and_then(|v| v.parse().ok()).unwrap_or(FRESH));
        self.cut_timer(self.cut.turn);
    }
    fn cut_timer(&mut self, turn: u64) {
        self.after(15.0, move |st| {
            if st.cut.turn == turn {
                st.bring_up_to_date(AGAIN_WHILE);
                st.cut_timer(turn);
            }
        });
    }

    /// The wheel stops a moment: the strip doesn't stay between a board and the first page.
    pub fn settle_soon(&mut self) {
        if self.core.board().is_none() {
            return;
        }
        self.cut.settling += 1;
        let n = self.cut.settling;
        self.after(0.16, move |st| {
            if st.cut.settling == n {
                st.core.settle();
            }
        });
    }

    /// The command: to the board, or a word on how to have one.
    pub fn go_to_board(&mut self) {
        if !self.cuttings_on() {
            return self.beep();
        }
        if !self.core.show_board() {
            match self.focused_id() {
                Some(id) => self.note(id, SCISSORS, "No cuttings here yet: Ctrl+Alt+X cuts one out"),
                None => self.beep(),
            }
        }
    }

    // --- Up to date ---

    fn bring_up_to_date(&mut self, older: f64) {
        let (space, now) = (self.cut_space(), sys::now());
        for c in &self.cut.all {
            let id = id_of(c);
            if c["space"].as_u64() != Some(space) || self.cut.busy.contains(&id) || self.cut.queue.contains(&id) {
                continue;
            }
            // One that failed waits its turn like the rest, rather than being asked for again and again.
            let last = c["at"].as_f64().unwrap_or(0.0).max(self.cut.tried.get(&id).copied().unwrap_or(0.0));
            if now - last >= older {
                self.cut.queue.push_back(id);
            }
        }
        self.cut_next();
    }

    fn cut_next(&mut self) {
        while self.cut.busy.len() < AT_ONCE {
            let Some(id) = self.cut.queue.pop_front() else { return };
            self.cut_update(&id);
        }
    }

    /// Its picture as its page is now: the page loaded out of sight, with the logins it was cut with
    /// (the space's, or those of the page an agent cut it from).
    fn picture_now(&mut self, c: &Value, done: Pictured) {
        let wide = num(&c["pageW"]).clamp(320.0, 2400.0);
        let of = if c["logins"].is_u64() { &c["logins"] } else { &c["space"] }.as_u64().unwrap_or(0);
        // The space's logins as they are now: its own, or everyone's (0).
        let spaces = self.core.spaces();
        let own = (0..spaces.len()).any(|i| spaces[i].isolated && self.core.space_partition(i as u32) == of);
        self.cut.next += 1;
        let id = self.cut.next;
        self.cut.waiting.insert(id, (done, None));
        let find = format!("{LIBRARY}\n;globalThis.__tsubasaCut.take({}, {wide:.1})", c["find"]);
        let q = json!({"id": id.to_string(), "url": c["url"], "partition": if own { of } else { 0 }, "w": wide as u32, "h": num(&c["pageH"]).clamp(400.0, 1400.0) as u32, "find": find});
        self.ask_host("piece", 0, q);
        // A browser that never answers doesn't hold the others up.
        self.after(60.0, move |st| st.piece_said(&json!({"id": id.to_string(), "error": "load"})));
    }

    /// A piece's picture came (its answer is right behind it).
    pub fn piece_pictured(&mut self, id: u64, bgra: &[u8], w: u32, h: u32) {
        if let Some(p) = self.cut.waiting.get_mut(&id) {
            p.1 = (!bgra.is_empty()).then(|| (bgra.to_vec(), w, h));
        }
    }
    pub fn piece_said(&mut self, v: &Value) {
        let Some((done, pixels)) = text(&v["id"]).parse().ok().and_then(|id: u64| self.cut.waiting.remove(&id)) else { return };
        let (w, h) = (v["w"].as_f64().unwrap_or(0.0), v["h"].as_f64().unwrap_or(0.0));
        let error = text(&v["error"]);
        done(self, match pixels {
            Some(pixels) if error.is_empty() && w >= 1.0 && h >= 1.0 => Ok(Piece { pixels, w, h }),
            _ => Err(if error.is_empty() { "load" } else { error }.into()),
        });
    }

    fn cut_update(&mut self, id: &str) {
        let Some(c) = self.cutting(id).cloned() else { return };
        if !self.cut.busy.insert(id.into()) {
            return;
        }
        self.cut.tried.insert(id.into(), sys::now());
        let id = id.to_string();
        self.picture_now(&c, Box::new(move |st, r| {
            st.cut.busy.remove(&id);
            if let Some(c) = st.cutting_mut(&id) {
                match r {
                    Ok(p) => {
                        (c["state"], c["at"]) = (json!(""), json!(sys::now()));
                        st.keep_picture(&id, p, true);
                    }
                    Err(e) => c["state"] = json!(e),
                }
                st.cut_save();
            }
            if st.cut.at {
                st.cut_next();
            }
        }));
    }

    // --- Cutting ---

    /// Lets a piece of a page be picked. `again`: the one it's for (Find It Again…). `css`: the
    /// tests pick with it.
    pub fn cut_out(&mut self, tab: u64, again: Option<String>, css: Option<&str>) {
        if !self.cuttings_on() || !is_web(&self.url_of(tab)) {
            return self.beep();
        }
        self.core.focus(tab);
        self.out.push_back(Out::Activate(tab, false));
        let mut pick = format!("{LIBRARY}\n;globalThis.__tsubasaCut.pick()");
        if let Some(css) = css {
            pick += &format!("; globalThis.__tsubasaCut.keep(document.querySelector({})); 'picking'", json!(css));
        }
        self.script(tab, &pick, move |st, v| {
            if v == "picking" {
                st.cut_wait(tab, again, 0);
            } else if v != "already" {
                st.note(tab, SCISSORS, "This page can\u{2019}t be cut from");
            }
        });
    }

    fn cut_wait(&mut self, tab: u64, again: Option<String>, tries: u32) {
        self.after(0.15, move |st| {
            let again = again.clone();
            st.script(tab, "globalThis.__tsubasaCut?.state", move |st, s| {
                // The page went, or Esc: nothing.
                if !s.is_object() {
                    return;
                }
                if s["done"] != true {
                    // Ten minutes at most.
                    if tries < 4000 { st.cut_wait(tab, again, tries + 1) } else { st.script(tab, "globalThis.__tsubasaCut?.stopPicking?.()", |_, _| {}) }
                } else if s["find"].is_object() {
                    st.cut_picked(tab, s, again);
                }
            });
        });
    }

    fn cut_picked(&mut self, tab: u64, s: Value, again: Option<String>) {
        let Some(page) = self.pages.iter().find(|p| p.id == tab).and_then(|p| self.page_frame(p)) else { return };
        let Some(r) = s["rect"].as_array().filter(|r| r.len() == 4).map(|r| [num(&r[0]), num(&r[1]), num(&r[2]), num(&r[3])]) else { return };
        // The page's zoom.
        let k = page.w / num(&s["wide"]).max(1.0);
        let (x, y) = ((r[0] * k).max(0.0), (r[1] * k).max(0.0));
        let (w, h) = (((r[0] + r[2]) * k).min(page.w) - x, ((r[1] + r[3]) * k).min(page.h) - y);
        if w < 8.0 || h < 8.0 {
            return;
        }
        let whole = h >= r[3] * k - 2.0;
        // The page as it's shown now, and the piece out of that.
        self.page_pixels(tab, self.px(page.w).max(1) as u32, move |st, p| {
            let Some(p) = p else { return st.note(tab, SCISSORS, "This page can\u{2019}t be cut from") };
            let px = p.1 as f32 / page.w;
            let Some(pixels) = part_of(&p, x * px, y * px, w * px, h * px) else { return };
            let piece = Piece { pixels, w: w.round() as f64, h: h.round() as f64 };
            st.cut_keep(&s, piece, R::new(page.x + x, page.y + y, w, h), page, again, whole);
        });
    }

    fn cut_keep(&mut self, s: &Value, p: Piece, from: R, page: R, again: Option<String>, whole: bool) {
        let mut c = match &again {
            Some(id) => match self.cutting(id) {
                Some(c) => c.clone(),
                None => return,
            },
            None => json!({"id": new_id(), "space": self.cut_space(), "size": (p.w as f32 + 2.0 * ROOM).clamp(160.0, 440.0)}),
        };
        let o = c.as_object_mut().unwrap();
        // The space's own logins.
        o.remove("logins");
        o.insert("url".into(), s["url"].clone());
        o.insert("find".into(), s["find"].clone());
        if o.get("named").is_none_or(|n| n != true) {
            o.insert("title".into(), json!(text(&s["title"])));
        }
        (c["pageW"], c["pageH"], c["w"], c["h"]) = (json!(page.w), json!(page.h), json!(p.w), json!(p.h));
        // One taller than the window was is only partly in the picture: it's brought up to date at once.
        c["at"] = json!(if whole { sys::now() } else { 0.0 });
        c["state"] = json!("");
        c["edge"] = edges(&p.pixels, p.w, p.h);
        let id = id_of(&c);
        self.cut.tried.remove(&id);
        if again.is_some() {
            *self.cutting_mut(&id).unwrap() = c;
        } else {
            self.cut_place(&mut c);
            self.cut.all.push(c);
        }
        self.keep_picture(&id, p, false);
        self.cut_save();
        self.boards();
        self.cut.landing = Some(Landing { id, from, since: Instant::now(), gone: false });
    }

    fn cut_place(&self, c: &mut Value) {
        let others: Vec<Value> = self.cut.all.iter().filter(|o| o["space"] == c["space"] && o["id"] != c["id"]).cloned().collect();
        find_place(c, &others, self.cut_room());
    }

    // --- What can be done with one ---

    fn cut_by(&self, k: u64) -> Option<String> { self.cut.all.iter().map(id_of).find(|id| key_of(id) == k) }

    /// Its page, scrolled to the piece.
    pub fn cut_open(&mut self, k: u64) {
        let Some(c) = self.cut_by(k).and_then(|id| self.cutting(&id).cloned()) else { return };
        let show = format!("{LIBRARY}\n;globalThis.__tsubasaCut.show({})", c["find"]);
        self.cut_page(text(&c["url"]), Rc::new(move |st, tab| st.script(tab, &show, |_, _| {})));
    }

    fn cut_tab(&self, url: &str, loaded: bool) -> Option<u64> {
        self.core.pages(false).iter().find(|p| p.url == url && !p.has(PAGE_CLOSING) && (!loaded || p.loading < 0.0 && !p.has(PAGE_ASLEEP))).map(|p| p.id)
    }

    /// The page at an address, in front: the one that's open there, or a new one.
    fn cut_page(&mut self, url: &str, then: ui::ActOn<u64>) {
        match self.cut_tab(url, false) {
            Some(tab) => self.core.go(tab),
            None => self.core.open_text(url),
        }
        self.cut_when(url.into(), then, 0);
    }
    fn cut_when(&mut self, url: String, then: ui::ActOn<u64>, tries: u32) {
        self.after(0.4, move |st| {
            if let Some(tab) = st.cut_tab(&url, true) {
                then(st, tab);
            } else if tries < 50 {
                st.cut_when(url.clone(), then.clone(), tries + 1);
            }
        });
    }

    pub fn cut_menu(&mut self, k: u64) -> Vec<Item> {
        let Some(id) = self.cut_by(k) else { return vec![] };
        let c = self.cutting(&id).cloned().unwrap_or_default();
        let (one, two, three, four, url) = (id.clone(), id.clone(), id.clone(), id, text(&c["url"]).to_string());
        vec![
            Item::new("Open Its Page", move |st| st.cut_open(k)),
            Item::new("Update Now", move |st| st.cut_update(&one)),
            Item::new("Rename\u{2026}", move |st| {
                let title = st.cutting(&two).map(|c| text(&c["title"]).to_string()).unwrap_or_default();
                st.cut.renaming = two.clone();
                st.ui.set_text(RENAME, &title);
                st.ui_focus(key_of(RENAME));
                if let Some(f) = st.ui.fields.get_mut(&key_of(RENAME)) {
                    f.select_all();
                }
            }),
            Item::new(if c["state"] == "lost" { "Find It Again\u{2026}" } else { "Cut Out Another Piece Instead\u{2026}" }, move |st| {
                let id = three.clone();
                st.cut_page(&url, Rc::new(move |st, tab| st.cut_out(tab, Some(id.clone()), None)));
            }),
            Item::line(),
            Item::new("Remove", move |st| st.cut_remove(&four)),
        ]
    }

    fn cut_remove(&mut self, id: &str) {
        let Some(i) = self.cut.all.iter().position(|c| c["id"] == id) else { return };
        self.cut_forget_removed();
        let c = self.cut.all.remove(i);
        self.cut.queue.retain(|q| q != id);
        let since = Instant::now();
        self.cut.removed = Some((c, since));
        self.cut_save();
        // Undo, for a while.
        self.after(7.0, move |st| {
            if st.cut.removed.as_ref().is_some_and(|r| r.1 == since) {
                st.cut_forget_removed();
            }
        });
    }
    fn cut_undo(&mut self) {
        if let Some((c, _)) = self.cut.removed.take() {
            self.cut.all.push(c);
            self.cut_save();
        }
    }
    fn cut_forget_removed(&mut self) {
        if let Some((c, _)) = self.cut.removed.take() {
            self.cut_forget_files(&id_of(&c));
            self.boards();
        }
    }

    /// A space was deleted: what was on its board goes.
    pub fn cut_space_gone(&mut self, space: u64) {
        let gone: Vec<String> = self.cut.all.iter().filter(|c| c["space"].as_u64() == Some(space)).map(id_of).collect();
        if gone.is_empty() {
            return;
        }
        self.cut.all.retain(|c| c["space"].as_u64() != Some(space));
        for id in gone {
            self.cut_forget_files(&id);
        }
        self.cut_save();
    }

    pub fn cut_press(&mut self, k: u64, corner: bool) {
        self.cut.held = self.cut_by(k).and_then(|id| {
            let was = frame_of(self.cutting(&id)?, self.cut_room());
            Some(Held { id, corner, was, moved: false })
        });
    }

    pub fn cut_drag(&mut self, dx: f32, dy: f32) {
        let room = self.cut_room();
        let Some(h) = self.cut.held.as_mut() else { return };
        if !h.moved {
            if dx.hypot(dy) < 4.0 {
                return;
            }
            h.moved = true;
            // Over the others from now on.
            if let Some(i) = self.cut.all.iter().position(|c| c["id"] == h.id.as_str()) {
                let c = self.cut.all.remove(i);
                self.cut.all.push(c);
            }
        }
        let (id, corner, was) = (h.id.clone(), h.corner, h.was);
        let Some(c) = self.cutting_mut(&id) else { return };
        if corner {
            // Its own shape, by whichever way it's pulled further.
            let shape = ((was.h - CAPTION) / was.w.max(1.0)).max(0.1);
            c["size"] = json!((was.w + dx.max(dy / shape)).max(120.0));
        } else {
            (c["x"], c["y"]) = (json!(was.x + dx), json!(was.y + dy));
        }
        let f = frame_of(c, room);
        for (what, v) in [("x", f.x), ("y", f.y), ("w", f.w)] {
            self.eases.insert(key_of(&format!("cut/{what}/{id}")), v);
        }
    }

    /// Let go: snapped to a grid; one that wasn't moved was clicked.
    pub fn cut_release(&mut self) {
        let room = self.cut_room();
        let Some(h) = self.cut.held.take() else { return };
        if !h.moved {
            return self.cut_open(key_of(&h.id));
        }
        if let Some(c) = self.cutting_mut(&h.id) {
            let f = frame_of(c, room);
            let to = |v: f32| if h.corner { v } else { (v / 8.0).round() * 8.0 };
            (c["x"], c["y"], c["size"]) = (json!(to(f.x)), json!(to(f.y)), json!(f.w));
        }
        self.cut_save();
    }

    // --- Settings › Layout ---

    pub fn cuttings_settings(&mut self) -> Option<Group> {
        self.cuttings_there().then(|| {
            group("Cuttings", vec![
                row(
                    "Cut pieces out of pages",
                    "Ctrl+Alt+X on a page, then click a piece of it. It\u{2019}s kept on the space\u{2019}s board, before its first page, and shown as it is now each time you look.",
                    Control::Switch(self.cuttings_on(), true, Rc::new(|st, on| {
                        st.prefs.set("cuttings.off", !on);
                        if !on {
                            st.cut_forget_removed();
                            st.cut.queue.clear();
                        }
                        st.boards();
                    })),
                )
                .words("cuttings cut out piece board widget clip pin live scissors"),
            ])
        })
    }

    // --- Agents (`tsubasa cut …`) ---
    //
    // An agent's piece is kept only once it has been found again on a fresh load of its page, which is
    // how it's brought up to date from then on. Nothing the person is looking at moves for it.

    /// Its short name for agents: c1, c2…
    fn cut_name(&mut self, id: &str) -> String {
        let most = self.cut.all.iter().filter_map(|c| c["n"].as_u64()).max().unwrap_or(0);
        let mut new = false;
        let n = match self.cutting_mut(id) {
            Some(c) => c["n"].as_u64().unwrap_or_else(|| {
                new = true;
                c["n"] = json!(most + 1);
                most + 1
            }),
            None => 0,
        };
        if new {
            self.cut_save();
        }
        format!("c{n}")
    }

    fn cut_space_name(&self, space: u64) -> String {
        let spaces = self.core.spaces();
        (0..spaces.len()).find(|i| self.core.space_partition(*i as u32) == space).map(|i| spaces[i].name.clone()).unwrap_or_default()
    }

    const CUT_OFF: &'static str = "the person turned Cuttings off (Settings \u{203A} Layout \u{203A} Cuttings)";

    /// `element`: a script's word for what's cut (a ref), else `what`: a selector or words.
    #[allow(clippy::too_many_arguments)]
    pub fn agent_cut(&mut self, agent: &str, tab: u64, element: Option<String>, what: &str, title: Option<String>, to: Option<String>, said: Said) {
        if !self.cuttings_there() {
            return said(self, Err("this browser can't cut pieces".into()));
        }
        if !self.cuttings_on() {
            return said(self, Err(Self::CUT_OFF.into()));
        }
        let spaces = self.core.spaces();
        let to = to.unwrap_or_default();
        let on = spaces.iter().position(|s| if to.is_empty() { s.current } else { s.name.to_lowercase() == to.to_lowercase() });
        let Some(space) = on.map(|i| self.core.space_partition(i as u32)) else { return said(self, Err(format!("no space called \u{201C}{to}\u{201D}"))) };
        // The logins it's seen with are the page's, whichever board it goes on.
        let logins = self.core.pages(true).iter().find(|p| p.id == tab).map_or(0, |p| self.core.space_partition(p.space));
        let (agent, title) = (agent.to_string(), title.unwrap_or_default());
        let ask = format!("{LIBRARY}\n;globalThis.__tsubasaCut.of({}, {})", element.as_deref().unwrap_or("null"), if element.is_some() { Value::Null } else { json!(what) });
        self.script(tab, &ask, move |st, s| {
            if !s.is_object() {
                return said(st, Err("the page didn't answer (is it loaded?)".into()));
            }
            if !text(&s["error"]).is_empty() {
                return said(st, Err(text(&s["error"]).into()));
            }
            let url = text(&s["url"]).to_string();
            if !is_web(&url) {
                return said(st, Err("only web pages can be cut from".into()));
            }
            // Asked for again: the one that's there, brought up to date.
            let had = st.cut.all.iter().find(|o| o["space"].as_u64() == Some(space) && o["url"] == url.as_str() && o["find"]["css"] == s["find"]["css"]).cloned();
            let c = had.clone().unwrap_or_else(|| {
                // The page's zoom.
                let k = (num(&s["dpr"]) / st.scale.max(0.5)).max(0.25);
                let mut c = json!({"id": new_id(), "space": space, "url": url, "by": agent, "x": 16, "y": TOP, "state": "", "find": s["find"],
                    "pageW": num(&s["wide"]) * k, "pageH": num(&s["tall"]) * k, "title": if title.is_empty() { text(&s["title"]) } else { &title }});
                if logins != space {
                    c["logins"] = json!(logins);
                }
                c
            });
            st.picture_now(&c.clone(), Box::new(move |st, r| {
                let p = match r {
                    Ok(p) => p,
                    Err(e) if e == "lost" => return said(st, Err("not kept: that piece isn't there on a fresh load of the page (it may need a click or a search first). Go to an address that shows it straight away, or name another part".into())),
                    Err(_) => return said(st, Err("not kept: the page didn't load a second time for its picture".into())),
                };
                if !st.cuttings_on() {
                    return said(st, Err("the person turned Cuttings off".into()));
                }
                let id = id_of(&c);
                let (w, h) = (p.w, p.h);
                match (had.is_some(), st.cutting_mut(&id)) {
                    // (Taken away while its page loaded: put back would be wrong.)
                    (true, None) => return said(st, Err("it was removed meanwhile".into())),
                    (true, Some(now)) => {
                        (now["at"], now["state"]) = (json!(sys::now()), json!(""));
                        if !title.is_empty() && !text(&now["by"]).is_empty() {
                            now["title"] = json!(title);
                        }
                    }
                    _ => {
                        let mut c = c;
                        (c["at"], c["w"], c["h"], c["edge"]) = (json!(sys::now()), json!(w), json!(h), edges(&p.pixels, w, h));
                        c["size"] = json!((w as f32 + 2.0 * ROOM).clamp(160.0, 440.0));
                        st.cut_place(&mut c);
                        st.cut.all.push(c);
                    }
                }
                st.keep_picture(&id, p, had.is_some());
                st.cut_save();
                st.boards();
                let name = st.cut_name(&id);
                let title = st.cutting(&id).map(|c| text(&c["title"]).to_string()).unwrap_or_default();
                let board = st.cut_space_name(space);
                if had.is_none() {
                    // A word to the person, on the page they're on.
                    if let Some(tab) = st.focused_id() {
                        st.note(tab, SCISSORS, &format!("{agent} put \u{201C}{title}\u{201D} on {board}\u{2019}s board"));
                    }
                }
                let mut out = format!("{name} \u{201C}{title}\u{201D} {} \u{201C}{board}\u{201D}\u{2019}s board, {w:.0}\u{D7}{h:.0}", if had.is_some() { "was already there: brought up to date on" } else { "is on" });
                if num(&s["many"]) > 1.0 {
                    out += &format!("\nnote: {:.0} things match; this is the first", num(&s["many"]));
                }
                let says = text(&s["says"]);
                if !says.is_empty() {
                    out += &format!("\n<<page {name}>>\n{says}\n<</page {name}>>");
                }
                said(st, Ok(out));
            }));
        });
    }

    /// What's on the boards: agents' own pieces, and the person's too when agents may use all their
    /// pages.
    pub fn agent_cuttings(&mut self) -> String {
        if !self.cuttings_on() {
            return Self::CUT_OFF.into();
        }
        let all = self.core.settings().0.agent_pages == 2;
        let (mut lines, mut theirs) = (vec![], 0);
        for c in self.cut.all.clone() {
            let agents = !text(&c["by"]).is_empty();
            if !agents && !all {
                theirs += 1;
                continue;
            }
            let state = match text(&c["state"]) {
                "" => "",
                "lost" => " \u{B7} not on the page any more",
                _ => " \u{B7} couldn't update",
            };
            let name = self.cut_name(text(&c["id"]));
            let board = self.cut_space_name(c["space"].as_u64().unwrap_or(0));
            let whose = if agents { "" } else { " (the person's)" };
            lines.push(format!("{name} {} \u{B7} {} \u{B7} on \u{201C}{board}\u{201D} \u{B7} {}{state}{whose}", text(&c["title"]), text(&c["url"]), ago(c["at"].as_f64().unwrap_or(0.0))));
        }
        if theirs > 0 {
            lines.push(format!("and {theirs} of the person's own"));
        }
        if lines.is_empty() { "nothing on the boards (tsubasa cut <ref | selector | words>)".into() } else { lines.join("\n") }
    }

    pub fn agent_uncut(&mut self, name: &str) -> Result<String, String> {
        if name.is_empty() {
            return Err("uncut <c1> (tsubasa cuttings)".into());
        }
        let n = name.to_lowercase().strip_prefix('c').and_then(|n| n.parse::<u64>().ok());
        let Some(c) = self.cut.all.iter().find(|c| n.is_some() && c["n"].as_u64() == n).cloned() else { return Err("no such piece (tsubasa cuttings)".into()) };
        if text(&c["by"]).is_empty() {
            return Err("that's the person's own: only they take it away".into());
        }
        let id = id_of(&c);
        self.cut.all.retain(|o| o["id"] != id.as_str());
        self.cut.queue.retain(|q| *q != id);
        self.cut_forget_files(&id);
        self.cut_save();
        self.boards();
        Ok(format!("took \u{201C}{}\u{201D} off the board", text(&c["title"])))
    }

    /// For the tests: does `act` to the first of them, and says how they are.
    pub fn cut_test(&mut self, act: &str) -> String {
        let first = self.cut.all.first().map(id_of).unwrap_or_default();
        match act {
            "open" => self.cut_open(key_of(&first)),
            "remove" => self.cut_remove(&first),
            "undo" => self.cut_undo(),
            "update" => self.bring_up_to_date(0.0),
            _ => {}
        }
        let room = self.cut_room();
        let cards: Vec<String> = self
            .cut
            .all
            .iter()
            .map(|c| {
                let f = frame_of(c, room);
                let state = if text(&c["state"]).is_empty() { "ok" } else { text(&c["state"]) };
                let busy = if self.cut.busy.contains(text(&c["id"])) { " busy" } else { "" };
                let landing = if self.cut.landing.as_ref().is_some_and(|l| c["id"] == l.id.as_str()) { " landing" } else { "" };
                format!("{} {}x{} at {},{} {}x{} {state}{busy}{landing}", text(&c["title"]), num(&c["w"]), num(&c["h"]), f.x, f.y, f.w, f.h)
            })
            .collect();
        format!("{}{}: {}", if self.cut.at { "at the board, " } else { "" }, cards.len(), cards.join(" | "))
    }
}

fn new_id() -> String {
    let b = sys::random_bytes(16).unwrap_or_else(|| ui::key(&format!("{:?}", Instant::now())).to_le_bytes().repeat(2));
    b.iter().map(|b| format!("{b:02x}")).collect()
}

// --- Drawing ---

/// The board, on the wallpaper: before everything else that's over the pages.
pub fn draw(st: &mut State) {
    let on = st.cut.folder.is_some() && st.cuttings_on();
    let seen = st.core.board().filter(|(r, _)| on && r.x + r.w > 0.0 && r.x < st.w);
    st.cuttings_at(seen.is_some_and(|b| b.1));
    let Some((board, _)) = seen else { return };
    let (bx, by) = (board.x.round(), board.y);
    let room = st.cut_room();
    let title = R::new(bx + 18.0, by + 14.0, 200.0, 26.0);
    shaded(st, "Cuttings", title, 20.0);
    let space = st.cut_space();
    let landing = st.cut.landing.as_ref().map(|l| l.id.clone()).unwrap_or_default();
    for c in st.cut.all.clone().iter().filter(|c| c["space"].as_u64() == Some(space) && c["id"] != landing.as_str()) {
        let id = id_of(c);
        let f = frame_of(c, room);
        // On its way there, when the board changes size or it was let go off the grid.
        let mut at = |what: &str, v: f32| st.ease(key_of(&format!("cut/{what}/{id}")), v, 20.0);
        let (x, y, w) = (at("x", f.x), at("y", f.y), at("w", f.w));
        card(st, c, R::new(bx + x, by + y, w, if w == f.w { f.h } else { laid(c, w).1 + CAPTION }), true);
    }
    // One just removed goes, and may come back for a while.
    if let Some((c, since)) = st.cut.removed.clone().filter(|r| r.0["space"].as_u64() == Some(space)) {
        let p = since.elapsed().as_secs_f32() / 0.2;
        if p < 1.0 {
            st.drew_moving = true;
            let f = frame_of(&c, room);
            let r = R::new(bx + f.x, by + f.y, f.w, f.h);
            st.g.push_fade(R::new(0.0, 0.0, st.w, st.h), 1.0 - p);
            st.g.zoom(1.0 - 0.12 * p, r.cx(), r.cy());
            card(st, &c, r, false);
            st.g.zoom(1.0, 0.0, 0.0);
            st.g.pop_layer();
        }
        let word = "Undo Remove";
        let r = R::new(bx + 128.0, by + 13.0, st.g.text_w(word, Font::Semi, 12.0) + 26.0, 28.0);
        let h = ui::act(st, r, "cut/undo", |st| st.cut_undo());
        st.g.round(r, 14.0, if ui::hover(st, h) { C(0.24, 0.24, 0.24, 0.9) } else { C(0.12, 0.12, 0.12, 0.8) });
        st.g.text(word, r, Font::Semi, 12.0, C::WHITE, Align::Center);
    }
}

/// White words over a wallpaper of any kind.
fn shaded(st: &State, words: &str, r: R, size: f32) {
    for (dx, dy, a) in [(0.0, 1.0, 0.28), (1.0, 0.0, 0.16), (-1.0, 0.0, 0.16), (0.0, 2.0, 0.12), (0.0, -1.0, 0.12)] {
        st.g.text(words, R::new(r.x + dx, r.y + dy, r.w, r.h), Font::Bold, size, C::black(a), Align::Left);
    }
    st.g.text(words, r, Font::Bold, size, C::WHITE, Align::Left);
}

fn card(st: &mut State, c: &Value, r: R, live: bool) {
    let id = id_of(c);
    let k = key_of(&id);
    let url = text(&c["url"]).to_string();
    let site = host_of(&url);
    let (busy, lost) = (st.cut.busy.contains(&id), c["state"] == "lost");
    // Lifted while it's moved.
    let up = st.cut.held.as_ref().is_some_and(|h| h.id == id && h.moved && !h.corner);
    let lift = if live { st.ease(key_of(&format!("cut/up/{id}")), if up { 1.0 } else { 0.0 }, 16.0) } else { 0.0 };
    for i in 1..=7 {
        let f = i as f32 * (2.0 + 1.5 * lift);
        st.g.round(R::new(r.x - f, r.y - f + 5.0 + 3.0 * lift, r.w + 2.0 * f, r.h + 2.0 * f), 12.0 + f, C::black(0.034 + 0.012 * lift));
    }
    // Its page's own colour round it; under it its own words, on a dark strip, to be read over any
    // wallpaper.
    let bg = c["edge"]["bg"].as_array().filter(|b| b.len() == 3).map(|b| C(num(&b[0]) / 255.0, num(&b[1]) / 255.0, num(&b[2]) / 255.0, 1.0));
    st.g.round(r, 12.0, bg.unwrap_or(C(0.12, 0.12, 0.12, 0.94)));
    st.g.push_round_clip(r, 12.0);
    if st.cut_picture(&id) {
        let p = laid(c, r.w).0;
        let to = R::new(r.x + p.x, r.y + p.y, p.w, p.h);
        let a = if lost { 0.45 } else { 1.0 };
        let pic = &st.cut.pictures[&id];
        let new = pic.was.as_ref().map_or(1.0, |_| (pic.since.elapsed().as_secs_f32() / 0.35).min(1.0));
        if let Some(was) = pic.was.as_ref().filter(|_| new < 1.0) {
            st.g.draw_fine(was, to, a);
        }
        st.g.draw_fine(&pic.now, to, a * new);
        st.drew_moving |= new < 1.0;
    }
    let foot = R::new(r.x, r.bottom() - CAPTION, r.w, CAPTION);
    st.g.fill(foot, C(0.12, 0.12, 0.12, 0.96));
    st.g.pop_layer();
    st.g.stroke_round(r.inset(0.5, 0.5), 11.5, C::white(0.18), 1.0);

    let at = c["at"].as_f64().unwrap_or(0.0);
    let when = if busy {
        "updating\u{2026}".into()
    } else if lost {
        "not on the page any more".into()
    } else if c["state"] == "load" {
        format!("couldn\u{2019}t update \u{B7} {}", ago(at))
    } else {
        ago(at)
    };
    let mut ink = if lost { C(1.0, 0.72, 0.3, 1.0) } else { C::white(0.6) };
    if busy && live && !sys::calm() {
        ink.3 *= 0.675 + 0.325 * (st.started.elapsed().as_secs_f32() * std::f32::consts::PI / 0.7).cos();
        st.drew_moving = true;
    }
    let ww = (st.g.text_w(&when, Font::Ui, 11.0) + 2.0).min(r.w * 0.62);
    let title = if text(&c["title"]).is_empty() { site.clone() } else { text(&c["title"]).to_string() };
    let icon = st.site_icon(&url);
    let letter = site.chars().next().map(|c| c.to_uppercase().to_string()).unwrap_or_default();
    if live {
        st.hits.push((r, Hit::Card(k)));
        let by = text(&c["by"]);
        let who = if by.is_empty() { String::new() } else { format!("{by} put this here. ") };
        st.ui.tips.insert(k, format!("{who}Click for its page. Drag to move it, its corner to resize it. Right-click for more."));
        st.hits.push((R::new(r.right() - 20.0, r.bottom() - 20.0, 20.0, 20.0), Hit::CardCorner(k)));
        if matches!(st.hover, Hit::Card(h) | Hit::CardCorner(h) if h == k) {
            // Three lines in the corner to pull it by.
            for i in 1..=2 {
                let d = i as f32 * 3.5 + 2.0;
                st.g.line(r.right() - d - 2.0, r.bottom() - 4.0, r.right() - 4.0, r.bottom() - d - 2.0, C::white(0.45), 1.0);
            }
        }
    }
    crate::draw::fav_tile(st, R::new(foot.x + 12.0, foot.y + 7.0, 14.0, 14.0), &letter, Rgb { r: 0.45, g: 0.47, b: 0.55 }, icon.as_ref(), 1.0);
    let tr = R::new(foot.x + 32.0, foot.y + 6.0, (r.w - 32.0 - ww - 20.0).max(0.0), 16.0);
    let renaming = live && st.cut.renaming == id;
    if renaming && st.ui.field == Some(key_of(RENAME)) {
        let f = R::new(tr.x - 4.0, foot.y + 3.0, r.w - 32.0 - 8.0, CAPTION - 6.0);
        st.g.round(f, 6.0, C::white(0.14));
        ui::bare_edit(st, f.inset(4.0, 0.0), RENAME, None, "Name", 11.5, None, Some(Rc::new(move |st, name| {
            st.cut.renaming.clear();
            let name = name.trim();
            if let Some(c) = st.cutting_mut(&id).filter(|_| !name.is_empty()) {
                (c["title"], c["named"]) = (json!(name), json!(true));
                st.cut_save();
            }
            st.ui_blur();
        })));
        return;
    }
    if renaming {
        st.cut.renaming.clear();
    }
    st.g.text(&title, tr, Font::Semi, 11.5, C::white(0.94), Align::Left);
    st.g.text(&when, R::new(r.right() - ww - 12.0, foot.y + 6.0, ww, 16.0), Font::Ui, 11.0, ink, Align::Right);
}

/// A piece just cut lifts off the page and goes to its place, as the strip goes to the board.
pub fn draw_landing(st: &mut State) {
    let Some(l) = st.cut.landing.as_ref() else { return };
    let (id, from, t) = (l.id.clone(), l.from, l.since.elapsed().as_secs_f32());
    let (lift, fly) = if sys::calm() { (0.0, 0.0) } else { (0.16f32, 0.62f32) };
    st.drew_moving = true;
    let land = |st: &mut State| {
        st.cut.landing = None;
        if st.cutting(&id).is_some_and(|c| c["at"].as_f64() == Some(0.0)) {
            st.cut_update(&id);
        }
    };
    if t >= lift && !l.gone {
        if !st.core.show_board() {
            return land(st);
        }
        if let Some(l) = st.cut.landing.as_mut() {
            l.gone = true;
        }
    }
    let raised = from.inset(-from.w * 0.02, -from.h * 0.02);
    let mix = |a: R, b: R, p: f32| R::new(a.x + (b.x - a.x) * p, a.y + (b.y - a.y) * p, a.w + (b.w - a.w) * p, a.h + (b.h - a.h) * p);
    let r = if t < lift {
        mix(from, raised, 1.0 - (1.0 - t / lift).powi(2))
    } else {
        let p = if fly > 0.0 { ((t - lift) / fly).min(1.0) } else { 1.0 };
        let (Some(c), Some((b, _))) = (st.cutting(&id).cloned(), st.core.board()) else { return land(st) };
        let f = frame_of(&c, st.cut_room());
        let p_in = laid(&c, f.w).0;
        // Where the board will be, once the strip is at it.
        let to = R::new(st.look.pad + f.x + p_in.x, b.y + f.y + p_in.y, p_in.w, p_in.h);
        if p >= 1.0 {
            land(st);
        }
        mix(raised, to, 1.0 - (1.0 - p).powi(4))
    };
    for i in 1..=8 {
        let f = i as f32 * 3.0;
        st.g.round(R::new(r.x - f, r.y - f + 8.0, r.w + 2.0 * f, r.h + 2.0 * f), 8.0 + f, C::black(0.045));
    }
    if let Some(p) = st.cut.pictures.get(&id) {
        st.g.push_round_clip(r, 8.0);
        st.g.draw_bitmap(&p.now, r, 1.0, false);
        st.g.pop_layer();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn picture(w: u32, h: u32, f: impl Fn(u32, u32) -> [u8; 3]) -> Pixels {
        let px = (0..h).flat_map(|y| (0..w).map(move |x| (x, y))).flat_map(|(x, y)| { let [r, g, b] = f(x, y); [b, g, r, 255] }).collect();
        (px, w, h)
    }

    #[test]
    fn a_piece_cut_tight_gets_its_pages_colour_and_a_photo_none() {
        // Words 4 points from the left and 10 from the top, on cream (at 1.5 pixels a point).
        let tight = picture(300, 150, |x, y| if (6..240).contains(&x) && (15..120).contains(&y) { [20, 20, 20] } else { [250, 240, 220] });
        let e = edges(&tight, 200.0, 100.0);
        assert_eq!(e["bg"], json!([250, 240, 220]));
        assert_eq!((e["x"].as_i64(), e["t"].as_i64(), e["b"].as_i64()), (Some(4), Some(10), Some(20)));
        let photo = picture(200, 100, |x, y| [(x * 7 % 256) as u8, (y * 13 % 256) as u8, ((x + y) * 5 % 256) as u8]);
        assert_eq!(edges(&photo, 200.0, 100.0), json!(0));
    }

    #[test]
    fn cards_keep_their_shape_and_stay_on_the_board() {
        let c = json!({"w": 400, "h": 200, "size": 300, "x": 5000, "y": -40, "edge": 0});
        let f = frame_of(&c, (800.0, 600.0));
        assert_eq!((f.w, f.h), (300.0, 150.0 + CAPTION));
        assert_eq!((f.right(), f.y), (788.0, TOP));
        // One too tall for it is made to fit.
        let tall = json!({"w": 200, "h": 2000, "size": 400, "x": 0, "y": 0, "edge": 0});
        let f = frame_of(&tall, (800.0, 1600.0));
        assert!(f.bottom() <= 1600.0 && f.w >= 120.0 && f.w < 400.0);
    }

    #[test]
    fn a_new_one_takes_a_free_place() {
        let mut others: Vec<Value> = vec![];
        for i in 0..5 {
            let mut c = json!({"id": i.to_string(), "w": 300, "h": 120, "size": 300, "edge": 0});
            find_place(&mut c, &others, (1100.0, 700.0));
            let f = frame_of(&c, (1100.0, 700.0));
            for o in &others {
                let t = frame_of(o, (1100.0, 700.0));
                assert!(t.right() <= f.x || f.right() <= t.x || t.bottom() <= f.y || f.bottom() <= t.y);
            }
            others.push(c);
        }
    }

    #[test]
    fn a_part_is_taken_out_whole() {
        let p = picture(10, 6, |x, y| [x as u8, y as u8, 9]);
        let (px, w, h) = part_of(&p, 7.0, 2.0, 10.0, 3.0).unwrap();
        assert_eq!((w, h, px.len()), (3, 3, 36));
        assert_eq!(&px[..4], &[9, 2, 7, 255]);
        assert!(part_of(&p, 20.0, 0.0, 4.0, 4.0).is_none());
    }
}
