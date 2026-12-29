//! What hangs off the bar and the grips: a site's card (tsubasa_sitecard.mm), downloads,
//! extensions, and the player for what pages play (tsubasa_bar.mm).

use std::rc::Rc;

use serde_json::{Value, json};
use windows::Win32::Foundation::POINT;
use windows::Win32::Graphics::Gdi::ClientToScreen;

use crate::core::*;
use crate::draw::{fav_tile, pop_card, pop_card_at};
use crate::extras::is_web;
use crate::gfx::{Align, C, Font, R};
use crate::settings::{pop_item, shell_open};
use crate::ui::{self, Act, act};
use crate::win::{Hit, Out, Pop, State};

pub(crate) const ORANGE: C = C(1.0, 0.62, 0.2, 1.0);

fn text<'a>(v: &'a Value, k: &str) -> &'a str { v[k].as_str().unwrap_or("") }

/// A heading in small capitals ("SITE MAY USE").
fn heading(st: &State, t: &str, x: f32, y: f32, w: f32) { st.g.text(&t.to_uppercase(), R::new(x, y, w, 16.0), Font::Semi, 10.5, C::white(0.42), Align::Left) }

fn permission_icon(key: &str) -> char {
    match key {
        "notifications" => '\u{EA8F}',
        "geolocation" => '\u{E819}',
        "camera" => '\u{E714}',
        "mic" => '\u{E720}',
        "clipboard" => '\u{E77F}',
        "popups" => '\u{E8A7}',
        "sound" => '\u{E767}',
        "midi" => '\u{E8D6}',
        _ => '\u{E8D7}',
    }
}

struct Tile {
    glyph: char,
    word: String,
    lit: bool,
    name: &'static str,
    act: Act,
}

impl State {
    pub fn open_site(&mut self, tab: u64) {
        if self.pop == Some(Pop::Site(tab)) {
            self.close_pop();
            return;
        }
        self.close_pop();
        self.ask_host("site", tab, json!({}));
        self.check_reader(tab);
        self.unease(ui::key("site/reader"));
        self.open_pop(Pop::Site(tab));
    }

    /// What a site may do: ask, allow or block.
    pub fn permit(&mut self, tab: u64, key: &str, setting: usize) {
        self.ask_host("permission", tab, json!({"key": key, "setting": setting}));
        // Shown as set at once; the browser answers with the site as it is now.
        if let Some(list) = self.ex.site.get_mut(&tab).and_then(|s| s["permissions"].as_array_mut()) {
            for p in list.iter_mut().filter(|p| p["key"] == json!(key)) {
                p["setting"] = json!(setting);
            }
        }
    }

    pub fn open_downloads(&mut self) {
        if !self.can("downloads") {
            self.out.push_back(Out::BrowserPage(1));
        } else if self.pop == Some(Pop::Downloads) {
            self.close_pop();
        } else {
            self.open_pop(Pop::Downloads);
        }
    }

    pub fn open_extensions(&mut self) {
        if !self.can("extensions") {
            self.out.push_back(Out::BrowserPage(2));
        } else if self.pop == Some(Pop::Extensions) {
            self.close_pop();
        } else {
            self.open_pop(Pop::Extensions);
        }
    }

    pub fn download(&mut self, id: u64, action: u32) { self.ask_host("download", 0, json!({"id": id, "action": action})) }
    pub fn extension(&mut self, id: &str, action: u32) {
        let mut q = json!({"id": id, "action": action});
        if action == 0 {
            // Its popup opens at its button in the bar, or the Extensions button it was run from
            // (TsubasaBar showExtensionPopup), as far off the bar as Tsubasa's own.
            let pin = Hit::Act(ui::key(&format!("pin/{id}")));
            let of = |h: Hit| self.hits.iter().find(|x| x.1 == h).map(|x| x.0);
            let b = of(pin).or_else(|| of(Hit::Extensions)).unwrap_or(R::new(self.w - 40.0, 0.0, 30.0, 0.0));
            let above = self.look.bar_top == 0;
            let y = if above { self.h - self.look.band - 8.0 } else { self.look.band + 8.0 };
            let mut at = POINT { x: self.px(b.x), y: self.px(y) };
            unsafe {
                let _ = ClientToScreen(self.hwnd, &mut at);
            }
            q["at"] = json!([at.x, at.y, self.px(b.w), 1]);
            q["above"] = json!(above);
        }
        self.ask_host("extension", 0, q)
    }
    pub fn media(&mut self, tab: u64, action: u32) { self.ask_host("media", tab, json!({"action": action})) }

