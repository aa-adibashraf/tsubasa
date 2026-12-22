//! Spaces, folders, pages, settings and the Archive, saved in SQLite between runs.
//!
//! Pages are Chrome's tabs, so a page isn't restored by itself: at launch Tsubasa asks the browser to
//! open each saved page (`Command::Restore`) and, as each tab reports its address, puts it back in
//! its space, folder, width and pin (`Tsubasa::adopt_restored`). What's brought back follows the
//! launch setting: everything, only pins, or everything used within `sweep_hours` (the rest goes
//! to the Archive).
//!
//! Sync-able (iPhone plan M1): every space, folder and page keeps a uid for life; pages and spaces
//! keep order keys that a move changes in one place; each row keeps the fields it was saved with
//! and a clock stamp per field, so a save stamps exactly the fields that changed since the last
//! one; and whatever disappears leaves a tombstone. The model above doesn't know any of this.

use std::collections::{HashMap, HashSet};

use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Map, Value, json};

use crate::model::*;
use crate::state::{Command, Tsubasa, wall_clock};
use crate::sync::{Hlc, device_id, keys_for, uid};

/// A saved page waiting for its tab.
#[derive(Clone, Debug, PartialEq)]
pub struct SavedPage {
    pub space: usize,
    pub ord: usize,
    pub url: String,
    pub title: String,
    pub width: Width,
    pub pinned: bool,
    pub folder: Option<FolderId>,
    pub last_used: f64,
    pub focused: bool,
    /// Brought back asleep (the browser discards it until it's focused).
    pub asleep: bool,
    /// A pinned page's own address (`Page::pin_url`).
    pub pin_url: String,
    /// The person's name for it (`Page::name`).
    pub name: String,
    /// Its id for life (`Page::uid`).
    pub uid: String,
    /// Its order key in its space, if it had one (`sync::keys_for`).
    pub okey: Option<String>,
}

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS spaces (idx INTEGER PRIMARY KEY, id INTEGER, name TEXT, icon INTEGER, source TEXT, image TEXT,
  dots TEXT, light REAL, mode INTEGER, grain REAL, dither_on INTEGER, pattern INTEGER, palette INTEGER, cell REAL,
  contrast REAL, exposure REAL, darkness REAL DEFAULT 0, shift INTEGER DEFAULT 0, site INTEGER DEFAULT 0,
  drawing INTEGER DEFAULT 0, density REAL DEFAULT 0.4, isolated INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS folders (space INTEGER, id INTEGER, name TEXT, hue REAL, collapsed INTEGER);
CREATE TABLE IF NOT EXISTS pages (space INTEGER, ord INTEGER, url TEXT, title TEXT, width INTEGER, pinned INTEGER,
  folder INTEGER, last_used REAL, focused INTEGER);
CREATE TABLE IF NOT EXISTS archive (title TEXT, url TEXT, space TEXT, at REAL);
CREATE TABLE IF NOT EXISTS link_rules (ord INTEGER, pattern TEXT, space INTEGER);
CREATE TABLE IF NOT EXISTS tombstones (uid TEXT PRIMARY KEY, kind TEXT, at TEXT);
";

/// Columns added since a store was made (an error means it has them already).
fn migrate(db: &Connection) {
    for col in ["darkness REAL DEFAULT 0", "shift INTEGER DEFAULT 0", "site INTEGER DEFAULT 0", "drawing INTEGER DEFAULT 0", "density REAL DEFAULT 0.4", "isolated INTEGER DEFAULT 0"] {
        let _ = db.execute_batch(&format!("ALTER TABLE spaces ADD COLUMN {col};"));
    }
    let _ = db.execute_batch("ALTER TABLE pages ADD COLUMN pin_url TEXT DEFAULT '';");
    let _ = db.execute_batch("ALTER TABLE pages ADD COLUMN name TEXT DEFAULT '';");
    // Sync-able (M1): uid, order key, the fields as last saved, and a clock stamp per field.
    for table in ["pages", "spaces", "folders"] {
        for col in ["uid TEXT", "okey TEXT", "fields TEXT", "clock TEXT"] {
            let _ = db.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN {col};"));
        }
    }
}

/// A row as the last save left it.
struct PrevRow {
    okey: Option<String>,
    fields: Map<String, Value>,
    clock: Map<String, Value>,
}

/// What the last save left: rows by uid, the device and its clock.
struct Prev {
    rows: HashMap<String, PrevRow>,
    kinds: HashMap<String, &'static str>,
    device: String,
    hlc: Option<String>,
}

fn read_prev(db: &Connection) -> rusqlite::Result<Prev> {
    let mut rows = HashMap::new();
    let mut kinds = HashMap::new();
    for (table, kind) in [("pages", "page"), ("spaces", "space"), ("folders", "folder")] {
        let mut q = db.prepare(&format!("SELECT uid, okey, fields, clock FROM {table} WHERE uid IS NOT NULL"))?;
        let found = q.query_map([], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?, r.get::<_, Option<String>>(2)?, r.get::<_, Option<String>>(3)?))
        })?;
        for row in found {
            let (u, okey, fields, clock) = row?;
            let obj = |t: Option<String>| t.and_then(|t| serde_json::from_str::<Map<String, Value>>(&t).ok()).unwrap_or_default();
            kinds.insert(u.clone(), kind);
            rows.insert(u, PrevRow { okey, fields: obj(fields), clock: obj(clock) });
        }
    }
    let meta = |k: &str| -> rusqlite::Result<Option<String>> {
        db.query_row("SELECT value FROM meta WHERE key = ?1", [k], |r| r.get(0)).optional()
    };
    Ok(Prev { rows, kinds, device: meta("device")?.unwrap_or_else(device_id), hlc: meta("hlc")? })
}

/// Stamps fields that changed: one clock tick per save, taken only when something did change.
struct Stamper {
    hlc: Hlc,
    stamp: Option<String>,
}

impl Stamper {
    fn now(&mut self) -> String { self.stamp.get_or_insert_with(|| self.hlc.tick()).clone() }

    /// Each field's stamp: the old one where the value is as it was, the new one where it changed.
    fn clock(&mut self, prev: Option<&PrevRow>, fields: &Map<String, Value>) -> Map<String, Value> {
        let mut out = Map::new();
        for (k, v) in fields {
            let kept = prev.filter(|p| p.fields.get(k) == Some(v)).and_then(|p| p.clock.get(k)).cloned();
            out.insert(k.clone(), kept.unwrap_or_else(|| Value::String(self.now())));
        }
        out
    }
}

