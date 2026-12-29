//! Everyday things a browser does (tsubasa_window.mm): what was closed comes back, bookmarks,
//! printing, private windows, pages out of sight going to sleep, and pages got ready ahead of a
//! click.

use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::time::Instant;

use serde_json::{Value, json};
use windows::Win32::System::Diagnostics::Debug::MessageBeep;

use crate::core::Core;
use crate::ui::Act;
use crate::win::{Out, State};

/// Words in a page's grip for a moment.
#[derive(Clone)]
pub struct Note {
    pub tab: u64,
    pub glyph: char,
    pub text: String,
    until: Instant,
    pub act: Option<Act>,
}

#[derive(Default)]
pub struct Everyday {
    /// The note that has had its time, while its grip closes on it.
    pub note_gone: Option<Note>,
    /// A closed page asked back of the browser, and which asking this is: the core gives the next
    /// one once this has come.
    undoing: Option<u64>,
    asked: u64,
    /// It was only opened again (a browser that can't bring one back): it's here once its tab is.
    plain: bool,
    front: bool,
    pub note: Option<Note>,
    /// When the last "Ctrl+Shift+T brings it back" showed.
    said_closed: Option<Instant>,
    /// Whether each page is bookmarked, as last told.
    pub marks: HashMap<u64, bool>,
    /// And the address that was about.
    pub marked_at: HashMap<u64, String>,
    /// Pages with Reader on.
    pub reading: HashSet<u64>,
    /// Pages shown translated, or on their way there (translate.rs): which go at it.
    pub translated: HashMap<u64, u64>,
    pub turns: u64,
    /// Whether pages are got ready ahead of a click (None: the browser hasn't said).
    pub preloads: Option<bool>,
    /// This is a private window: nothing of its pages is kept.
    pub private: bool,
    /// Its search is up because the window came without a page.
    pub waiting: bool,
    looking: bool,
}

impl State {
    /// What this browser can't do isn't offered. (The Passwords app is macOS's own, a page's files are its
    /// downloads view's, and the tour is the Mac's.)
    pub fn without(&self) {
        let mut no = vec!["FillPassword", "Passwords", "PageFiles", "Tour"];
        if !self.memory_there() {
            no.extend(["Rewind", "NextChange"]);
        }
        if !self.cuttings_there() {
            no.extend(["CutOut", "Board"]);
        }
        for (kind, commands) in [("bookmarks", &["Bookmark", "Bookmarks"][..]), ("script", &["Reader"]), ("print", &["Print"]), ("private-window", &["PrivateWindow"])] {
            if !self.can(kind) {
                no.extend(commands);
            }
        }
        if self.ev.private {
            no.extend(["AskAgent", "AgentChats", "PageWatches"]);
        }
        self.core.without(&no.join(","));
    }

    /// The browser said what it can do.
    pub fn everyday_ready(&mut self) {
        self.without();
        self.ask_host("preload", 0, json!({}));
        if self.can("may-sleep") && !self.ev.looking {
            self.ev.looking = true;
            self.look_for_unseen();
        }
    }

    pub fn beep(&self) {
        unsafe {
            let _ = MessageBeep(Default::default());
        }
    }

    // --- Words in a grip ---

    pub fn note(&mut self, tab: u64, glyph: char, text: &str) { self.note_for(tab, glyph, text, 1.8, None) }

    /// One that stays until the next (there is one, or half a minute's enough).
    pub fn note_long(&mut self, tab: u64, glyph: char, text: &str) { self.note_for(tab, glyph, text, 30.0, None) }

    /// A long note about something that stopped.
    pub fn note_done(&mut self, tab: u64, glyph: char) {
        if self.ev.note.as_ref().is_some_and(|n| n.tab == tab && n.glyph == glyph) {
            self.ev.note_gone = self.ev.note.take();
        }
    }

    fn note_for(&mut self, tab: u64, glyph: char, text: &str, secs: f32, act: Option<Act>) {
        self.unease(crate::ui::key("note"));
        self.ev.note = Some(Note { tab, glyph, text: text.into(), until: Instant::now() + std::time::Duration::from_secs_f32(secs), act });
        // Its going needs a frame of its own.
        self.after(secs + 0.02, |st| st.note_over());
    }