    /// The shield off or back on for a page's site; the page loads again with it.
    pub fn shield_site(&mut self, tab: u64, on: bool) {
        let url = self.url_of(tab);
        self.core.shield_site(&url, on);
        self.ask_host("shield-off", 0, json!({"sites": self.core.shield_off_sites(), "on": self.core.settings().0.shield != 0}));
        self.core.page(tab, 2);
    }

    /// Whether the shield is on for the site of `url`.
    pub fn shield_on_for(&self, url: &str) -> bool {
        let host = host_of(url);
        self.core.settings().0.shield != 0 && !self.core.shield_off_sites().lines().any(|s| !s.is_empty() && (host == s || host.ends_with(&format!(".{s}"))))
    }

    fn site_tiles(&mut self, p: &Page) -> Vec<Tile> {
        let (id, url, web) = (p.id, p.url.clone(), is_web(&p.url));
        let mut t = vec![];
        t.push(Tile { glyph: '\u{E8A7}', word: "Pop out".into(), lit: false, name: "site/out", act: Rc::new(move |st| {
            st.close_pop();
            st.core.tab_float(id, 2);
        }) });
        if web {
            let clean = self.core.clean_link(Some(&url));
            t.push(Tile { glyph: '\u{E71B}', word: "Copy link".into(), lit: false, name: "site/copy", act: Rc::new(move |st| {
                st.close_pop();
                st.copy(&clean, "Copied without trackers");
            }) });
            if self.can_translate() {
                let on = self.ev.translated.contains_key(&id);
                t.push(Tile { glyph: '\u{F2B7}', word: if on { "Original" } else { "Translate" }.into(), lit: on, name: "site/translate", act: Rc::new(move |st| {
                    st.close_pop();
                    st.toggle_translation(id);
                }) });
            }
            if self.can("script") && !self.ev.private {
                t.push(Tile { glyph: '\u{E7B3}', word: "Watch".into(), lit: false, name: "site/watch", act: Rc::new(move |st| {
                    st.close_pop();
                    st.open_watch(id);
                }) });
            }
        }
        if let Some(on) = self.bookmarked(id) {
            t.push(Tile { glyph: if on { '\u{E735}' } else { '\u{E734}' }, word: "Bookmark".into(), lit: on, name: "site/bookmark", act: Rc::new(move |st| st.toggle_bookmark(id)) });
        }
        if web {
            if self.can("script") {
                t.push(Tile { glyph: '\u{E8A5}', word: "Reader".into(), lit: self.ev.reading.contains(&id), name: "site/reader", act: Rc::new(move |st| st.toggle_reader(id)) });
            }
            if self.can("pip") {
                let on = self.core.pip_on_for(&url);
                let u = url.clone();
                t.push(Tile { glyph: '\u{E8AA}', word: "Float video".into(), lit: on, name: "site/pip", act: Rc::new(move |st| {
                    st.core.pip_site(&u, !on);
                    st.ask_host("pip", id, json!({"on": !on}));
                }) });
            }
            if self.can("shield") {
                let on = self.shield_on_for(&url);
                let n = self.ex.blocked.get(&id).copied().unwrap_or(0);
                let word = if on && n > 0 { format!("{n} blocked") } else if on { "Shield on".into() } else { "Shield off".into() };
                t.push(Tile { glyph: '\u{E83D}', word, lit: on, name: "site/shield", act: Rc::new(move |st| st.shield_site(id, !on)) });
            }
        }
        t
    }
}

pub fn host_of(url: &str) -> String {
    url.split("://").nth(1).and_then(|r| r.split(['/', '?', '#']).next()).map(|h| h.rsplit('@').next().unwrap_or(h).split(':').next().unwrap_or(h).trim_start_matches("www.").to_lowercase()).unwrap_or_default()
}