fn source_name(s: &Source) -> (&'static str, String) {
    match s {
        Source::Gradient => ("gradient", String::new()),
        Source::Cumulus => ("cumulus", String::new()),
        Source::Aurora => ("aurora", String::new()),
        Source::Dusk => ("dusk", String::new()),
        Source::Image(p) => ("image", p.clone()),
    }
}

pub(crate) fn source_of(name: &str, image: String) -> Source {
    match name {
        "cumulus" => Source::Cumulus,
        "aurora" => Source::Aurora,
        "dusk" => Source::Dusk,
        "image" if !image.is_empty() => Source::Image(image),
        _ => Source::Gradient,
    }
}

fn idx<T: PartialEq + Copy>(all: &[T], v: T) -> i64 { all.iter().position(|x| *x == v).unwrap_or(0) as i64 }
pub(crate) fn at<T: Copy>(all: &[T], i: i64) -> T { all[(i.max(0) as usize).min(all.len() - 1)] }

pub(crate) const MODES: [Mode; 3] = [Mode::Light, Mode::Dark, Mode::Auto];
pub(crate) const PATTERNS: [DitherPattern; 3] = [DitherPattern::Halftone, DitherPattern::Bayer, DitherPattern::Noise];
pub(crate) const PALETTES: [DitherPalette; 2] = [DitherPalette::TwoTone, DitherPalette::Colour];
const RINGS: [RingStyle; 4] = [RingStyle::Glow, RingStyle::Hairline, RingStyle::Gradient, RingStyle::LiftOnly];
const LAUNCHES: [Launch; 3] = [Launch::RestoreAsleep, Launch::KeepPins, Launch::Sweep];

