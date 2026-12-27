//! Translating a page in place (tsubasa_translate.mm). What gathers the page's text and puts the
//! translation in is the Mac's, read from that file as this is built. The translating itself is
//! done on this PC by the browser's translator (chromium/extensions/translate, run out of sight):
//! a page's text goes nowhere. A language's model is fetched the first time it's needed.

use serde_json::{Value, json};
use windows::Win32::Globalization::{GetLocaleInfoEx, GetUserDefaultLocaleName, LOCALE_SLOCALIZEDLANGUAGENAME};
use windows::core::HSTRING;

use crate::extras::is_web;
use crate::win::State;

const MAC: &str = include_str!("../../../host/tsubasa_translate.mm");
const GLYPH: char = '\u{F2B7}';
const WRONG: char = '\u{E783}';
/// Pieces of text sent at once: each lot shows in the page as it's done.
const LOT: usize = 60;

/// The language of a code as models are named by: "en-GB" is "en", Chinese keeps its script.
fn base(code: &str) -> String {
    let parts: Vec<String> = code.split(['-', '_']).map(str::to_lowercase).collect();
    match parts[0].as_str() {
        "zh" if parts[1..].iter().any(|p| ["hant", "tw", "hk", "mo"].contains(&p.as_str())) => "zh-Hant".into(),
        "zh" => "zh-Hans".into(),
        l => l.into(),
    }
}

/// The person's language, as they set Windows to.
fn mine() -> String {
    if let Ok(l) = std::env::var("TSUBASA_TEST_LANGUAGE") {
        return base(&l);
    }
    let mut buf = [0u16; 85];
    let n = unsafe { GetUserDefaultLocaleName(&mut buf) } as usize;
    if n > 1 { base(&String::from_utf16_lossy(&buf[..n - 1])) } else { "en".into() }
}

/// A language's name in the person's own ("French").
pub fn name_of(code: &str) -> String {
    let mut buf = [0u16; 128];
    let n = unsafe { GetLocaleInfoEx(&HSTRING::from(code), LOCALE_SLOCALIZEDLANGUAGENAME, Some(&mut buf)) } as usize;
    if n > 1 { String::from_utf16_lossy(&buf[..n - 1]) } else { code.into() }
}

/// The Mac's script that puts a lot of translations in, from the `offset`th piece on.
fn apply(offset: usize, texts: &Value) -> Option<String> {
    let js = MAC.split_once("stringWithFormat:@R\"JS(")?.1.split_once(")JS\"")?.0;
    Some(js.replace("%lu", &offset.to_string()).replace("%@", &texts.to_string()))
}

/// The Mac's script that gathers a page's text, and then an order to it: what's on the screen, what
/// comes after, what came before, and last what isn't shown (menus). The Mac translates a page at
/// once; here a long one takes a while, and it's read from where it's open.
fn collect() -> Option<String> {
    Some(format!(
        "(() => {{ const got = {}; const s = window.__tsubasaT, r = document.createRange();
  const rank = s.nodes.map(n => {{
    if (!n.parentElement.checkVisibility({{ visibilityProperty: true, opacityProperty: true }})) return 3;
    r.selectNodeContents(n);
    const b = r.getBoundingClientRect();
    if (b.width < 2 || b.height < 2) return 3;
    return b.bottom < 0 ? 2 : b.top > innerHeight || b.right < 0 || b.left > innerWidth ? 1 : 0;
  }});
  const order = rank.map((_, i) => i).sort((a, b) => rank[a] - rank[b] || a - b);
  s.nodes = order.map(i => s.nodes[i]);
  s.originals = order.map(i => s.originals[i]);
  got.texts = order.map(i => got.texts[i]);
  got.sample = got.texts.join(' ').slice(0, 3000);
  return got; }})()",
        crate::reader::script_in(MAC, "kCollect")?.trim_end().trim_end_matches(';')
    ))
}

struct Work {
    tab: u64,
    /// Which go at this page this is: another one, or the page going elsewhere, ends it.
    turn: u64,
    from: String,
    to: String,
    texts: Vec<Value>,
}

impl State {
    /// (The browser runs the translator, but it comes in a folder of its own.)
    pub fn can_translate(&self) -> bool {
        static THERE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        self.can("translator")
            && self.can("script")
            && *THERE.get_or_init(|| crate::sys::own_folder().is_some_and(|f| f.join("tsubasa-extensions").join("translate").join("worker.js").exists()))
    }

