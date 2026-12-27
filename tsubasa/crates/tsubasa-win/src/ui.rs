//! Controls the larger surfaces are built of (settings, the site card, downloads...): each is drawn
//! where it's asked for and carries what it does as a closure, found again by its key when it's
//! clicked. Text fields, sliders and scrolling live here too, and native menus that run with the
//! window's state free (tabs come and go while one is open).

use std::collections::HashMap;
use std::rc::Rc;
use std::time::Instant;

use windows::Win32::Foundation::{LPARAM, POINT, WPARAM};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::PCWSTR;

use crate::field::{Edit, Field};
use crate::gfx::{Align, C, Font, R};
use crate::sys;
use crate::win::{Focus, Hit, State};

pub type Act = Rc<dyn Fn(&mut State)>;
pub type ActOn<T> = Rc<dyn Fn(&mut State, T)>;

/// A control's key: its name, hashed.
pub fn key(name: &str) -> u64 {
    let mut h = 0xcbf2_9ce4_8422_2325u64;
    for b in name.bytes() {
        h = (h ^ b as u64).wrapping_mul(0x100_0000_01b3);
    }
    h
}

/// An item of a native menu.
#[derive(Clone, Default)]
pub struct Item {
    pub title: String,
    pub act: Option<Act>,
    pub on: bool,
    pub off: bool,
    pub sub: Vec<Item>,
    /// The key that does the same ("Ctrl+Shift+Left"), shown at the right.
    pub keys: &'static str,
}

impl Item {
    pub fn new(title: impl Into<String>, act: impl Fn(&mut State) + 'static) -> Item { Item { title: title.into(), act: Some(Rc::new(act)), ..Item::default() } }
    pub fn line() -> Item { Item::default() }
    pub fn sub(title: impl Into<String>, sub: Vec<Item>) -> Item { Item { title: title.into(), sub, ..Item::default() } }
    /// Words that do nothing ("None running").
    pub fn note(title: impl Into<String>) -> Item { Item { title: title.into(), off: true, ..Item::default() } }
    pub fn checked(mut self, on: bool) -> Item {
        self.on = on;
        self
    }
    pub fn enabled(mut self, yes: bool) -> Item {
        self.off = !yes;
        self
    }
    pub fn keyed(mut self, keys: &'static str) -> Item {
        self.keys = keys;
        self
    }
}

/// A question over everything, with a yes and a Cancel (the Mac's alert sheets).
#[derive(Clone)]
pub struct Ask {
    pub title: String,
    pub detail: String,
    pub yes: String,
    pub danger: bool,
    pub act: Act,
    /// What Cancel (or Esc) does, and its words when they're others.
    pub no: Option<Act>,
    pub no_words: String,
    /// Text to look over, as it is, in a box of its own.
    pub report: String,
    /// A third answer, at the left.
    pub also: Option<(String, Act)>,
}

impl Default for Ask {
    fn default() -> Ask { Ask { title: String::new(), detail: String::new(), yes: String::new(), danger: false, act: Rc::new(|_| {}), no: None, no_words: String::new(), report: String::new(), also: None } }
}

/// One of Windows' file dialogs, shown once the state is free.
#[derive(Clone)]
pub struct Dialog {
    pub save: bool,
    /// The kind's name, or (saving) the file's.
    pub name: String,
    pub pattern: &'static str,
    pub done: ActOn<String>,
}

/// A scrolling part's bar: where its thumb is, and when it last moved.
struct Bar {
    of: u64,
    at: f32,
    max: f32,
    track: R,
    y: f32,
    h: f32,
    /// How far down the thumb it was taken.
    grip: f32,
    moved: Instant,
    frame: u64,
    due: bool,
}

struct Slide {
    r: R,
    act: ActOn<f32>,
}

#[derive(Clone)]
struct EditAct {
    /// Each change as it's typed.
    live: Option<ActOn<String>>,
    /// Enter, or the keyboard going elsewhere.
    done: Option<ActOn<String>>,
    /// Several lines: Enter makes a new one, or (Shift+Enter then does) hands the text to this.
    lines: Option<Option<ActOn<String>>>,
}

#[derive(Default)]
pub struct Ui {
    acts: HashMap<u64, Act>,
    slides: HashMap<u64, Slide>,
    edits: HashMap<u64, EditAct>,
    /// The edit in use's, kept while its control isn't drawn (a page left with a name half typed).
    editing: Option<EditAct>,
    pub fields: HashMap<u64, Field>,
    pub field: Option<u64>,
    was: String,
    /// The text size each field is drawn at (to find the letter under the pointer).
    sizes: HashMap<u64, f32>,
    /// The fields of several lines: their font, size and width as drawn.
    areas: HashMap<u64, (Font, f32, f32)>,
    /// One whose caret moved: it's scrolled into view as it's drawn.
    reveal: Option<u64>,
    pub scroll: HashMap<u64, f32>,
    /// The scrolling parts' bars, and which frame this is (a part just opened shows its bar a moment).
    bars: HashMap<u64, Bar>,
    frame: u64,
    wheels: Vec<(R, u64, f32)>,
    pub menu: Option<(Vec<Item>, i32, i32)>,
    /// Menus stay where they are for the self test to read, a page it drags stays held, and nothing
    /// leaves the window.
    pub hold: bool,
    pub dialog: Option<Dialog>,
    pub ask: Option<Ask>,
    /// Tooltips: what a control under the pointer says of itself.
    pub tips: HashMap<u64, String>,
    /// The controls that show only a picture.
    pub pictures: HashMap<u64, char>,
    /// Whether a switch is on, or one of several is the one chosen.
    pub states: HashMap<u64, bool>,
}

impl Ui {
    /// The frame's controls are registered afresh as they're drawn.
    pub fn begin(&mut self) {
        self.frame += 1;
        self.acts.clear();
        self.slides.clear();
        self.edits.clear();
        self.wheels.clear();
        self.sizes.clear();
        self.areas.clear();
        self.tips.clear();
        self.states.clear();
        self.pictures.clear();
    }
    pub fn text(&self, name: &str) -> String { self.fields.get(&key(name)).map(|f| f.text()).unwrap_or_default() }
    pub fn set_text(&mut self, name: &str, text: &str) { self.fields.entry(key(name)).or_default().set(text, false) }
}

impl State {
    // --- Input ---