/// Writes everything (one transaction; the data is small).
pub fn save(r: &Tsubasa, path: &str) -> rusqlite::Result<()> {
    let mut db = Connection::open(path)?;
    db.execute_batch(SCHEMA)?;
    migrate(&db);
    let prev = read_prev(&db)?;
    let mut st_ = Stamper { hlc: Hlc::resume(prev.device.clone(), prev.hlc.as_deref()), stamp: None };
    let mut seen: HashSet<String> = HashSet::new();
    let tx = db.transaction()?;
    tx.execute_batch("DELETE FROM meta; DELETE FROM spaces; DELETE FROM folders; DELETE FROM pages; DELETE FROM archive; DELETE FROM link_rules;")?;
    let st = &r.m.settings;
    // ⌘T's pinned sites: a line each, name and address split by a tab.
    let pins: String = st.pins.iter().map(|p| format!("{}\t{}", p.name.replace(['\t', '\n'], " "), p.url.replace(['\t', '\n'], ""))).collect::<Vec<_>>().join("\n");
    let fits: String = st.fit_sites.iter().map(|(h, w)| format!("{}\t{w}", h.replace(['\t', '\n'], ""))).collect::<Vec<_>>().join("\n");
    let meta: [(&str, String); 28] = [
        ("new_tab_width", st.new_tab_width.code().to_string()),
        ("fit_sites", fits),
        ("pins", pins),
        ("shield", u8::from(st.shield).to_string()),
        ("agent_reach", st.agent_reach.to_string()),
        ("agent_pages", st.agent_pages.to_string()),
        ("shield_off", st.shield_off.join("\n")),
        ("pip_off", st.pip_off.join("\n")),
        ("version", "2".into()),
        ("current", r.m.current.to_string()),
        ("spacing", idx(&Spacing::ALL, st.spacing).to_string()),
        ("corners", idx(&Corners::ALL, st.corners).to_string()),
        ("concentric", u8::from(st.concentric).to_string()),
        ("ring", idx(&RINGS, st.ring).to_string()),
        ("folders", u8::from(st.folders == FolderStyle::Outline).to_string()),
        ("bar", u8::from(st.bar == BarPos::Top).to_string()),
        ("launch", idx(&LAUNCHES, st.launch).to_string()),
        ("sweep_hours", st.sweep_hours.to_string()),
        ("peek_pinned", u8::from(st.peek_pinned).to_string()),
        ("peek_shift", u8::from(st.peek_shift).to_string()),
        ("peek_cross_site", u8::from(st.peek_cross_site).to_string()),
        ("switcher_all_spaces", u8::from(st.switcher_all_spaces).to_string()),
        ("window_buttons", u8::from(st.window_buttons).to_string()),
        ("tab_titles", u8::from(st.tab_titles).to_string()),
        ("ai_tab_titles", u8::from(st.ai_tab_titles).to_string()),
        ("ai_names", u8::from(st.ai_names).to_string()),
        ("wake_on_focus", u8::from(st.wake_on_focus).to_string()),
        ("sleep_hours", st.sleep_hours.to_string()),
    ];
    for (k, v) in meta {
        tx.execute("INSERT INTO meta (key, value) VALUES (?1, ?2)", params![k, v])?;
    }
    let space_keys = keys_for(&r.m.spaces.iter().map(|s| prev.rows.get(&s.uid).and_then(|p| p.okey.clone())).collect::<Vec<_>>());
    for (si, s) in r.m.spaces.iter().enumerate() {
        let t = &s.theme;
        let (src, image) = source_name(&t.source);
        let dots = t.dots.iter().map(|d| format!("{}:{}", d.h, d.s)).collect::<Vec<_>>().join(",");
        let okey = &space_keys[si];
        let theme = format!(
            "{src}|{image}|{dots}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}",
            t.light, idx(&MODES, t.mode), t.grain, t.dither.on, idx(&PATTERNS, t.dither.pattern), idx(&PALETTES, t.dither.palette),
            t.dither.cell, t.dither.contrast, t.dither.exposure, t.darkness
        );
        let fields = obj(json!({ "name": s.name, "icon": s.icon, "theme": theme, "isolated": s.isolated, "okey": okey }));
        let clock = st_.clock(prev.rows.get(&s.uid), &fields);
        seen.insert(s.uid.clone());
        tx.execute(
            "INSERT INTO spaces (idx, id, name, icon, source, image, dots, light, mode, grain, dither_on, pattern, palette, cell, contrast, exposure, darkness, shift, site, drawing, density, isolated, uid, okey, fields, clock) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23, ?24, ?25, ?26)",
            params![
                si as i64,
                s.id as i64,
                s.name,
                s.icon as i64,
                src,
                image,
                dots,
                t.light,
                idx(&MODES, t.mode),
                t.grain,
                t.dither.on,
                idx(&PATTERNS, t.dither.pattern),
                idx(&PALETTES, t.dither.palette),
                t.dither.cell,
                t.dither.contrast,
                t.dither.exposure,
                t.darkness,
                false,  // was "shift with tabs" (removed; the column stays for old stores)
                false,  // was "take the site's colour"
                0,    // was the drawings over the wallpaper (removed; the columns stay for old stores)
                0.4,
                s.isolated,
                s.uid,
                okey,
                Value::Object(fields).to_string(),
                Value::Object(clock).to_string()
            ],
        )?;
        for f in &s.folders {
            // Numbers as integers: serde_json doesn't read every float back to the same bits.
            let fields = obj(json!({ "name": f.name, "hue": (f.hue * 1000.0).round() as i64, "collapsed": f.collapsed, "space": s.uid }));
            let clock = st_.clock(prev.rows.get(&f.uid), &fields);
            seen.insert(f.uid.clone());
            tx.execute(
                "INSERT INTO folders (space, id, name, hue, collapsed, uid, fields, clock) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                params![si as i64, f.id as i64, f.name, f.hue, f.collapsed, f.uid, Value::Object(fields).to_string(), Value::Object(clock).to_string()],
            )?;
        }
        // The strip in order: its pages (not those above the strip or closing), then those still
        // waiting for their tab. Each keeps its order key unless it moved.
        let folder_uid = |id: Option<FolderId>| -> Option<String> {
            let id = id?;
            s.folders.iter().find(|f| f.id == id).or_else(|| r.saved_folders.iter().find(|(fsi, f)| *fsi == si && f.id == id).map(|(_, f)| f)).map(|f| f.uid.clone())
        };
        struct Row<'a> { p: Option<&'a Page>, sp: Option<&'a SavedPage> }
        let mut strip: Vec<Row> = s.pages.iter().filter(|p| p.float == Float::None && !p.closing && !p.url.is_empty()).map(|p| Row { p: Some(p), sp: None }).collect();
        let mut waiting: Vec<&SavedPage> = r.restoring.iter().filter(|sp| sp.space.min(r.m.spaces.len() - 1) == si).collect();
        waiting.sort_by_key(|sp| sp.ord);
        strip.extend(waiting.into_iter().map(|sp| Row { p: None, sp: Some(sp) }));
        let row_uid = |row: &Row| row.p.map(|p| p.uid.clone()).or_else(|| row.sp.map(|sp| sp.uid.clone())).unwrap_or_default();
        let keys = keys_for(&strip.iter().map(|row| {
            let u = row_uid(row);
            prev.rows.get(&u).and_then(|p| p.okey.clone()).or_else(|| row.sp.and_then(|sp| sp.okey.clone()))
        }).collect::<Vec<_>>());
        for (ord, (row, okey)) in strip.iter().zip(&keys).enumerate() {
            let u = row_uid(row);
            let (url, title, width, pinned, folder, last_used, focused, pin_url, name) = match (row.p, row.sp) {
                (Some(p), _) => (&p.url, &p.title, p.width, p.pinned, p.folder, p.last_used, s.focus == Some(p.id), &p.pin_url, &p.name),
                (None, Some(sp)) => (&sp.url, &sp.title, sp.width, sp.pinned, sp.folder, sp.last_used, sp.focused, &sp.pin_url, &sp.name),
                _ => continue,
            };
            let fields = obj(json!({
                "url": url, "title": title, "width": width.code(), "pinned": pinned, "folder": folder_uid(folder),
                "last_used": (last_used * 1000.0).round() as i64, "pin_url": pin_url, "name": name, "space": s.uid, "okey": okey,
            }));
            let clock = st_.clock(prev.rows.get(&u), &fields);
            seen.insert(u.clone());
            tx.execute(
                "INSERT INTO pages (space, ord, url, title, width, pinned, folder, last_used, focused, pin_url, name, uid, okey, fields, clock) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)",
                params![
                    si as i64,
                    ord as i64,
                    url,
                    title,
                    i64::from(width.code()),
                    pinned,
                    folder.map(|f| f as i64),
                    last_used,
                    focused,
                    pin_url,
                    name,
                    u,
                    okey,
                    Value::Object(fields).to_string(),
                    Value::Object(clock).to_string()
                ],
            )?;
        }
    }
    // Whatever the last save had and this one doesn't is gone: a tombstone, so other devices
    // delete it too (instead of bringing it back).
    for (u, kind) in &prev.kinds {
        if !seen.contains(u) {
            let at = st_.now();
            tx.execute("INSERT OR REPLACE INTO tombstones (uid, kind, at) VALUES (?1, ?2, ?3)", params![u, kind, at])?;
        }
    }
    for a in &r.m.archive {
        tx.execute("INSERT INTO archive VALUES (?1, ?2, ?3, ?4)", params![a.title, a.url, a.space, a.when])?;
    }
    for (ord, rule) in st.link_rules.iter().enumerate() {
        tx.execute("INSERT INTO link_rules VALUES (?1, ?2, ?3)", params![ord as i64, rule.pattern, rule.space as i64])?;
    }
    let last = st_.stamp.clone().or(prev.hlc.clone()).unwrap_or_default();
    tx.execute("INSERT INTO meta (key, value) VALUES ('device', ?1)", params![prev.device])?;
    tx.execute("INSERT INTO meta (key, value) VALUES ('hlc', ?1)", params![last])?;
    tx.commit()
}

fn obj(v: Value) -> Map<String, Value> {
    match v {
        Value::Object(m) => m,
        _ => Map::new(),
    }
}

/// What a store holds.
pub struct Saved {
    pub spaces: Vec<Space>,
    pub current: usize,
    pub settings: Settings,
    pub pages: Vec<SavedPage>,
    pub archive: Vec<Archived>,
}

