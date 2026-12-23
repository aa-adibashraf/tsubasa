//! Bookmarks, history and Arc's spaces from another browser on this PC (tsubasa_settings.mm's
//! importFrom): which browser and profile, what to bring, then what came. The browser finds the
//! sources and reads bookmarks and history; Arc's sidebar is read here.

use std::rc::Rc;

use serde_json::{Value, json};

use crate::gfx::{Align, C, Font, R};
use crate::ui::{self, Ask};
use crate::win::{Hit, State};

pub struct Import {
    /// Still looking for browsers.
    looking: bool,
    /// Bringing it in: from which browser.
    from: Option<String>,
    sources: Vec<Value>,
    pub at: usize,
    /// Bookmarks, history, Arc's spaces.
    want: [bool; 3],
    /// What came of Arc's spaces, for the summary.
    spaces: Option<String>,
}

fn has(s: &Value, i: usize) -> bool {
    match i {
        0 => s["bookmarks"].as_bool() == Some(true),
        1 => s["history"].as_bool() == Some(true),
        _ => s["arc"].as_str().is_some_and(|p| !p.is_empty()),
    }
}

fn title(s: &Value) -> String {
    let (b, p) = (s["browser"].as_str().unwrap_or("Browser"), s["profile"].as_str().unwrap_or(""));
    if p.is_empty() || p == "Default" { b.into() } else { format!("{b} \u{2014} {p}") }
}

fn count(n: u64, one: &str, many: &str) -> String { format!("{n} {}", if n == 1 { one } else { many }) }

impl State {
    pub fn open_import(&mut self) {
        if !self.can("import") {
            return self.toast("This browser can\u{2019}t import");
        }
        self.import = Some(Import { looking: true, from: None, sources: vec![], at: 0, want: [true; 3], spaces: None });
        self.ask_host("import-sources", 0, json!({}));
    }

    pub fn import_sources(&mut self, v: Value) {
        if let Some(i) = self.import.as_mut().filter(|i| i.looking) {
            i.looking = false;
            i.sources = v.as_array().cloned().unwrap_or_default();
        }
    }

    pub fn import_go(&mut self) {
        let Some(i) = &self.import else { return };
        let Some(s) = i.sources.get(i.at).cloned() else { return };
        let want: Vec<bool> = (0..3).map(|k| i.want[k] && has(&s, k)).collect();
        if i.from.is_some() || !want.iter().any(|w| *w) {
            return;
        }
        let mut arc = None;
        if want[2] {
            let made = s["arc"].as_str().and_then(|p| std::fs::read_to_string(p).ok()).map_or((0, 0, 0), |j| self.core.import_arc(&j));
            arc = Some(if made.0 == 0 {
                "Arc\u{2019}s spaces couldn\u{2019}t be read".to_string()
            } else {
                format!("{} with {} and {}", count(made.0.into(), "space", "spaces"), count(made.1.into(), "tab", "tabs"), count(made.2.into(), "pinned site", "pinned sites"))
            });
        }
        if let Some(i) = &mut self.import {
            i.from = Some(s["browser"].as_str().unwrap_or("the other browser").into());
            i.spaces = arc;
        }
        if want[0] || want[1] {
            self.ask_host("import", 0, json!({"id": s["id"], "bookmarks": want[0], "history": want[1]}));
        } else {
            self.imported(&json!({}));
        }
    }

    /// It's all in: what came.
    pub fn imported(&mut self, v: &Value) {
        let Some(i) = self.import.take() else { return };
        let Some(from) = i.from else { return };
        let mut parts: Vec<String> = vec![];
        for (k, one, many) in [("bookmarks", "bookmark", "bookmarks"), ("pages", "page of history", "pages of history")] {
            if let Some(n) = v[k].as_u64().filter(|n| *n > 0) {
                parts.push(count(n, one, many));
            }
        }
        parts.extend(i.spaces);
        let error = v["error"].as_str().unwrap_or("").trim_end_matches('.').to_string();
        let title = if parts.is_empty() && !error.is_empty() { format!("{from} couldn\u{2019}t be imported") } else { format!("Imported from {from}") };
        if !error.is_empty() {
            parts.push(error);
        } else if parts.is_empty() {
            parts.push("Nothing new to bring in".into());
        }
        self.ask(Ask { title, detail: format!("{}.", parts.join(", ")), yes: "Done".into(), danger: false, act: Rc::new(|_| {}), no: None, ..Default::default() });
    }