pub fn site_card(st: &mut State, tab: u64) {
    let Some(p) = st.pages.iter().find(|p| p.id == tab).cloned() else {
        st.close_pop();
        return;
    };
    let info = st.ex.site.get(&tab).cloned().unwrap_or_default();
    let tiles = st.site_tiles(&p);
    let perms = info["permissions"].as_array().cloned().unwrap_or_default();
    let (w, pad) = (312.0, 16.0);
    // Up to four tiles in a row; more go in two rows as even as can be.
    let per = if tiles.len() <= 4 { tiles.len().max(1) } else { tiles.len().div_ceil(2) };
    let rows = tiles.len().div_ceil(per);
    let zoom = st.can("zoom");
    // Reader's look, while it's on: it opens out between the tiles and the rest.
    let reading = st.ease(ui::key("site/reader"), if st.ev.reading.contains(&tab) { 1.0 } else { 0.0 }, 13.0);
    let look_h = (crate::reader::LOOK_H * reading).round();
    let mut h = 66.0 + rows as f32 * 64.0 + 6.0 + look_h;
    if zoom {
        h += 52.0;
    }
    if !perms.is_empty() {
        h += 22.0 + perms.len() as f32 * 36.0;
    }
    // Whether Memory keeps the site.
    let remembers = st.memory_on() && !p.domain.is_empty();
    if remembers {
        h += 36.0;
    }
    h += 8.0;
    let r = st.page_frame(&p).unwrap_or_default();
    let c = pop_card_at(st, r.cx(), r.y + 46.0, w, h);
    let fv = st.fav(tab);
    fav_tile(st, R::new(c.x + 16.0, c.y + 16.0, 34.0, 34.0), &p.fav_letter, p.fav_rgb, fv.as_ref(), 1.0);
    let name = if p.domain.is_empty() { "This page" } else { &p.domain };
    st.g.text(name, R::new(c.x + 60.0, c.y + 16.0, w - 76.0, 19.0), Font::Semi, 15.0, C::WHITE, Align::Left);
    // Told by the browser; from the address when it hasn't said.
    let secure = info["secure"].as_u64().unwrap_or(if p.url.starts_with("https://") { 1 } else if p.url.starts_with("http://") { 0 } else { 2 });
    let (glyph, words, ink) = match secure {
        1 => ('\u{E72E}', "Secure connection", C::white(0.55)),
        2 => ('\u{E734}', "Tsubasa\u{2019}s own page", C::white(0.55)),
        _ => ('\u{E7BA}', "Not secure", ORANGE),
    };
    st.g.icon(glyph, R::new(c.x + 60.0, c.y + 37.0, 12.0, 15.0), 10.0, ink);
    st.g.text(words, R::new(c.x + 76.0, c.y + 37.0, w - 92.0, 15.0), Font::Ui, 11.5, ink, Align::Left);
    let mut y = c.y + 66.0;
    let gap = 8.0;
    let tw = (w - 2.0 * pad - gap * (per as f32 - 1.0)) / per as f32;
    for (i, t) in tiles.into_iter().enumerate() {
        let tr = R::new(c.x + pad + (i % per) as f32 * (tw + gap), y + (i / per) as f32 * 64.0, tw, 56.0);
        let hh = ui::act_rc(st, tr, t.name, t.act);
        ui::tip(st, hh, t.word.clone());
        let z = crate::draw::press(st, tr, hh, 0.94);
        let k = st.lit(hh);
        let (fill, ink) = if t.lit { (C::rgb(st.look.accent, 0.9 + 0.1 * k), C::rgb(st.look.on_accent, 1.0)) } else { (C::white(0.08 + 0.07 * k), C::WHITE) };
        st.g.round(tr, 12.0, fill);
        st.g.stroke_round(tr.inset(0.25, 0.25), 11.75, C::white(if t.lit { 0.25 } else { 0.08 }), 0.5);
        st.g.icon(t.glyph, R::new(tr.x, tr.y + 9.0, tr.w, 22.0), 16.0, ink);
        st.g.text(&t.word, R::new(tr.x + 2.0, tr.y + 34.0, tr.w - 4.0, 15.0), Font::Medium, 10.5, ink.a(if t.lit { 1.0 } else { 0.8 }), Align::Center);
        st.g.unscale(z);
    }
    y += rows as f32 * 64.0 + 6.0;
    if look_h > 0.0 {
        let whole = look_h >= crate::reader::LOOK_H;
        if !whole {
            st.g.clip(R::new(c.x, y, w, look_h));
        }
        crate::reader::look(st, R::new(c.x + pad, y, w - 2.0 * pad, crate::reader::LOOK_H), tab);
        if !whole {
            st.g.unclip();
        }
        y += look_h;
    }
    if zoom {
        st.g.fill(R::new(c.x + pad, y, w - 2.0 * pad, 1.0), C::white(0.08));
        y += 12.0;
        let z = info["zoom"].as_f64().unwrap_or(100.0).round() as i64;
        st.g.icon('\u{E8A3}', R::new(c.x + pad, y, 26.0, 28.0), 13.0, C::white(0.7));
        st.g.text("Zoom", R::new(c.x + 50.0, y, 80.0, 28.0), Font::Medium, 12.5, C::WHITE, Align::Left);
        let step = |n: i64| -> Act { Rc::new(move |st: &mut State| st.ask_host("zoom", tab, json!({"step": n}))) };
        let mut x = c.right() - pad - 28.0;
        card_button(st, R::new(x, y, 28.0, 28.0), "site/zoom+", '\u{E710}', "", step(1));
        x -= 50.0;
        st.g.text(&format!("{z}%"), R::new(x, y, 50.0, 28.0), Font::Mono, 12.0, C::WHITE, Align::Center);
        x -= 28.0;
        card_button(st, R::new(x, y, 28.0, 28.0), "site/zoom-", '\u{E738}', "", step(-1));
        if z != 100 {
            card_button(st, R::new(x - 60.0, y, 52.0, 28.0), "site/zoom0", ' ', "Reset", step(0));
        }
        y += 40.0;
    }
    if !perms.is_empty() {
        heading(st, &format!("{name} may use"), c.x + pad, y - 1.0, w - 2.0 * pad);
        y += 22.0;
        for q in perms {
            let k = text(&q, "key").to_string();
            // Ask, allow, block: the well behind its icon says which at a glance.
            let setting = q["setting"].as_u64().unwrap_or(0) as usize;
            let well = R::new(c.x + pad, y + 1.0, 26.0, 26.0);
            st.g.round(well, 8.0, [C::white(0.07), C(0.20, 0.78, 0.45, 0.9), C(1.0, 0.34, 0.32, 0.9)][setting.min(2)]);
            st.g.icon(permission_icon(&k), well, 12.0, C::WHITE);
            st.g.text(text(&q, "name"), R::new(c.x + 50.0, y, 100.0, 28.0), Font::Medium, 12.5, C::WHITE, Align::Left);
            let labels = ["Ask", "Allow", "Block"].map(String::from);
            ui::choice(st, R::new(c.right() - pad - 150.0, y, 150.0, 28.0), &format!("site/{k}"), &labels, setting, Rc::new(move |st, i| st.permit(tab, &k, i)));
            y += 36.0;
        }
    }
    if remembers {
        st.g.icon('\u{E81C}', R::new(c.x + pad, y, 26.0, 28.0), 13.0, C::white(0.7));
        st.g.text("Memory", R::new(c.x + 50.0, y, 80.0, 28.0), Font::Medium, 12.5, C::WHITE, Align::Left);
        match st.memory_site(&p.url) {
            Some(kept) => {
                let domain = p.domain.clone();
                ui::choice(st, R::new(c.right() - pad - 150.0, y, 150.0, 28.0), "site/memory", &["Remember", "Never"].map(String::from), usize::from(!kept), Rc::new(move |st, i| st.memory_never(&domain, i == 1)));
            }
            None => st.g.text("Not kept", R::new(c.right() - pad - 120.0, y, 118.0, 28.0), Font::Ui, 12.0, C::white(0.5), Align::Right),
        }
    }
}