pub fn load(path: &str) -> rusqlite::Result<Option<Saved>> {
    if !std::path::Path::new(path).exists() {
        return Ok(None);
    }
    let db = Connection::open(path)?;
    db.execute_batch(SCHEMA)?;
    migrate(&db);
    let mut meta = std::collections::HashMap::new();
    {
        let mut q = db.prepare("SELECT key, value FROM meta")?;
        for row in q.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
            let (k, v) = row?;
            meta.insert(k, v);
        }
    }
    let num = |k: &str| meta.get(k).and_then(|v| v.parse::<i64>().ok());
    let mut settings = Settings::default();
    if let Some(v) = num("spacing") {
        settings.spacing = at(&Spacing::ALL, v);
        // Version 1 saved Compact as the default; Relaxed is the default since version 2.
        if num("version").unwrap_or(1) < 2 && settings.spacing == Spacing::Compact {
            settings.spacing = Spacing::Relaxed;
        }
    }
    if let Some(v) = num("corners") {
        // 2 was "Concentric" as a third shape (one build, 2026-12-21): squircles that follow the window.
        settings.corners = if v == 2 { Corners::Squircle } else { at(&Corners::ALL, v) };
    }
    if let Some(v) = num("ring") {
        settings.ring = at(&RINGS, v);
    }
    if let Some(v) = num("folders") {
        settings.folders = if v == 1 { FolderStyle::Outline } else { FolderStyle::Spine };
    }
    if let Some(v) = num("bar") {
        settings.bar = if v == 1 { BarPos::Top } else { BarPos::Bottom };
    }
    if let Some(v) = num("launch") {
        settings.launch = at(&LAUNCHES, v);
    }
    if let Some(v) = num("sweep_hours") {
        settings.sweep_hours = v.clamp(1, 24 * 30) as u32;
    }
    let flag = |k: &str, d: bool| num(k).map_or(d, |v| v != 0);
    settings.concentric = flag("concentric", settings.concentric);
    settings.peek_pinned = flag("peek_pinned", settings.peek_pinned);
    settings.peek_shift = flag("peek_shift", settings.peek_shift);
    settings.peek_cross_site = flag("peek_cross_site", settings.peek_cross_site);
    settings.switcher_all_spaces = flag("switcher_all_spaces", settings.switcher_all_spaces);
    settings.window_buttons = flag("window_buttons", settings.window_buttons);
    settings.tab_titles = flag("tab_titles", settings.tab_titles);
    settings.ai_tab_titles = flag("ai_tab_titles", settings.ai_tab_titles);
    settings.ai_names = flag("ai_names", settings.ai_names);
    settings.wake_on_focus = flag("wake_on_focus", settings.wake_on_focus);
    if let Some(v) = num("sleep_hours") {
        settings.sleep_hours = v.clamp(0, 24 * 7) as u32;
    }
    settings.shield = flag("shield", settings.shield);
    settings.agent_reach = num("agent_reach").map_or(0, |v| v.clamp(0, 2) as u8);
    settings.agent_pages = num("agent_pages").map_or(0, |v| v.clamp(0, 2) as u8);
    if let Some(v) = meta.get("shield_off") {
        settings.shield_off = v.lines().filter(|l| !l.is_empty()).map(str::to_string).collect();
    }
    if let Some(v) = num("new_tab_width") {
        // A preset or fitted; never a dragged width.
        settings.new_tab_width = match Width::from_code(v.max(0) as u32) {
            Width::Fit(_) => Width::Fit(0),
            w @ (Width::Third | Width::Half | Width::TwoThirds | Width::Full) => w,
            _ => Width::Half,
        };
    }
    if let Some(v) = meta.get("fit_sites") {
        settings.fit_sites = v
            .lines()
            .filter_map(|l| l.split_once('\t'))
            .filter_map(|(h, w)| Some((h.to_string(), w.parse::<u16>().ok()?)))
            .filter(|(h, w)| !h.is_empty() && *w > 0)
            .collect();
    }
    if let Some(v) = meta.get("pip_off") {
        settings.pip_off = v.lines().filter(|l| !l.is_empty()).map(str::to_string).collect();
    }
    if let Some(v) = meta.get("pins") {
        // Saved (even empty: the person removed them all).
        settings.pins = v
            .lines()
            .filter_map(|l| l.split_once('\t'))
            .filter(|(_, u)| !u.is_empty())
            .take(crate::panel::MAX_PINS)
            .map(|(n, u)| crate::panel::Pin::new(n, u))
            .collect();
    }

    let mut spaces = Vec::new();
    {
        let mut q = db.prepare("SELECT id, name, icon, source, image, dots, light, mode, grain, dither_on, pattern, palette, cell, contrast, exposure, darkness, shift, site, drawing, density, isolated, uid FROM spaces ORDER BY idx")?;
        let rows = q.query_map([], |r| {
            let dots: String = r.get(5)?;
            let dots = dots
                .split(',')
                .filter_map(|d| {
                    let (h, s) = d.split_once(':')?;
                    Some(Dot { h: h.parse().ok()?, s: s.parse().ok()? })
                })
                .collect::<Vec<_>>();
            Ok(Space {
                id: r.get::<_, i64>(0)? as u64,
                // Stores from before M1 have none: one now, kept from the next save on.
                uid: r.get::<_, Option<String>>(21)?.unwrap_or_else(uid),
                name: r.get(1)?,
                icon: r.get::<_, i64>(2)?.clamp(0, 9999) as u32,
                theme: Theme {
                    source: source_of(&r.get::<_, String>(3)?, r.get(4)?),
                    dots: if dots.is_empty() { vec![Dot { h: 226.0, s: 0.8 }] } else { dots },
                    light: r.get(6)?,
                    mode: at(&MODES, r.get(7)?),
                    grain: r.get(8)?,
                    darkness: r.get::<_, Option<f64>>(15)?.unwrap_or(0.0) as f32,
                    dither: Dither {
                        on: r.get(9)?,
                        pattern: at(&PATTERNS, r.get(10)?),
                        palette: at(&PALETTES, r.get(11)?),
                        cell: r.get(12)?,
                        contrast: r.get(13)?,
                        exposure: r.get(14)?,
                    },
                },
                folders: Vec::new(),
                pages: Vec::new(),
                focus: None,
                isolated: r.get::<_, Option<bool>>(20)?.unwrap_or(false),
                board: false,
            })
        })?;
        for s in rows {
            spaces.push(s?);
        }
    }
    if spaces.is_empty() {
        return Ok(None);
    }
    {
        let mut q = db.prepare("SELECT space, id, name, hue, collapsed, uid FROM folders")?;
        let rows = q.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)? as usize,
                Folder { id: r.get::<_, i64>(1)? as u64, uid: r.get::<_, Option<String>>(5)?.unwrap_or_else(uid), name: r.get(2)?, hue: r.get(3)?, collapsed: r.get(4)? },
            ))
        })?;
        for row in rows {
            let (si, f) = row?;
            if let Some(s) = spaces.get_mut(si) {
                s.folders.push(f);
            }
        }
    }
    let mut pages = Vec::new();
    {
        let mut q = db.prepare("SELECT space, ord, url, title, width, pinned, folder, last_used, focused, COALESCE(pin_url, ''), COALESCE(name, ''), uid, okey FROM pages ORDER BY space, ord")?;
        let rows = q.query_map([], |r| {
            Ok(SavedPage {
                space: r.get::<_, i64>(0)? as usize,
                ord: r.get::<_, i64>(1)? as usize,
                url: r.get(2)?,
                title: r.get(3)?,
                width: Width::from_code(r.get::<_, i64>(4)?.max(0) as u32),
                pinned: r.get(5)?,
                folder: r.get::<_, Option<i64>>(6)?.map(|f| f as u64),
                last_used: r.get(7)?,
                focused: r.get(8)?,
                asleep: false,
                pin_url: r.get(9)?,
                name: r.get(10)?,
                uid: r.get::<_, Option<String>>(11)?.unwrap_or_else(uid),
                okey: r.get(12)?,
            })
        })?;
        for p in rows {
            let p = p?;
            if p.space < spaces.len() {
                pages.push(p);
            }
        }
    }
    let mut archive = Vec::new();
    {
        let mut q = db.prepare("SELECT title, url, space, at FROM archive")?;
        for a in q.query_map([], |r| Ok(Archived { title: r.get(0)?, url: r.get(1)?, space: r.get(2)?, when: r.get(3)? }))? {
            archive.push(a?);
        }
    }
    {
        let mut q = db.prepare("SELECT pattern, space FROM link_rules ORDER BY ord")?;
        for rule in q.query_map([], |r| Ok(LinkRule { pattern: r.get(0)?, space: r.get::<_, i64>(1)? as u64 }))? {
            settings.link_rules.push(rule?);
        }
    }
    let current = num("current").map_or(0, |v| (v.max(0) as usize).min(spaces.len() - 1));
    Ok(Some(Saved { spaces, current, settings, pages, archive }))
}