    /// What the self test looks at: the browsers offered, and whether it's working.
    pub fn import_state(&self) -> Value { self.import.as_ref().map_or(Value::Null, |i| json!({"looking": i.looking, "from": i.from, "sources": i.sources.iter().map(title).collect::<Vec<_>>()})) }
}

pub fn draw(st: &mut State) {
    let Some(i) = &st.import else { return };
    let (looking, busy, at, want) = (i.looking, i.from.clone(), i.at, i.want);
    let sources = i.sources.clone();
    let s = sources.get(at).cloned().unwrap_or(Value::Null);
    let full = R::new(0.0, 0.0, st.w, st.h);
    st.hits.push((full, Hit::PanelBody));
    st.g.fill(full, C::black(0.35));
    let form = !looking && !sources.is_empty();
    let rows: Vec<usize> = if form { (0..3).filter(|k| *k < 2 || has(&s, 2)).collect() } else { vec![] };
    let w = 420.0f32.min(st.w - 40.0);
    let h = if form { 200.0 + rows.len() as f32 * 34.0 } else { 134.0 };
    let c = R::new(((st.w - w) / 2.0).round(), ((st.h - h) * 0.4).round(), w, h);
    ui::card(st, c, 22.0);
    let (x, iw) = (c.x + 22.0, w - 44.0);
    st.g.text("Import from another browser", R::new(x, c.y + 18.0, iw, 24.0), Font::Semi, 15.0, C::WHITE, Align::Left);
    let say = if looking {
        "Looking for other browsers\u{2026}".to_string()
    } else if !form {
        "No other browsers with bookmarks or history were found on this PC.".into()
    } else if let Some(b) = &busy {
        format!("Bringing it in from {b}\u{2026}")
    } else {
        "Bookmarks go in a folder of their own; history fills Ctrl+T\u{2019}s suggestions.".into()
    };
    st.g.text_wrap(&say, R::new(x, c.y + 46.0, iw, 38.0), Font::Ui, 12.5, C::white(0.62));
    if form {
        let titles: Vec<String> = sources.iter().map(title).collect();
        let pw = ui::picker_w(st, &titles, at);
        ui::picker(st, R::new(x, c.y + 90.0, pw.max(180.0).min(iw), 30.0), "import/which", &titles, at, busy.is_none(), Rc::new(|st, n| {
            if let Some(i) = &mut st.import {
                i.at = n;
            }
        }));
        let mut y = c.y + 134.0;
        for k in rows {
            let there = has(&s, k);
            st.g.text(["Bookmarks", "History", "Spaces and pinned tabs"][k], R::new(x, y, iw - 60.0, 26.0), Font::Ui, 13.0, C::white(if there { 0.9 } else { 0.35 }), Align::Left);
            ui::switch(st, R::new(c.right() - 22.0 - 38.0, y + 2.0, 38.0, 22.0), &format!("import/{k}"), want[k] && there, there && busy.is_none(), Rc::new(move |st, on| {
                if let Some(i) = &mut st.import {
                    i.want[k] = on;
                }
            }));
            y += 34.0;
        }
    }
    if busy.is_some() {
        return;
    }
    let by = c.bottom() - 48.0;
    let mut right = c.right() - 18.0;
    if form {
        ui::primary(st, R::new(right - 84.0, by, 84.0, 30.0), "import/go", "Import", false, Rc::new(State::import_go));
        right -= 92.0;
    }
    ui::button(st, R::new(right - 84.0, by, 84.0, 30.0), "import/no", if form { "Cancel" } else { "Close" }, true, Rc::new(|st| st.import = None));
}
