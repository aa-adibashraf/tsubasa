//! Reader (tsubasa_reader.mm): a page's article on its own, over the page. What runs in the page is
//! the Mac's: Defuddle finds the article there and the scripts in tsubasa_reader.mm show it, read
//! from that file as this is built, so the two can't come apart.

use serde_json::{Value, json};

use crate::extras::is_web;
use crate::gfx::{Align, C, Font, R};
use crate::ui;
use crate::win::State;

const MAC: &str = include_str!("../../../host/tsubasa_reader.mm");
const LIBRARY: &str = include_str!("../../../host/reader/defuddle.full.js");

const THEMES: [&str; 4] = ["auto", "light", "sepia", "dark"];
/// Where the page's own style while Reader's on begins.
const SHEET: &str = "page.replaceSync('";
/// The height of its look in the site card.
pub const LOOK_H: f32 = 76.0;

/// One of a Mac file's scripts, by the name it has there.
pub fn script_in(mac: &'static str, name: &str) -> Option<&'static str> {
    let at = mac.split_once(&format!("NSString* const {name} = @"))?.1;
    match at.strip_prefix("R\"JS(") {
        Some(js) => js.split_once(")JS\"").map(|s| s.0),
        None => at.strip_prefix('"')?.split_once("\";").map(|s| s.0),
    }
}

fn script(name: &str) -> Option<&'static str> { script_in(MAC, name) }

/// The look as saved, whole and within bounds.
fn clean(v: &Value) -> Value {
    let theme = v["theme"].as_str().filter(|t| THEMES.contains(t)).unwrap_or("auto");
    json!({"theme": theme, "size": v["size"].as_f64().unwrap_or(19.0).round().clamp(13.0, 32.0), "serif": v["serif"].as_bool().unwrap_or(false)})
}

impl State {
    fn reader_look(&self) -> Value { clean(self.prefs.get("reader.look").unwrap_or(&Value::Null)) }

    /// On, or off again when it's on. A page with no article says so in its grip.
    pub fn toggle_reader(&mut self, tab: u64) {
        if !is_web(&self.url_of(tab)) {
            return self.note(tab, '\u{E8A5}', "No article on this page");
        }
        let Some(toggle) = script("kToggle") else { return };
        self.script(tab, toggle, move |st, v| {
            if v == "off" {
                st.ev.reading.remove(&tab);
                return;
            }
            let (Some(show), true) = (script("kShow"), v.is_string()) else { return st.no_article(tab) };
            let library = if v == "need" { LIBRARY } else { "" };
            // Windows' scroll bars take room: the page's own goes while the article's is there.
            let show = show.replace(SHEET, &format!("{SHEET}html {{ scrollbar-width: none !important; }} "));
            let show = show.replace("(LOOK)", &format!("({})", st.reader_look()));
            st.script(tab, &format!("{library}\n;{show}"), move |st, v| {
                if v == "on" {
                    st.ev.reading.insert(tab);
                } else {
                    st.no_article(tab);
                }
            });
        });
    }

    fn no_article(&mut self, tab: u64) {
        self.ev.reading.remove(&tab);
        self.note(tab, '\u{E8A5}', "No article on this page");
    }

    /// Whether it's on in a page (Esc there takes it away without asking), for the site's card.
    pub fn check_reader(&mut self, tab: u64) {
        let Some(open) = script("kIsOpen") else { return };
        self.script(tab, open, move |st, v| {
            if v == true { st.ev.reading.insert(tab) } else { st.ev.reading.remove(&tab) };
        });
    }

    fn set_reader_look(&mut self, tab: u64, key: &'static str, v: Value) {
        let mut look = self.reader_look();
        look[key] = v;
        let look = clean(&look);
        self.set_pref("reader.look", look.clone());
        self.script(tab, &format!("{{ const h = globalThis.__tsubasaReader; if (h && h.isConnected) h.applyLook({look}); }}"), |_, _| {});
    }
}

/// Its theme, typeface and size, in the site's card.
pub fn look(st: &mut State, r: R, tab: u64) {
    let now = st.reader_look();
    let theme = THEMES.iter().position(|t| now["theme"] == *t).unwrap_or(0);
    let labels = ["Auto", "Light", "Sepia", "Dark"].map(String::from);
    ui::choice(st, R::new(r.x, r.y, r.w, 28.0), "reader/theme", &labels, theme, std::rc::Rc::new(move |st, i| st.set_reader_look(tab, "theme", json!(THEMES[i]))));
    let y = r.y + 36.0;
    let faces = ["Sans", "Serif"].map(String::from);
    let serif = now["serif"] == true;
    ui::choice(st, R::new(r.x, y, 130.0, 28.0), "reader/face", &faces, usize::from(serif), std::rc::Rc::new(move |st, i| st.set_reader_look(tab, "serif", json!(i == 1))));
    let size = now["size"].as_f64().unwrap_or(19.0);
    let step = |by: f64| std::rc::Rc::new(move |st: &mut State| st.set_reader_look(tab, "size", json!(size + by)));
    ui::button(st, R::new(r.right() - 28.0, y, 28.0, 28.0), "reader/larger", "A+", true, step(1.0));
    st.g.text(&format!("{size}"), R::new(r.right() - 68.0, y, 40.0, 28.0), Font::Semi, 12.0, C::WHITE, Align::Center);
    ui::button(st, R::new(r.right() - 96.0, y, 28.0, 28.0), "reader/smaller", "A\u{2212}", true, step(-1.0));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_macs_scripts_are_found() {
        assert!(script("kToggle").is_some_and(|s| s.starts_with("(() =>") && s.contains("'need'") && s.ends_with(")()")));
        assert!(script("kIsOpen").is_some_and(|s| s.starts_with("!!(") && s.ends_with(')')));
        assert!(script("kShow").is_some_and(|s| s.contains("new Defuddle(") && s.matches("(LOOK)").count() == 1 && s.contains(SHEET)));
        assert!(LIBRARY.contains("Defuddle"));
    }

    #[test]
    fn a_look_stays_within_bounds() {
        assert_eq!(clean(&Value::Null), json!({"theme": "auto", "size": 19.0, "serif": false}));
        assert_eq!(clean(&json!({"theme": "neon", "size": 90, "serif": true})), json!({"theme": "auto", "size": 32.0, "serif": true}));
    }
}
