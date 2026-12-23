//! Sync between devices (iPhone plan M7; design in `iphone-design.md` §13).
//!
//! The store (M1) keeps, for every space, folder and page, its fields as last saved with a clock
//! stamp per field, and a tombstone for whatever went. Sync is built on that:
//!
//! - **Out**: `outbox` reads the rows and sends each field this device stamped since the last push
//!   (and its tombstones) as records `{kind, uid, fields, clock}`.
//! - **In**: `apply` merges records field by field, last writer wins by stamp, into the running
//!   model (spaces, folders, pages: a page new here comes back through the browser as a restored,
//!   asleep page) and into the rows, so the next save keeps the other device's stamps instead of
//!   stamping them again as its own.
//! - **On the wire**: records are sealed with XChaCha20-Poly1305 under a key derived (HKDF-SHA256)
//!   from a 256-bit pairing secret that never leaves the devices; the server sees a room id, a
//!   write token and sealed blobs. The host carries the blobs (a Cloudflare Worker: `sync-worker/`).
//!
//! Synced: spaces (name, icon, theme, separate logins, order), folders (name, colour, collapsed),
//! pages (address, title, name, width, pin, folder, space, order, last used) and deletions. Not
//! synced: settings, pinned sites, link rules, the Archive, history, anything per device.

use std::collections::HashMap;
use std::sync::Mutex;

use base64::Engine;
use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use hkdf::Hkdf;
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Map, Value, json};
use sha2::Sha256;

use crate::model::*;
use crate::state::{Command, Tsubasa};
use crate::store::SavedPage;

// MARK: Keys and sealing

/// What a pairing secret gives: the server's room name, the key (never sent) and the write token.
pub struct Keys {
    pub room: String,
    pub key: [u8; 32],
    pub token: String,
}

pub fn keys(secret: &[u8; 32]) -> Keys {
    let hk = Hkdf::<Sha256>::new(Some(b"tsubasa-sync-v1"), secret);
    let mut room = [0u8; 16];
    let mut key = [0u8; 32];
    let mut token = [0u8; 32];
    hk.expand(b"room", &mut room).expect("16 bytes");
    hk.expand(b"key", &mut key).expect("32 bytes");
    hk.expand(b"token", &mut token).expect("32 bytes");
    Keys { room: hex(&room), key, token: hex(&token) }
}

fn hex(b: &[u8]) -> String { b.iter().map(|x| format!("{x:02x}")).collect() }

/// A new pairing secret.
pub fn new_secret() -> [u8; 32] {
    let mut s = [0u8; 32];
    getrandom::getrandom(&mut s).expect("the system's random numbers");
    s
}

/// The secret as a code to show and type: 52 letters and digits (Crockford's base 32: no I, L, O
/// or U), in groups of four.
pub fn code(secret: &[u8; 32]) -> String {
    const A: &[u8] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    let mut bits: u32 = 0;
    let mut n = 0;
    let mut out = String::new();
    for &b in secret {
        bits = (bits << 8) | u32::from(b);
        n += 8;
        while n >= 5 {
            n -= 5;
            out.push(A[((bits >> n) & 31) as usize] as char);
        }
    }
    if n > 0 {
        out.push(A[((bits << (5 - n)) & 31) as usize] as char);
    }
    out.as_bytes().chunks(4).map(|c| String::from_utf8_lossy(c).into_owned()).collect::<Vec<_>>().join("-")
}

/// A code back to its secret (case, spaces and dashes don't matter; O reads as 0, I and L as 1).
pub fn secret_from_code(code: &str) -> Option<[u8; 32]> {
    const A: &[u8] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    let mut bits: u64 = 0;
    let mut n = 0;
    let mut out = Vec::with_capacity(33);
    for c in code.chars().filter(|c| c.is_ascii_alphanumeric()) {
        let c = match c.to_ascii_uppercase() {
            'O' => '0',
            'I' | 'L' => '1',
            c => c,
        };
        let v = A.iter().position(|a| *a as char == c)? as u64;
        bits = (bits << 5) | v;
        n += 5;
        if n >= 8 {
            n -= 8;
            out.push((bits >> n) as u8);
        }
    }
    (out.len() == 32).then(|| out.try_into().ok()).flatten()
}

/// Seals a message: base64 of a random 24-byte nonce and the ciphertext.
pub fn seal(key: &[u8; 32], plain: &[u8]) -> String {
    let cipher = XChaCha20Poly1305::new(key.into());
    let mut nonce = [0u8; 24];
    getrandom::getrandom(&mut nonce).expect("the system's random numbers");
    let mut out = nonce.to_vec();
    out.extend(cipher.encrypt(XNonce::from_slice(&nonce), plain).expect("sealing doesn't fail"));
    base64::engine::general_purpose::STANDARD.encode(out)
}

