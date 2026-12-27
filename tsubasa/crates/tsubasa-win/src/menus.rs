//! The right-click menus (tsubasa_menus.mm): a page's, several picked pages', a folder's, the bar's
//! and the developer's.

use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::time::Duration;

use serde_json::json;

use crate::core::*;
use crate::extras::is_web;
use crate::sys;
use crate::ui::{Ask, Item};
use crate::win::{Out, State};

/// Development servers' usual ports.
const PORTS: [u16; 16] = [3000, 3001, 3002, 4000, 4200, 4321, 5000, 5173, 5174, 6006, 8000, 8080, 8081, 8787, 8888, 9000];

/// Development servers answering on this PC now. Windows takes a couple of seconds to refuse a
/// connection to a closed port, so every port is asked at once and given a moment.
pub fn local_servers() -> Vec<u16> {
    let tries: Vec<_> = PORTS
        .iter()
        .map(|p| {
            let p = *p;
            std::thread::spawn(move || TcpStream::connect_timeout(&SocketAddr::from((Ipv4Addr::LOCALHOST, p)), Duration::from_millis(120)).is_ok().then_some(p))
        })
        .collect();
    tries.into_iter().filter_map(|t| t.join().ok().flatten()).collect()
}

impl State {
    pub fn copy(&mut self, text: &str, said: &str) {
        if sys::set_clipboard_text(self.hwnd, text) {
            self.toast(said);
        }
    }

    /// The other spaces, to pick one.
    pub fn space_items(&self, here: Option<u32>, f: impl Fn(&mut State, u32) + Clone + 'static) -> Vec<Item> {
        self.spaces
            .iter()
            .enumerate()
            .map(|(i, s)| {
                let f = f.clone();
                let i = i as u32;
                Item::new(s.name.clone(), move |st| f(st, i)).checked(here == Some(i)).enabled(here != Some(i))
            })
            .collect()
    }

    /// The picked pages' menu (a right-click on one of them).
    pub fn pages_menu(&mut self) -> Vec<Item> {
        let tabs = self.picked_in_order();
        let n = tabs.len();
        let pages = format!("{n} page{}", if n == 1 { "" } else { "s" });
        let act = |what: u32| {
            let tabs = tabs.clone();
            move |st: &mut State| {
                st.pages_do(&tabs, what, 0);
                st.picked.clear();
            }
        };
        let mut m = vec![Item::new(format!("Put {pages} in a new folder"), act(0)), Item::new("Pin or unpin", act(5)), Item::new(format!("Sleep {pages}"), act(1))];
        if self.spaces.len() > 1 {
            let t = tabs.clone();
            m.push(Item::sub(
                "Move to space",
                self.space_items(Some(self.current_space()), move |st, to| {
                    st.pages_do(&t, 4, to);
                    st.picked.clear();
                }),
            ));
        }
        m.extend([Item::line(), Item::new(format!("Archive {pages}"), act(2)), Item::new(format!("Close {pages}"), act(3))]);
        m
    }

    pub fn folder_menu(&mut self, id: u64) -> Vec<Item> {
        let collapsed = self.folds.iter().find(|f| f.id == id).is_some_and(|f| f.collapsed);
        let colours = self
            .core
            .folder_colours(id)
            .into_iter()
            .map(|(name, hue, _, current)| Item::new(name, move |st| st.core.folder_set_hue(id, hue)).checked(current))
            .collect();
        vec![
            Item::new("Rename Folder\u{2026}", move |st| st.open_folder(id)),
            Item::new(if collapsed { "Expand" } else { "Collapse" }, move |st| st.core.toggle_folder(id)),
            Item::sub("Colour", colours),
        ]
    }

    /// The bar's empty space.
    pub fn bar_menu(&mut self) -> Vec<Item> {
        let top = self.look.bar_top != 0;
        vec![
            Item::new(if top { "Tab bar at the bottom" } else { "Tab bar at the top" }, move |st| st.core.set(4, u32::from(!top))),
            Item::new("New space", |st| {
                st.core.new_space("");
            }),
            Item::line(),
            Item::new("Settings\u{2026}", |st| st.open_settings("")),
        ]
    }

