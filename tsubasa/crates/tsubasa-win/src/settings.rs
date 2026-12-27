//! The settings window (tsubasa_settings.mm): sections down the left with a search over all of
//! them, the page in cards at the right. Drawn in the window, over everything; its numbers are the
//! Mac's.

use std::rc::Rc;

use serde_json::json;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::SW_SHOW;
use windows::core::{PCWSTR, w};

use crate::core::*;
use crate::gfx::{Align, C, Font, R};
use crate::sys;
use crate::ui::{self, Act, ActOn, Ask, act, act_rc};
use crate::win::{Out, State};

const SIDEBAR: f32 = 250.0;
const PAGE_W: f32 = 640.0;
const HEIGHT: f32 = 680.0;
const RADIUS: f32 = 20.0;
const INSET: f32 = 24.0;
const SLEEP_HOURS: [u32; 5] = [1, 3, 12, 24, 0];

pub const GITHUB: &str = "https://github.com/aa-adibashraf/tsubasa";
pub const CHANGELOG: &str = "https://tsubasa.download/changelog";

#[derive(Clone, Default)]
pub struct Sheet {
    pub section: &'static str,
    back: Vec<&'static str>,
    forward: Vec<&'static str>,
}

pub type Draw = Rc<dyn Fn(&mut State, R)>;