/// Opens a sealed message; None if it isn't ours (another key, or tampered with).
pub fn open(key: &[u8; 32], blob: &str) -> Option<Vec<u8>> {
    let raw = base64::engine::general_purpose::STANDARD.decode(blob.trim()).ok()?;
    if raw.len() < 24 + 16 {
        return None;
    }
    XChaCha20Poly1305::new(key.into()).decrypt(XNonce::from_slice(&raw[..24]), &raw[24..]).ok()
}

// MARK: Out

const TABLES: [(&str, &str); 3] = [("spaces", "space"), ("folders", "folder"), ("pages", "page")];

fn device_of(stamp: &str) -> &str { stamp.rsplit('-').next().unwrap_or("") }

fn meta(db: &Connection, key: &str) -> Option<String> {
    db.query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0)).optional().ok().flatten()
}

/// This device's changes since `since` (a stamp; "" for everything it ever stamped), and the
/// latest stamp among them (to pass next time once they're delivered). Only this device's own
/// stamps: what it took from others isn't sent back.
pub fn outbox(path: &str, since: &str) -> rusqlite::Result<(Vec<Value>, String)> {
    let db = Connection::open(path)?;
    let device = meta(&db, "device").unwrap_or_default();
    let mut out = Vec::new();
    let mut latest = since.to_string();
    for (table, kind) in TABLES {
        let mut q = db.prepare(&format!("SELECT uid, fields, clock FROM {table} WHERE uid IS NOT NULL"))?;
        let rows = q.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?, r.get::<_, Option<String>>(2)?)))?;
        for row in rows {
            let (uid, fields, clock) = row?;
            let fields = obj(fields.as_deref());
            let clock = obj(clock.as_deref());
            let mut f = Map::new();
            let mut c = Map::new();
            for (k, stamp) in &clock {
                let Some(st) = stamp.as_str() else { continue };
                if st > since && device_of(st) == device {
                    f.insert(k.clone(), fields.get(k).cloned().unwrap_or(Value::Null));
                    c.insert(k.clone(), stamp.clone());
                    if st > latest.as_str() {
                        latest = st.to_string();
                    }
                }
            }
            if !f.is_empty() {
                out.push(json!({ "kind": kind, "uid": uid, "fields": f, "clock": c }));
            }
        }
    }
    let mut q = db.prepare("SELECT uid, kind, at FROM tombstones")?;
    for row in q.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?)))? {
        let (uid, kind, at) = row?;
        if at.as_str() > since && device_of(&at) == device {
            if at > latest {
                latest = at.clone();
            }
            out.push(json!({ "kind": "tomb", "uid": uid, "of": kind, "at": at }));
        }
    }
    Ok((out, latest))
}

fn obj(s: Option<&str>) -> Map<String, Value> {
    match s.and_then(|s| serde_json::from_str::<Value>(s).ok()) {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    }
}

/// This device's id in the store (made on its first save).
pub fn device(path: &str) -> Option<String> { Connection::open(path).ok().and_then(|db| meta(&db, "device")) }

// MARK: In

/// What a row holds as last saved or merged.
struct Row {
    table: &'static str,
    fields: Map<String, Value>,
    clock: Map<String, Value>,
}

/// Pages that came from another device and are waiting for their tab: their order keys, to put
/// them in their place once the browser has them (`after_adopt`).
static WAITING: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