pub fn downloads(st: &mut State) {
    let list: Vec<Value> = st.ex.downloads.iter().take(8).cloned().collect();
    let w = 340.0;
    let c = pop_card(st, w, if list.is_empty() { 74.0 } else { 36.0 + list.len() as f32 * 46.0 } + 44.0);
    crate::pops::title(st, c, "Downloads");
    let mut y = c.y + 36.0;
    if list.is_empty() {
        st.g.text("Nothing downloaded yet.", R::new(c.x + 14.0, y, w - 28.0, 20.0), Font::Ui, 12.5, C::white(0.55), Align::Left);
        y += 38.0;
    }
    for d in list {
        let id = d["id"].as_u64().unwrap_or(0);
        let state = d["state"].as_u64().unwrap_or(0);
        let r = R::new(c.x + 6.0, y, w - 12.0, 44.0);
        if state == 1 {
            let h = act(st, r, &format!("dl/{id}"), move |st| st.download(id, 0));
            crate::draw::wash(st, r, 10.0, h, 0.07);
        }
        st.g.icon(if state == 2 { '\u{E783}' } else { '\u{E8A5}' }, R::new(r.x + 8.0, r.y, 26.0, r.h), 17.0, if state == 2 { C(1.0, 0.4, 0.36, 1.0) } else { C::white(0.6) });
        let tw = r.w - 42.0 - 44.0;
        st.g.text(text(&d, "name"), R::new(r.x + 42.0, r.y + 4.0, tw, 18.0), Font::Medium, 12.5, C::white(0.95), Align::Left);
        if state == 0 {
            let track = R::new(r.x + 42.0, r.y + 28.0, tw, 4.0);
            let p = d["progress"].as_f64().unwrap_or(-1.0) as f32;
            st.g.round(track, 2.0, C::white(0.1));
            st.g.round(R::new(track.x, track.y, track.w * p.clamp(0.03, 1.0), 4.0), 2.0, C::rgb(st.look.accent, 1.0));
        } else {
            st.g.text(text(&d, "detail"), R::new(r.x + 42.0, r.y + 22.0, tw, 16.0), Font::Ui, 11.0, C::white(0.55), Align::Left);
        }
        // Cancel while it runs; show it in its folder once it's done.
        let (glyph, action, tip) = match state {
            0 => ('\u{E711}', 2, "Cancel"),
            1 => ('\u{E838}', 1, "Show in folder"),
            _ => ('\u{E74D}', 3, "Remove"),
        };
        let h = ui::icon_button(st, R::new(r.right() - 38.0, r.y + 9.0, 26.0, 26.0), &format!("dl/{id}/do"), glyph, 11.0, C::white(0.65), Rc::new(move |st| st.download(id, action)));
        ui::tip(st, h, tip);
        y += 46.0;
    }
    st.g.fill(R::new(c.x + 14.0, y + 3.0, w - 28.0, 1.0), C::white(0.08));
    pop_item(st, R::new(c.x + 6.0, y + 8.0, w - 12.0, 30.0), "dl/all", '\u{E896}', "All downloads", Rc::new(|st| {
        st.close_pop();
        st.out.push_back(Out::BrowserPage(1));
    }));
}