    pub fn ui_click(&mut self, k: u64) {
        if let Some(a) = self.ui.acts.get(&k).cloned() {
            a(self);
        }
    }

    pub fn ui_slide(&mut self, k: u64, x: f32) {
        let (y, start) = (self.pointer.1, self.pointer == self.press_at);
        if let Some(b) = self.ui.bars.get_mut(&k) {
            if start {
                // (Beside the thumb: it comes to the pointer.)
                b.grip = if (b.y..b.y + b.h).contains(&y) { y - b.y } else { b.h / 2.0 };
            }
            let to = ((y - b.grip - b.track.y) / (b.track.h - b.h).max(1.0)).clamp(0.0, 1.0) * b.max;
            self.ui.scroll.insert(b.of, to);
            return;
        }
        let Some(s) = self.ui.slides.get(&k) else { return };
        let v = ((x - s.r.x) / s.r.w.max(1.0)).clamp(0.0, 1.0);
        let act = s.act.clone();
        act(self, v);
    }

    /// The wheel over a scrolling part: true when it's one's.
    pub fn ui_wheel(&mut self, x: f32, y: f32, dy: f32) -> bool {
        let Some((_, k, max)) = self.ui.wheels.iter().rev().find(|(r, ..)| r.contains(x, y)).copied() else { return false };
        let v = self.ui.scroll.entry(k).or_insert(0.0);
        *v = (*v - dy * 64.0).clamp(0.0, max);
        true
    }

    /// The keyboard into a field.
    pub fn ui_focus(&mut self, k: u64) {
        if self.ui.field == Some(k) {
            return;
        }
        self.ui_blur();
        self.ui.field = Some(k);
        self.ui.editing = self.ui.edits.get(&k).cloned();
        self.ui.was = self.ui.fields.get(&k).map(|f| f.text()).unwrap_or_default();
        self.focus = Focus::Ui;
        unsafe {
            let _ = SetFocus(Some(self.hwnd));
        }
    }

    /// The field in use is done with: what it does with its text, if it changed.
    pub fn ui_blur(&mut self) {
        let Some(k) = self.ui.field.take() else { return };
        let edit = self.ui.editing.take();
        let text = self.ui.fields.get(&k).map(|f| f.text()).unwrap_or_default();
        if text != self.ui.was {
            if let Some(d) = edit.and_then(|e| e.done) {
                d(self, text);
            }
        }
        if self.focus == Focus::Ui {
            self.focus = Focus::Page;
        }
    }

    pub fn ui_place(&mut self, k: u64, x: f32, extend: bool) {
        let Some((r, _)) = self.hits.iter().find(|(_, h)| *h == Hit::Edit(k)).copied() else { return };
        if let Some((font, size, w)) = self.ui.areas.get(&k).copied() {
            let y = self.pointer.1 - r.y - 8.0 + self.ui.scroll.get(&k).copied().unwrap_or(0.0);
            if let Some(f) = self.ui.fields.get_mut(&k) {
                let i = area_index(&self.g, f, font, size, w, x - r.x - 10.0, y);
                f.place(i, extend);
            }
            return;
        }
        let size = self.ui.sizes.get(&k).copied().unwrap_or(13.0);
        let Some(f) = self.ui.fields.get(&k) else { return };
        let i = crate::win::index_at(&self.g, f, r, size, x);
        if let Some(f) = self.ui.fields.get_mut(&k) {
            f.place(i, extend);
        }
    }

    pub fn ui_char(&mut self, s: &str) {
        let Some(k) = self.ui.field else { return };
        self.ui.reveal = Some(k);
        let edit = self.ui.fields.entry(k).or_default().insert(s);
        self.ui_changed(k, edit);
    }

    fn ui_changed(&mut self, k: u64, edit: Edit) {
        if let Edit::Changed = edit {
            if let Some(l) = self.ui.editing.clone().and_then(|e| e.live) {
                let text = self.ui.fields.get(&k).map(|f| f.text()).unwrap_or_default();
                l(self, text);
            }
        }
    }