/// The spaces' uids in their order before `order` sorts them (to move waiting pages' indexes).
static UIDS: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// Merges records from another device. Returns whether anything changed.
pub fn apply(r: &mut Tsubasa, path: &str, records: &[Value]) -> rusqlite::Result<bool> {
    let mut db = Connection::open(path)?;
    let mut rows: HashMap<String, Row> = HashMap::new();
    for (table, _) in TABLES {
        let mut q = db.prepare(&format!("SELECT uid, fields, clock FROM {table} WHERE uid IS NOT NULL"))?;
        for row in q.query_map([], |x| Ok((x.get::<_, String>(0)?, x.get::<_, Option<String>>(1)?, x.get::<_, Option<String>>(2)?)))? {
            let (u, f, c) = row?;
            rows.insert(u, Row { table, fields: obj(f.as_deref()), clock: obj(c.as_deref()) });
        }
    }
    let mut tombs: HashMap<String, String> = HashMap::new();
    {
        let mut q = db.prepare("SELECT uid, at FROM tombstones")?;
        for row in q.query_map([], |x| Ok((x.get::<_, String>(0)?, x.get::<_, String>(1)?)))? {
            let (u, at) = row?;
            tombs.insert(u, at);
        }
    }
    let mut latest = meta(&db, "hlc").unwrap_or_default();
    let mut changed = false;
    // Field winners per uid, in the order spaces, folders, pages (so pages find their space).
    let mut won: Vec<(String, &'static str, Map<String, Value>)> = Vec::new();
    let mut gone: Vec<(String, String)> = Vec::new();
    let tx = db.transaction()?;
    let rank = |k: &str| match k {
        "space" => 0,
        "folder" => 1,
        _ => 2,
    };
    let mut sorted: Vec<&Value> = records.iter().collect();
    sorted.sort_by_key(|v| v["kind"].as_str().map_or(3, rank));
    for rec in sorted {
        let Some(u) = rec["uid"].as_str() else { continue };
        match rec["kind"].as_str() {
            Some("tomb") => {
                let Some(at) = rec["at"].as_str() else { continue };
                if at > latest.as_str() {
                    latest = at.to_string();
                }
                // Gone, unless it was changed here after it was deleted there.
                let newest = rows.get(u).and_then(|row| row.clock.values().filter_map(|v| v.as_str()).max().map(str::to_string));
                if newest.as_deref().is_some_and(|n| n > at) || tombs.get(u).is_some_and(|t| t.as_str() >= at) {
                    continue;
                }
                tx.execute("INSERT OR REPLACE INTO tombstones (uid, kind, at) VALUES (?1, ?2, ?3)", params![u, rec["of"].as_str().unwrap_or(""), at])?;
                tombs.insert(u.to_string(), at.to_string());
                if let Some(row) = rows.remove(u) {
                    tx.execute(&format!("DELETE FROM {} WHERE uid = ?1", row.table), [u])?;
                }
                gone.push((u.to_string(), rec["of"].as_str().unwrap_or("").to_string()));
                changed = true;
            }
            Some(kind @ ("space" | "folder" | "page")) => {
                let table = match kind {
                    "space" => "spaces",
                    "folder" => "folders",
                    _ => "pages",
                };
                let (Some(fields), Some(clock)) = (rec["fields"].as_object(), rec["clock"].as_object()) else { continue };
                // Deleted here after these changes were made: stays deleted.
                let newest = clock.values().filter_map(|v| v.as_str()).max().unwrap_or("");
                if tombs.get(u).is_some_and(|t| t.as_str() >= newest) {
                    continue;
                }
                let row = rows.entry(u.to_string()).or_insert_with(|| Row { table, fields: Map::new(), clock: Map::new() });
                let mut w = Map::new();
                for (k, stamp) in clock {
                    let Some(st) = stamp.as_str() else { continue };
                    if st > latest.as_str() {
                        latest = st.to_string();
                    }
                    let mine = row.clock.get(k).and_then(|v| v.as_str()).unwrap_or("");
                    if st > mine {
                        let v = fields.get(k).cloned().unwrap_or(Value::Null);
                        row.fields.insert(k.clone(), v.clone());
                        row.clock.insert(k.clone(), stamp.clone());
                        w.insert(k.clone(), v);
                    }
                }
                if w.is_empty() {
                    continue;
                }
                // The row as merged: the next save finds the same values and keeps these stamps.
                let okey = row.fields.get("okey").and_then(|v| v.as_str()).map(str::to_string);
                let f = Value::Object(row.fields.clone()).to_string();
                let c = Value::Object(row.clock.clone()).to_string();
                let updated = tx.execute(&format!("UPDATE {table} SET fields = ?2, clock = ?3 WHERE uid = ?1"), params![u, f, c])?;
                if updated == 0 {
                    tx.execute(&format!("INSERT INTO {table} (uid, fields, clock) VALUES (?1, ?2, ?3)"), params![u, f, c])?;
                }
                if table != "folders" {
                    tx.execute(&format!("UPDATE {table} SET okey = ?2 WHERE uid = ?1"), params![u, okey])?;
                }
                won.push((u.to_string(), kind_of(table), w));
                changed = true;
            }
            _ => {}
        }
    }
    tx.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('hlc', ?1)", [&latest])?;
    tx.commit()?;
    if !changed {
        return Ok(false);
    }
    let okeys: HashMap<String, String> =
        rows.iter().filter_map(|(u, row)| row.fields.get("okey").and_then(|v| v.as_str()).map(|k| (u.clone(), k.to_string()))).collect();
    for (u, kind, w) in &won {
        let full = &rows[u].fields;
        match *kind {
            "space" => space_in(r, u, w),
            "folder" => folder_in(r, u, full),
            _ => page_in(r, u, w, full),
        }
    }
    for (u, kind) in &gone {
        gone_in(r, u, kind);
    }
    order(r, &okeys);
    r.reconcile();
    r.dirty = true;
    r.changed = true;
    Ok(true)
}

fn kind_of(table: &str) -> &'static str {
    match table {
        "spaces" => "space",
        "folders" => "folder",
        _ => "page",
    }
}

fn space_index(r: &Tsubasa, uid: &str) -> Option<usize> { r.m.spaces.iter().position(|s| s.uid == uid) }