    fn note_over(&mut self) {
        if self.ev.note.as_ref().is_some_and(|n| n.until <= Instant::now()) {
            self.ev.note_gone = self.ev.note.take();
        }
    }

    // --- What was closed comes back ---

    /// Whether the core's next command waits for the browser to bring a page back.
    pub fn undo_waits(&self) -> bool { self.ev.undoing.is_some() }

    /// The core wants a closed page back, `url` (empty: whatever the browser closed last).
    pub fn undo_close(&mut self, url: String, partition: u64, front: bool) {
        self.ev.asked += 1;
        let n = self.ev.asked;
        self.ev.undoing = Some(n);
        self.ev.front = front;
        self.ev.plain = !self.can("undo-close");
        if !self.ev.plain {
            self.ask_host("undo-close", 0, json!({"url": url, "partition": partition, "front": front}));
        } else if url.is_empty() {
            return self.undone(false);
        } else {
            self.out.push_back(Out::Restore(url, String::new(), partition, false));
        }
        // A browser that never answers doesn't hold everything up.
        self.after(5.0, move |st| {
            if st.ev.undoing == Some(n) {
                st.undone(false);
            }
        });
    }

    pub fn undo_tab_came(&mut self) {
        if self.ev.plain && self.ev.undoing.is_some() {
            self.undone(true);
        }
    }

    /// The browser has done it, or couldn't.
    pub fn undone(&mut self, back: bool) {
        if self.ev.undoing.take().is_none() {
            return;
        }
        self.core.undo_done();
        if !back {
            if let Some(tab) = self.focused_id() {
                self.note(tab, '\u{E7A7}', "Nothing to bring back");
            }
        } else if self.ev.front {
            self.prefs.set("reopen.used", self.prefs.int("reopen.used", 0) + 1);
        }
    }

    /// Pages were closed: the one that comes in front says how to get them back. The first few
    /// times, until it has been used; after that only for what's more to lose, several pages at once
    /// or a pinned one. A click on it brings them back too.
    pub fn closed_said(&mut self) {
        let (n, pinned) = self.core.closed_note();
        let learnt = self.prefs.int("reopen.used", 0) >= 2 || self.prefs.int("reopen.said", 0) >= 5;
        if n == 0 || learnt && n < 2 && !pinned {
            return;
        }
        let text = match (n, pinned) {
            (2.., _) => format!("{n} pages closed \u{B7} Ctrl+Shift+T brings them back"),
            (_, true) => "Pinned page closed \u{B7} Ctrl+Shift+T brings it back".into(),
            _ => "Closed \u{B7} Ctrl+Shift+T brings it back".into(),
        };
        // Once the page in front has begun to move in.
        self.after(0.12, move |st| {
            let Some(tab) = st.focused_id() else { return };
            st.note_for(tab, '\u{E7A7}', &text, 3.0, Some(Rc::new(|st| {
                st.ev.note = None;
                st.core.undo_close();
            })));
            // Several closed in a row are one time.
            if st.ev.said_closed.is_none_or(|t| t.elapsed().as_secs() > 10) {
                st.prefs.set("reopen.said", st.prefs.int("reopen.said", 0) + 1);
            }
            st.ev.said_closed = Some(Instant::now());
        });
    }

    /// Closes a page of an agent's: not one Ctrl+Shift+T brings back.
    pub fn close_quietly(&mut self, tab: u64) {
        if self.can("close-quiet") {
            self.ask_host("close-quiet", tab, json!({}));
        } else {
            self.out.push_back(Out::Close(tab));
        }
    }

    // --- Bookmarks ---

    /// Whether a page is bookmarked; None when it can't be, or the browser can't say.
    pub fn bookmarked(&self, tab: u64) -> Option<bool> { self.ev.marks.get(&tab).copied().filter(|_| self.can("bookmark")) }

    pub fn toggle_bookmark(&mut self, tab: u64) {
        self.ask_host("bookmark", tab, json!({"toggle": true}));
    }