    /// A copy of a page beside it.
    pub fn duplicate(&mut self, id: u64) {
        if self.can("duplicate") {
            self.ask_host("duplicate", id, json!({}));
            return;
        }
        let url = self.url_of(id);
        if !url.is_empty() {
            let partition = self.core.pages(true).iter().find(|p| p.id == id).map_or(0, |p| self.core.space_partition(p.space));
            self.core.focus(id);
            self.out.push_back(Out::Open(url, 0, partition));
        }
    }

    pub fn page_menu(&mut self, id: u64) -> Vec<Item> {
        let pages = self.core.pages(true);
        let Some(p) = pages.iter().find(|p| p.id == id).cloned() else { return vec![] };
        let (pinned, asleep, web) = (p.has(PAGE_PINNED), p.has(PAGE_ASLEEP), is_web(&p.url));
        let url = p.url.clone();
        let mut m = vec![
            Item::new(if pinned { "Unpin page" } else { "Pin page" }, move |st| st.core.page_do(id, 0)),
            Item::new("Reload", move |st| st.core.page(id, 2)).keyed("Ctrl+R"),
            Item::new("Duplicate page", move |st| st.duplicate(id)),
            Item::new("Rename page\u{2026}", move |st| st.open_rename(id)),
            Item::new("Sleep page", move |st| st.core.sleep(id)).enabled(!asleep),
            Item::new("Copy address", {
                let url = url.clone();
                move |st| st.copy(&url, "Link copied")
            }),
        ];
        // Without the trackers sites add (Ctrl+Shift+C does this for the focused page).
        let clean = self.core.clean_link(Some(&url));
        if !clean.is_empty() && clean != url {
            m.push(Item::new("Copy clean link", move |st| st.copy(&clean, "Copied without trackers")));
        }
        // The page: its bookmark, Reader, printing.
        if let Some(on) = self.bookmarked(id) {
            m.push(Item::new(if on { "Remove bookmark" } else { "Bookmark" }, move |st| st.toggle_bookmark(id)).keyed("Ctrl+D"));
        }
        if web && self.can("script") {
            m.push(Item::new("Reader", move |st| st.toggle_reader(id)).keyed("Ctrl+Alt+R").enabled(!asleep));
        }
        if web && self.can_translate() {
            m.push(Item::new(self.translate_words(id), move |st| st.toggle_translation(id)).enabled(!asleep));
        }
        if web && self.can("print") {
            m.push(Item::new("Print\u{2026}", move |st| st.ask_host("print", id, json!({}))).keyed("Ctrl+P").enabled(!asleep));
        }
        if web && self.cuttings_on() {
            m.push(Item::new("Cut out a piece\u{2026}", move |st| st.cut_out(id, None, None)).keyed("Ctrl+Alt+X").enabled(!asleep));
        }
        if web {
            m.extend(self.agent_items(&p));
            m.extend(self.watch_items(&p));
            let boosts = self.boost_items(&p);
            if !boosts.is_empty() {
                m.push(Item::sub("Boosts", boosts));
            }
        }
        m.push(Item::line());

        let mut widths: Vec<Item> = ["\u{2153}", "\u{BD}", "\u{2154}", "Full"]
            .iter()
            .enumerate()
            .map(|(w, name)| Item::new(*name, move |st| st.core.page_width(id, w as u32)).checked(p.width == w as u32))
            .collect();
        if self.can("script") {
            widths.push(Item::line());
            widths.push(Item::new("Fit the site", move |st| st.fit_page(id, false)).checked(p.width >= 20000));
        }
        m.push(Item::sub("Width", widths));

        let mut to = self.space_items(Some(p.space), move |st, i| st.core.page_move(id, i));
        to.push(Item::line());
        to.push(Item::new("New space", move |st| {
            let i = st.core.new_space("");
            st.core.page_move(id, i);
        }));
        m.push(Item::sub("Move to space", to));

        // Always open this site in a space (a link rule; Settings > Spaces lists them).
        let site = self.core.link_rule_site(&url);
        if !site.is_empty() {
            let ruled = self.core.link_rules().iter().find(|r| r.0 == site).map(|r| r.1);
            let items = self
                .spaces
                .iter()
                .enumerate()
                .map(|(i, s)| {
                    let site = site.clone();
                    Item::new(s.name.clone(), move |st| {
                        st.core.link_rule_add(&site, i as u32);
                    })
                    .checked(ruled == Some(i as u32))
                })
                .collect();
            m.push(Item::sub(format!("Always open {site} in"), items));
        }

        // Along the strip, where there's room to go.
        let here: Vec<u64> = pages.iter().filter(|q| q.space == p.space && !q.has(PAGE_CLOSING) && !q.has(PAGE_PEEK) && !q.has(PAGE_MINI)).map(|q| q.id).collect();
        let at = here.iter().position(|q| *q == id);
        for (title, by, keys, room) in [
            ("Move left", -1, "Ctrl+Alt+Shift+Left", at.is_some_and(|i| i > 0)),
            ("Move right", 1, "Ctrl+Alt+Shift+Right", at.is_some_and(|i| i + 1 < here.len())),
        ] {
            m.push(
                Item::new(title, move |st| {
                    st.core.page_shift(id, by);
                })
                .keyed(keys)
                .enabled(room),
            );
        }
        m.push(Item::line());
        m.push(Item::sub("Developer", self.developer_menu(&p)));
        if p.folder != 0 {
            let f = p.folder;
            m.push(Item::new("Rename Folder\u{2026}", move |st| st.open_folder(f)));
            m.push(Item::new("Take Out of Folder", move |st| st.core.page_do(id, 2)));
        } else if !pinned {
            m.push(Item::new("New Folder with Page\u{2026}", move |st| {
                st.core.page_do(id, 1);
                // Named straight away.
                if let Some(f) = st.core.pages(true).iter().find(|q| q.id == id && q.folder != 0).map(|q| q.folder) {
                    st.after(0.05, move |st| st.open_folder(f));
                }
            }));
        }
        if !pinned {
            let into: Vec<Item> =
                self.folds.iter().filter(|f| f.id != p.folder).map(|f| (f.id, f.name.clone())).map(|(f, name)| Item::new(name, move |st| st.core.folder_add(f, id))).collect();
            if !into.is_empty() {
                m.push(Item::sub(if p.folder != 0 { "Move to Folder" } else { "Add to Folder" }, into));
            }
        }
        m.push(Item::line());
        m.push(Item::new("Archive page", move |st| st.core.page_do(id, 3)));
        m.push(Item::new("Close page", move |st| st.core.page(id, 3)).keyed("Ctrl+W"));
        m
    }