pub fn extensions(st: &mut State) {
    let list = st.ex.extensions.clone();
    let w = 320.0;
    let c = pop_card(st, w, 36.0 + if list.is_empty() { 28.0 } else { list.len() as f32 * 36.0 } + 8.0 + 60.0 + 10.0);
    crate::pops::title(st, c, "Extensions");
    let mut y = c.y + 36.0;
    if list.is_empty() {
        st.g.text("No extensions with buttons.", R::new(c.x + 14.0, y, w - 28.0, 20.0), Font::Ui, 12.5, C::white(0.55), Align::Left);
        y += 28.0;
    }
    for e in list {
        let id = text(&e, "id").to_string();
        let pinned = e["pinned"].as_bool().unwrap_or(false);
        let r = R::new(c.x + 6.0, y, w - 12.0, 34.0);
        let i2 = id.clone();
        let h = act(st, r, &format!("ext/{id}"), move |st| {
            st.close_pop();
            st.extension(&i2, 0);
        });
        crate::draw::wash(st, r, 9.0, h, 0.07);
        extension_icon(st, &e, R::new(r.x + 10.0, r.y + 8.0, 18.0, 18.0));
        st.g.text(text(&e, "name"), R::new(r.x + 38.0, r.y, r.w - 78.0, r.h), Font::Ui, 12.5, C::white(0.92), Align::Left);
        let name = format!("ext/{id}/pin");
        let ink = if pinned { C::rgb(st.look.accent, 1.0) } else { C::white(0.55) };
        let h = ui::icon_button(st, R::new(r.right() - 34.0, r.y + 4.0, 26.0, 26.0), &name, if pinned { '\u{E841}' } else { '\u{E718}' }, 11.0, ink, Rc::new(move |st| {
            st.extension(&id, if pinned { 2 } else { 1 })
        }));
        ui::tip(st, h, if pinned { "Unpin from the tab bar" } else { "Pin to the tab bar" });
        y += 36.0;
    }
    st.g.fill(R::new(c.x + 14.0, y + 3.0, w - 28.0, 1.0), C::white(0.08));
    y += 8.0;
    for (name, glyph, label, action) in [("ext/all", '\u{EA86}', "Manage extensions", 3), ("ext/store", '\u{E719}', "Chrome Web Store", 4)] {
        pop_item(st, R::new(c.x + 6.0, y, w - 12.0, 30.0), name, glyph, label, Rc::new(move |st| {
            st.close_pop();
            st.extension("", action);
        }));
        y += 30.0;
    }
}