    /// A key while a field has the keyboard: true when it's the field's.
    pub fn ui_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool) -> bool {
        let Some(k) = self.ui.field else { return false };
        let hwnd = self.hwnd;
        if let Some(lines) = self.ui.editing.as_ref().and_then(|e| e.lines.clone()) {
            return self.area_key(k, lines, v, ctrl, shift);
        }
        match v {
            VK_ESCAPE => {
                // As it was.
                let was = self.ui.was.clone();
                self.ui.fields.entry(k).or_default().set(&was, false);
                if let Some(l) = self.ui.editing.clone().and_then(|e| e.live) {
                    l(self, was);
                }
                self.ui_blur();
                return true;
            }
            VK_RETURN | VK_TAB => {
                let text = self.ui.fields.get(&k).map(|f| f.text()).unwrap_or_default();
                if let Some(d) = self.ui.editing.clone().and_then(|e| e.done) {
                    self.ui.was = text.clone();
                    d(self, text);
                }
                return true;
            }
            _ => {}
        }
        let f = self.ui.fields.entry(k).or_default();
        let edit = match v {
            VK_BACK => f.backspace(ctrl),
            VK_DELETE => f.delete(ctrl),
            VK_LEFT => f.step(-1, ctrl, shift),
            VK_RIGHT => f.step(1, ctrl, shift),
            VK_HOME => f.home(shift),
            VK_END => f.end(shift),
            VK_A if ctrl => f.select_all(),
            VK_C if ctrl => {
                if f.has_selection() {
                    sys::set_clipboard_text(hwnd, &f.selected());
                }
                Edit::None
            }
            VK_X if ctrl => match f.cut() {
                Some(t) => {
                    sys::set_clipboard_text(hwnd, &t);
                    Edit::Changed
                }
                None => Edit::None,
            },
            VK_V if ctrl => match sys::clipboard_text(hwnd) {
                Some(t) => f.insert(&t.replace(['\r', '\n'], " ")),
                None => Edit::None,
            },
            _ => return !ctrl,
        };
        self.ui_changed(k, edit);
        true
    }

    /// A key in a field of several lines.
    fn area_key(&mut self, k: u64, send: Option<ActOn<String>>, v: VIRTUAL_KEY, ctrl: bool, shift: bool) -> bool {
        let hwnd = self.hwnd;
        self.ui.reveal = Some(k);
        if v == VK_ESCAPE {
            self.ui_blur();
            return true;
        }
        if let (VK_RETURN, false, Some(s)) = (v, shift, send) {
            let text = self.ui.fields.get(&k).map(|f| f.text()).unwrap_or_default();
            s(self, text);
            return true;
        }
        let (font, size, w) = self.ui.areas.get(&k).copied().unwrap_or((Font::Ui, 13.0, 300.0));
        let f = self.ui.fields.entry(k).or_default();
        // To a place in the text: a line up or down, or a line's start or end.
        let go = |g: &crate::gfx::Gfx, f: &mut Field, key: VIRTUAL_KEY| {
            let (x, y, h) = area_caret(g, f, font, size, w, f.caret);
            let (x, y) = match key {
                VK_UP => (x, y - h * 0.5),
                VK_DOWN => (x, y + h * 1.5),
                VK_HOME => (-10.0, y + h * 0.5),
                _ => (100_000.0, y + h * 0.5),
            };
            let i = if y < 0.0 { 0 } else { area_index(g, f, font, size, w, x, y) };
            f.place(i, shift);
            Edit::Moved
        };
        let edit = match v {
            VK_RETURN => f.insert_lines("\n"),
            VK_TAB => f.insert_lines("  "),
            VK_UP | VK_DOWN => go(&self.g, f, v),
            VK_HOME | VK_END if !ctrl => go(&self.g, f, v),
            VK_HOME => f.home(shift),
            VK_END => f.end(shift),
            VK_BACK => f.backspace(ctrl),
            VK_DELETE => f.delete(ctrl),
            VK_LEFT => f.step(-1, ctrl, shift),
            VK_RIGHT => f.step(1, ctrl, shift),
            VK_A if ctrl => f.select_all(),
            VK_C if ctrl => {
                if f.has_selection() {
                    sys::set_clipboard_text(hwnd, &f.selected());
                }
                Edit::None
            }
            VK_X if ctrl => match f.cut() {
                Some(t) => {
                    sys::set_clipboard_text(hwnd, &t);
                    Edit::Changed
                }
                None => Edit::None,
            },
            VK_V if ctrl => sys::clipboard_text(hwnd).map_or(Edit::None, |t| f.insert_lines(&t)),
            _ => return !ctrl,
        };
        self.ui_changed(k, edit);
        true
    }

    // --- Menus ---

    /// A native menu at a screen point: shown once the state is free.
    pub fn popup(&mut self, items: Vec<Item>, sx: i32, sy: i32) {
        self.ui.menu = Some((items, sx, sy));
        unsafe {
            let _ = PostMessageW(Some(self.hwnd), crate::win::WM_MENU, WPARAM(0), LPARAM(0));
        }
    }

    /// The same under a control.
    pub fn popup_under(&mut self, items: Vec<Item>, r: R) {
        let mut p = POINT { x: self.px(r.x), y: self.px(r.bottom() + 4.0) };
        unsafe {
            let _ = windows::Win32::Graphics::Gdi::ClientToScreen(self.hwnd, &mut p);
        }
        self.popup(items, p.x, p.y);
    }

    pub fn ask(&mut self, ask: Ask) { self.ui.ask = Some(ask); }

    fn show_dialog(&mut self, d: Dialog) {
        self.ui.dialog = Some(d);
        unsafe {
            let _ = PostMessageW(Some(self.hwnd), crate::win::WM_MENU, WPARAM(0), LPARAM(0));
        }
    }

    /// A file of the person's ("Images", "*.png;*.jpg"): `done` gets its path, if one's chosen.
    pub fn choose_file(&mut self, name: &str, pattern: &'static str, done: impl Fn(&mut State, String) + 'static) {
        self.show_dialog(Dialog { save: false, name: name.into(), pattern, done: Rc::new(done) });
    }