    pub fn developer_menu(&mut self, p: &Page) -> Vec<Item> {
        let id = p.id;
        let mut m = vec![];
        let dev = self.can("developer");
        let st = self.ex.developer.get(&id).cloned().unwrap_or_default();
        let act = move |action: u32| move |st: &mut State| st.developer(id, action);
        if dev {
            let open = self.devtools_open(id);
            m.extend([
                Item::new(if open { "Hide Developer Tools" } else { "Developer Tools" }, act(0)).keyed("F12"),
                Item::new("Console", act(1)).keyed("Ctrl+Shift+J"),
                Item::new("Inspect Element", act(2)),
            ]);
        }
        let servers: Vec<Item> = local_servers()
            .into_iter()
            .map(|port| {
                Item::new(format!("localhost:{port}"), move |st| {
                    let part = st.core.pages(true).iter().find(|q| q.id == id).map_or(0, |q| st.core.space_partition(q.space));
                    st.out.push_back(Out::Open(format!("http://localhost:{port}"), id, part));
                })
            })
            .collect();
        m.push(Item::sub("Local Servers", if servers.is_empty() { vec![Item::note("None running")] } else { servers }));
        if dev {
            let cache = st["cacheOff"].as_bool().unwrap_or(false);
            m.extend([
                Item::line(),
                Item::new("Reload Without Cache", act(4)).keyed("Ctrl+Shift+R"),
                Item::new("Disable Cache", act(if cache { 11 } else { 10 })).checked(cache),
            ]);
            let now = st["network"].as_u64().unwrap_or(0);
            let mut nets: Vec<Item> =
                ["No Throttling", "Fast 4G", "Slow 4G", "3G", "Offline"].iter().enumerate().map(|(i, n)| Item::new(*n, act(20 + i as u32)).checked(i as u64 == now)).collect();
            nets.insert(1, Item::line());
            m.push(Item::sub("Network", nets));
            let scheme = st["scheme"].as_u64().unwrap_or(0);
            let mut looks: Vec<Item> = ["System", "Light", "Dark"].iter().enumerate().map(|(i, n)| Item::new(*n, act(30 + i as u32)).checked(i as u64 == scheme)).collect();
            let reduce = st["reduceMotion"].as_bool().unwrap_or(false);
            looks.extend([Item::line(), Item::new("Reduce Motion", act(if reduce { 40 } else { 41 })).checked(reduce)]);
            m.push(Item::sub("Appearance", looks));
        }
        m.push(Item::sub(
            "Responsive Width",
            [("Phone \u{B7} 375", 375.0), ("Large phone \u{B7} 430", 430.0), ("Tablet \u{B7} 768", 768.0), ("Laptop \u{B7} 1024", 1024.0), ("Desktop \u{B7} 1280", 1280.0)]
                .iter()
                .map(|(name, w)| {
                    let w = *w;
                    Item::new(*name, move |st| st.core.page_drag_width(id, w))
                })
                .collect(),
        ));
        let url = p.url.clone();
        m.extend([
            Item::line(),
            Item::new("Copy as cURL", move |st| {
                // Double quotes: what cmd, PowerShell and a POSIX shell all take round an address.
                let safe: String = url.chars().filter(|c| !matches!(c, '"' | '`' | '$')).collect();
                st.copy(&format!("curl \"{safe}\" --compressed"), "Copied as cURL")
            }),
        ]);
        if dev {
            m.push(Item::new("View Source", act(5)).keyed("Ctrl+U"));
        }
        m
    }