pub fn extension_icon(st: &State, e: &Value, r: R) {
    match st.ex.images.get(&format!("extensions/{}", text(e, "id"))) {
        Some(b) => st.g.draw_bitmap(b, r, 1.0, false),
        None => fav_tile(st, r, &text(e, "name").chars().next().unwrap_or('?').to_string(), st.look.accent, None, 1.0),
    }
}

/// The extensions pinned to the bar.
pub fn pinned(st: &State) -> Vec<Value> {
    if !st.can("extensions") || !st.bar_shows("pins") {
        return vec![];
    }
    st.ex.extensions.iter().filter(|e| e["pinned"].as_bool().unwrap_or(false)).take(8).cloned().collect()
}

// --- The player ---

/// The page's picture (the media's artwork, else its icon, else a note) in `r`.
fn artwork(st: &State, m: &Value, r: R, rad: f32, alpha: f32) {
    let tab = m["tab"].as_u64().unwrap_or(0);
    st.g.round(r, rad, C::white(0.12 * alpha));
    if let Some(b) = st.ex.images.get(&format!("media/{tab}")) {
        st.g.push_round_clip(r, rad);
        st.g.draw_bitmap(b, r, alpha, false);
        st.g.pop_layer();
    } else if let Some(b) = st.fav(tab) {
        let i = r.w * 0.2;
        st.g.draw_bitmap(&b, r.inset(i, i), alpha, false);
    } else {
        st.g.icon('\u{E8D6}', r, r.w * 0.5, C::white(0.8 * alpha));
    }
}

/// How wide the player's pill is (0: nothing plays), and draws it when `at` says where.
pub fn player(st: &mut State, at: Option<R>, tight: bool) -> f32 {
    let Some(m) = st.ex.media.last().cloned() else { return 0.0 };
    let it = 32.0;
    let art = 22.0;
    let sub = if text(&m, "artist").is_empty() { text(&m, "source") } else { text(&m, "artist") };
    let max = if tight { 72.0 } else { 150.0 };
    let (title, tw) = st.g.fit(text(&m, "title"), Font::Semi, 12.0, max);
    let (sub, sw) = st.g.fit(sub, Font::Medium, 10.5, max);
    let muted = m["muted"].as_bool().unwrap_or(false);
    let more = st.ex.media.len() - 1;
    let count = if more > 0 { format!("+{more}") } else { String::new() };
    let cw = st.g.text_w(&count, Font::Semi, 10.0);
    let mut x = 3.0 + art + 7.0 + tw.max(sw) + 6.0;
    let w = x + if muted { 16.0 } else { 0.0 } + if more > 0 { cw + 6.0 } else { 0.0 } + 4.0;
    let Some(g) = at else { return w };
    let tab = m["tab"].as_u64().unwrap_or(0);
    let r = R::new(g.x + 2.0, g.y + 2.0, w - 4.0, it);
    let h = act(st, r, "player/go", move |st| st.core.go(tab));
    crate::draw::wash(st, r, 8.0, h, 0.10);
    let playing = m["playing"].as_bool().unwrap_or(false);
    let ar = R::new(r.x + 3.0, r.y + (it - art) / 2.0, art, art);
    artwork(st, &m, ar, 5.0, if playing { 1.0 } else { 0.55 });
    if !playing {
        st.g.icon('\u{E769}', ar, 9.0, C::WHITE);
    }
    let tx = r.x + 3.0 + art + 7.0;
    if sub.is_empty() {
        st.g.text(&title, R::new(tx, r.y, tw + 2.0, it), Font::Semi, 12.0, C::white(0.92), Align::Left);
    } else {
        st.g.text(&title, R::new(tx, r.y + 1.0, tw + 2.0, 17.0), Font::Semi, 12.0, C::white(0.92), Align::Left);
        st.g.text(&sub, R::new(tx, r.y + 15.0, sw + 2.0, 15.0), Font::Medium, 10.5, C::white(0.55), Align::Left);
    }
    x += r.x;
    if muted {
        st.g.icon('\u{E74F}', R::new(x, r.y, 14.0, it), 9.5, C::white(0.6));
        x += 16.0;
    }
    if more > 0 {
        st.g.text(&count, R::new(x, r.y, cw + 2.0, it), Font::Semi, 10.0, C::white(0.55), Align::Left);
    }
    w
}