    /// Where to save a file called `name`.
    pub fn save_file(&mut self, name: &str, pattern: &'static str, done: impl Fn(&mut State, String) + 'static) {
        self.show_dialog(Dialog { save: true, name: name.into(), pattern, done: Rc::new(done) });
    }
}

/// Shows a file dialog (the state isn't borrowed): the path chosen.
pub fn run_dialog(hwnd: windows::Win32::Foundation::HWND, d: &Dialog) -> Option<String> {
    use windows::Win32::UI::Controls::Dialogs::*;
    use windows::core::PWSTR;
    let mut buf = vec![0u16; 4096];
    if d.save {
        for (b, u) in buf.iter_mut().zip(d.name.encode_utf16()) {
            *b = u;
        }
    }
    let kind = if d.save { "Files" } else { &d.name };
    let filter: Vec<u16> = format!("{kind}\0{}\0All files\0*.*\0\0", d.pattern).encode_utf16().collect();
    let ext: Vec<u16> = sys::wide(d.pattern.trim_start_matches("*."));
    let mut o = OPENFILENAMEW {
        lStructSize: std::mem::size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: hwnd,
        lpstrFilter: PCWSTR(filter.as_ptr()),
        lpstrFile: PWSTR(buf.as_mut_ptr()),
        nMaxFile: buf.len() as u32,
        lpstrDefExt: if d.save { PCWSTR(ext.as_ptr()) } else { PCWSTR::null() },
        Flags: if d.save { OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR } else { OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR },
        ..Default::default()
    };
    unsafe { if d.save { GetSaveFileNameW(&mut o) } else { GetOpenFileNameW(&mut o) } }.as_bool().then(|| sys::from_wide(&buf))
}

/// Shows a menu (the state isn't borrowed) and returns what was picked.
pub fn track(hwnd: windows::Win32::Foundation::HWND, items: &[Item], sx: i32, sy: i32) -> Option<Act> {
    fn build(items: &[Item], acts: &mut Vec<Act>) -> Option<HMENU> {
        unsafe {
            let menu = CreatePopupMenu().ok()?;
            for it in items {
                if it.title.is_empty() {
                    let _ = AppendMenuW(menu, MF_SEPARATOR, 0, PCWSTR::null());
                    continue;
                }
                // An & in a title is a letter, not a shortcut's mark.
                let mut title = it.title.replace('&', "&&");
                if !it.keys.is_empty() {
                    title = format!("{title}\t{}", it.keys);
                }
                let w = sys::wide(&title);
                let mut flags = MF_STRING;
                if it.on {
                    flags |= MF_CHECKED;
                }
                if it.off {
                    flags |= MF_GRAYED;
                }
                if !it.sub.is_empty() {
                    if let Some(sub) = build(&it.sub, acts) {
                        let _ = AppendMenuW(menu, flags | MF_POPUP, sub.0 as usize, PCWSTR(w.as_ptr()));
                    }
                    continue;
                }
                let id = match &it.act {
                    Some(a) => {
                        acts.push(a.clone());
                        acts.len()
                    }
                    None => 0,
                };
                let _ = AppendMenuW(menu, flags, id, PCWSTR(w.as_ptr()));
            }
            Some(menu)
        }
    }
    let mut acts = vec![];
    let menu = build(items, &mut acts)?;
    unsafe {
        let cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, sx, sy, Some(0), hwnd, None).0 as usize;
        let _ = DestroyMenu(menu);
        (cmd > 0).then(|| acts.get(cmd - 1).cloned()).flatten()
    }
}

// --- Drawing ---