pub enum Control {
    None,
    Switch(bool, bool, ActOn<bool>),
    Choice(Vec<String>, usize, ActOn<usize>),
    /// The titles, the one chosen, whether it can be used.
    Pick(Vec<String>, usize, bool, ActOn<usize>),
    /// Its words, whether it can be pressed, what it does.
    Button(String, bool, Act),
    Slider(f32, ActOn<f32>),
    /// A text field: its text, the words when it's empty, what a new text does.
    Edit(String, &'static str, ActOn<String>),
    Text(String),
    Keys(Vec<&'static str>),
    /// Anything else: its width, how it draws.
    Own(f32, Draw),
}

pub struct Row {
    pub title: String,
    pub detail: String,
    pub control: Control,
    /// More words a search finds it by.
    words: &'static str,
}

pub struct Group {
    pub title: String,
    pub rows: Vec<Row>,
}

pub fn row(title: impl Into<String>, detail: impl Into<String>, control: Control) -> Row { Row { title: title.into(), detail: detail.into(), control, words: "" } }

impl Row {
    pub fn words(mut self, words: &'static str) -> Row {
        self.words = words;
        self
    }
}

pub fn group(title: impl Into<String>, rows: Vec<Row>) -> Group { Group { title: title.into(), rows } }

fn titles(t: &[&str]) -> Vec<String> { t.iter().map(|s| s.to_string()).collect() }

/// A core setting by its number, on or off.
fn toggle(which: u32, on: bool) -> Control { Control::Switch(on, true, Rc::new(move |st, v| st.core.set(which, u32::from(v)))) }

fn choose(which: u32, t: &[&str], values: &'static [u32], now: u32) -> Control {
    let cur = values.iter().position(|v| *v == now).unwrap_or(0);
    Control::Choice(titles(t), cur, Rc::new(move |st, i| st.core.set(which, values[i])))
}

pub fn button(label: &str, f: impl Fn(&mut State) + 'static) -> Control { Control::Button(label.into(), true, Rc::new(f)) }


pub struct Section {
    pub name: &'static str,
    detail: &'static str,
    icon: char,
    /// A heading over it in the list ("On the web").
    heading: &'static str,
}

const SECTIONS: &[Section] = &[
    Section { name: "General", detail: "How Tsubasa starts, and how you move between pages.", icon: '\u{E713}', heading: "" },
    Section { name: "Spaces", detail: "This space\u{2019}s name, icon and wallpaper. Its colours live with the space, in its button.", icon: '\u{E81E}', heading: "" },
    Section { name: "Layout", detail: "Spacing, how wide new tabs open, corners, the focus ring, folders and the tab bar.", icon: '\u{E8A9}', heading: "" },
    Section { name: "Links & Peek", detail: "Which links open in Peek, a page floating over the strip.", icon: '\u{E71B}', heading: "On the web" },
    Section { name: "Boosts", detail: "Your own changes to sites, seen only in your Tsubasa. Each keeps what it\u{2019}s for, so an agent can repair it when the site changes.", icon: '\u{E790}', heading: "" },
    Section { name: "Memory", detail: "What you read, kept on this PC for you: go back to it, search it, see what changed.", icon: '\u{E81C}', heading: "" },
    Section { name: "Agents", detail: "Your coding agents can use Tsubasa: they work in their own space, in the background, signed in as you.", icon: '\u{E99A}', heading: "" },
    Section { name: "About", detail: "Pages side by side on a strip. Built on ungoogled-chromium.", icon: '\u{E946}', heading: " " },
];

/// What the bar's right group can show: its key, its name, what it is.
pub const BAR_ITEMS: [(&str, &str, &str); 7] = [
    ("pins", "Pinned extensions", "The extensions you pin, one click away."),
    ("extensions", "Extensions", "The puzzle piece: every extension."),
    ("downloads", "Downloads", "Recent downloads, and how far they are."),
    ("memory", "Memory", "What Tsubasa uses, and pages to put to sleep."),
    ("search", "Search", "The command panel (Ctrl+T)."),
    ("searchWords", "Search in words", "\u{201C}Search Ctrl T\u{201D} in words, or just the magnifier."),
    ("layout", "Layout", "Spacing, corners and the tab bar, and all settings."),
];

/// Opens an address with whatever Windows opens it with (its settings, a folder).
pub fn shell_open(what: &str) {
    let t = sys::wide(what);
    unsafe {
        ShellExecuteW(None, w!("open"), PCWSTR(t.as_ptr()), PCWSTR::null(), PCWSTR::null(), SW_SHOW);
    }
}

/// A section by its place in the list ("": whichever was open).
pub fn section_name(i: usize) -> &'static str { SECTIONS.get(i).map_or("", |s| s.name) }

impl State {
    pub fn bar_shows(&self, item: &str) -> bool { self.prefs.on(&format!("bar.{item}"), true) }

    pub fn set_pref(&mut self, key: &str, v: impl Into<serde_json::Value>) {
        self.prefs.set(key, v);
        self.prefs_ready();
    }

    pub fn open_settings(&mut self, section: &str) {
        if self.ev.private {
            self.close_pop();
            self.core.panel_close();
            return crate::win::main_settings(SECTIONS.iter().position(|s| s.name == section).unwrap_or(usize::MAX));
        }
        self.close_pop();
        self.core.panel_close();
        self.set_overview(false);
        let name = SECTIONS.iter().find(|s| s.name == section).map(|s| s.name);
        match (&mut self.sheet, name) {
            (Some(_), None) => {}
            (Some(_), Some(n)) => self.go_section(n),
            (none, n) => *none = Some(Sheet { section: n.unwrap_or("General"), ..Sheet::default() }),
        }
        self.ui.set_text("settings/find", "");
        self.ask_host("engines", 0, json!({}));
        // The keys come here, not to the page behind.
        unsafe {
            let _ = SetFocus(Some(self.hwnd));
        }
    }

    pub fn close_settings(&mut self) {
        if self.hotkey.recording {
            self.hotkey_pressed();
        }
        self.ui_blur();
        if self.sheet.take().is_some() {
            if let Some(id) = self.focused_id() {
                self.out.push_back(Out::Activate(id, false));
            }
        }
    }

    fn go_section(&mut self, name: &'static str) {
        self.ui.set_text("settings/find", "");
        if let Some(s) = &mut self.sheet {
            if s.section != name {
                s.back.push(s.section);
                s.forward.clear();
                s.section = name;
                self.ui.scroll.insert(ui::key("settings/page"), 0.0);
                self.unease(ui::key("settings/page"));
            }
        }
    }

    fn step_section(&mut self, back: bool) {
        self.ui.set_text("settings/find", "");
        if let Some(s) = &mut self.sheet {
            let (from, to) = if back { (&mut s.back, &mut s.forward) } else { (&mut s.forward, &mut s.back) };
            if let Some(n) = from.pop() {
                to.push(s.section);
                s.section = n;
            }
        }
    }

    /// Keys while the settings are open: true when they're theirs.
    pub fn sheet_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, alt: bool) -> bool {
        match v {
            VK_ESCAPE => self.close_settings(),
            VK_W if ctrl => self.close_settings(),
            VK_F if ctrl => self.ui_focus(ui::key("settings/find")),
            VK_LEFT if alt => self.step_section(true),
            VK_RIGHT if alt => self.step_section(false),
            VK_CONTROL | VK_SHIFT | VK_MENU => {}
            // Tsubasa's other keys work as ever, with the settings out of the way.
            _ if ctrl || alt => {
                self.close_settings();
                return false;
            }
            _ => {}
        }
        true
    }

    /// An edit to a space's colours or wallpaper.
    pub fn edit_space_theme(&mut self, space: u32, f: impl FnOnce(&mut Theme)) {
        let mut t = self.core.space_theme(space);
        let before = t.clone();
        f(&mut t);
        if t != before {
            self.core.set_space_theme(space, &t);
        }
    }

    pub fn open_page(&mut self, url: &str) {
        self.close_settings();
        self.core.open_text(url);
    }

    fn groups(&mut self, section: &str) -> Vec<Group> {
        match section {
            "General" => self.general(),
            "Spaces" => self.spaces_page(),
            "Layout" => self.layout_page(),
            "Links & Peek" => self.links_page(),
            "Boosts" => self.boosts_page(),
            "Memory" => self.memory_settings(),
            "Agents" => self.agents_page(),
            _ => self.about_page(),
        }
    }

    fn general(&mut self) -> Vec<Group> {
        let s = self.core.settings().0;
        let hours = [12, 24, 72, 168];
        let mut web = vec![row("Default browser", "Links from other apps open in Tsubasa. Windows asks you to choose.", button("Open Windows Settings", |_| shell_open("ms-settings:defaultapps")))];
        if self.can("import") {
            web.push(row("Import", "Bookmarks, history and more from another browser.", button("Import\u{2026}", |st| st.open_import())).words("chrome edge firefox arc brave bookmarks passwords"));
        }
        let names: Vec<String> = self.ex.engines["names"].as_array().map(|a| a.iter().filter_map(|n| n.as_str().map(String::from)).collect()).unwrap_or_default();
        if !names.is_empty() {
            let cur = self.ex.engines["current"].as_u64().unwrap_or(0) as usize;
            web.push(
                row("Search with", "What the command panel searches the web with.", Control::Pick(names, cur, true, Rc::new(|st, i| {
                    st.ask_host("engine", 0, json!({"index": i}));
                    st.ex.engines["current"] = json!(i);
                })))
                .words("engine google duckduckgo bing"),
            );
        }
        web.push(row("Block ads and trackers", "Turn it off for one site from its card, under the page\u{2019}s grip.", toggle(14, s.shield != 0)).words("shield ublock adblock"));
        if let Some(on) = self.ev.preloads {
            web.push(
                row("Preload pages", "Gets links you\u{2019}re likely to open ready ahead of the click. Those sites may see a visit you don\u{2019}t make.", Control::Switch(on, true, Rc::new(|st, on| {
                    st.ask_host("preload", 0, json!({"on": on}));
                    st.ev.preloads = Some(on);
                })))
                .words("preload prefetch prerender preconnect faster speed privacy links predict"),
            );
        }
        web.push(row("Everything else", "Privacy, permissions, languages and the rest are the browser\u{2019}s own.", button("Browser Settings\u{2026}", |st| {
            st.close_settings();
            st.out.push_back(Out::BrowserPage(0));
        })));
        let bar = BAR_ITEMS
            .iter()
            .filter(|(key, ..)| *key != "pins" || self.can("extensions"))
            .map(|(key, name, detail)| {
                let k = format!("bar.{key}");
                let usable = *key != "searchWords" || self.bar_shows("search");
                row(*name, *detail, Control::Switch(self.bar_shows(key), usable, Rc::new(move |st, v| st.set_pref(&k, v)))).words("tab bar items hide show")
            })
            .collect();
        vec![
            group(
                "At launch",
                vec![
                    row("Pages from last time", "", Control::Pick(titles(&["Restore every page", "Keep pinned pages only", "Restore, sweep unused ones"]), s.launch as usize, true, Rc::new(|st, i| st.core.set(5, i as u32))))
                        .words("restore session startup"),
                    row(
                        "Sweep pages not used for",
                        "Swept pages go to the Archive, in the command panel.",
                        Control::Pick(titles(&["12 hours", "A day", "3 days", "A week"]), hours.iter().position(|h| *h == s.sweep_hours).unwrap_or(1), s.launch == 2, Rc::new(move |st, i| st.core.set(6, hours[i]))),
                    ),
                ],
            ),
            group(
                "Moving around",
                vec![
                    row("Recent pages", "What Ctrl+Tab goes through.", choose(10, &["This space", "Every space"], &[0, 1], s.switcher_all_spaces)).words("switcher"),
                    row("Asleep pages wake", "Moving to one shows it; it loads when it wakes.", choose(13, &["When focused", "When clicked"], &[1, 0], s.wake_on_focus)),
                    row(
                        "Unused pages go to sleep",
                        "After this long out of sight, to free memory. Not pinned pages, or ones with sound, a call or something typed.",
                        Control::Pick(
                            titles(&["After an hour", "After 3 hours", "After 12 hours", "After a day", "Never"]),
                            SLEEP_HOURS.iter().position(|h| *h == s.sleep_hours).unwrap_or(1),
                            self.can("may-sleep"),
                            Rc::new(|st, i| st.core.set(21, SLEEP_HOURS[i])),
                        ),
                    )
                    .words("sleep asleep memory saver idle unused automatic hours battery ram"),
                    row("Search from anywhere", self.hotkey_detail(), button(&self.hotkey_label(), State::hotkey_pressed)).words("shortcut global hotkey anywhere spotlight launcher command panel"),
                    row(
                        "Its links and searches open in",
                        "",
                        Control::Choice(titles(&["Mini window", "Browser"]), usize::from(self.prefs.on("anywhere.browser", false)), Rc::new(|st, i| st.set_pref("anywhere.browser", i == 1))),
                    ),
                ],
            ),
            group("Web", web),
            group("Look", vec![row("App icon", "Shown on the taskbar while Tsubasa is open.", crate::appicon::picker()).words("app icon taskbar colour color sky midnight amethyst rose sunset jade graphite noir")]),
            group("The bar\u{2019}s right group", bar),
        ]
    }

    fn spaces_page(&mut self) -> Vec<Group> {
        let i = self.current_space();
        let Some(s) = self.spaces.get(i as usize).cloned() else { return vec![] };
        let t = self.core.space_theme(i);
        let sky = t.source == 4 && t.image == tsubasa_core::model::BUILTIN_SKY;
        let picture = if sky { 4 } else if t.source == 4 { 5 } else { t.source as usize };
        let mut this = vec![
            row("Name", "", Control::Edit(s.name.clone(), "Name", Rc::new(move |st, v| {
                let v = v.trim();
                if !v.is_empty() {
                    st.core.space_edit(i, Some(v), None);
                }
            }))),
            row("Icon", "Dozens of symbols, by kind, with search.", Control::Own(28.0, Rc::new(move |st, r| {
                let Some(s) = st.spaces.get(i as usize).cloned() else { return };
                let h = act(st, r, "set/space/icon", move |st| {
                    st.close_settings();
                    st.open_theme(i);
                    st.show_icons(true);
                });
                ui::tip(st, h, "Pick another");
                let z = crate::draw::press(st, r, h, 0.9);
                st.g.circle(r.cx(), r.cy(), 14.0, C::rgb(s.swatch, 1.0));
                st.g.icon(crate::icons::space_icon(s.icon), r, 13.0, if crate::draw::is_light(s.swatch) { C::black(0.85) } else { C::WHITE });
                st.g.unscale(z);
            })))
            .words("symbol emoji picture"),
            row("Colours", "Colours, presets and the wallpaper live with the space.", button("Edit the space\u{2019}s theme\u{2026}", move |st| {
                st.close_settings();
                st.open_theme(i);
            }))
            .words("color theme palette presets swatch light dark auto"),
            row("Separate logins", "This space keeps its own cookies and logins. Its pages reload when this changes.", Control::Switch(s.isolated, true, Rc::new(move |st, on| st.isolate_ask(i, on)))).words("cookies accounts"),
        ];
        if s.isolated {
            this.push(row("Its own logins", "Signs this space out of every site.", button("Clear\u{2026}", move |st| st.clear_logins_ask(i))));
        }
        if self.spaces.len() > 1 {
            this.push(row("Delete this space", "Its pages move to another space.", button("Delete\u{2026}", move |st| st.delete_space_ask(i))));
        }
        let mut wall = vec![row(
            "Picture",
            "",
            Control::Pick(titles(&["Colours", "Cumulus", "Aurora", "Dusk", "Sky", "Your own image"]), picture, true, Rc::new(move |st, v| st.space_picture(i, v))),
        )
        .words("wallpaper image background")];
        if picture == 5 {
            let name = std::path::Path::new(&t.image).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            wall.push(row("Image", name, button("Choose\u{2026}", move |st| st.pick_image(i))));
        }
        wall.push(row("Darkness", "Darkens the wallpaper, so the pages stand out.", Control::Slider(t.darkness, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.darkness = v)))));
        let mut texture = vec![
            row(
                "Dither",
                "Made for your own images; built-ins stay smooth.",
                Control::Pick(titles(&["None", "Halftone", "Bayer", "Noise"]), t.dither as usize, true, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.dither = v as u32))),
            )
            .words("texture pattern"),
            row("Two-tone", "Ink and paper from your colours.", Control::Switch(t.two_tone, t.dither != 0, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.two_tone = v)))),
            row("Grain", "", Control::Slider(t.grain / 0.6, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.grain = v * 0.6)))),
        ];
        if t.dither != 0 {
            texture.extend([
                row("Dither size", "", Control::Slider((t.cell - 1.0) / 5.0, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.cell = 1.0 + v * 5.0)))).words("cell dots coarse fine"),
                row("Contrast", "", Control::Slider((t.contrast - 0.5) / 2.0, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.contrast = 0.5 + v * 2.0)))),
                row("Exposure", "", Control::Slider(t.exposure + 0.5, Rc::new(move |st, v| st.edit_space_theme(i, |t| t.exposure = v - 0.5)))),
            ]);
        }
        // Sites that always open in a space, then a row to add one.
        let names: Vec<String> = self.spaces.iter().map(|s| s.name.clone()).collect();
        let mut rules: Vec<Row> = self
            .core
            .link_rules()
            .into_iter()
            .enumerate()
            .map(|(n, (site, space))| {
                let names = names.clone();
                let n = n as u32;
                row(site, "", Control::Own(230.0, Rc::new(move |st, r| {
                    let w = ui::picker_w(st, &names, space as usize).min(r.w - 36.0);
                    let known = (space as usize) < names.len();
                    let list = if known { names.clone() } else { vec!["Gone".into()] };
                    let pr = R::new(r.right() - 36.0 - w.max(80.0), r.y, w.max(80.0), r.h);
                    let shown = list.clone();
                    ui::picker(st, pr, &format!("rule/{n}"), &shown, if known { space as usize } else { 0 }, true, Rc::new(move |st, i| st.core.link_rule_space(n, i as u32)));
                    ui::icon_button(st, R::new(r.right() - 28.0, r.y, 28.0, 28.0), &format!("rule/{n}/x"), '\u{E711}', 9.0, C::white(0.6), Rc::new(move |st| st.core.link_rule_remove(n)));
                })))
            })
            .collect();
        let to = (self.prefs.int("rule.space", 0) as usize).min(names.len().saturating_sub(1));
        rules.push(row("Add a site", "figma.com, or *.figma.com for all of it.", Control::Own(330.0, Rc::new(move |st, r| {
            let add: Act = Rc::new(move |st| {
                let site = st.ui.text("rule/new");
                if st.core.link_rule_add(site.trim(), to as u32) {
                    st.ui.set_text("rule/new", "");
                } else {
                    st.toast("That isn\u{2019}t a site\u{2019}s address");
                }
            });
            let enter = add.clone();
            ui::edit(st, R::new(r.x, r.y, 150.0, 28.0), "rule/new", None, "Site", 12.5, None, None);
            ui::picker(st, R::new(r.x + 156.0, r.y, 116.0, 28.0), "rule/to", &names, to, true, Rc::new(|st, i| st.prefs.set("rule.space", i as i64)));
            ui::button(st, R::new(r.x + 278.0, r.y, 52.0, 28.0), "rule/add", "Add", !st.ui.text("rule/new").trim().is_empty(), enter);
        })))
        .words("link rules open links in a space"));
        vec![group(format!("This space \u{B7} {}", s.name), this), group("Wallpaper", wall), group("Texture", texture), group("Open links in a space", rules)]
    }

    fn layout_page(&mut self) -> Vec<Group> {
        let (l, s) = (self.look, self.core.settings().0);
        let mut widths = vec!["\u{2153}", "\u{BD}", "\u{2154}", "Full"];
        if self.can("script") {
            widths.push("Fit");
        }
        let mut groups = vec![
            group(
                "Pages",
                vec![
                    row("Spacing", "The space round and between pages.", choose(0, &["Tight", "Compact", "Relaxed", "Airy"], &[0, 1, 2, 3], l.spacing)),
                    row("New tabs open", if s.new_tab_width == 4 { "As wide as each site is built for." } else { "Double-click a page\u{2019}s edge to fit its site." }, choose(19, &widths, &[0, 1, 2, 3, 4], s.new_tab_width)).words("width"),
                    row("Follow the window\u{2019}s corners", "Pages\u{2019} corners and the bar\u{2019}s nest inside the window\u{2019}s.", toggle(20, l.concentric != 0)).words("concentric radius round"),
                    row("Focus", "How the page in front is marked.", choose(2, &["Glow", "Hairline", "Lift only"], &[0, 1, 3], l.ring)).words("ring"),
                    row("Folders", "", choose(3, &["Spine", "Outline"], &[0, 1], l.folders)),
                ],
            ),
            group(
                "Tab bar",
                vec![
                    row("Position", "", choose(4, &["Bottom", "Top"], &[0, 1], l.bar_top)),
                    row("Tab titles", if l.tab_titles != 0 { "Every tab shows its icon and title, shortened to fit, without the site\u{2019}s name. When the bar has no room for them, only icons." } else { "Only the page in front has its title." }, toggle(17, l.tab_titles != 0)).words("names"),
                ],
            ),
        ];
        groups.extend(self.cuttings_settings());
        groups
    }

    fn links_page(&mut self) -> Vec<Group> {
        let s = self.core.settings().0;
        vec![group(
            "Peek",
            vec![
                row("Links in pinned pages", "Open above the strip in Peek instead of as a new page.", toggle(7, s.peek_pinned != 0)),
                row("Shift-click a link", "Opens it in Peek.", Control::Switch(s.peek_shift != 0, true, Rc::new(|st, v| {
                    st.core.set(8, u32::from(v));
                    st.links_said();
                }))),
                row("Links to other sites", "Open in Peek when a page links away from its own site.", toggle(9, s.peek_cross_site != 0)),
            ],
        )]
    }

    fn about_page(&mut self) -> Vec<Group> {
        let mut tsubasa: Vec<Row> = self.crash.iter().map(|c| row("Tsubasa quit unexpectedly", &format!("{}. See the report, and send it if you like.", c.when), button("See Report\u{2026}", |st| {
            st.close_settings();
            st.show_crash();
        })).words("crash report")).collect();
        let version = self.ex.engines["version"].as_str().map(|v| format!("{} \u{B7} Chromium {v}", env!("CARGO_PKG_VERSION"))).unwrap_or_else(|| env!("CARGO_PKG_VERSION").into());
        tsubasa.extend([
            row("Version", "", Control::Text(version)),
            row("What\u{2019}s new", "Every version of Tsubasa and what changed in it.", button("See What\u{2019}s New", |st| st.open_page(CHANGELOG))).words("changelog update release notes"),
        ]);
        let k = |t: &'static str, keys: &[&'static str]| row(t, "", Control::Keys(keys.to_vec())).words("keyboard shortcuts keys");
        vec![
            group(
                "Tsubasa",
                tsubasa,
            ),
            group(
                "Open source",
                vec![
                    row("Tsubasa is free and open source", "GPL-3.0. If you like it, a star on GitHub helps others find it.", button("Star on GitHub", |st| st.open_page(GITHUB))).words("github license source code"),
                    row("Something not right?", "Tell us on GitHub: what you did, and what happened.", button("Report a Problem", |st| st.open_page(&format!("{GITHUB}/issues")))).words("bug issue feedback"),
                ],
            ),
            group(
                "Keyboard",
                vec![
                    k("New page", &["Ctrl", "T"]),
                    k("Address and page actions", &["Ctrl", "L"]),
                    k("History", &["Ctrl", "H"]),
                    k("Recent pages", &["Ctrl", "Tab"]),
                    k("The page left or right", &["Ctrl", "Alt", "\u{2190}\u{2192}"]),
                    k("Narrower or wider", &["Ctrl", "Alt", "- ="]),
                    k("A space by its number", &["Alt", "1\u{2013}9"]),
                    k("Copy the link without trackers", &["Ctrl", "Shift", "C"]),
                    k("Find in the page", &["Ctrl", "F"]),
                ],
            ),
        ]
    }

    /// A space's wallpaper by its place in the menus: Tsubasa's own, the website's sky (dithered as
    /// the first launch has it), or an image of the person's.
    pub fn space_picture(&mut self, space: u32, which: usize) {
        match which {
            4 => self.edit_space_theme(space, |t| {
                t.source = 4;
                t.image = tsubasa_core::model::BUILTIN_SKY.into();
                t.dither = 2;
                t.two_tone = false;
            }),
            5 => self.pick_image(space),
            v => self.edit_space_theme(space, |t| t.source = v as u32),
        }
    }

    /// One colour more or fewer in a space's theme.
    pub fn theme_dots(&mut self, space: u32, by: i32) {
        self.edit_space_theme(space, |t| {
            t.dots = (t.dots as i32 + by).clamp(1, 3) as u32;
            // New ones start near the first one's colour, as the Mac's do.
            for i in 1..3 {
                if t.sat[i] <= 0.01 {
                    t.hue[i] = (t.hue[0] + 40.0 * i as f32) % 360.0;
                    t.sat[i] = 0.7;
                }
            }
        });
    }

    /// An image of the person's own for a space's wallpaper.
    pub fn pick_image(&mut self, space: u32) {
        self.choose_file("Images", "*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.webp", move |st, path| {
            st.edit_space_theme(space, |t| {
                t.source = 4;
                t.image = path.clone();
            })
        });
    }

    fn isolate_ask(&mut self, i: u32, on: bool) {
        let Some(s) = self.spaces.get(i as usize).cloned() else { return };
        if s.pages == 0 {
            self.core.space_isolate(i, on);
            return;
        }
        let pages = if s.pages == 1 { "Its page reloads".to_string() } else { format!("Its {} pages reload", s.pages) };
        let (title, detail) = if on {
            (format!("Give {} its own logins?", s.name), format!("{pages}, signed out of the sites in it until you sign in there."))
        } else {
            (format!("Use the shared logins in {}?", s.name), format!("{pages} with the shared logins. This space\u{2019}s own logins are kept for when you turn this on again."))
        };
        self.ask(Ask { title, detail, yes: if on { "Turn On".into() } else { "Turn Off".into() }, danger: false, act: Rc::new(move |st| st.core.space_isolate(i, on)), no: None, ..Default::default() });
    }

    fn clear_logins_ask(&mut self, i: u32) {
        let Some(s) = self.spaces.get(i as usize).cloned() else { return };
        self.ask(Ask {
            title: format!("Clear {}\u{2019}s own logins?", s.name),
            detail: "This signs the space out of every site and deletes the cookies and site data it keeps apart. It can\u{2019}t be undone. The shared logins aren\u{2019}t touched.".into(),
            yes: "Clear".into(),
            danger: true,
            act: Rc::new(move |st| {
                let p = st.core.space_partition(i);
                if p != 0 {
                    st.out.push_back(Out::ClearPartition(p));
                    st.toast("Signed out of every site in this space");
                }
            }),
            no: None,
            ..Default::default()
        });
    }
}