/// The card the pill grows into under the pointer: every player, with back, play, forward and
/// the volume.
pub fn player_card(st: &mut State, pill: R) {
    const ACTS: [&str; 6] = ["player/go", "player/card", "player/back", "player/play", "player/next", "player/mute"];
    let n = st.ex.media.len();
    let over = |st: &State| {
        let hovered = matches!(st.hover, Hit::Act(k) | Hit::Slide(k) if (0..n).any(|i| ACTS.iter().chain(&["player/volume"]).any(|a| ui::key(&format!("{a}{i}")) == k || ui::key(a) == k)));
        hovered || matches!(st.pressed, Hit::Slide(k) if (0..n).any(|i| ui::key(&format!("player/volume{i}")) == k))
    };
    let open = n > 0 && !st.modal && over(st);
    let o = st.ease(ui::key("player/open"), if open { 1.0 } else { 0.0 }, 20.0);
    if n == 0 || o < 0.02 {
        return;
    }
    let w = pill.w.max(300.0);
    let one = 98.0;
    let top = st.look.bar_top != 0;
    for (i, m) in st.ex.media.clone().into_iter().rev().enumerate() {
        let tab = m["tab"].as_u64().unwrap_or(0);
        // Next to the bar the newest, the others beyond it.
        let off = i as f32 * (one + 8.0);
        let c = R::new(pill.x, if top { pill.bottom() + 6.0 + off } else { pill.y - 6.0 - one - off }, w, one);
        let c = R::new(c.x, c.y + if top { -10.0 } else { 10.0 } * (1.0 - o), c.w, c.h);
        crate::draw::lift(st, c, 16.0, 0.9, o);
        st.g.round(c, 16.0, C(0.09, 0.09, 0.10, o));
        st.g.stroke_round(c.inset(0.5, 0.5), 15.5, C::white(0.12 * o), 1.0);
        // The whole of it and the gap to the pill keep it open.
        let hold = if top { R::new(c.x, c.y - 8.0, c.w, c.h + 8.0) } else { R::new(c.x, c.y, c.w, c.h + 8.0) };
        st.over_pages.push(hold);
        act(st, hold, &format!("player/card{i}"), |_| {});
        let ir = R::new(c.x + 4.0, c.y + 8.0, c.w - 8.0, 44.0);
        let h = act(st, ir, &format!("player/go{i}"), move |st| st.core.go(tab));
        crate::draw::wash(st, ir, 12.0, h, 0.08 * o);
        artwork(st, &m, R::new(ir.x + 4.0, ir.y + 4.0, 36.0, 36.0), 8.0, o);
        let sub = if text(&m, "artist").is_empty() { text(&m, "source") } else { text(&m, "artist") };
        let tr = R::new(ir.x + 50.0, ir.y + 4.0, ir.w - 58.0, 19.0);
        st.g.text(text(&m, "title"), tr, Font::Semi, 13.0, C::white(0.95 * o), Align::Left);
        st.g.text(sub, R::new(tr.x, tr.y + 18.0, tr.w, 17.0), Font::Medium, 11.5, C::white(0.6 * o), Align::Left);

        let (playing, muted) = (m["playing"].as_bool().unwrap_or(false), m["muted"].as_bool().unwrap_or(false));
        let can = m["actions"].as_u64().unwrap_or(0);
        let cy = c.y + 54.0 + 18.0;
        // Tracks when the page has them, else ten seconds.
        let (track, skip) = (can & 8 != 0, can & 16 != 0);
        let (ntrack, nskip) = (can & 4 != 0, can & 32 != 0);
        let want = if playing { 2 } else { 1 };
        let mut x = c.x + 8.0;
        for (name, glyph, size, usable, action) in [
            ("player/back", if track { '\u{E892}' } else { '\u{ED3C}' }, 32.0, track || skip, if track { 4 } else { 6 }),
            ("player/play", if playing { '\u{E769}' } else { '\u{E768}' }, 38.0, can == 0 || can & want != 0, want as u32),
            ("player/next", if ntrack { '\u{E893}' } else { '\u{ED3D}' }, 32.0, ntrack || nskip, if ntrack { 3 } else { 7 }),
        ] {
            let r = R::new(x, cy - size / 2.0, size, size);
            let ink = C::white(if usable { 0.95 } else { 0.35 } * o);
            if usable {
                ui::icon_button(st, r, &format!("{name}{i}"), glyph, if size > 34.0 { 17.0 } else { 13.5 }, ink, Rc::new(move |st| st.media(tab, action)));
            } else {
                st.g.icon(glyph, r, 13.5, ink);
            }
            x += size + 4.0;
        }
        let right = c.right() - 12.0;
        ui::icon_button(st, R::new(right - 96.0 - 32.0, cy - 14.0, 28.0, 28.0), &format!("player/mute{i}"), if muted { '\u{E74F}' } else { '\u{E767}' }, 13.0, C::white(0.95 * o), Rc::new(move |st| st.media(tab, 5)));
        let v = if muted { 0.0 } else { m["volume"].as_f64().unwrap_or(1.0) as f32 };
        ui::slider(st, R::new(right - 100.0, cy - 12.0, 104.0, 24.0), &format!("player/volume{i}"), v, Rc::new(move |st, v| {
            st.ask_host("media", tab, json!({"volume": v}));
            if let Some(m) = st.ex.media.iter_mut().find(|m| m["tab"].as_u64() == Some(tab)) {
                m["volume"] = json!(v);
            }
        }));
    }
}