/// `r` does `act` when clicked; its hit.
pub fn act(st: &mut State, r: R, name: &str, act: impl Fn(&mut State) + 'static) -> Hit { act_rc(st, r, name, Rc::new(act)) }

pub fn act_rc(st: &mut State, r: R, name: &str, act: Act) -> Hit {
    let k = key(name);
    st.ui.acts.insert(k, act);
    st.hits.push((r, Hit::Act(k)));
    Hit::Act(k)
}

/// What a control says of itself after a moment under the pointer.
pub fn tip(st: &mut State, h: Hit, text: impl Into<String>) {
    if let Hit::Act(k) = h {
        st.ui.tips.insert(k, text.into());
    }
}

pub fn hover(st: &State, h: Hit) -> bool { st.hover == h && !matches!(st.pressed, Hit::Slide(_)) }

/// A filled button, as wide as its words want: (its width).
pub fn button_w(st: &State, label: &str) -> f32 { st.g.text_w(label, Font::Medium, 12.0) + 24.0 }

pub fn button(st: &mut State, r: R, name: &str, label: &str, enabled: bool, f: Act) {
    let a = if enabled { 1.0 } else { 0.4 };
    let h = if enabled { act_rc(st, r, name, f) } else { Hit::None };
    let k = if enabled { st.lit(h) } else { 0.0 };
    let z = crate::draw::press(st, r, h, 0.96);
    st.g.round(r, r.h / 2.0, C::white((0.10 + 0.08 * k) * a));
    st.g.stroke_round(r.inset(0.25, 0.25), r.h / 2.0, C::white(0.08 * a), 0.5);
    st.g.text(label, r, Font::Medium, 12.0, C::white(0.95 * a), Align::Center);
    st.g.unscale(z);
}

/// The one to press: filled with the accent (or red).
pub fn primary(st: &mut State, r: R, name: &str, label: &str, danger: bool, f: Act) {
    let h = act_rc(st, r, name, f);
    let c = if danger { C(0.86, 0.2, 0.2, 1.0) } else { C::rgb(st.look.accent, 1.0) };
    let k = st.lit(h);
    let z = crate::draw::press(st, r, h, 0.96);
    st.g.round(r, r.h / 2.0, c.a(1.0 - 0.15 * k));
    st.g.text(label, r, Font::Semi, 12.5, if danger { C::WHITE } else { C::rgb(st.look.on_accent, 1.0) }, Align::Center);
    st.g.unscale(z);
}

/// A round button with an icon alone.
pub fn icon_button(st: &mut State, r: R, name: &str, glyph: char, size: f32, ink: C, f: Act) -> Hit {
    let h = act_rc(st, r, name, f);
    st.ui.pictures.insert(key(name), glyph);
    let z = crate::draw::press(st, r, h, 0.92);
    crate::draw::wash(st, r, r.h / 2.0, h, 0.12);
    st.g.icon(glyph, r, size, ink);
    st.g.unscale(z);
    h
}

pub const SWITCH_W: f32 = 34.0;
pub const SWITCH_H: f32 = 20.0;

/// An on/off switch.
pub fn switch(st: &mut State, r: R, name: &str, on: bool, enabled: bool, f: ActOn<bool>) {
    let a = if enabled { 1.0 } else { 0.4 };
    if enabled {
        act(st, r.inset(-4.0, -4.0), name, move |st| f(st, !on));
        st.ui.states.insert(key(name), on);
    }
    // Its knob eases across.
    let at = st.ease(key(name) ^ 0x5157, if on { 1.0 } else { 0.0 }, 18.0);
    st.g.round(r, r.h / 2.0, C::white(0.16 * a * (1.0 - at)));
    st.g.round(r, r.h / 2.0, C::rgb(st.look.accent, a * at));
    let d = r.h - 4.0;
    st.g.circle(r.x + 2.0 + d / 2.0 + (r.w - r.h) * at, r.cy(), d / 2.0, C::white(if enabled { 1.0 } else { 0.7 }));
}

/// How wide a choice is when each of its words has the room it wants.
pub fn choice_w(st: &State, labels: &[String]) -> f32 { labels.iter().map(|l| st.g.text_w(l, Font::Semi, 12.0) + 22.0).sum::<f32>() + 6.0 }

/// A choice of a few in a track, the one picked on a light lens.
pub fn choice(st: &mut State, r: R, name: &str, labels: &[String], cur: usize, f: ActOn<usize>) {
    segments(st, r, name, labels, cur, |st, i, sr| {
        let f = f.clone();
        let part = format!("{name}/{i}");
        let h = act(st, sr, &part, move |st| f(st, i));
        st.ui.states.insert(key(&part), i == cur);
        h
    });
}

/// The same with whatever each part's hit is (the Mac's TsubasaSegments, by its sizes: the lens
/// slides across, a little past and back).
pub fn segments(st: &mut State, r: R, name: &str, labels: &[String], cur: usize, mut hit: impl FnMut(&mut State, usize, R) -> Hit) {
    let size = (r.h * 0.375).clamp(10.5, 12.0);
    st.g.round(r, r.h / 2.0, C::white(0.06));
    // As wide as its words want, or, told how wide to be, in equal parts.
    let n = labels.len().max(1) as f32;
    let own = choice_w(st, labels);
    let ws: Vec<f32> = labels.iter().map(|l| if (r.w - own).abs() < 1.0 { st.g.text_w(l, Font::Semi, 12.0) + 22.0 + (r.w - own) / n } else { (r.w - 6.0) / n }).collect();
    let spans: Vec<(f32, f32)> = ws.iter().scan(3.0, |at, w| {
        let x = *at;
        *at += w;
        Some((x, *w))
    }).collect();
    if let Some((x, w)) = spans.get(cur).copied() {
        let lx = st.glide(key(name) ^ 0x1e4, x, 0.32, crate::motion::OVER);
        let lw = st.glide(key(name) ^ 0x1e5, w, 0.32, crate::motion::OVER);
        let lens = R::new(r.x + lx, r.y + 3.0, lw, r.h - 6.0);
        st.g.round(lens, lens.h / 2.0, C::white(0.19));
        st.g.stroke_round(lens.inset(0.25, 0.25), lens.h / 2.0, C::white(0.16), 0.5);
    }
    for (i, l) in labels.iter().enumerate() {
        let (x, w) = spans[i];
        let sr = R::new(r.x + x, r.y + 3.0, w, r.h - 6.0);
        let h = hit(st, i, sr);
        let z = crate::draw::press(st, sr, h, 0.96);
        crate::draw::wash(st, sr, sr.h / 2.0, h, 0.05);
        st.g.text(l, sr, Font::Semi, size, C::white(if i == cur { 0.98 } else { 0.55 }), Align::Center);
        st.g.unscale(z);
    }
}

/// A pop-up menu's button: what's chosen, and arrows.
pub fn picker_w(st: &State, titles: &[String], cur: usize) -> f32 { titles.get(cur).map_or(40.0, |t| st.g.text_w(t, Font::Ui, 12.0)).min(230.0) + 38.0 }

pub fn picker(st: &mut State, r: R, name: &str, titles: &[String], cur: usize, enabled: bool, f: ActOn<usize>) {
    let a = if enabled { 1.0 } else { 0.4 };
    let mut on = false;
    if enabled {
        let list = titles.to_vec();
        let h = act(st, r, name, move |st| {
            let items = list
                .iter()
                .enumerate()
                .map(|(i, t)| {
                    let f = f.clone();
                    Item::new(t.clone(), move |st| f(st, i)).checked(i == cur)
                })
                .collect();
            st.popup_under(items, r);
        });
        on = hover(st, h);
    }
    st.g.round(r, 8.0, C::white(if on { 0.15 } else { 0.09 } * a));
    st.g.stroke_round(r.inset(0.25, 0.25), 8.0, C::white(0.08 * a), 0.5);
    st.g.text(titles.get(cur).map_or("", |t| t.as_str()), R::new(r.x + 11.0, r.y, r.w - 34.0, r.h), Font::Ui, 12.0, C::white(0.95 * a), Align::Left);
    st.g.icon('\u{E70E}', R::new(r.right() - 22.0, r.cy() - 7.5, 14.0, 8.0), 6.5, C::white(0.6 * a));
    st.g.icon('\u{E70D}', R::new(r.right() - 22.0, r.cy() - 0.5, 14.0, 8.0), 6.5, C::white(0.6 * a));
}

/// A slider, 0-1.
pub fn slider(st: &mut State, r: R, name: &str, v: f32, f: ActOn<f32>) {
    let k = key(name);
    let track = R::new(r.x + 8.0, r.cy() - 2.0, r.w - 16.0, 4.0);
    st.ui.slides.insert(k, Slide { r: track, act: f });
    st.hits.push((r, Hit::Slide(k)));
    let v = v.clamp(0.0, 1.0);
    st.g.round(track, 2.0, C::white(0.14));
    st.g.round(R::new(track.x, track.y, track.w * v, track.h), 2.0, C::rgb(st.look.accent, 1.0));
    st.g.circle(track.x + track.w * v, r.cy() + 0.75, 8.0, C::black(0.25));
    st.g.circle(track.x + track.w * v, r.cy(), 7.5, C::WHITE);
}

/// A text field in its box. `live` hears each change, `done` Enter or leaving it. What's in it is
/// `st.ui.text(name)`; `value` fills it while nobody is typing there.
#[allow(clippy::too_many_arguments)]
pub fn edit(st: &mut State, r: R, name: &str, value: Option<&str>, placeholder: &str, size: f32, live: Option<ActOn<String>>, done: Option<ActOn<String>>) {
    let focused = st.ui.field == Some(key(name));
    st.g.round(r, 8.0, C::white(if focused { 0.10 } else { 0.07 }));
    st.g.stroke_round(r.inset(0.5, 0.5), 7.5, if focused { C::rgb(st.look.accent, 0.8) } else { C::white(0.10) }, 1.0);
    bare_edit(st, r.inset(9.0, 0.0), name, value, placeholder, size, live, done);
}

/// The same without the box.
#[allow(clippy::too_many_arguments)]
pub fn bare_edit(st: &mut State, r: R, name: &str, value: Option<&str>, placeholder: &str, size: f32, live: Option<ActOn<String>>, done: Option<ActOn<String>>) {
    let k = key(name);
    let focused = st.ui.field == Some(k);
    st.ui.edits.insert(k, EditAct { live, done, lines: None });
    if focused && st.ui.editing.is_none() {
        st.ui.editing = st.ui.edits.get(&k).cloned();
    }
    st.ui.sizes.insert(k, size);
    let f = st.ui.fields.entry(k).or_default();
    if let Some(v) = value.filter(|_| !focused) {
        if f.text() != v {
            f.set(v, false);
        }
    }
    let field = f.clone();
    crate::draw::draw_field(st, &field, r, size, placeholder, focused, Hit::Edit(k));
}

/// Where a char of a field of several lines is: its x, its line's top and height.
fn area_caret(g: &crate::gfx::Gfx, f: &Field, font: Font, size: f32, w: f32, i: usize) -> (f32, f32, f32) {
    let (mut x, mut y) = (0.0f32, 0.0f32);
    let mut m = windows::Win32::Graphics::DirectWrite::DWRITE_HIT_TEST_METRICS::default();
    if let Some(l) = g.wrapped(&f.text(), font, size, w) {
        unsafe {
            let _ = l.HitTestTextPosition(f.utf16_at(i), false, &mut x, &mut y, &mut m);
        }
    }
    (x, y, if m.height > 0.0 { m.height } else { size * 1.35 })
}

/// The char under a point of its text.
fn area_index(g: &crate::gfx::Gfx, f: &Field, font: Font, size: f32, w: f32, x: f32, y: f32) -> usize {
    let (mut trailing, mut inside) = (windows::core::BOOL(0), windows::core::BOOL(0));
    let mut m = windows::Win32::Graphics::DirectWrite::DWRITE_HIT_TEST_METRICS::default();
    let Some(l) = g.wrapped(&f.text(), font, size, w) else { return 0 };
    unsafe {
        let _ = l.HitTestPoint(x, y, &mut trailing, &mut inside, &mut m);
    }
    let i = f.char_at_utf16(m.textPosition + if trailing.as_bool() { m.length } else { 0 });
    // The end of a line is before its break, not after it.
    if trailing.as_bool() && i > 0 && f.chars.get(i - 1) == Some(&'\n') { i - 1 } else { i }
}

/// How tall what's in one is, at a width of `w` with its margins.
pub fn area_h(st: &State, name: &str, w: f32, font: Font, size: f32) -> f32 {
    let t = st.ui.text(name);
    st.g.wrap_h(if t.is_empty() { "x" } else { &t }, w - 20.0, font, size) + 16.0
}

/// A text field of several lines in its box. With `send`, Enter hands the text over (Shift+Enter
/// makes a line); its text is `st.ui.text(name)`.
#[allow(clippy::too_many_arguments)]
pub fn area(st: &mut State, r: R, name: &str, placeholder: &str, font: Font, size: f32, boxed: bool, send: Option<ActOn<String>>) {
    let k = key(name);
    let focused = st.ui.field == Some(k);
    let tw = r.w - 20.0;
    st.ui.edits.insert(k, EditAct { live: None, done: None, lines: Some(send) });
    if focused {
        st.ui.editing = st.ui.edits.get(&k).cloned();
    }
    st.ui.areas.insert(k, (font, size, tw));
    st.hits.push((r, Hit::Edit(k)));
    let f = st.ui.fields.entry(k).or_default().clone();
    // (An empty last line counts too.)
    let tall = st.g.wrap_h(&format!("{}\u{200B}", f.text()), tw, font, size);
    let max = (tall + 16.0 - r.h).max(0.0);
    let (cx, cy, ch) = area_caret(&st.g, &f, font, size, tw, f.caret);
    let mut at = st.ui.scroll.get(&k).copied().unwrap_or(0.0);
    if st.ui.reveal == Some(k) {
        st.ui.reveal = None;
        at = at.min(cy).max(cy + ch - (r.h - 16.0));
    }
    at = at.clamp(0.0, max);
    st.ui.scroll.insert(k, at);
    st.ui.wheels.push((r, k, max));
    if boxed {
        st.g.round(r, 10.0, C::white(if focused { 0.10 } else { 0.07 }));
        st.g.stroke_round(r.inset(0.5, 0.5), 9.5, if focused { C::rgb(st.look.accent, 0.8) } else { C::white(0.10) }, 1.0);
    }
    st.g.clip(R::new(r.x + 2.0, r.y + 2.0, r.w - 4.0, r.h - 4.0));
    let (x0, y0) = (r.x + 10.0, r.y + 8.0 - at);
    if f.chars.is_empty() {
        st.g.text_wrap(placeholder, R::new(x0, y0, tw, r.h), font, size, C::white(0.38));
    } else if let Some(l) = st.g.wrapped(&f.text(), font, size, tw) {
        if f.has_selection() {
            use windows::Win32::Graphics::DirectWrite::DWRITE_HIT_TEST_METRICS;
            let (a, b) = f.selection();
            let (a, b) = (f.utf16_at(a), f.utf16_at(b));
            let mut n = 0;
            unsafe {
                let _ = l.HitTestTextRange(a, b - a, x0, y0, None, &mut n);
                let mut boxes = vec![DWRITE_HIT_TEST_METRICS::default(); n as usize];
                let _ = l.HitTestTextRange(a, b - a, x0, y0, Some(&mut boxes), &mut n);
                for m in boxes {
                    st.g.fill(R::new(m.left, m.top, m.width.max(4.0), m.height), C(0.35, 0.55, 1.0, 0.45));
                }
            }
        }
        unsafe {
            st.g.ctx.DrawTextLayout(windows_numerics::Vector2 { X: x0, Y: y0 }, &l, st.g.brush(C::white(0.95)), windows::Win32::Graphics::Direct2D::D2D1_DRAW_TEXT_OPTIONS_NONE);
        }
    }
    if focused {
        st.g.fill(R::new(x0 + cx, y0 + cy, 1.6, ch), C::white(0.95));
        st.place_ime(x0 + cx, y0 + cy, ch);
    }
    st.g.unclip();
    bar(st, r, k, at, at, max);
}

/// A part that scrolls: `f` draws it from the y it's given and returns how tall it all is.
pub fn scroll(st: &mut State, r: R, name: &str, f: impl FnOnce(&mut State, f32) -> f32) {
    let k = key(name);
    let at = st.ui.scroll.get(&k).copied().unwrap_or(0.0);
    let shown = st.ease(k, at, 24.0);
    st.g.clip(r);
    let first = st.hits.len();
    let end = f(st, r.y - shown);
    st.g.unclip();
    // Controls scrolled out of sight take no clicks.
    for (hr, _) in &mut st.hits[first..] {
        let (y, b) = (hr.y.max(r.y), hr.bottom().min(r.bottom()));
        (hr.y, hr.h) = (y, (b - y).max(0.0));
    }
    let tall = end - (r.y - shown);
    let max = (tall - r.h).max(0.0);
    st.ui.wheels.push((r, k, max));
    if at > max {
        st.ui.scroll.insert(k, max);
    }
    bar(st, r, k, at.min(max), shown, max);
}

/// A scrolling part's bar, as a page's (Chromium's, native_theme_fluent.cc in windows-host.patch): only
/// a thumb, there while it scrolls and a moment after, wider under the pointer, which can drag it.
fn bar(st: &mut State, r: R, k: u64, at: f32, shown: f32, max: f32) {
    const STAYS: f32 = 0.75;
    let bk = k ^ 0x5c20_11ba_75c2_011b;
    if max <= 0.5 {
        st.ui.bars.remove(&bk);
        return;
    }
    let track = R::new(r.right() - 12.0, r.y + 4.0, 12.0, (r.h - 8.0).max(1.0));
    let h = (track.h * r.h / (r.h + max)).max(32.0).min(track.h);
    let y = track.y + (track.h - h) * (shown / max).clamp(0.0, 1.0);
    let (now, frame) = (Instant::now(), st.ui.frame);
    let b = st.ui.bars.entry(bk).or_insert(Bar { of: k, at, max, track, y, h, grip: 0.0, moved: now, frame, due: false });
    if (b.at - at).abs() > 0.5 || b.frame + 1 < frame {
        b.moved = now;
    }
    (b.at, b.max, b.track, b.y, b.h, b.frame) = (at, max, track, y, h, frame);
    let left = STAYS - b.moved.elapsed().as_secs_f32();
    let wake = left > 0.0 && !b.due;
    b.due |= wake;
    if wake {
        st.after(left + 0.01, move |st| {
            if let Some(b) = st.ui.bars.get_mut(&bk) {
                b.due = false;
            }
        });
    }
    let on_it = Hit::Slide(bk);
    let over = st.pressed == on_it || (st.hover == on_it && st.drag.is_none());
    let a = st.toward(bk, over || left > 0.0 || sys::bars_stay(), 30.0, 12.0);
    let wide = st.toward(bk ^ 1, over, 24.0, 16.0);
    if a <= 0.0 {
        return;
    }
    let w = 6.0 + 3.0 * wide;
    st.g.round(R::new(r.right() - 3.0 - w, y, w, h), w / 2.0, C::white((0.42 + 0.18 * wide) * a));
    st.hits.push((track, on_it));
}

/// The question over everything.
/// What dims the window behind a question, and takes the presses meant for it.
pub fn ask_scrim(st: &mut State) -> (f32, f32) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    st.hits.push((full, Hit::PanelBody));
    st.g.fill(full, C::black(0.35));
    (0.0, 0.0)
}