    /// "Translate to English", or back.
    pub fn translate_words(&self, tab: u64) -> String {
        if self.ev.translated.contains_key(&tab) { "Show original".into() } else { format!("Translate to {}", name_of(&mine())) }
    }

    /// Translates a page into the person's language, or shows it as it was.
    pub fn toggle_translation(&mut self, tab: u64) {
        self.ev.turns += 1;
        if self.ev.translated.remove(&tab).is_some() {
            if let Some(js) = crate::reader::script_in(MAC, "kRestore") {
                self.script(tab, js, move |st, _| st.note(tab, GLYPH, "Showing the original"));
            }
            return;
        }
        let (Some(collect), true) = (collect(), is_web(&self.url_of(tab))) else {
            return self.note(tab, GLYPH, "Nothing on this page to translate");
        };
        let turn = self.ev.turns;
        self.ev.translated.insert(tab, turn);
        self.note_long(tab, GLYPH, "Translating\u{2026}");
        self.script(tab, &collect, move |st, page| {
            let Some(texts) = page["texts"].as_array().filter(|t| !t.is_empty()).cloned() else {
                return st.not_translated(tab, turn, GLYPH, "Nothing on this page to translate");
            };
            let to = mine();
            let look = json!({"do": "look", "lang": page["lang"], "sample": page["sample"], "to": to});
            st.ask_translator(look, move |st, v| {
                if !st.translating(tab, turn) {
                    return true;
                }
                let from = v["from"].as_str().unwrap_or_default().to_string();
                if v["error"].is_string() {
                    st.not_translated(tab, turn, WRONG, "Couldn\u{2019}t get the list of languages");
                } else if v.is_null() {
                    st.not_translated(tab, turn, WRONG, "Couldn\u{2019}t reach the translator");
                } else if from.is_empty() {
                    st.not_translated(tab, turn, WRONG, "Couldn\u{2019}t tell what language this page is in");
                } else if from == to {
                    st.not_translated(tab, turn, '\u{E73E}', &format!("Already in {}", name_of(&to)));
                } else if v["can"] != true {
                    st.not_translated(tab, turn, WRONG, &format!("Can\u{2019}t translate {}", name_of(&from)));
                } else {
                    let work = Work { tab, turn, from, to: to.clone(), texts: texts.clone() };
                    st.get_languages(work, v["bytes"].as_u64().unwrap_or(0));
                }
                true
            });
        });
    }

    /// A page loaded: one that isn't the translated one any more is offered translation again.
    pub fn check_translated(&mut self, tab: u64) {
        let Some(turn) = self.ev.translated.get(&tab).copied() else { return };
        self.script(tab, "!!window.__tsubasaT", move |st, v| if v == false && st.translating(tab, turn) {
            st.ev.translated.remove(&tab);
            st.note_done(tab, GLYPH);
        });
    }

    fn translating(&self, tab: u64, turn: u64) -> bool { self.ev.translated.get(&tab) == Some(&turn) }

    fn not_translated(&mut self, tab: u64, turn: u64, glyph: char, why: &str) {
        if self.translating(tab, turn) {
            self.ev.translated.remove(&tab);
            self.note(tab, glyph, why);
        }
    }

    /// The languages' models, fetched when they aren't here yet (`bytes` of them).
    fn get_languages(&mut self, work: Work, bytes: u64) {
        let (tab, turn, name) = (work.tab, work.turn, name_of(&work.from));
        let getting = if bytes > 0 { format!("Getting {name} ({} MB)", bytes.div_ceil(1_000_000)) } else { format!("Translating from {name}\u{2026}") };
        self.note_long(tab, GLYPH, &getting);
        let mut work = Some(work);
        let ask = json!({"do": "get", "from": work.as_ref().map(|w| &w.from), "to": work.as_ref().map(|w| &w.to)});
        self.ask_translator(ask, move |st, v| {
            if !st.translating(tab, turn) {
                return true;
            }
            if let Some(p) = v["progress"].as_f64() {
                st.note_long(tab, GLYPH, &format!("{getting}: {}%", (p * 100.0).floor()));
                return false;
            }
            match work.take() {
                Some(w) if v["done"] == true => {
                    if bytes > 0 {
                        st.note_long(tab, GLYPH, &format!("Translating from {name}\u{2026}"));
                    }
                    st.translate_lots(w, 0);
                }
                _ => st.not_translated(tab, turn, WRONG, &format!("Couldn\u{2019}t get {name}")),
            }
            true
        });
    }