/// How tall a row is at width `w`, and its detail's height.
/// The room a control takes from the words beside it.
fn beside(w: f32) -> f32 { if w > 0.0 { w + 20.0 } else { 0.0 } }

fn row_size(st: &State, r: &Row, w: f32) -> (f32, f32) {
    if r.detail.is_empty() {
        return (48.0, 0.0);
    }
    let dh = st.g.wrap_h(&r.detail, w - 32.0 - beside(control_w(st, &r.control)), Font::Ui, 12.5);
    ((13.0 + 18.0 + 3.0 + dh + 13.0f32).max(60.0), dh)
}

fn control_w(st: &State, c: &Control) -> f32 {
    match c {
        Control::None => 0.0,
        Control::Switch(..) => ui::SWITCH_W,
        Control::Choice(t, ..) => ui::choice_w(st, t),
        Control::Pick(t, cur, ..) => ui::picker_w(st, t, *cur),
        Control::Button(t, ..) => ui::button_w(st, t),
        Control::Slider(..) => 180.0,
        Control::Edit(..) => 200.0,
        Control::Text(t) => st.g.text_w(t, Font::Ui, 13.0) + 2.0,
        Control::Keys(k) => crate::draw::keys_w_h(st, &k.iter().map(|s| s.to_string()).collect::<Vec<_>>(), 20.0),
        Control::Own(w, _) => *w,
    }
}