fn space_in(r: &mut Tsubasa, u: &str, w: &Map<String, Value>) {
    let si = match space_index(r, u) {
        Some(i) => i,
        None => {
            let i = r.m.new_space(w.get("name").and_then(|v| v.as_str()).unwrap_or("Space"));
            r.m.spaces[i].uid = u.to_string();
            i
        }
    };
    let s = &mut r.m.spaces[si];
    if let Some(v) = w.get("name").and_then(|v| v.as_str()) {
        s.name = v.to_string();
    }
    if let Some(v) = w.get("icon").and_then(|v| v.as_u64()) {
        s.icon = v as SpaceIcon;
    }
    if let Some(t) = w.get("theme").and_then(|v| v.as_str()).and_then(theme_from) {
        s.theme = t;
    }
    if let Some(v) = w.get("isolated").and_then(|v| v.as_bool()) {
        s.isolated = v;
    }
}

/// A space's theme from its saved line (`store::save`'s format).
fn theme_from(line: &str) -> Option<Theme> {
    use crate::store::{MODES, PALETTES, PATTERNS, at, source_of};
    let p: Vec<&str> = line.split('|').collect();
    if p.len() < 13 {
        return None;
    }
    let f = |i: usize| p[i].parse::<f32>().unwrap_or(0.0);
    let n = |i: usize| p[i].parse::<i64>().unwrap_or(0);
    let dots: Vec<Dot> = p[2]
        .split(',')
        .filter_map(|d| {
            let (h, s) = d.split_once(':')?;
            Some(Dot { h: h.parse().ok()?, s: s.parse().ok()? })
        })
        .collect();
    Some(Theme {
        source: source_of(p[0], p[1].to_string()),
        dots: if dots.is_empty() { vec![Dot { h: 226.0, s: 0.8 }] } else { dots },
        light: f(3),
        mode: at(&MODES, n(4)),
        grain: f(5),
        dither: Dither {
            on: p[6] == "true" || p[6] == "1",
            pattern: at(&PATTERNS, n(7)),
            palette: at(&PALETTES, n(8)),
            cell: f(9),
            contrast: f(10),
            exposure: f(11),
        },
        darkness: f(12),
    })
}

fn folder_in(r: &mut Tsubasa, u: &str, full: &Map<String, Value>) {
    let Some(si) = full.get("space").and_then(|v| v.as_str()).and_then(|s| space_index(r, s)) else { return };
    // In another space now: it moves there.
    let from = r.m.spaces.iter().position(|s| s.folders.iter().any(|f| f.uid == u));
    let mut folder = match from {
        Some(fi) => {
            let s = &mut r.m.spaces[fi];
            let k = s.folders.iter().position(|f| f.uid == u).unwrap();
            s.folders.remove(k)
        }
        None => Folder { id: r.m.id(), uid: u.to_string(), name: String::new(), hue: 0.0, collapsed: false },
    };
    if let Some(v) = full.get("name").and_then(|v| v.as_str()) {
        folder.name = v.to_string();
    }
    if let Some(v) = full.get("hue").and_then(|v| v.as_i64()) {
        folder.hue = v as f32 / 1000.0;
    }
    if let Some(v) = full.get("collapsed").and_then(|v| v.as_bool()) {
        folder.collapsed = v;
    }
    let id = folder.id;
    // Its pages may still be on their way (`normalise` drops an empty folder): kept where
    // `adopt_restored` looks for a restored page's folder.
    r.saved_folders.retain(|(_, f)| f.uid != u);
    r.saved_folders.push((si, folder.clone()));
    r.m.spaces[si].folders.push(folder);
    if let Some(fi) = from.filter(|f| *f != si) {
        // Its pages go with it.
        let moving: Vec<Page> = {
            let s = &mut r.m.spaces[fi];
            let (m, keep): (Vec<Page>, Vec<Page>) = s.pages.drain(..).partition(|p| p.folder == Some(id));
            s.pages = keep;
            m
        };
        r.m.spaces[si].pages.extend(moving);
    }
}

fn folder_id(r: &Tsubasa, si: usize, uid: Option<&str>) -> Option<FolderId> {
    let uid = uid?;
    r.m.spaces.get(si)?.folders.iter().find(|f| f.uid == uid).map(|f| f.id)
}