impl Tsubasa {
    /// Takes what a store saved (before the browser adds its tabs): spaces, folders, settings and
    /// the Archive now; pages as the browser brings their tabs back, by the launch setting.
    pub fn restore(&mut self, saved: Saved) {
        let now = wall_clock();
        let Saved { spaces, current, settings, pages, archive } = saved;
        // Tabs the browser has added already stay, in the first space.
        let existing: Vec<Page> = self.m.spaces.iter_mut().flat_map(|s| s.pages.drain(..)).collect();
        let max_id = spaces.iter().flat_map(|s| s.folders.iter().map(|f| f.id).chain([s.id])).max().unwrap_or(0);
        self.m.bump_ids(max_id + 1);
        self.m.spaces = spaces;
        self.m.current = current;
        self.m.settings = settings;
        self.push_shield();
        self.m.archive = archive;
        self.saved_folders = self.m.spaces.iter().enumerate().flat_map(|(si, s)| s.folders.iter().map(move |f| (si, f.clone()))).collect();
        for s in &mut self.m.spaces {
            s.folders.clear();
        }
        self.m.spaces[0].pages.extend(existing);
        for s in &mut self.m.spaces {
            s.normalise();
        }
        let sweep = self.m.settings.sweep_hours as f64 * 3600.0;
        for mut p in pages {
            let keep = match self.m.settings.launch {
                Launch::RestoreAsleep => true,
                Launch::KeepPins => p.pinned,
                Launch::Sweep => p.pinned || now - p.last_used < sweep,
            };
            if keep {
                // Asleep unless it's the page you were on: the focused page of the space Tsubasa
                // opens in (other spaces' focused pages wake when you go there).
                p.asleep = !(p.focused && p.space == current);
                self.commands.push(Command::Restore(p.url.clone()));
                self.restoring.push(p);
            } else {
                let space = self.m.spaces[p.space].name.clone();
                self.m.archive.push(Archived { title: p.title, url: p.url, space, when: now });
            }
        }
        self.changed = true;
        self.dirty = true;
        self.reveal_focus(true);
    }

    /// A tab reported its first address: if it's a saved page coming back, put it where it was.
    /// An agent's page never is, even at the same address: it stays in the agent's space.
    pub fn adopt_restored(&mut self, id: PageId, url: &str) {
        if self.agent_pages.contains(&id) {
            return;
        }
        let norm = |u: &str| u.trim_end_matches('/').to_string();
        let Some(i) = self.restoring.iter().position(|s| norm(&s.url) == norm(url)) else { return };
        let sp = self.restoring.remove(i);
        // The browser had it open already (its own session restore): don't ask for it again.
        if let Some(c) = self.commands.iter().position(|c| matches!(c, Command::Restore(u) if norm(u) == norm(url))) {
            self.commands.remove(c);
        }
        let Some(from) = self.m.space_of(id) else { return };
        let s = &mut self.m.spaces[from];
        let Some(pi) = s.index_of(id) else { return };
        let mut p = s.pages.remove(pi);
        if s.focus == Some(id) {
            s.focus = None;
        }
        s.normalise();
        if p.title.is_empty() {
            p.title = sp.title.clone();
        }
        p.width = sp.width;
        p.pinned = sp.pinned;
        // Pins from before pins kept their address: where they are now.
        p.pin_url = if !sp.pinned { String::new() } else if sp.pin_url.is_empty() { sp.url.clone() } else { sp.pin_url.clone() };
        p.last_used = sp.last_used;
        p.name = sp.name.clone();
        // The same page as before, for good: its uid comes back with it.
        p.uid = sp.uid.clone();
        p.folder = sp.folder;
        let to = sp.space.min(self.m.spaces.len() - 1);
        if let Some(f) = sp.folder {
            if self.m.spaces[to].folder(f).is_none() {
                match self.saved_folders.iter().find(|(si, fo)| *si == to && fo.id == f) {
                    Some((_, fo)) => self.m.spaces[to].folders.push(fo.clone()),
                    None => p.folder = None,
                }
            }
        }
        if sp.asleep {
            p.state = PageState::Asleep;
            self.commands.push(Command::Sleep(id));
        }
        self.restored_ord.insert(id, sp.ord);
        let t = &mut self.m.spaces[to];
        // Back in saved order among the restored pages; new tabs stay after them.
        let at = t.pages.iter().position(|q| self.restored_ord.get(&q.id).is_none_or(|o| *o > sp.ord)).unwrap_or(t.pages.len());
        t.pages.insert(at, p);
        if sp.focused || t.focus.is_none() {
            t.focus = Some(id);
        }
        t.normalise();
        if sp.focused && to == self.m.current {
            self.commands.push(Command::Activate(id));
        }
        self.changed = true;
        self.dirty = true;
        self.reveal_focus(true);
    }
}