fn draw_groups(st: &mut State, groups: Vec<Group>, x: f32, mut y: f32, w: f32, seen: R) -> f32 {
    for g in groups {
        if g.rows.is_empty() {
            continue;
        }
        if !g.title.is_empty() {
            st.g.text(&g.title, R::new(x + 16.0, y, w - 32.0, 20.0), Font::Semi, 13.5, C::white(0.88), Align::Left);
            y += 28.0;
        }
        let sizes: Vec<(f32, f32)> = g.rows.iter().map(|r| row_size(st, r, w)).collect();
        let card = R::new(x, y, w, sizes.iter().map(|s| s.0).sum());
        st.g.round(card, 14.0, C::white(0.045));
        st.g.stroke_round(card.inset(0.5, 0.5), 13.5, C::white(0.06), 1.0);
        for (i, r) in g.rows.iter().enumerate() {
            let (h, dh) = sizes[i];
            let rr = R::new(x, y, w, h);
            y += h;
            if rr.bottom() < seen.y || rr.y > seen.bottom() {
                continue;
            }
            if i > 0 {
                st.g.fill(R::new(rr.x + 16.0, rr.y, rr.w - 32.0, 1.0), C::white(0.065));
            }
            let cw = control_w(st, &r.control);
            let tw = w - 32.0 - beside(cw);
            if r.detail.is_empty() {
                st.g.text(&r.title, R::new(rr.x + 16.0, rr.y, tw, h), Font::Ui, 14.0, C::white(0.94), Align::Left);
            } else {
                st.g.text(&r.title, R::new(rr.x + 16.0, rr.y + 12.0, tw, 20.0), Font::Ui, 14.0, C::white(0.94), Align::Left);
                st.g.text_wrap(&r.detail, R::new(rr.x + 16.0, rr.y + 34.0, tw, dh + 4.0), Font::Ui, 12.5, C::white(0.5));
            }
            let name = format!("set/{}/{}", g.title.split(" \u{203A} ").last().unwrap_or(""), r.title);
            let at = |ch: f32| R::new(rr.right() - 16.0 - cw, rr.y + ((h - ch) / 2.0).round(), cw, ch);
            match &r.control {
                Control::None => {}
                Control::Switch(on, usable, f) => ui::switch(st, at(ui::SWITCH_H), &name, *on, *usable, f.clone()),
                Control::Choice(t, cur, f) => ui::choice(st, at(28.0), &name, t, *cur, f.clone()),
                Control::Pick(t, cur, usable, f) => ui::picker(st, at(28.0), &name, t, *cur, *usable, f.clone()),
                Control::Button(t, usable, f) => ui::button(st, at(28.0), &name, t, *usable, f.clone()),
                Control::Slider(v, f) => ui::slider(st, at(24.0), &name, *v, f.clone()),
                Control::Edit(v, ph, f) => ui::edit(st, at(28.0), &name, Some(v), ph, 13.0, None, Some(f.clone())),
                Control::Text(t) => st.g.text(t, at(20.0), Font::Ui, 13.0, C::white(0.6), Align::Right),
                Control::Keys(k) => {
                    let k: Vec<String> = k.iter().map(|s| s.to_string()).collect();
                    crate::draw::keycaps(st, &k, rr.right() - 16.0, rr.cy(), 20.0, 0.95);
                }
                Control::Own(_, f) => f(st, at(28.0)),
            }
        }
        y += 26.0;
    }
    y
}