fn page_in(r: &mut Tsubasa, u: &str, w: &Map<String, Value>, full: &Map<String, Value>) {
    let to = full.get("space").and_then(|v| v.as_str()).and_then(|s| space_index(r, s));
    let s_ = |k: &str| full.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let found = r.m.spaces.iter().enumerate().find_map(|(si, s)| s.pages.iter().find(|p| p.uid == u).map(|p| (si, p.id)));
    if let Some((si, id)) = found {
        let to = to.unwrap_or(si);
        if to != si {
            let s = &mut r.m.spaces[si];
            let k = s.index_of(id).unwrap();
            let p = s.pages.remove(k);
            if s.focus == Some(id) {
                s.focus = s.pages.first().map(|p| p.id);
            }
            r.m.spaces[to].pages.push(p);
        }
        let folder = folder_id(r, to, full.get("folder").and_then(|v| v.as_str()));
        let front = r.m.current == to && r.m.spaces[to].focus == Some(id);
        let Some(p) = r.m.spaces[to].page_mut(id) else { return };
        if w.contains_key("folder") || w.contains_key("space") {
            p.folder = folder;
        }
        if let Some(v) = w.get("pinned").and_then(|v| v.as_bool()) {
            p.pinned = v;
        }
        if w.contains_key("pin_url") {
            p.pin_url = s_("pin_url");
        }
        if w.contains_key("name") {
            p.name = s_("name");
        }
        if let Some(v) = w.get("width").and_then(|v| v.as_u64()) {
            p.width = Width::from_code(v as u32);
        }
        if let Some(v) = w.get("last_used").and_then(|v| v.as_i64()) {
            p.last_used = p.last_used.max(v as f64 / 1000.0);
        }
        if w.contains_key("title") && !front {
            p.title = s_("title");
        }
        // Somewhere else on the other device: this tab goes there too, unless it's the page in
        // front here (that one wins on the next save).
        let url = s_("url");
        if w.contains_key("url") && !url.is_empty() && url != p.url && !front {
            p.url = url.clone();
            r.commands.push(Command::Open { text: url, into: Some(id) });
        }
        return;
    }
    // Still waiting for its tab from an earlier restore.
    if let Some(sp) = r.restoring.iter_mut().find(|sp| sp.uid == u) {
        if w.contains_key("title") {
            sp.title = s_("title");
        }
        if let Some(t) = to {
            sp.space = t;
        }
        return;
    }
    // New here: the browser opens it (asleep), and `adopt_restored` puts it in its place.
    let Some(to) = to else { return };
    let url = s_("url");
    if url.is_empty() {
        return;
    }
    let okey = full.get("okey").and_then(|v| v.as_str()).map(str::to_string);
    if let Some(k) = &okey {
        WAITING.lock().unwrap().get_or_insert_with(HashMap::new).insert(u.to_string(), k.clone());
    }
    let pinned = full.get("pinned").and_then(|v| v.as_bool()).unwrap_or(false);
    r.restoring.push(SavedPage {
        space: to,
        ord: usize::MAX / 2,
        url: url.clone(),
        title: s_("title"),
        width: Width::from_code(full.get("width").and_then(|v| v.as_u64()).unwrap_or(1) as u32),
        pinned,
        folder: folder_id(r, to, full.get("folder").and_then(|v| v.as_str())),
        last_used: full.get("last_used").and_then(|v| v.as_i64()).map_or(0.0, |v| v as f64 / 1000.0),
        focused: false,
        asleep: true,
        pin_url: s_("pin_url"),
        name: s_("name"),
        uid: u.to_string(),
        okey,
    });
    r.commands.push(Command::Restore(url));
}

fn gone_in(r: &mut Tsubasa, u: &str, kind: &str) {
    match kind {
        "page" => {
            if let Some((si, id)) =
                r.m.spaces.iter().enumerate().find_map(|(si, s)| s.pages.iter().find(|p| p.uid == u && !p.closing).map(|p| (si, p.id)))
            {
                // In front: it narrows away as a close does; elsewhere the browser just closes it.
                if si == r.m.current {
                    r.close_quietly(id);
                } else {
                    r.commands.push(Command::Close(id));
                }
            } else if let Some(i) = r.restoring.iter().position(|sp| sp.uid == u) {
                let sp = r.restoring.remove(i);
                r.commands.retain(|c| !matches!(c, Command::Restore(x) if *x == sp.url));
            }
        }
        "folder" => {
            for s in &mut r.m.spaces {
                if let Some(k) = s.folders.iter().position(|f| f.uid == u) {
                    let f = s.folders.remove(k);
                    for p in &mut s.pages {
                        if p.folder == Some(f.id) {
                            p.folder = None;
                        }
                    }
                }
            }
        }
        "space" => {
            if let Some(si) = space_index(r, u) {
                // Its pages went to another space there (they'll say so) or were closed: what's
                // left here goes to the next space rather than being lost.
                let into = if si == 0 { 1 } else { si - 1 };
                r.delete_space(si, Some(into));
            }
        }
        _ => {}
    }
}