#[cfg(test)]
mod tests {
    /// A stress profile: `TSUBASA_STRESS_STORE=<path> cargo test -p tsubasa-core stress_store --
    /// --ignored` writes a store with 5 spaces of 100 pages each (or `TSUBASA_STRESS_PAGES`; addresses on
    /// `TSUBASA_STRESS_HOST`, default bench.test), for launching the browser with.
    #[test]
    #[ignore]
    fn stress_store() {
        let path = std::env::var("TSUBASA_STRESS_STORE").expect("TSUBASA_STRESS_STORE");
        let host = std::env::var("TSUBASA_STRESS_HOST").unwrap_or_else(|_| "bench.test".into());
        let mut m = crate::model::Model::new(Vec::new(), (1512.0, 945.0), 2.0);
        let pages: usize = std::env::var("TSUBASA_STRESS_PAGES").ok().and_then(|n| n.parse().ok()).unwrap_or(100);
        for s in 0..5 {
            let si = m.new_space(&format!("Space {}", s + 1));
            for n in 0..pages {
                let id = m.id();
                let mut p = crate::state::blank_page(id);
                p.url = format!("http://{host}/link.html?s={s}&n={n}");
                p.title = format!("Page {n} of space {}", s + 1);
                p.pinned = n < 3;
                // Used just now (older unpinned pages would be swept to the Archive at launch).
                p.last_used = crate::state::wall_clock() - n as f64;
                m.spaces[si].pages.push(p);
            }
            m.spaces[si].focus = m.spaces[si].pages.first().map(|p| p.id);
        }
        let r = crate::state::Tsubasa::new(m);
        let _ = std::fs::remove_file(&path);
        save(&r, &path).unwrap();
    }

    use super::*;
    use crate::state::{Tsubasa, blank_page};