/// What dims the window behind it; a press there closes it.
pub fn scrim(st: &mut State) -> (f32, f32) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    st.g.fill(full, C::black(0.42));
    act(st, full, "settings/out", |st| st.close_settings());
    (0.0, 0.0)
}

pub fn draw(st: &mut State) {
    let Some(sheet) = st.sheet.clone() else { return };
    let w = (SIDEBAR + PAGE_W).min(st.w - 40.0);
    let h = HEIGHT.min(st.h - 40.0);
    let c = R::new(((st.w - w) / 2.0).round(), ((st.h - h) / 2.0).round(), w, h);
    ui::card(st, c, RADIUS);
    st.g.push_round_clip(c, RADIUS);
    st.g.fill(c, C(0.098, 0.098, 0.1, 1.0));
    let side = R::new(c.x, c.y, SIDEBAR.min(w * 0.4), h);
    st.g.fill(side, C(0.122, 0.122, 0.1245, 1.0));
    st.g.fill(R::new(side.right() - 1.0, c.y, 1.0, h), C::white(0.05));

    // The search, then the sections.
    st.g.text("Settings", R::new(side.x + 22.0, side.y + 14.0, 160.0, 26.0), Font::Semi, 15.0, C::white(0.94), Align::Left);
    ui::edit(st, R::new(side.x + 14.0, side.y + 50.0, side.w - 28.0, 32.0), "settings/find", None, "Search settings\u{2026}", 13.0, None, None);
    let find = st.ui.text("settings/find").trim().to_lowercase();
    let mut y = side.y + 98.0;
    for s in SECTIONS {
        if s.name == "Agents" && !st.agents_there() {
            continue;
        }
        if s.name == "Boosts" && !st.can("script") {
            continue;
        }
        if s.heading == " " {
            y += 14.0;
        } else if !s.heading.is_empty() {
            st.g.text(s.heading, R::new(side.x + 22.0, y + 8.0, side.w - 40.0, 24.0), Font::Medium, 12.5, C::white(0.42), Align::Left);
            y += 36.0;
        }
        let r = R::new(side.x + 10.0, y + 1.0, side.w - 20.0, 32.0);
        let hname = format!("settings/{}", s.name);
        let hh = act(st, r, &hname, move |st| {
            st.ui_blur();
            st.go_section(s.name)
        });
        let here = s.name == sheet.section && find.is_empty();
        if here {
            st.g.round(r, 9.0, C::white(0.085));
        } else if ui::hover(st, hh) {
            st.g.round(r, 9.0, C::white(0.04));
        }
        st.g.icon(s.icon, R::new(side.x + 20.0, y, 24.0, 34.0), 14.0, C::white(0.82));
        st.g.text(s.name, R::new(side.x + 52.0, y, side.w - 70.0, 34.0), Font::Ui, 14.0, C::white(0.92), Align::Left);
        y += 37.0;
    }

    // The page.
    let p = R::new(side.right(), c.y, c.right() - side.right(), h);
    let sec = SECTIONS.iter().find(|s| s.name == sheet.section).unwrap_or(&SECTIONS[0]);
    let (title, detail) = if find.is_empty() { (sec.name.to_string(), sec.detail) } else { (format!("Results for \u{201C}{}\u{201D}", st.ui.text("settings/find").trim()), "Settings from every section that match.") };
    st.g.text(&title, R::new(p.x + 40.0, p.y + 26.0, p.w - 160.0, 30.0), Font::Semi, 22.0, C::white(0.96), Align::Left);
    let dh = st.g.wrap_h(detail, p.w - 80.0, Font::Ui, 13.5);
    st.g.text_wrap(detail, R::new(p.x + 40.0, p.y + 59.0, p.w - 80.0, dh + 4.0), Font::Ui, 13.5, C::white(0.55));
    // On the title's line: back and forward as a pair in one well, then Close in its own.
    let close = R::new(p.right() - INSET - 28.0, p.y + 27.0, 28.0, 28.0);
    st.g.circle(close.cx(), close.cy(), 14.0, C::white(0.07));
    let h = ui::icon_button(st, close, "settings/close", '\u{E711}', 9.5, C::white(0.85), Rc::new(|st| st.close_settings()));
    ui::tip(st, h, "Close (Esc)");
    let pair = R::new(close.x - 10.0 - 62.0, close.y, 62.0, 28.0);
    st.g.round(pair, 14.0, C::white(0.07));
    for (i, (glyph, usable)) in [('\u{E76B}', !sheet.back.is_empty()), ('\u{E76C}', !sheet.forward.is_empty())].into_iter().enumerate() {
        let r = R::new(pair.x + 2.0 + 30.0 * i as f32, pair.y + 2.0, 28.0, 24.0);
        if usable {
            let f: Act = Rc::new(move |st| st.step_section(i == 0));
            let h = ui::icon_button(st, r, if i == 0 { "settings/back" } else { "settings/forward" }, glyph, 10.0, C::white(0.85), f);
            ui::tip(st, h, if i == 0 { "Back" } else { "Forward" });
        } else {
            st.g.icon(glyph, r, 10.0, C::white(0.22));
        }
    }
    let top = p.y + 59.0 + dh + if dh > 0.0 { 16.0 } else { 6.0 };
    st.g.fill(R::new(p.x + INSET, top, p.w - 2.0 * INSET, 1.0), C::white(0.09));

    let groups = if find.is_empty() {
        st.groups(sheet.section)
    } else {
        // Every word somewhere in the row, its group or its section.
        let words: Vec<&str> = find.split_whitespace().collect();
        let mut out = vec![];
        for s in SECTIONS {
            if s.name == "Agents" && !st.agents_there() || s.name == "Boosts" && !st.can("script") {
                continue;
            }
            for g in st.groups(s.name) {
                let around = format!("{} {}", s.name, g.title).to_lowercase();
                let rows: Vec<Row> = g
                    .rows
                    .into_iter()
                    .filter(|r| {
                        let all = format!("{around} {} {} {}", r.title.to_lowercase(), r.detail.to_lowercase(), r.words);
                        words.iter().all(|w| all.contains(w))
                    })
                    .collect();
                if !rows.is_empty() {
                    out.push(group(format!("{} \u{203A} {}", s.name, g.title), rows));
                }
            }
        }
        out
    };
    let body = R::new(p.x, top + 1.0, p.w, c.bottom() - top - 1.0);
    if groups.is_empty() {
        let none = if find.is_empty() { "Nothing here yet." } else { "Nothing matches." };
        st.g.text(none, R::new(body.x, body.y + 40.0, body.w, 30.0), Font::Ui, 14.0, C::white(0.5), Align::Center);
    }
    ui::scroll(st, body, "settings/page", |st, y| draw_groups(st, groups, body.x + INSET, y + 22.0, body.w - 2.0 * INSET, body) - 6.0);
    st.g.pop_layer();
    st.g.stroke_round(c.inset(0.5, 0.5), RADIUS - 0.5, C::white(0.11), 1.0);
}

/// The bar's Layout popover: what's changed most, and the way to the rest.
/// A row of a popover that does something: an icon and words.
pub fn pop_item(st: &mut State, r: R, name: &str, glyph: char, label: &str, f: Act) {
    let h = act_rc(st, r, name, f);
    crate::draw::wash(st, r, 9.0, h, 0.08);
    st.g.icon(glyph, R::new(r.x + 10.0, r.y, 18.0, r.h), 12.5, C::white(0.95));
    st.g.text(label, R::new(r.x + 38.0, r.y, r.w - 50.0, r.h), Font::Ui, 12.5, C::white(0.95), Align::Left);
}