/// The link under the pointer in a page, at the page's foot.
pub fn hover_link(st: &mut State) {
    let Some((tab, url)) = st.ex.hover.clone().filter(|_| !st.modal) else { return };
    let Some(r) = st.page_rect(tab) else { return };
    let shown = url.trim_start_matches("https://").trim_start_matches("http://").trim_end_matches('/');
    let (t, w) = st.g.fit(shown, Font::Ui, 11.5, (r.w * 0.6).max(60.0));
    let c = R::new(r.x + 8.0, r.bottom() - 32.0, w + 20.0, 24.0);
    st.g.round(c, 12.0, C(0.08, 0.08, 0.09, 0.9));
    st.g.stroke_round(c.inset(0.5, 0.5), 11.5, C::white(0.12), 1.0);
    st.g.text(&t, R::new(c.x + 10.0, c.y, w + 2.0, c.h), Font::Ui, 11.5, C::white(0.85), Align::Left);
}

/// A tooltip for the control under the pointer, after a moment.
pub fn tooltip(st: &mut State) {
    let said = match st.hover {
        Hit::Act(k) | Hit::Card(k) => st.ui.tips.get(&k).cloned(),
        Hit::PanelPin(i) => st.pins.get(i as usize).map(|p| format!("{} (Ctrl+{})", p.url, i + 1)),
        h => st.hit_tip(h),
    };
    let Some(t) = said.filter(|_| st.drag != Some(crate::win::Drag::Card) && st.tipped != st.hover) else { return };
    if st.hover_since.elapsed().as_secs_f32() < 0.6 {
        st.drew_moving = true;
        return;
    }
    let w = st.g.text_w(&t, Font::Ui, 11.5) + 18.0;
    let (x, y) = st.pointer;
    let r = R::new((x - w / 2.0).clamp(6.0, (st.w - w - 6.0).max(6.0)), if y > st.h - 50.0 { y - 36.0 } else { y + 20.0 }, w, 24.0);
    st.g.round(r, 7.0, C(0.16, 0.16, 0.17, 0.98));
    st.g.stroke_round(r.inset(0.5, 0.5), 6.5, C::white(0.14), 1.0);
    st.g.text(&t, r, Font::Ui, 11.5, C::white(0.92), Align::Center);
}

/// Opens a folder of this PC's.
pub fn open_folder_on_disk(path: &std::path::Path) { shell_open(&path.to_string_lossy()) }

#[cfg(test)]
mod tests {
    #[test]
    fn hosts_are_read_from_addresses() {
        assert_eq!(super::host_of("https://www.Example.com:8080/a?b"), "example.com");
        assert_eq!(super::host_of("https://user@mail.example.org#x"), "mail.example.org");
        assert_eq!(super::host_of("chrome-less"), "");
    }
}

/// A small rounded button of the site card: a glyph, or words.
fn card_button(st: &mut State, r: R, name: &str, glyph: char, words: &str, f: Act) {
    let h = ui::act_rc(st, r, name, f);
    let z = crate::draw::press(st, r, h, 0.94);
    let k = st.lit(h);
    st.g.round(r, 8.0, C::white(0.08 + 0.08 * k));
    if words.is_empty() {
        st.g.icon(glyph, r, 11.0, C::WHITE);
    } else {
        st.g.text(words, r, Font::Medium, 11.5, C::WHITE, Align::Center);
    }
    st.g.unscale(z);
}