    /// A page is at `url`: whether that's bookmarked is asked once.
    pub fn bookmark_at(&mut self, tab: u64, url: &str) {
        if self.can("bookmark") && self.ev.marked_at.get(&tab).is_none_or(|u| u != url) {
            self.ev.marked_at.insert(tab, url.into());
            self.ask_host("bookmark", tab, json!({}));
        }
    }

    /// Asks again about the pages at `url`, but not `but`.
    fn ask_marks(&mut self, url: &str, but: u64) {
        let tabs: Vec<u64> = self.ev.marked_at.iter().filter(|(t, u)| **t != but && *u == url).map(|(t, _)| *t).collect();
        for t in tabs {
            self.ask_host("bookmark", t, json!({}));
        }
    }

    pub fn remove_bookmark(&mut self, url: &str) {
        self.ask_host("remove-bookmark", 0, json!({"url": url}));
        self.ask_marks(url, 0);
    }

    pub fn bookmark_said(&mut self, tab: u64, v: &Value) {
        match v["on"].as_bool() {
            Some(on) => {
                self.ev.marks.insert(tab, on);
                if v["toggled"] == true {
                    if let Some(url) = self.ev.marked_at.get(&tab).cloned() {
                        self.ask_marks(&url, tab);
                    }
                    self.note(tab, if on { '\u{E735}' } else { '\u{E734}' }, if on { "Bookmarked" } else { "Bookmark removed" });
                }
            }
            None => {
                self.ev.marks.remove(&tab);
                if v["toggled"] == true {
                    self.beep();
                }
            }
        }
    }

    pub fn bookmarks_said(&mut self, v: &Value) {
        let of = |i: &Value, k: &str| i[k].as_str().unwrap_or("").to_string();
        let items: Vec<(String, String, String)> = v["items"].as_array().map(|a| a.iter().map(|i| (of(i, "title"), of(i, "url"), of(i, "folder"))).collect()).unwrap_or_default();
        self.core.panel_bookmarks(v["query"].as_str().unwrap_or(""), &items);
    }

    // --- Pages out of sight go to sleep ---

    /// A look every 5 minutes for pages out of sight as long as Settings says: they go to sleep if
    /// the browser says nothing in them would be lost. TSUBASA_TEST_AUTOSLEEP=<s>: every 2 s, for
    /// pages out of sight that long.
    fn look_for_unseen(&mut self) {
        let test = std::env::var("TSUBASA_TEST_AUTOSLEEP").ok().and_then(|s| s.parse::<f64>().ok());
        let secs = test.unwrap_or(f64::from(self.core.settings().0.sleep_hours) * 3600.0);
        if secs > 0.0 {
            let tabs = self.core.may_sleep();
            if !tabs.is_empty() {
                self.ask_host("may-sleep", 0, json!({"tabs": tabs, "hidden": secs}));
            }
        }
        self.after(if test.is_some() { 2.0 } else { 300.0 }, State::look_for_unseen);
    }

    pub fn may_sleep_said(&mut self, v: &Value) {
        // Only those that still may (one could have come to the front meanwhile).
        let still = self.core.may_sleep();
        for tab in v["tabs"].as_array().into_iter().flatten().filter_map(Value::as_u64).filter(|t| still.contains(t)) {
            crate::probe::note(|| format!("asleep unseen: {tab}"));
            self.core.sleep(tab);
        }
    }

    // --- Private windows ---

    /// Makes this a private window, set up as `main` is; nothing in it is saved.
    pub fn start_private(&mut self, main: &Core, prefs: crate::prefs::Prefs) {
        self.ev.private = true;
        self.core.private(main);
        self.prefs = prefs;
        self.app_icon_ready();
        self.without();
        // Opened without a page: Ctrl+T's up, ready to type.
        self.after(0.35, |st| {
            if st.tabs.is_empty() {
                if !st.panel.open {
                    st.core.panel_open(false);
                }
                st.ev.waiting = true;
            } else if st.panel.open && st.field.chars.is_empty() {
                st.core.panel_close();
            }
        });
    }

    /// Something a private window leaves to the main one.
    pub fn not_in_private(&mut self) -> bool {
        if self.ev.private {
            self.beep();
            if let Some(tab) = self.focused_id() {
                self.note(tab, '\u{E72E}', "Not in a private window");
            }
        }
        self.ev.private
    }
}