    pub fn developer(&mut self, tab: u64, action: u32) { self.ask_host("developer", tab, json!({"action": action})); }

    /// Deleting a space: where its pages go, and its own logins if it has any.
    pub fn delete_space_ask(&mut self, space: u32) {
        if self.spaces.len() < 2 || space as usize >= self.spaces.len() {
            return;
        }
        let s = self.spaces[space as usize].clone();
        // Its pages go to the space before it (or after, for the first).
        let into = if space == 0 { 1 } else { space - 1 };
        let to = self.spaces[into as usize].name.clone();
        let partition = if s.isolated { self.core.space_partition(space) } else { 0 };
        let mut detail = match s.pages {
            0 => "It has no pages.".to_string(),
            1 => format!("Its page moves to {to}."),
            n => format!("Its {n} pages move to {to}."),
        };
        if partition != 0 {
            detail += " Its own logins and site data are deleted too.";
        }
        self.ask(Ask {
            title: format!("Delete {}?", s.name),
            detail,
            yes: "Delete Space".into(),
            danger: true,
            act: std::rc::Rc::new(move |st| {
                let gone = st.core.space_partition(space);
                if st.core.delete_space(space, into) {
                    st.cut_space_gone(gone);
                    if partition != 0 {
                        st.out.push_back(Out::ClearPartition(partition));
                    }
                    st.toast("Space deleted");
                }
            }),
            no: None,
            ..Default::default()
        });
    }

    /// A menu for what's under the pointer, at a screen point.
    pub fn right_click(&mut self, x: f32, y: f32, sx: i32, sy: i32) {
        use crate::win::Hit;
        let items = match self.hit_at(x, y) {
            Hit::Dock(id) | Hit::DockClose(id) | Hit::Grip(id) | Hit::GripAddress(id) | Hit::GripSite(id) | Hit::PinBack(id) | Hit::Asleep(id) => {
                if self.picked.len() > 1 && self.picked.contains(&id) {
                    self.pages_menu()
                } else {
                    self.page_menu(id)
                }
            }
            Hit::Fold(id) | Hit::DockFold(id) => self.folder_menu(id),
            Hit::Space | Hit::PopSpace(_) | Hit::PopEditSpace(_) => {
                let i = if let Hit::PopSpace(i) | Hit::PopEditSpace(i) = self.hit_at(x, y) { i } else { self.current_space() };
                self.open_theme(i);
                return;
            }
            Hit::Card(k) | Hit::CardCorner(k) => self.cut_menu(k),
            Hit::PanelPin(i) if !self.searching() => vec![
                Item::new("Edit\u{2026}", move |st| st.edit_pin(i)),
                Item::new("Move left", move |st| st.core.pin_move(i, i - 1)).enabled(i > 0),
                Item::new("Move right", move |st| st.core.pin_move(i, i + 1)).enabled(i as usize + 1 < self.pins.len()),
                Item::line(),
                Item::new("Remove", move |st| st.core.pin_remove(i)),
            ],
            Hit::Caption => self.bar_menu(),
            _ => return,
        };
        if !items.is_empty() {
            self.popup(items, sx, sy);
        }
    }
}