/// Spaces and pages in their order keys' order (pages without one keep their place after the
/// page before them); pins first and folders together, as always.
fn order(r: &mut Tsubasa, okeys: &HashMap<String, String>) {
    *UIDS.lock().unwrap() = r.m.spaces.iter().map(|s| s.uid.clone()).collect();
    let cur = r.m.spaces.get(r.m.current).map(|s| s.uid.clone());
    let key_of = |u: &str, prev: &str| okeys.get(u).cloned().unwrap_or_else(|| format!("{prev}~"));
    let mut prev = String::new();
    let mut keyed: Vec<(String, Space)> = r
        .m
        .spaces
        .drain(..)
        .map(|s| {
            let k = key_of(&s.uid, &prev);
            prev = k.clone();
            (k, s)
        })
        .collect();
    // Ties (two devices' first spaces can share a key) by uid, the same on every device.
    keyed.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.uid.cmp(&b.1.uid)));
    r.m.spaces = keyed.into_iter().map(|(_, s)| s).collect();
    if let Some(c) = cur {
        r.m.current = space_index(r, &c).unwrap_or(0);
    }
    // Pages and folders still waiting for their tab know their space by index: by its new one.
    let new_of: HashMap<String, usize> = r.m.spaces.iter().enumerate().map(|(i, s)| (s.uid.clone(), i)).collect();
    let remap = |i: usize, was: &[String]| was.get(i).and_then(|u| new_of.get(u)).copied().unwrap_or(i);
    let was = std::mem::take(&mut *UIDS.lock().unwrap());
    for sp in &mut r.restoring {
        sp.space = remap(sp.space, &was);
    }
    for (si, _) in &mut r.saved_folders {
        *si = remap(*si, &was);
    }
    for s in &mut r.m.spaces {
        sort_pages(s, okeys);
    }
}

fn sort_pages(s: &mut Space, okeys: &HashMap<String, String>) {
    let mut prev = String::new();
    let mut keyed: Vec<(String, Page)> = s
        .pages
        .drain(..)
        .map(|p| {
            let k = okeys.get(&p.uid).cloned().unwrap_or_else(|| format!("{prev}~"));
            prev = k.clone();
            (k, p)
        })
        .collect();
    keyed.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.uid.cmp(&b.1.uid)));
    s.pages = keyed.into_iter().map(|(_, p)| p).collect();
    s.normalise();
}

/// A tab came back for a page from another device: into its place by order key.
pub fn after_adopt(r: &mut Tsubasa, id: PageId, path: Option<&str>) {
    let Some(si) = r.m.space_of(id) else { return };
    let Some(u) = r.m.spaces[si].page(id).map(|p| p.uid.clone()) else { return };
    let waiting = WAITING.lock().unwrap().as_mut().and_then(|w| w.remove(&u));
    if waiting.is_none() {
        return;
    }
    let mut okeys: HashMap<String, String> = HashMap::new();
    if let Some(db) = path.and_then(|p| Connection::open(p).ok()) {
        if let Ok(mut q) = db.prepare("SELECT uid, okey FROM pages WHERE uid IS NOT NULL AND okey IS NOT NULL") {
            if let Ok(rows) = q.query_map([], |x| Ok((x.get::<_, String>(0)?, x.get::<_, String>(1)?))) {
                okeys.extend(rows.flatten());
            }
        }
    }
    sort_pages(&mut r.m.spaces[si], &okeys);
    r.changed = true;
}

