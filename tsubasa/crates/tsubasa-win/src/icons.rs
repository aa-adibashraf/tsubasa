//! A space's icon: the Mac's catalogue (tsubasa_theme.mm's Catalogue, group for group and index for
//! index) in Windows' own icon font, and the picker for it: a search field, then the icons by
//! group. Where the font has nothing like the Mac's, the nearest there is stands in its place; the
//! icons are ones both of Windows' icon fonts have (10's and 11's).

use crate::draw::press;
use crate::gfx::{Align, Font, C, R};
use crate::ui::{self, key};
use crate::win::{Focus, State};
use std::rc::Rc;

/// Each group's icons and the words that find them.
type Group = (&'static str, &'static [(char, &'static str)]);

pub const CATALOGUE: [Group; 9] = [
    ("General", &[
        ('\u{E943}', "code dev developer programming html web"),
        ('\u{E80F}', "house home"),
        ('\u{E82D}', "book reading"),
        ('\u{E81E}', "layers stack"),
        ('\u{E734}', "star favourite favorite"),
        ('\u{EB51}', "heart love"),
        ('\u{E945}', "bolt lightning energy"),
        ('\u{E7C1}', "flag"),
        ('\u{E8A4}', "bookmark list"),
        ('\u{E8EC}', "tag label price"),
        ('\u{E8B7}', "folder files"),
        ('\u{E8C3}', "tray inbox mail open"),
        ('\u{E7B8}', "archive box storage"),
        ('\u{E724}', "paper plane send mail message telegram"),
        ('\u{EA8F}', "bell notification alert"),
        ('\u{E718}', "pin pinned"),
    ]),
    ("Work", &[
        ('\u{E821}', "briefcase work job office business"),
        ('\u{E731}', "building office company city"),
        ('\u{E9F9}', "chart bar stats analytics graph"),
        ('\u{EB05}', "chart pie stats analytics finance"),
        ('\u{E8A5}', "document file notes writing"),
        ('\u{E787}', "calendar date schedule events"),
        ('\u{E9D5}', "checklist todo tasks list"),
        ('\u{E8FD}', "list notes"),
        ('\u{E715}', "envelope mail email letter inbox message"),
        ('\u{E717}', "phone call contact"),
        ('\u{E716}', "people team friends social"),
        ('\u{E77B}', "person profile account user me"),
        ('$', "dollar money finance bank"),
        ('\u{E8C7}', "credit card money payment bank shopping"),
        ('\u{E7BF}', "cart shopping store buy"),
        ('\u{E823}', "clock time history"),
    ]),
    ("Making", &[
        ('\u{EC7A}', "hammer build tools"),
        ('\u{E90F}', "wrench tools settings fix"),
        ('\u{E771}', "paintbrush art design paint"),
        ('\u{E790}', "palette art design colour color"),
        ('\u{E70F}', "pencil write draw edit"),
        ('\u{E8C6}', "scissors cut"),
        ('\u{E722}', "camera photo picture"),
        ('\u{E91B}', "photo image picture gallery"),
        ('\u{E8B2}', "film movie video cinema"),
        ('\u{E8D6}', "music song audio"),
        ('\u{E720}', "microphone podcast record audio"),
        ('\u{E7F6}', "headphones music audio listen"),
        ('\u{E7FC}', "gamecontroller games play gaming"),
        ('\u{EA86}', "puzzle piece extension game"),
        ('\u{F158}', "cube 3d box model"),
        ('\u{E756}', "terminal code shell console dev"),
    ]),
    ("Learning", &[
        ('\u{E7BE}', "graduation school university study education"),
        ('\u{E8F1}', "books library reading study"),
        ('\u{EA91}', "thought brain think mind ai"),
        ('\u{EA80}', "lightbulb idea"),
        ('\u{F22C}', "atom molecule science physics"),
        ('\u{192}', "function math maths"),
        ('\u{EF3C}', "dropper science chemistry lab"),
        ('\u{E909}', "globe world web internet travel"),
        ('\u{E816}', "directions map travel location places"),
        ('\u{E8A1}', "newspaper news reading"),
        ('\u{E736}', "open book reading"),
        ('\u{E8C1}', "characters dictionary language"),
        ('\u{E8BD}', "quote chat message talk"),
        ('\u{E721}', "magnifying glass search research"),
        ('\u{E9CA}', "thermometer science lab test"),
        ('\u{ED5E}', "ruler design measure"),
    ]),
    ("Life", &[
        ('\u{E8BE}', "leaf nature plant green"),
        ('\u{EC0A}', "leaves tree nature forest"),
        ('\u{E706}', "sun weather day"),
        ('\u{E708}', "moon night sleep"),
        ('\u{E753}', "cloud weather sky"),
        ('\u{EA38}', "snowflake winter cold"),
        ('\u{ECAD}', "flame fire hot trending"),
        ('\u{EB42}', "drop water"),
        ('\u{E902}', "group pet dog cat animal"),
        ('\u{ED56}', "pizza food restaurant cooking recipe eat"),
        ('\u{EC32}', "cup coffee tea cafe"),
        ('\u{E805}', "walk run sport fitness exercise health"),
        ('\u{E7E3}', "boat ferry sea travel"),
        ('\u{E709}', "airplane travel flight trip"),
        ('\u{E804}', "car drive travel"),
        ('\u{E913}', "stay hotel home sleep bed"),
    ]),
    ("Fun", &[
        ('\u{F4A5}', "sparkles magic ai new"),
        ('\u{F133}', "surprise wand magic gift present birthday"),
        ('\u{EB95}', "award crown king queen premium"),
        ('\u{E899}', "laugh smile fun face"),
        ('\u{ED55}', "balloon party birthday"),
        ('\u{EC24}', "party popper celebration fun"),
        ('\u{F119}', "mask theatre theater drama entertainment"),
        ('\u{E8E1}', "thumbs up like good"),
        ('\u{221E}', "infinity"),
        ('\u{EA3B}', "circle"),
        ('\u{E73B}', "square"),
        ('\u{F139}', "triangle"),
        ('\u{E82C}', "diamond"),
        ('\u{EBD2}', "hexagon model"),
        ('\u{EC61}', "seal check done"),
        ('\u{F16A}', "burst dots"),
    ]),
    ("Tech", &[
        ('\u{E968}', "server servers hosting cloud backend"),
        ('\u{E950}', "cpu chip computer hardware"),
        ('\u{E977}', "desktop computer pc"),
        ('\u{E7F8}', "laptop computer notebook"),
        ('\u{E8EA}', "phone mobile iphone android"),
        ('\u{EC59}', "drive disk storage backup"),
        ('\u{EC27}', "network internet web"),
        ('\u{E72E}', "lock security private password"),
        ('\u{E8D7}', "key password security"),
        ('\u{EA18}', "shield security privacy"),
        ('\u{EBE8}', "bug ant debug"),
        ('\u{F259}', "app window code json dev"),
        ('\u{E713}', "gear settings"),
        ('\u{E8F2}', "bubbles chat messages talk social"),
        ('\u{E714}', "video call meeting camera"),
        ('\u{E786}', "play youtube video watch stream"),
        ('\u{E7F4}', "tv television watch stream screen"),
    ]),
    ("Places and money", &[
        ('\u{E719}', "bag shopping"),
        ('\u{EC09}', "groceries storefront shop store food"),
        ('\u{EE94}', "coin money cash"),
        ('\u{20BF}', "bitcoin crypto money"),
        ('\u{E825}', "bank government museum columns"),
        ('\u{ECAF}', "place location map pin"),
        ('\u{E7C0}', "tram train transit travel"),
        ('\u{ED39}', "sunrise mountain hiking outdoors nature"),
        ('\u{E914}', "guide beach holiday vacation travel"),
        ('\u{EAFC}', "growth market stocks finance"),
        ('\u{EA99}', "broom cleaning chores home"),
    ]),
    ("Health and play", &[
        ('\u{E95E}', "heartbeat health"),
        ('\u{F10E}', "cross health medical doctor"),
        ('\u{E95B}', "headset support help call"),
        ('\u{E726}', "gym fitness workout run sport"),
        ('\u{F272}', "target goal football sport"),
        ('\u{E95A}', "podcast broadcast radio sport"),
        ('\u{F4AA}', "sticker fun movies cinema"),
        ('\u{EDFB}', "pen nib writing drawing design"),
        ('\u{E90B}', "playlist music piano guitar band"),
        ('\u{E7BC}', "reading list book"),
    ]),
];

fn all() -> impl Iterator<Item = &'static (char, &'static str)> { CATALOGUE.iter().flat_map(|g| g.1) }

/// The icon a space has by its number (layers for one there isn't).
pub fn space_icon(i: u32) -> char { all().nth(i as usize).map_or('\u{E81E}', |x| x.0) }

/// Whether what's typed finds an icon: every word of it starts one of the icon's, or it starts its
/// group's name.
fn found(typed: &str, group: &str, words: &str) -> bool {
    let q = typed.trim().to_lowercase();
    q.is_empty() || group.to_lowercase().starts_with(&q) || q.split_whitespace().all(|part| words.split(' ').any(|w| w.starts_with(part)))
}

const SEARCH: &str = "icons/search";

impl State {
    /// The space's icons, in place of its name and colours; and back.
    pub fn show_icons(&mut self, on: bool) {
        self.theme_icons = on;
        let k = key(SEARCH);
        self.ui.scroll.remove(&key("icons/all"));
        self.ui.fields.entry(k).or_default().set("", false);
        if on {
            self.icons_fresh = true;
        } else {
            self.ui_blur();
            self.focus = Focus::Pop;
        }
    }
}

/// The picker (the Mac's TsubasaIconPicker, 320 by 380).
pub fn picker(st: &mut State, space: u32) {
    let c = crate::draw::pop_card(st, 320.0, 380.0f32.min(st.h - st.look.band - 24.0));
    let info = st.spaces.get(space as usize).cloned().unwrap_or_default();
    let pick = move |st: &mut State, i: u32| {
        st.core.space_edit(space, None, Some(i));
        st.show_icons(false);
    };

    // Back to the theme, then the search field.
    let br = R::new(c.x + 12.0, c.y + 12.0, 30.0, 30.0);
    let h = ui::act(st, br, "icons/back", |st| st.show_icons(false));
    ui::tip(st, h, "Back");
    let z = press(st, br, h, 0.94);
    let k = st.lit(h);
    st.g.round(br, 15.0, C::white(0.06 + 0.08 * k));
    st.g.icon('\u{E76B}', br, 11.0, C::white(0.85));
    st.g.unscale(z);
    let track = R::new(c.x + 50.0, c.y + 12.0, 258.0, 30.0);
    st.g.round(track, 15.0, C::white(0.08));
    st.g.stroke_round(track.inset(0.5, 0.5), 14.5, C::white(0.1), 1.0);
    st.g.icon('\u{E721}', R::new(c.x + 60.0, track.y, 16.0, 30.0), 11.5, C::white(0.5));
    let typed = st.ui.fields.get(&key(SEARCH)).map(|f| f.text()).unwrap_or_default();
    let first = {
        let mut i = 0;
        CATALOGUE.iter().find_map(|(g, icons)| icons.iter().find_map(|(_, w)| { i += 1; found(&typed, g, w).then_some(i - 1) }))
    };
    // Enter takes the first (not the field being left).
    let enter = Rc::new(move |st: &mut State, _: String| {
        if let Some(i) = first.filter(|_| st.ui.field.is_some()) {
            pick(st, i);
        }
    });
    ui::bare_edit(st, R::new(c.x + 81.0, track.y, 200.0, 30.0), SEARCH, None, "Search icons", 13.0, Some(Rc::new(|st, _| drop(st.ui.scroll.remove(&key("icons/all"))))), Some(enter));
    if std::mem::take(&mut st.icons_fresh) {
        st.ui_focus(key(SEARCH));
    }
    if !typed.is_empty() {
        let r = R::new(c.x + 284.0, c.y + 17.0, 20.0, 20.0);
        ui::icon_button(st, r, "icons/clear", '\u{EB90}', 12.0, C::white(0.45), Rc::new(|st| {
            st.ui.fields.entry(key(SEARCH)).or_default().set("", false);
            st.ui.scroll.remove(&key("icons/all"));
        }));
    }

    let view = R::new(c.x, c.y + 52.0, c.w, c.h - 52.0 - 1.0);
    let tint = C::rgb(info.swatch, 1.0);
    ui::scroll(st, view, "icons/all", |st, y0| {
        const CELL: f32 = 42.0;
        let mut y = y0 + 4.0;
        let mut index = 0;
        for (group, icons) in &CATALOGUE {
            let hits: Vec<(u32, char, &str)> = icons.iter().enumerate().filter(|(_, (_, w))| found(&typed, group, w)).map(|(i, (g, w))| (index + i as u32, *g, *w)).collect();
            index += icons.len() as u32;
            if hits.is_empty() {
                continue;
            }
            st.g.text(&group.to_uppercase(), R::new(c.x + 17.0, y + 4.0, 200.0, 14.0), Font::Semi, 10.5, C::white(0.45), Align::Left);
            y += 24.0;
            for (n, (i, glyph, words)) in hits.iter().copied().enumerate() {
                let r = R::new(c.x + 13.0 + (n % 7) as f32 * CELL, y + (n / 7) as f32 * CELL, CELL - 4.0, CELL - 4.0);
                if r.bottom() < view.y || r.y > view.bottom() {
                    continue;
                }
                let h = ui::act(st, r, &format!("theme/icon/{i}"), move |st| pick(st, i));
                ui::tip(st, h, words.split(' ').next().unwrap_or_default());
                let on = info.icon == i;
                let z = press(st, r, h, 0.88);
                let k = st.lit(h);
                st.g.round(r, 11.0, if on { tint } else { C::white(0.05 + 0.11 * k) });
                st.g.icon(glyph, r, 16.0, C::white(if on { 1.0 } else { 0.9 }));
                st.g.unscale(z);
            }
            y += hits.len().div_ceil(7) as f32 * CELL + 8.0;
        }
        if first.is_none() {
            st.g.text("No icons match", R::new(c.x, y0 + 40.0, c.w, 18.0), Font::Ui, 13.0, C::white(0.55), Align::Center);
        }
        y
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn as_many_as_the_macs() {
        assert_eq!(CATALOGUE.map(|g| g.1.len()), [16, 16, 16, 16, 16, 16, 17, 11, 10]);
        let mut seen: Vec<char> = all().map(|x| x.0).collect();
        seen.sort_unstable();
        seen.dedup();
        assert_eq!(seen.len(), all().count(), "no icon twice");
        assert_eq!(space_icon(1), '\u{E80F}');
        assert_eq!(space_icon(9999), '\u{E81E}');
    }

    #[test]
    fn words_find_them() {
        assert!(found("", "Work", "mail"));
        assert!(found("wor", "Work", "phone"));
        assert!(found("ma em", "Work", "envelope mail email"));
        assert!(!found("ail", "General", "envelope mail"));
    }
}