    fn tmp(name: &str) -> String {
        let p = std::env::temp_dir().join(format!("tsubasa-store-{}-{name}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&p);
        p.to_string_lossy().into_owned()
    }

    #[test]
    fn a_saved_strip_comes_back_in_its_spaces_and_folders() {
        let path = tmp("roundtrip");
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        for (id, url) in [(1, "https://a.example/"), (2, "https://b.example/"), (3, "https://c.example/")] {
            r.add_tab(blank_page(id), true, id == 1);
            r.page_mut(id).unwrap().url = url.into();
        }
        r.m.new_folder(2, "Work");
        r.m.toggle_pin(3);
        let home = r.m.new_space("Home");
        r.m.move_page(1, home);
        r.m.settings.launch = Launch::RestoreAsleep;
        r.m.settings.link_rules.push(LinkRule { pattern: "*.figma.com".into(), space: r.m.spaces[home].id });
        save(&r, &path).unwrap();

        let mut back = Tsubasa::browser((1440.0, 900.0), 2.0);
        back.restore(load(&path).unwrap().unwrap());
        assert_eq!(back.m.spaces.len(), 2);
        assert_eq!(back.m.settings.link_rules, r.m.settings.link_rules);
        assert_eq!(back.commands.iter().filter(|c| matches!(c, Command::Restore(_))).count(), 3);
        // The browser opens them; each tab reports its address.
        for (id, url) in [(10, "https://c.example"), (11, "https://b.example/"), (12, "https://a.example/")] {
            back.add_tab(blank_page(id), true, false);
            back.adopt_restored(id, url);
        }
        let s0 = &back.m.spaces[0];
        assert_eq!(s0.pages.iter().map(|p| p.id).collect::<Vec<_>>(), vec![10, 11]);
        assert!(s0.pages[0].pinned);
        assert_eq!(s0.folders.len(), 1);
        assert_eq!(s0.pages[1].folder, Some(s0.folders[0].id));
        assert_eq!(back.m.spaces[1].pages[0].id, 12);
        // Every page came back through a tab already open: nothing left to ask for.
        assert!(!back.commands.iter().any(|c| matches!(c, Command::Restore(_))));
    }

    #[test]
    fn new_tab_width_and_fitted_sites_come_back() {
        let path = tmp("fits");
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        r.add_tab(blank_page(1), true, true);
        r.page_mut(1).unwrap().url = "https://a.example/".into();
        r.m.settings.new_tab_width = Width::Fit(0);
        r.m.settings.sleep_hours = 0;
        r.fit_page(1, 1100.0);
        r.m.settings.remember_fit("wide.example", 60_000);
        save(&r, &path).unwrap();
        let saved = load(&path).unwrap().unwrap();
        assert_eq!(saved.settings.new_tab_width, Width::Fit(0));
        assert_eq!(saved.settings.sleep_hours, 0);
        assert_eq!(saved.settings.fit_for("a.example"), Some(1100));
        assert_eq!(saved.settings.fit_for("wide.example"), Some(60_000));
        assert_eq!(saved.pages[0].width, Width::Fit(1100));
    }

    #[test]
    fn darkness_saves_and_old_stores_move_to_relaxed() {
        // A version 1 store: no darkness column, Compact saved as the default then.
        let path = tmp("migrate");
        {
            let db = Connection::open(&path).unwrap();
            db.execute_batch(
                "CREATE TABLE spaces (idx INTEGER PRIMARY KEY, id INTEGER, name TEXT, icon INTEGER, source TEXT, image TEXT,
                   dots TEXT, light REAL, mode INTEGER, grain REAL, dither_on INTEGER, pattern INTEGER, palette INTEGER, cell REAL,
                   contrast REAL, exposure REAL);
                 CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 INSERT INTO meta VALUES ('version', '1'), ('spacing', '1');
                 INSERT INTO spaces VALUES (0, 1, 'Old', 0, 'cumulus', '', '226:0.8', 0.5, 0, 0.1, 0, 0, 0, 3, 1, 0);",
            )
            .unwrap();
        }
        let saved = load(&path).unwrap().unwrap();
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        r.restore(saved);
        assert_eq!(r.m.settings.spacing, Spacing::Relaxed);
        assert_eq!(r.m.spaces[0].theme.darkness, 0.0);
        assert!(r.m.settings.window_buttons);  // on unless turned off
        r.m.settings.window_buttons = false;
        assert!(!r.m.settings.tab_titles);  // off unless turned on
        r.m.settings.tab_titles = true;
        r.m.settings.ai_tab_titles = true;
        r.m.spaces[0].theme.darkness = 0.4;
        r.m.settings.spacing = Spacing::Compact;
        save(&r, &path).unwrap();
        let mut back = Tsubasa::browser((1440.0, 900.0), 2.0);
        back.restore(load(&path).unwrap().unwrap());
        assert!((back.m.spaces[0].theme.darkness - 0.4).abs() < 1e-6);
        assert!(!back.m.settings.window_buttons);
        assert!(back.m.settings.tab_titles);
        assert!(back.m.settings.ai_tab_titles);
        // Chosen after version 2: Compact stays.
        assert_eq!(back.m.settings.spacing, Spacing::Compact);
        // Pinned sites, a space's colours and a dragged width come back as they were.
        assert_eq!(back.m.settings.pins, crate::panel::default_pins());
        back.m.settings.pins = vec![crate::panel::Pin::new("Docs", "https://docs.rs"), crate::panel::Pin::new("", "https://news.ycombinator.com")];
        save(&back, &path).unwrap();
        let mut again = Tsubasa::browser((1440.0, 900.0), 2.0);
        again.restore(load(&path).unwrap().unwrap());
        assert_eq!(again.m.settings.pins.len(), 2);
        assert_eq!(again.m.settings.pins[1].name, "News");
        assert_eq!(again.m.settings.pins[0].url, "https://docs.rs");
        assert_eq!(crate::model::Width::from_code(crate::model::Width::Custom(437).code()), crate::model::Width::Custom(437));
        assert_eq!(crate::model::Width::from_code(crate::model::Width::Points(412).code()), crate::model::Width::Points(412));
    }

    #[test]
    fn sweep_sends_old_unpinned_pages_to_the_archive() {
        let path = tmp("sweep");
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        r.add_tab(blank_page(1), true, true);
        r.add_tab(blank_page(2), true, false);
        for (id, url) in [(1, "https://new.example/"), (2, "https://old.example/")] {
            r.page_mut(id).unwrap().url = url.into();
        }
        r.page_mut(2).unwrap().last_used = wall_clock() - 3.0 * 86400.0;
        r.m.settings.launch = Launch::Sweep;
        save(&r, &path).unwrap();
        let mut back = Tsubasa::browser((1440.0, 900.0), 2.0);
        back.restore(load(&path).unwrap().unwrap());
        assert_eq!(back.commands, vec![Command::Restore("https://new.example/".into())]);
        assert_eq!(back.m.archive.len(), 1);
        assert_eq!(back.m.archive[0].url, "https://old.example/");
    }

    // MARK: M1 — sync-able store

    /// (uid, okey, clock) of each page, in strip order.
    fn page_rows(path: &str) -> Vec<(String, String, Map<String, Value>)> {
        let db = Connection::open(path).unwrap();
        let mut q = db.prepare("SELECT uid, okey, clock FROM pages ORDER BY space, ord").unwrap();
        q.query_map([], |r| {
            let clock: String = r.get(2)?;
            Ok((r.get(0)?, r.get(1)?, serde_json::from_str(&clock).unwrap()))
        })
        .unwrap()
        .map(Result::unwrap)
        .collect()
    }

    fn three_pages() -> Tsubasa {
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        for (id, url) in [(1, "https://a.example/"), (2, "https://b.example/"), (3, "https://c.example/")] {
            r.add_tab(blank_page(id), true, id == 1);
            r.page_mut(id).unwrap().url = url.into();
        }
        r.m.settings.launch = Launch::RestoreAsleep;
        r
    }

    #[test]
    fn uids_survive_a_restart_and_a_move_changes_one_key() {
        let path = tmp("uids");
        let r = three_pages();
        let uids: Vec<String> = r.m.spaces[0].pages.iter().map(|p| p.uid.clone()).collect();
        save(&r, &path).unwrap();
        let first = page_rows(&path);
        assert_eq!(first.iter().map(|x| x.0.clone()).collect::<Vec<_>>(), uids);
        assert!(first.windows(2).all(|w| w[0].1 < w[1].1));

        // Back after a restart: same uids on the new tabs.
        let mut back = Tsubasa::browser((1440.0, 900.0), 2.0);
        back.restore(load(&path).unwrap().unwrap());
        for (id, url) in [(10, "https://a.example/"), (11, "https://b.example/"), (12, "https://c.example/")] {
            back.add_tab(blank_page(id), true, false);
            back.page_mut(id).unwrap().url = url.into();
            back.adopt_restored(id, url);
        }
        assert_eq!(back.m.spaces[0].pages.iter().map(|p| p.uid.clone()).collect::<Vec<_>>(), uids);
        save(&back, &path).unwrap();
        assert_eq!(page_rows(&path).iter().map(|x| (x.0.clone(), x.1.clone())).collect::<Vec<_>>(),
                   first.iter().map(|x| (x.0.clone(), x.1.clone())).collect::<Vec<_>>());

        // Move the first page to the end: only its key changes.
        back.m.spaces[0].pages.rotate_left(1);
        back.m.spaces[0].normalise();
        save(&back, &path).unwrap();
        let moved = page_rows(&path);
        assert_eq!(moved.iter().map(|x| x.0.clone()).collect::<Vec<_>>(), vec![uids[1].clone(), uids[2].clone(), uids[0].clone()]);
        assert!(moved.windows(2).all(|w| w[0].1 < w[1].1));
        assert_eq!(moved[0].1, first[1].1);
        assert_eq!(moved[1].1, first[2].1);
        assert_ne!(moved[2].1, first[0].1);
    }

    #[test]
    fn a_save_stamps_only_the_fields_that_changed() {
        let path = tmp("clock");
        let mut r = three_pages();
        save(&r, &path).unwrap();
        let before = page_rows(&path);
        r.page_mut(1).unwrap().title = "A, renamed by its site".into();
        save(&r, &path).unwrap();
        let after = page_rows(&path);
        // Page 1: the title has a newer stamp, its address kept its own.
        assert!(after[0].2["title"].as_str().unwrap() > before[0].2["title"].as_str().unwrap());
        assert_eq!(after[0].2["url"], before[0].2["url"]);
        // The others didn't change at all.
        assert_eq!(after[1].2, before[1].2);
        assert_eq!(after[2].2, before[2].2);
        // The same device, a clock that only goes forward.
        let db = Connection::open(&path).unwrap();
        let device: String = db.query_row("SELECT value FROM meta WHERE key = 'device'", [], |r| r.get(0)).unwrap();
        assert!(after[0].2["title"].as_str().unwrap().ends_with(&device));
    }

    #[test]
    fn a_closed_page_leaves_a_tombstone() {
        let path = tmp("tomb");
        let mut r = three_pages();
        save(&r, &path).unwrap();
        let gone = r.page_mut(2).unwrap().uid.clone();
        r.m.spaces[0].pages.retain(|p| p.id != 2);
        save(&r, &path).unwrap();
        let db = Connection::open(&path).unwrap();
        let (kind, at): (String, String) = db.query_row("SELECT kind, at FROM tombstones WHERE uid = ?1", [&gone], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!(kind, "page");
        assert!(!at.is_empty());
        assert_eq!(page_rows(&path).len(), 2);
        // Saving again changes nothing: no new tombstones, no new stamps.
        let rows = page_rows(&path);
        save(&r, &path).unwrap();
        assert_eq!(page_rows(&path), rows);
        let n: i64 = db.query_row("SELECT COUNT(*) FROM tombstones", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 1);
    }

    #[test]
    fn a_store_from_before_m1_gets_uids_once_and_keeps_them() {
        // A store as the Mac wrote it before M1: no uid, okey, fields or clock columns.
        let path = tmp("pre-m1");
        {
            let db = Connection::open(&path).unwrap();
            db.execute_batch(
                "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 CREATE TABLE spaces (idx INTEGER PRIMARY KEY, id INTEGER, name TEXT, icon INTEGER, source TEXT, image TEXT,
                   dots TEXT, light REAL, mode INTEGER, grain REAL, dither_on INTEGER, pattern INTEGER, palette INTEGER, cell REAL,
                   contrast REAL, exposure REAL, darkness REAL DEFAULT 0, shift INTEGER DEFAULT 0, site INTEGER DEFAULT 0,
                   drawing INTEGER DEFAULT 0, density REAL DEFAULT 0.4, isolated INTEGER DEFAULT 0);
                 CREATE TABLE folders (space INTEGER, id INTEGER, name TEXT, hue REAL, collapsed INTEGER);
                 CREATE TABLE pages (space INTEGER, ord INTEGER, url TEXT, title TEXT, width INTEGER, pinned INTEGER,
                   folder INTEGER, last_used REAL, focused INTEGER, pin_url TEXT DEFAULT '', name TEXT DEFAULT '');
                 INSERT INTO meta VALUES ('version', '2'), ('launch', '0');
                 INSERT INTO spaces (idx, id, name, icon, source, image, dots, light, mode, grain, dither_on, pattern, palette, cell, contrast, exposure)
                   VALUES (0, 1, 'Work', 0, 'gradient', '', '226:0.8', 0.5, 1, 0.04, 0, 1, 1, 2, 1.2, 0);
                 INSERT INTO folders VALUES (0, 7, 'Launch', 30, 0);
                 INSERT INTO pages VALUES (0, 0, 'https://a.example/', 'A', 1, 0, NULL, 0, 1, '', ''),
                                          (0, 1, 'https://b.example/', 'B', 1, 0, 7, 0, 0, '', ''),
                                          (0, 2, 'https://c.example/', 'C', 1, 0, 7, 0, 0, '', '');",
            )
            .unwrap();
        }
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        r.restore(load(&path).unwrap().unwrap());
        for (id, url) in [(1, "https://a.example/"), (2, "https://b.example/"), (3, "https://c.example/")] {
            r.add_tab(blank_page(id), true, false);
            r.page_mut(id).unwrap().url = url.into();
            r.adopt_restored(id, url);
        }
        save(&r, &path).unwrap();
        let first = page_rows(&path);
        assert_eq!(first.len(), 3);
        assert!(first.iter().all(|x| x.0.len() == 36));
        assert!(first.windows(2).all(|w| w[0].1 < w[1].1));
        // The order and the folder came through; the page's folder field names the folder's uid.
        assert_eq!(r.m.spaces[0].pages.iter().map(|p| p.url.as_str()).collect::<Vec<_>>(), vec!["https://a.example/", "https://b.example/", "https://c.example/"]);
        let folder_uid = r.m.spaces[0].folders[0].uid.clone();
        let db = Connection::open(&path).unwrap();
        let fields: String = db.query_row("SELECT fields FROM pages WHERE url = 'https://b.example/'", [], |r| r.get(0)).unwrap();
        assert!(fields.contains(&folder_uid));
        // A restart later: the same uids and keys, and nothing was buried.
        let mut again = Tsubasa::browser((1440.0, 900.0), 2.0);
        again.restore(load(&path).unwrap().unwrap());
        for (id, url) in [(4, "https://a.example/"), (5, "https://b.example/"), (6, "https://c.example/")] {
            again.add_tab(blank_page(id), true, false);
            again.page_mut(id).unwrap().url = url.into();
            again.adopt_restored(id, url);
        }
        save(&again, &path).unwrap();
        assert_eq!(page_rows(&path).iter().map(|x| (x.0.clone(), x.1.clone())).collect::<Vec<_>>(),
                   first.iter().map(|x| (x.0.clone(), x.1.clone())).collect::<Vec<_>>());
        let n: i64 = db.query_row("SELECT COUNT(*) FROM tombstones", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
    }

    /// A dry run of M1's migration on a copy of a real store:
    /// `TSUBASA_STORE_COPY=<copy of Tsubasa.sqlite> cargo test -p tsubasa-core real_store -- --ignored --nocapture`.
    /// Never point it at the live store: it saves into the file it reads.
    #[test]
    #[ignore]
    fn real_store_migrates() {
        let path = std::env::var("TSUBASA_STORE_COPY").expect("TSUBASA_STORE_COPY");
        let saved = load(&path).unwrap().unwrap();
        let (n_spaces, n_pages) = (saved.spaces.len(), saved.pages.len());
        let urls: Vec<(usize, String)> = saved.pages.iter().map(|p| (p.space, p.url.clone())).collect();
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        r.m.settings.launch = Launch::RestoreAsleep;
        let mut saved = saved;
        saved.settings.launch = Launch::RestoreAsleep;
        r.restore(saved);
        for (i, (_, url)) in urls.iter().enumerate() {
            let id = 50_000 + i as u64;
            r.add_tab(blank_page(id), true, false);
            r.page_mut(id).unwrap().url = url.clone();
            r.adopt_restored(id, url);
        }
        save(&r, &path).unwrap();
        let rows = page_rows(&path);
        println!("spaces {n_spaces}, pages {n_pages} -> saved pages {}", rows.len());
        assert_eq!(rows.len(), n_pages);
        assert!(rows.iter().all(|x| x.0.len() == 36));
        let db = Connection::open(&path).unwrap();
        let no_uid: i64 = db.query_row("SELECT (SELECT COUNT(*) FROM spaces WHERE uid IS NULL) + (SELECT COUNT(*) FROM folders WHERE uid IS NULL)", [], |r| r.get(0)).unwrap();
        assert_eq!(no_uid, 0);
        // Pages stay in their spaces, in order.
        let mut q = db.prepare("SELECT space, url FROM pages ORDER BY space, ord").unwrap();
        let after: Vec<(usize, String)> = q.query_map([], |r| Ok((r.get::<_, i64>(0)? as usize, r.get(1)?))).unwrap().map(Result::unwrap).collect();
        let mut before = urls.clone();
        before.sort_by_key(|x| x.0);
        assert_eq!(after, before);
    }
}