/// Uids of the pages, folders and spaces the store knows (for tests).
#[cfg(test)]
pub fn known(path: &str) -> std::collections::HashSet<String> {
    let db = Connection::open(path).unwrap();
    let mut out = std::collections::HashSet::new();
    for (t, _) in TABLES {
        let mut q = db.prepare(&format!("SELECT uid FROM {t} WHERE uid IS NOT NULL")).unwrap();
        out.extend(q.query_map([], |x| x.get::<_, String>(0)).unwrap().flatten());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::Tsubasa;

    fn tmp(name: &str) -> String {
        let d = std::env::temp_dir().join(format!("tsubasa-sync-{name}-{}.sqlite", crate::sync::uid()));
        d.to_string_lossy().into_owned()
    }

    /// A device: a model with `n` pages (tabs 1…n) and its store.
    fn device(name: &str, urls: &[&str]) -> (Tsubasa, String) {
        let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
        r.m.settings.launch = Launch::RestoreAsleep;
        for (i, u) in urls.iter().enumerate() {
            let id = i as u64 + 1;
            r.add_tab(crate::state::blank_page(id), true, id == 1);
            r.page_mut(id).unwrap().url = u.to_string();
        }
        let path = tmp(name);
        crate::store::save(&r, &path).unwrap();
        (r, path)
    }

    /// Plays the browser: each Restore becomes a tab with that address (ids from 100 on).
    fn browser(r: &mut Tsubasa, path: &str, next: &mut u64) {
        for c in std::mem::take(&mut r.commands) {
            if let Command::Restore(u) = c {
                let id = *next;
                *next += 1;
                r.add_tab(crate::state::blank_page(id), true, false);
                r.page_mut(id).unwrap().url = u.clone();
                r.adopt_restored(id, &u);
                after_adopt(r, id, Some(path));
            }
        }
    }

    fn urls(r: &Tsubasa, si: usize) -> Vec<String> { r.m.spaces[si].pages.iter().map(|p| p.url.clone()).collect() }

    #[test]
    fn messages_carry_changes_and_sends_between_devices() {
        let (_a, pa) = device("a4", &["https://one.example/"]);
        let (mut b, pb) = device("b4", &[]);
        let s = new_secret();
        let k = keys(&s).key;
        let bdev = super::device(&pb).unwrap();
        let send = json!({ "kind": "send", "to": bdev, "url": "https://sent.example/", "title": "Sent" });
        let (blob, latest) = message(&pa, &k, "", "Mac", &[send]).unwrap();
        assert!(!blob.contains("one.example"), "sealed");
        let got = receive(&mut b, &pb, &k, &blob);
        assert_eq!(got["ok"], true);
        assert_eq!(got["changed"], true);
        assert_eq!(got["from"]["name"], "Mac");
        assert_eq!(got["sends"][0]["url"], "https://sent.example/");
        assert!(b.commands.iter().any(|c| matches!(c, Command::Restore(u) if u.contains("one.example"))));
        // Nothing new since: no message.
        assert!(message(&pa, &k, &latest, "Mac", &[]).is_none());
        // Another key: not ours.
        assert_eq!(receive(&mut b, &pb, &keys(&new_secret()).key, &blob)["ok"], false);
    }

    #[test]
    fn codes_round_trip_and_keys_differ() {
        let s = new_secret();
        let c = code(&s);
        assert_eq!(c.len(), 52 + 12);
        assert_eq!(secret_from_code(&c), Some(s));
        assert_eq!(secret_from_code(&c.to_lowercase().replace('-', " ")), Some(s));
        assert_eq!(secret_from_code("TOO-SHORT"), None);
        let k = keys(&s);
        assert_eq!(k.room.len(), 32);
        assert_ne!(k.token, hex(&k.key));
        let blob = seal(&k.key, b"hello");
        assert_eq!(open(&k.key, &blob).as_deref(), Some(&b"hello"[..]));
        assert_eq!(open(&keys(&new_secret()).key, &blob), None, "another key can't open it");
    }

    #[test]
    fn a_second_device_gets_the_first_ones_pages_in_order() {
        let (_a, pa) = device("a", &["https://one.example/", "https://two.example/", "https://three.example/"]);
        let (mut b, pb) = device("b", &[]);
        let (recs, latest) = outbox(&pa, "").unwrap();
        assert!(!latest.is_empty());
        assert!(apply(&mut b, &pb, &recs).unwrap());
        let mut next = 100;
        browser(&mut b, &pb, &mut next);
        let si = b.m.spaces.iter().position(|s| s.pages.len() == 3).expect("a's space with its pages");
        assert_eq!(urls(&b, si), ["https://one.example/", "https://two.example/", "https://three.example/"]);
        // Applying again changes nothing.
        assert!(!apply(&mut b, &pb, &recs).unwrap());
        // B saves: what it took from A isn't sent back as its own.
        crate::store::save(&b, &pb).unwrap();
        let (back, _) = outbox(&pb, "").unwrap();
        assert!(back.iter().all(|r| r["kind"] != "page"), "{back:?}");
    }

    #[test]
    fn edits_merge_field_by_field_and_deletes_win_over_older_edits() {
        let (mut a, pa) = device("a2", &["https://one.example/", "https://two.example/"]);
        let (mut b, pb) = device("b2", &[]);
        let (recs, mut ca) = outbox(&pa, "").unwrap();
        apply(&mut b, &pb, &recs).unwrap();
        let mut next = 100;
        browser(&mut b, &pb, &mut next);
        crate::store::save(&b, &pb).unwrap();
        let (_, mut cb) = outbox(&pb, "").unwrap();

        // A renames page one; B pins page two. Both come through.
        a.m.spaces[0].pages[0].name = "First".into();
        crate::store::save(&a, &pa).unwrap();
        let si = b.m.spaces.iter().position(|s| s.pages.len() == 2).unwrap();
        let two = b.m.spaces[si].pages.iter().find(|p| p.url.contains("two")).unwrap().id;
        b.m.toggle_pin(two);
        crate::store::save(&b, &pb).unwrap();
        let (from_a, ca2) = outbox(&pa, &ca).unwrap();
        let (from_b, cb2) = outbox(&pb, &cb).unwrap();
        ca = ca2;
        cb = cb2;
        assert_eq!(from_a.len(), 1, "only the renamed page: {from_a:?}");
        apply(&mut b, &pb, &from_a).unwrap();
        apply(&mut a, &pa, &from_b).unwrap();
        assert!(a.m.spaces[0].pages.iter().any(|p| p.url.contains("two") && p.pinned));
        assert!(b.m.spaces[si].pages.iter().any(|p| p.url.contains("one") && p.name == "First"));

        // A closes page one: B closes it too.
        let one = a.m.spaces[0].pages.iter().find(|p| p.url.contains("one")).unwrap().id;
        a.remove_tab(one);
        crate::store::save(&a, &pa).unwrap();
        let (gone, _) = outbox(&pa, &ca).unwrap();
        assert!(gone.iter().any(|r| r["kind"] == "tomb"));
        apply(&mut b, &pb, &gone).unwrap();
        assert!(b.commands.iter().any(|c| matches!(c, Command::Close(_))) || b.m.spaces[si].pages.iter().any(|p| p.closing));
        let _ = cb;
    }

    #[test]
    fn two_devices_with_pages_of_their_own_keep_each_space_s_pages() {
        let (mut a, pa) = device("a5", &["https://a1.example/", "https://a2.example/"]);
        let (mut b, pb) = device("b5", &["https://b1.example/"]);
        let read = b.m.new_space("Reading");
        crate::store::save(&b, &pb).unwrap();
        let (ra, _) = outbox(&pa, "").unwrap();
        let (rb, _) = outbox(&pb, "").unwrap();
        let (mut na, mut nb) = (100, 200);
        apply(&mut b, &pb, &ra).unwrap();
        browser(&mut b, &pb, &mut nb);
        apply(&mut a, &pa, &rb).unwrap();
        browser(&mut a, &pa, &mut na);
        let _ = read;
        for r in [&a, &b] {
            assert_eq!(r.m.spaces.len(), 3);
            let a_space = r.m.spaces.iter().find(|s| s.pages.iter().any(|p| p.url.contains("a1"))).unwrap();
            assert!(a_space.pages.iter().all(|p| p.url.contains("a1") || p.url.contains("a2")), "a's pages together: {:?}", a_space.pages.iter().map(|p| &p.url).collect::<Vec<_>>());
            let b_space = r.m.spaces.iter().find(|s| s.pages.iter().any(|p| p.url.contains("b1"))).unwrap();
            assert_eq!(b_space.pages.len(), 1);
        }
        // Both list the spaces in the same order.
        let names = |r: &Tsubasa| r.m.spaces.iter().map(|s| s.uid.clone()).collect::<Vec<_>>();
        assert_eq!(names(&a), names(&b));
    }

    #[test]
    fn new_spaces_and_folders_come_across() {
        let (mut a, pa) = device("a3", &["https://one.example/", "https://two.example/"]);
        let work = a.m.new_space("Work");
        a.m.spaces[work].icon = 16;
        let one = a.m.spaces[0].pages[0].id;
        a.m.new_folder(one, "Trip");
        crate::store::save(&a, &pa).unwrap();
        let (mut b, pb) = device("b3", &[]);
        let (recs, _) = outbox(&pa, "").unwrap();
        apply(&mut b, &pb, &recs).unwrap();
        let mut next = 100;
        browser(&mut b, &pb, &mut next);
        assert!(b.m.spaces.iter().any(|s| s.name == "Work" && s.icon == 16));
        let s = b.m.spaces.iter().find(|s| s.folders.iter().any(|f| f.name == "Trip")).expect("the folder");
        let f = s.folders.iter().find(|f| f.name == "Trip").unwrap().id;
        assert!(s.pages.iter().any(|p| p.folder == Some(f) && p.url.contains("one")));
    }
}

// MARK: Messages (what the host carries)

/// A sealed message of this device's changes since `since` (with `extra` records, such as a send),
/// and the stamp to pass next time once it's delivered. None when there's nothing to send.
pub fn message(path: &str, key: &[u8; 32], since: &str, name: &str, extra: &[Value]) -> Option<(String, String)> {
    let (mut records, latest) = outbox(path, since).ok()?;
    records.extend(extra.iter().cloned());
    if records.is_empty() {
        return None;
    }
    let body = json!({ "v": 1, "device": device(path).unwrap_or_default(), "name": name, "records": records });
    Some((seal(key, body.to_string().as_bytes()), latest))
}

/// Opens and merges a message. The result for the host: whether it was ours to open, whether the
/// model changed, who sent it, and the sends addressed to this device (or to every device).
pub fn receive(r: &mut Tsubasa, path: &str, key: &[u8; 32], blob: &str) -> Value {
    let Some(plain) = open(key, blob) else { return json!({ "ok": false }) };
    let Ok(body) = serde_json::from_slice::<Value>(&plain) else { return json!({ "ok": false }) };
    let me = device(path).unwrap_or_default();
    let from = body["device"].as_str().unwrap_or("").to_string();
    if from == me {
        return json!({ "ok": true, "changed": false, "own": true });
    }
    let records: Vec<Value> = body["records"].as_array().cloned().unwrap_or_default();
    let (sends, rest): (Vec<Value>, Vec<Value>) = records.into_iter().partition(|r| r["kind"] == "send");
    let sends: Vec<Value> = sends.into_iter().filter(|s| s["to"] == "*" || s["to"] == me.as_str()).collect();
    let changed = apply(r, path, &rest).unwrap_or(false);
    json!({ "ok": true, "changed": changed, "from": { "device": from, "name": body["name"] }, "sends": sends })
}