pub fn ask_card(st: &mut State) {
    let Some(a) = st.ui.ask.clone() else { return };
    let w = if a.report.is_empty() { 420.0f32 } else { 560.0 }.min(st.w - 40.0);
    let dh = st.g.wrap_h(&a.detail, w - 44.0, Font::Ui, 12.5);
    let lines = a.report.lines().count() as f32;
    let rh = if a.report.is_empty() { 0.0 } else { (lines * 15.0 + 20.0).min((st.h - dh - 200.0).max(60.0)).min(300.0) };
    let h = 56.0 + dh + 70.0 + if rh > 0.0 { rh + 14.0 } else { 0.0 };
    let c = R::new(((st.w - w) / 2.0).round(), ((st.h - h) * 0.4).round(), w, h);
    card(st, c, 22.0);
    st.g.text(&a.title, R::new(c.x + 22.0, c.y + 18.0, w - 44.0, 24.0), Font::Semi, 15.0, C::WHITE, Align::Left);
    st.g.text_wrap(&a.detail, R::new(c.x + 22.0, c.y + 48.0, w - 44.0, dh + 4.0), Font::Ui, 12.5, C::white(0.62));
    if rh > 0.0 {
        let r = R::new(c.x + 22.0, c.y + 48.0 + dh + 14.0, w - 44.0, rh);
        st.g.round(r, 10.0, C::black(0.35));
        scroll(st, r, "ask/report", |st, y0| {
            for (i, line) in a.report.lines().enumerate() {
                let y = y0 + 10.0 + i as f32 * 15.0;
                if y > r.y - 15.0 && y < r.bottom() {
                    st.g.text(line, R::new(r.x + 12.0, y, r.w - 24.0, 15.0), Font::Mono, 11.0, C::white(0.8), Align::Left);
                }
            }
            y0 + lines * 15.0 + 20.0
        });
    }
    let yw = (st.g.text_w(&a.yes, Font::Semi, 12.5) + 32.0).max(84.0);
    let by = c.bottom() - 48.0;
    primary(st, R::new(c.right() - 18.0 - yw, by, yw, 30.0), "ask/yes", &a.yes, a.danger, Rc::new(|st| st.answer(true)));
    // Only news ("Imported from Chrome"): nothing to cancel.
    if a.yes == "Done" {
        return;
    }
    let no = if a.no_words.is_empty() { "Cancel" } else { &a.no_words };
    let nw = (st.g.text_w(no, Font::Semi, 12.5) + 32.0).max(84.0);
    button(st, R::new(c.right() - 26.0 - yw - nw, by, nw, 30.0), "ask/no", no, true, Rc::new(|st| st.answer(false)));
    if let Some((words, act)) = a.also {
        button(st, R::new(c.x + 18.0, by, 84.0, 30.0), "ask/also", &words, true, Rc::new(move |st| {
            st.ui.ask = None;
            act(st);
        }));
    }
}

impl State {
    pub fn answer(&mut self, yes: bool) {
        if let Some(a) = self.ui.ask.take() {
            if yes {
                (a.act)(self);
            } else if let Some(no) = a.no {
                no(self);
            }
        }
    }
}

/// A dark card with a soft shadow, a hairline edge, and its own clicks.
pub fn card(st: &mut State, c: R, rad: f32) {
    crate::draw::lift(st, c, rad, 1.3, 1.0);
    st.g.round(c, rad, C(0.09, 0.09, 0.10, 1.0));
    st.g.stroke_round(c.inset(0.5, 0.5), rad - 0.5, C::white(0.11), 1.0);
    st.hits.push((c, Hit::PopBody));
}