    fn translate_lots(&mut self, work: Work, at: usize) {
        let (tab, turn) = (work.tab, work.turn);
        if at >= work.texts.len() {
            return self.note(tab, GLYPH, &format!("Translated from {}", name_of(&work.from)));
        }
        if at > 0 {
            self.note_long(tab, GLYPH, &format!("Translating from {}: {}%", name_of(&work.from), at * 100 / work.texts.len()));
        }
        let end = (at + LOT).min(work.texts.len());
        let ask = json!({"do": "translate", "from": work.from, "to": work.to, "texts": work.texts[at..end]});
        let mut work = Some(work);
        self.ask_translator(ask, move |st, v| {
            if !st.translating(tab, turn) {
                return true;
            }
            let (Some(js), Some(w)) = (v["texts"].as_array().and_then(|_| apply(at, &v["texts"])), work.take()) else {
                // What was already put in stays; the page can be shown as it was.
                st.note(tab, WRONG, "Couldn\u{2019}t translate all of this page");
                return true;
            };
            st.script(tab, &js, move |st, _| {
                if st.translating(tab, turn) {
                    st.translate_lots(w, end);
                }
            });
            true
        });
    }

    /// Asks the translator something. Its page answers in its own time, as often as it likes: `each`
    /// gets every answer, until it says that was the last (null: the translator isn't there any more).
    fn ask_translator(&mut self, mut ask: Value, each: impl FnMut(&mut State, Value) -> bool + 'static) {
        self.ev.turns += 1;
        let id = self.ev.turns;
        ask["id"] = json!(id);
        // The question and the answers cross between this script's world and the page's as events.
        let js = format!(
            "(() => {{ if (!window.__got) {{ window.__got = {{}}; document.addEventListener('tsubasa-answer', e => {{ \
             const a = JSON.parse(e.detail); (window.__got[a.id] ||= []).push(a); }}); }} \
             document.dispatchEvent(new CustomEvent('tsubasa-ask', {{ detail: {} }})); return true; }})()",
            json!(ask.to_string())
        );
        self.run_in_translator(&js, move |st, v| if v == true { st.take_answers(id, 0, Box::new(each)) } else {
            let mut each = each;
            each(st, Value::Null);
        });
    }

    fn take_answers(&mut self, id: u64, tries: u32, mut each: Box<dyn FnMut(&mut State, Value) -> bool>) {
        let js = format!("(() => {{ const g = window.__got; if (!g) return null; const a = g[{id}] || []; delete g[{id}]; return a; }})()");
        self.run_in_translator(&js, move |st, v| {
            let Some(answers) = v.as_array() else {
                each(st, Value::Null);
                return;
            };
            let heard = !answers.is_empty();
            for a in answers {
                if each(st, a.clone()) {
                    return;
                }
            }
            // (Two minutes without a word: it's stuck.)
            let tries = if heard { 0 } else { tries + 1 };
            if tries > 1200 {
                each(st, Value::Null);
                return;
            }
            let each = std::cell::RefCell::new(Some(each));
            st.after(0.1, move |st| if let Some(each) = each.borrow_mut().take() { st.take_answers(id, tries, each) });
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages_as_models_have_them() {
        for (code, want) in [("en-GB", "en"), ("fr", "fr"), ("zh-CN", "zh-Hans"), ("zh-TW", "zh-Hant"), ("zh_Hant_HK", "zh-Hant"), ("PT-br", "pt")] {
            assert_eq!(base(code), want, "{code}");
        }
        assert!(!name_of("fr").is_empty() && name_of("fr") != "fr");
    }

    #[test]
    fn the_macs_scripts_are_there() {
        assert!(crate::reader::script_in(MAC, "kCollect").is_some_and(|s| s.contains("createTreeWalker")));
        assert!(collect().is_some_and(|s| s.contains("createTreeWalker") && !s.contains("; ;") && !s.contains(";;")));
        assert!(crate::reader::script_in(MAC, "kRestore").is_some_and(|s| s.contains("originals")));
        let js = apply(250, &json!(["a \"b\""])).unwrap();
        assert!(js.ends_with(r#"(250, ["a \"b\""])"#), "{js}");
    }
}
