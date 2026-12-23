//! What the person read: each page they visited (its address, title, text and a picture), what the
//! strip looked like through the day, and which items of a feed they've seen. Rewind, What changed
//! and the end of a feed come from it.
//!
//! It's a file of its own, on this Mac only. Everything that says something about the person is
//! encrypted (AES-256-GCM, a fresh nonce each) with a key the app keeps in the keychain; addresses
//! are looked up by a keyed hash. In the clear are only times and sizes. Searching decrypts in
//! memory: there's no index on disk to read words from.

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use hkdf::Hkdf;
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Value, json};
use sha2::Sha256;
use std::collections::{HashMap, HashSet};

type Res<T> = Result<T, Box<dyn std::error::Error>>;

/// Pictures past this many bytes go, oldest first.
const PICTURES_MAX: i64 = 1 << 30;

pub struct Memory {
    db: Connection,
    aead: Aes256Gcm,
    lookup: [u8; 32],
}

const SCHEMA: &str = "
PRAGMA journal_mode = WAL;
PRAGMA secure_delete = ON;
CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS visits (id INTEGER PRIMARY KEY, url BLOB NOT NULL, first REAL NOT NULL, last REAL NOT NULL, body BLOB NOT NULL, pic BLOB);
CREATE INDEX IF NOT EXISTS visits_url ON visits (url, first);
CREATE INDEX IF NOT EXISTS visits_first ON visits (first);
CREATE TABLE IF NOT EXISTS moments (id INTEGER PRIMARY KEY, at REAL NOT NULL, body BLOB NOT NULL);
CREATE INDEX IF NOT EXISTS moments_at ON moments (at);
CREATE TABLE IF NOT EXISTS feeds (feed BLOB PRIMARY KEY, last REAL NOT NULL, body BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS seen (feed BLOB NOT NULL, item BLOB NOT NULL, at REAL NOT NULL, PRIMARY KEY (feed, item)) WITHOUT ROWID;
";

impl Memory {
    /// Opens the store. With another key than it was made with (the keychain item is gone), nothing
    /// in it can be read again: it starts empty.
    pub fn open(path: &str, key: &[u8; 32]) -> Res<Memory> {
        let hk = Hkdf::<Sha256>::new(None, key);
        let (mut seal, mut lookup) = ([0u8; 32], [0u8; 32]);
        hk.expand(b"tsubasa memory seal", &mut seal).map_err(|_| "hkdf")?;
        hk.expand(b"tsubasa memory lookup", &mut lookup).map_err(|_| "hkdf")?;
        let db = Connection::open(path)?;
        db.execute_batch(SCHEMA)?;
        // Marks have a place of their own: a search reads every page's words, and has no use for them.
        if db.prepare("SELECT marks FROM visits LIMIT 0").is_err() {
            db.execute_batch("ALTER TABLE visits ADD COLUMN marks BLOB")?;
        }
        let m = Memory { db, aead: Aes256Gcm::new_from_slice(&seal).map_err(|_| "key")?, lookup };
        let check: Option<Vec<u8>> = m.db.query_row("SELECT v FROM meta WHERE k = 'check'", [], |r| r.get(0)).optional()?;
        if check.is_none_or(|c| m.unseal(&c, "check").is_none()) {
            m.wipe()?;
            m.db.execute("INSERT OR REPLACE INTO meta VALUES ('check', ?1)", params![m.seal(b"tsubasa", "check")])?;
        }
        Ok(m)
    }

    fn seal(&self, plain: &[u8], what: &str) -> Vec<u8> {
        let mut nonce = [0u8; 12];
        getrandom::getrandom(&mut nonce).expect("the system's random numbers");
        let sealed = self.aead.encrypt(Nonce::from_slice(&nonce), Payload { msg: plain, aad: what.as_bytes() }).expect("AES-GCM");
        [&nonce[..], &sealed].concat()
    }

    fn unseal(&self, sealed: &[u8], what: &str) -> Option<Vec<u8>> { unseal(&self.aead, sealed, what) }

    fn unseal_json(&self, sealed: &[u8], what: &str) -> Option<Value> { serde_json::from_slice(&self.unseal(sealed, what)?).ok() }

    /// A keyed hash to look something up by, that says nothing without the key.
    fn key(&self, what: &str, text: &str) -> Vec<u8> {
        let mut out = [0u8; 16];
        // The text as HKDF's salt-side input keeps it a proper keyed hash (HMAC underneath).
        Hkdf::<Sha256>::new(Some(&self.lookup), text.as_bytes()).expand(what.as_bytes(), &mut out).expect("16 bytes");
        out.to_vec()
    }

    fn wipe(&self) -> Res<()> {
        self.db.execute_batch("DELETE FROM visits; DELETE FROM moments; DELETE FROM feeds; DELETE FROM seen; DELETE FROM meta WHERE k != 'check';")?;
        self.db.execute_batch("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }

    /// One request, by name, with JSON both ways (`memory` in tsubasa_core.h lists them).
    pub fn call(&mut self, op: &str, a: &Value, pic: Option<&[u8]>) -> Res<Value> {
        match op {
            "visit" => self.visit(a, pic),
            "before" => self.before(a),
            "feed" => self.feed(a),
            "seen" => self.seen(a),
            "moment" => self.moment(a),
            "timeline" => self.timeline(),
            "at" => self.at(a),
            "search" => self.search(a),
            "forget" => self.forget(a),
            "never" => self.never(a),
            "prune" => self.prune(a),
            "stats" => self.stats(),
            _ => Err(format!("no such request: {op}").into()),
        }
    }

    fn visit(&self, a: &Value, pic: Option<&[u8]>) -> Res<Value> {
        let url = text(a, "url");
        if url.is_empty() {
            return Err("no address".into());
        }
        let at = num(a, "at");
        let body = json!({"url": url, "title": text(a, "title"), "text": text(a, "text"), "space": text(a, "space")});
        let body = self.seal(body.to_string().as_bytes(), "visit");
        let marks = self.seal(a["marks"].to_string().as_bytes(), "marks");
        let pic = pic.filter(|p| !p.is_empty()).map(|p| self.seal(p, "pic"));
        let key = self.key("url", &url);
        let id = a["id"].as_i64().unwrap_or(0);
        if id > 0 && self.db.execute("UPDATE visits SET last = ?2, body = ?3, pic = COALESCE(?4, pic), marks = ?6 WHERE id = ?1 AND url = ?5", params![id, at, body, pic, key, marks])? > 0 {
            return Ok(json!({"id": id}));
        }
        self.db.execute("INSERT INTO visits (url, first, last, body, pic, marks) VALUES (?1, ?2, ?2, ?3, ?4, ?5)", params![key, at, body, pic, marks])?;
        Ok(json!({"id": self.db.last_insert_rowid()}))
    }

    /// How the page was the last time it was left, before `at`: when, and its text's marks.
    fn before(&self, a: &Value) -> Res<Value> {
        let row: Option<(f64, Vec<u8>, Option<Vec<u8>>)> = self
            .db
            .query_row("SELECT last, body, marks FROM visits WHERE url = ?1 AND last < ?2 ORDER BY last DESC LIMIT 1", params![self.key("url", &text(a, "url")), num(a, "at")], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            })
            .optional()?;
        // (The first build with Memory kept them in the body.)
        let marks = |body: &[u8], marks: Option<Vec<u8>>| match marks {
            Some(m) => self.unseal_json(&m, "marks"),
            None => Some(self.unseal_json(body, "visit")?["marks"].clone()),
        };
        Ok(row.and_then(|(last, body, m)| Some(json!({"last": last, "marks": marks(&body, m)?}))).unwrap_or(Value::Null))
    }

    /// Which of a feed's `items` were seen before, and when (0: not), and when it was last open.
    fn feed(&self, a: &Value) -> Res<Value> {
        let feed = self.key("feed", &text(a, "feed"));
        let last: Option<f64> = self.db.query_row("SELECT last FROM feeds WHERE feed = ?1", params![feed], |r| r.get(0)).optional()?;
        let mut q = self.db.prepare_cached("SELECT at FROM seen WHERE feed = ?1 AND item = ?2")?;
        let mut out = Vec::new();
        for item in a["items"].as_array().into_iter().flatten().filter_map(Value::as_str) {
            let at: Option<f64> = q.query_row(params![feed, self.key("item", item)], |r| r.get(0)).optional()?;
            out.push(json!(at.unwrap_or(0.0)));
        }
        Ok(json!({"last": last.unwrap_or(0.0), "seen": out}))
    }

    /// Items of a feed that were on the screen.
    fn seen(&mut self, a: &Value) -> Res<Value> {
        let (name, at) = (text(a, "feed"), num(a, "at"));
        let feed = self.key("feed", &name);
        let items: Vec<Vec<u8>> = a["items"].as_array().into_iter().flatten().filter_map(Value::as_str).map(|i| self.key("item", i)).collect();
        let body = self.seal(json!({"url": name}).to_string().as_bytes(), "feed");
        let tx = self.db.transaction()?;
        tx.execute("INSERT INTO feeds VALUES (?1, ?2, ?3) ON CONFLICT (feed) DO UPDATE SET last = excluded.last", params![feed, at, body])?;
        for item in items {
            // The first time counts: seen again now is still seen then.
            tx.execute("INSERT OR IGNORE INTO seen VALUES (?1, ?2, ?3)", params![feed, item, at])?;
        }
        tx.commit()?;
        Ok(Value::Null)
    }

    /// The strip as it is now: `space`, and its `pages` in order (`url`, `title`, `w` its share of
    /// the strip, `focus`; `hidden`: one that isn't remembered).
    fn moment(&self, a: &Value) -> Res<Value> {
        let body = json!({"space": a["space"], "pages": a["pages"]});
        self.db.execute("INSERT INTO moments (at, body) VALUES (?1, ?2)", params![num(a, "at"), self.seal(body.to_string().as_bytes(), "moment")])?;
        Ok(json!({"id": self.db.last_insert_rowid()}))
    }

    /// When the strip changed, oldest first.
    fn timeline(&self) -> Res<Value> {
        let mut q = self.db.prepare("SELECT at FROM moments ORDER BY at")?;
        let all: Vec<f64> = q.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
        Ok(json!(all))
    }

    /// The strip at a time: the last change up to it, each page with the visit that shows it as it
    /// was then (0: none).
    fn at(&self, a: &Value) -> Res<Value> {
        let t = num(a, "at");
        let row: Option<(f64, Vec<u8>)> =
            self.db.query_row("SELECT at, body FROM moments WHERE at <= ?1 ORDER BY at DESC LIMIT 1", params![t + 0.001], |r| Ok((r.get(0)?, r.get(1)?))).optional()?;
        let Some((at, mut body)) = row.and_then(|(at, b)| Some((at, self.unseal_json(&b, "moment")?))) else { return Ok(Value::Null) };
        for p in body["pages"].as_array_mut().into_iter().flatten() {
            let key = self.key("url", &text(p, "url"));
            // The visit it was in the middle of, else the nearest before, else the one just after.
            let id: Option<i64> = self
                .db
                .query_row(
                    "SELECT id FROM visits WHERE url = ?1 AND pic IS NOT NULL ORDER BY CASE WHEN first <= ?2 + 30 THEN 0 ELSE 1 END, ABS(first - ?2) LIMIT 1",
                    params![key, at],
                    |r| r.get(0),
                )
                .optional()?;
            p["visit"] = json!(id.unwrap_or(0));
        }
        body["at"] = json!(at);
        Ok(body)
    }

    pub fn picture(&self, id: i64) -> Option<Vec<u8>> {
        let sealed: Vec<u8> = self.db.query_row("SELECT pic FROM visits WHERE id = ?1", params![id], |r| r.get::<_, Option<Vec<u8>>>(0)).optional().ok()???;
        self.unseal(&sealed, "pic")
    }

    /// Pages by what they said: every word of `q` somewhere in one (or, if none has them all, most
    /// of them), best first, each address once.
    fn search(&self, a: &Value) -> Res<Value> {
        let words = words_of(&text(a, "q"));
        if words.is_empty() {
            return Ok(json!([]));
        }
        let now = num(a, "at");
        let mut q = self.db.prepare("SELECT id, first, body FROM visits ORDER BY first DESC")?;
        let mut rows = q.query([])?;
        let mut best: HashMap<String, (f64, Value)> = HashMap::new();
        // A few thousand at a time, shared out between the processor's cores.
        let cores = std::thread::available_parallelism().map_or(4, |n| n.get().clamp(2, 8));
        loop {
            let mut some: Vec<(i64, f64, Vec<u8>)> = Vec::new();
            while some.len() < 2000 {
                let Some(r) = rows.next()? else { break };
                some.push((r.get(0)?, r.get(1)?, r.get(2)?));
            }
            if some.is_empty() {
                break;
            }
            let (words, aead) = (&words, &self.aead);
            let found: Vec<Hit> = std::thread::scope(|s| {
                let parts: Vec<_> = some.chunks(some.len().div_ceil(cores)).map(|part| s.spawn(move || part.iter().filter_map(|v| score(aead, v, words, now)).collect::<Vec<_>>())).collect();
                parts.into_iter().flat_map(|p| p.join().unwrap_or_default()).collect()
            });
            for (url, score, hit) in found {
                if best.get(&url).is_none_or(|(s, _)| *s < score) {
                    best.insert(url, (score, hit));
                }
            }
        }
        let mut hits: Vec<(f64, Value)> = best.into_values().collect();
        hits.sort_by(|x, y| y.0.total_cmp(&x.0));
        let all = hits.first().is_some_and(|h| h.0 > 500.0);
        let limit = a["limit"].as_u64().unwrap_or(24) as usize;
        // What each said, for the ones that are shown.
        let mut said = self.db.prepare("SELECT body FROM visits WHERE id = ?1")?;
        let mut out = Vec::new();
        for (_, mut hit) in hits.into_iter().filter(|h| !all || h.0 > 500.0).take(limit) {
            let body: Vec<u8> = said.query_row(params![hit["id"].as_i64()], |r| r.get(0))?;
            let body = self.unseal_json(&body, "visit").map(|v| text(&v, "text")).unwrap_or_default();
            hit["snippet"] = json!(snippet(&body, &fold(&body), &words));
            out.push(hit);
        }
        Ok(json!(out))
    }

    /// Forgets one `visit`, a `site` (and its subdomains), what's from `since` on, or, with neither, everything.
    fn forget(&mut self, a: &Value) -> Res<Value> {
        if let Some(id) = a["visit"].as_i64() {
            let n = self.db.execute("DELETE FROM visits WHERE id = ?1", params![id])?;
            return Ok(json!({"visits": n}));
        }
        let site = text(a, "site");
        if !site.is_empty() {
            let mut gone = Vec::new();
            {
                let mut q = self.db.prepare("SELECT id, body FROM visits")?;
                let mut rows = q.query([])?;
                while let Some(r) = rows.next()? {
                    if self.unseal_json(&r.get::<_, Vec<u8>>(1)?, "visit").is_none_or(|v| on_site(&text(&v, "url"), &site)) {
                        gone.push(r.get::<_, i64>(0)?);
                    }
                }
            }
            let mut moments = Vec::new();
            {
                let mut q = self.db.prepare("SELECT id, body FROM moments")?;
                let mut rows = q.query([])?;
                while let Some(r) = rows.next()? {
                    let Some(mut m) = self.unseal_json(&r.get::<_, Vec<u8>>(1)?, "moment") else { continue };
                    let mut changed = false;
                    for p in m["pages"].as_array_mut().into_iter().flatten() {
                        if on_site(&text(p, "url"), &site) {
                            *p = json!({"hidden": true, "w": p["w"], "focus": p["focus"]});
                            changed = true;
                        }
                    }
                    if changed {
                        moments.push((r.get::<_, i64>(0)?, self.seal(m.to_string().as_bytes(), "moment")));
                    }
                }
            }
            let mut feeds = Vec::new();
            {
                let mut q = self.db.prepare("SELECT feed, body FROM feeds")?;
                let mut rows = q.query([])?;
                while let Some(r) = rows.next()? {
                    if self.unseal_json(&r.get::<_, Vec<u8>>(1)?, "feed").is_none_or(|v| on_site(&text(&v, "url"), &site)) {
                        feeds.push(r.get::<_, Vec<u8>>(0)?);
                    }
                }
            }
            let tx = self.db.transaction()?;
            for id in &gone {
                tx.execute("DELETE FROM visits WHERE id = ?1", params![id])?;
            }
            for (id, body) in moments {
                tx.execute("UPDATE moments SET body = ?2 WHERE id = ?1", params![id, body])?;
            }
            for f in feeds {
                tx.execute("DELETE FROM feeds WHERE feed = ?1", params![f])?;
                tx.execute("DELETE FROM seen WHERE feed = ?1", params![f])?;
            }
            tx.commit()?;
            self.db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?;
            return Ok(json!({"visits": gone.len()}));
        }
        if let Some(since) = a["since"].as_f64() {
            // A visit still going then began before: it's from after too.
            let n = self.db.execute("DELETE FROM visits WHERE last >= ?1", params![since])?;
            self.db.execute("DELETE FROM moments WHERE at >= ?1", params![since])?;
            self.db.execute("DELETE FROM seen WHERE at >= ?1", params![since])?;
            self.db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?;
            return Ok(json!({"visits": n}));
        }
        // Everything read; the sites never to remember stay so.
        let never = self.never(&Value::Null)?;
        self.wipe()?;
        self.set_never(&never)?;
        Ok(Value::Null)
    }

    /// The sites never to remember; `add` or `remove` one.
    fn never(&mut self, a: &Value) -> Res<Value> {
        let sealed: Option<Vec<u8>> = self.db.query_row("SELECT v FROM meta WHERE k = 'never'", [], |r| r.get(0)).optional()?;
        let mut list: Vec<String> = sealed
            .and_then(|s| self.unseal_json(&s, "never"))
            .and_then(|v| Some(v.as_array()?.iter().filter_map(|x| x.as_str().map(String::from)).collect()))
            .unwrap_or_default();
        let (add, remove) = (text(a, "add").to_lowercase(), text(a, "remove"));
        if !add.is_empty() && !list.contains(&add) {
            list.push(add);
            list.sort();
        }
        list.retain(|s| *s != remove);
        let list = json!(list);
        if a.is_object() {
            self.set_never(&list)?;
        }
        Ok(list)
    }

    fn set_never(&self, list: &Value) -> Res<()> {
        self.db.execute("INSERT OR REPLACE INTO meta VALUES ('never', ?1)", params![self.seal(list.to_string().as_bytes(), "never")])?;
        Ok(())
    }

    /// Lets go of what's from before `before`, and of the oldest pictures past a gigabyte.
    fn prune(&self, a: &Value) -> Res<Value> {
        let before = num(a, "before");
        let n = self.db.execute("DELETE FROM visits WHERE last < ?1", params![before])?;
        self.db.execute("DELETE FROM moments WHERE at < ?1", params![before])?;
        self.db.execute("DELETE FROM seen WHERE at < ?1", params![before])?;
        self.db.execute("DELETE FROM feeds WHERE last < ?1", params![before])?;
        let max = a["pictures"].as_i64().unwrap_or(PICTURES_MAX);
        self.db.execute(
            "UPDATE visits SET pic = NULL WHERE id IN (SELECT id FROM (SELECT id, SUM(LENGTH(pic)) OVER (ORDER BY first DESC, id DESC) AS so_far FROM visits WHERE pic IS NOT NULL) WHERE so_far > ?1)",
            params![max],
        )?;
        Ok(json!({"visits": n}))
    }

    fn stats(&self) -> Res<Value> {
        let (n, first): (i64, Option<f64>) = self.db.query_row("SELECT COUNT(*), MIN(first) FROM visits", [], |r| Ok((r.get(0)?, r.get(1)?)))?;
        let bytes: i64 = self.db.query_row("SELECT (SELECT page_count FROM pragma_page_count) * (SELECT page_size FROM pragma_page_size)", [], |r| r.get(0))?;
        Ok(json!({"visits": n, "first": first.unwrap_or(0.0), "bytes": bytes}))
    }
}

/// An address, how well its page answers, and what to say of it.
type Hit = (String, f64, Value);

/// How well a visit answers a search; None: it doesn't.
fn score(aead: &Aes256Gcm, (id, first, body): &(i64, f64, Vec<u8>), words: &[String], now: f64) -> Option<Hit> {
    let v: Value = serde_json::from_slice(&unseal(aead, body, "visit")?).ok()?;
    let (url, title) = (text(&v, "url"), text(&v, "title"));
    let (t, b, u) = (fold(&title), fold(v["text"].as_str().unwrap_or("")), fold(&url));
    let (mut found, mut score) = (0, 0.0);
    for w in words {
        let n = b.matches(w.as_str()).take(12).count() as f64;
        let s = f64::from(u8::from(t.contains(w.as_str()))) * 8.0 + f64::from(u8::from(u.contains(w.as_str()))) * 3.0 + (1.0 + n).ln() * 2.0;
        if s > 0.0 {
            found += 1;
            score += s;
        }
    }
    if found == 0 || found * 2 < words.len() {
        return None;
    }
    // Pages with every word come before any without; a newer one a little before an older.
    score += if found == words.len() { 1000.0 } else { found as f64 * 20.0 };
    score -= ((now - first).max(0.0) / 86_400.0 + 1.0).ln();
    let hit = json!({"id": id, "at": first, "url": url, "title": title});
    Some((url, score, hit))
}

fn unseal(aead: &Aes256Gcm, sealed: &[u8], what: &str) -> Option<Vec<u8>> {
    if sealed.len() < 12 {
        return None;
    }
    let (nonce, rest) = sealed.split_at(12);
    aead.decrypt(Nonce::from_slice(nonce), Payload { msg: rest, aad: what.as_bytes() }).ok()
}

fn text(v: &Value, k: &str) -> String { v[k].as_str().unwrap_or("").to_string() }
fn num(v: &Value, k: &str) -> f64 { v[k].as_f64().unwrap_or(0.0) }

/// An address's host, without `www.`.
fn host(url: &str) -> String {
    let rest = url.split_once("://").map_or(url, |x| x.1);
    let h = rest.split(['/', '?', '#']).next().unwrap_or("");
    let h = h.rsplit('@').next().unwrap_or(h).split(':').next().unwrap_or("").to_lowercase();
    h.strip_prefix("www.").map_or(h.clone(), String::from)
}

/// Whether an address is on a site or one of its subdomains.
pub fn on_site(url: &str, site: &str) -> bool {
    let (h, s) = (host(url), site.trim().to_lowercase());
    let s = s.strip_prefix("www.").unwrap_or(&s);
    !s.is_empty() && (h == s || h.ends_with(&format!(".{s}")))
}

/// Lower case, a character for a character (so places in it are places in the original).
fn fold(s: &str) -> String { s.chars().map(|c| c.to_lowercase().next().unwrap_or(c)).collect() }

/// The words to look for: the little ones that are on every page say nothing.
fn words_of(q: &str) -> Vec<String> {
    const LITTLE: &[&str] = &[
        "a", "an", "the", "of", "to", "in", "on", "at", "for", "and", "or", "is", "was", "it", "that", "this", "with", "about", "from", "by", "my", "i", "where", "what", "page", "article", "site",
    ];
    let all: Vec<String> = fold(q).split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(String::from).collect();
    let telling: Vec<String> = all.iter().filter(|w| !LITTLE.contains(&w.as_str())).cloned().collect();
    let mut seen = HashSet::new();
    (if telling.is_empty() { all } else { telling }).into_iter().filter(|w| seen.insert(w.clone())).collect()
}

/// About 160 characters of the text, around where the most of the words are together.
fn snippet(body: &str, folded: &str, words: &[String]) -> String {
    let original: Vec<char> = body.chars().collect();
    // Places of the words, as characters.
    let mut places: Vec<(usize, usize)> = Vec::new();
    for (i, w) in words.iter().enumerate() {
        for (byte, _) in folded.match_indices(w.as_str()).take(40) {
            places.push((folded[..byte].chars().count(), i));
        }
    }
    places.sort_unstable();
    let from = (0..places.len())
        .max_by_key(|&s| {
            let near: HashSet<usize> = places[s..].iter().take_while(|p| p.0 < places[s].0 + 150).map(|p| p.1).collect();
            (near.len(), std::cmp::Reverse(s))
        })
        .map_or(0, |s| places[s].0);
    let mut start = from.saturating_sub(36);
    while start > 0 && start < from && !original[start - 1].is_whitespace() {
        start += 1;
    }
    let end = (start + 170).min(original.len());
    let cut: String = original[start..end].iter().collect::<String>().split_whitespace().collect::<Vec<_>>().join(" ");
    format!("{}{}{}", if start > 0 { "… " } else { "" }, cut, if end < original.len() { " …" } else { "" })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn open(name: &str, key: u8) -> (Memory, String) {
        let p = std::env::temp_dir().join(format!("tsubasa-memory-{}-{name}.sqlite", std::process::id())).to_string_lossy().into_owned();
        (Memory::open(&p, &[key; 32]).unwrap(), p)
    }
    fn fresh(name: &str) -> (Memory, String) {
        for end in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(std::env::temp_dir().join(format!("tsubasa-memory-{}-{name}.sqlite{end}", std::process::id())));
        }
        open(name, 7)
    }
    fn visit(m: &mut Memory, url: &str, title: &str, body: &str, at: f64) -> i64 {
        m.call("visit", &json!({"url": url, "title": title, "text": body, "marks": [1, 2], "at": at}), Some(b"picture bytes")).unwrap()["id"].as_i64().unwrap()
    }

    #[test]
    fn nothing_readable_is_on_the_disk() {
        let (mut m, path) = fresh("disk");
        visit(&mut m, "https://secretsite.example/diagnosis", "Zebra title", "a paragraph about walrus things", 100.0);
        m.call("moment", &json!({"at": 100.0, "space": "Quokka", "pages": [{"url": "https://secretsite.example/diagnosis"}]}), None).unwrap();
        m.call("seen", &json!({"feed": "https://secretsite.example/", "items": ["wombat-item"], "at": 100.0}), None).unwrap();
        m.call("never", &json!({"add": "platypus.example"}), None).unwrap();
        for end in ["", "-wal"] {
            let bytes = std::fs::read(format!("{path}{end}")).unwrap_or_default();
            for word in ["secretsite", "Zebra", "walrus", "Quokka", "wombat", "platypus", "picture bytes"] {
                assert!(!bytes.windows(word.len()).any(|w| w == word.as_bytes()), "{word} in {path}{end}");
            }
        }
    }

    #[test]
    fn another_key_starts_empty() {
        let (mut m, _) = fresh("key");
        visit(&mut m, "https://a.example/", "A", "text", 1.0);
        drop(m);
        let (mut same, _) = open("key", 7);
        assert_eq!(same.call("stats", &Value::Null, None).unwrap()["visits"], 1);
        drop(same);
        let (mut other, _) = open("key", 8);
        assert_eq!(other.call("stats", &Value::Null, None).unwrap()["visits"], 0);
    }

    #[test]
    fn a_visit_goes_on_and_the_one_before_is_compared_with() {
        let (mut m, _) = fresh("visit");
        let first = visit(&mut m, "https://a.example/x", "X", "one", 100.0);
        let again = m.call("visit", &json!({"id": first, "url": "https://a.example/x", "text": "one two", "marks": [3], "at": 160.0}), None).unwrap();
        assert_eq!(again["id"], first);
        assert_eq!(m.picture(first).unwrap(), b"picture bytes", "a visit without a new picture keeps its own");
        assert_eq!(m.call("before", &json!({"url": "https://a.example/x", "at": 150.0}), None).unwrap(), Value::Null);
        let b = m.call("before", &json!({"url": "https://a.example/x", "at": 900.0}), None).unwrap();
        assert_eq!((b["last"].as_f64(), &b["marks"]), (Some(160.0), &json!([3])));
        // Another page's visit isn't overwritten by its id.
        let other = m.call("visit", &json!({"id": first, "url": "https://b.example/", "text": "b", "at": 200.0}), None).unwrap();
        assert_ne!(other["id"], first);
    }

    #[test]
    fn a_store_from_the_first_build_goes_on() {
        let (m, path) = fresh("old");
        // As it was: no marks column, and the marks in the body.
        let body = m.seal(json!({"url": "https://a.example/", "title": "A", "text": "old words", "marks": [5, 6]}).to_string().as_bytes(), "visit");
        m.db.execute_batch("ALTER TABLE visits DROP COLUMN marks").unwrap();
        m.db.execute("INSERT INTO visits (url, first, last, body) VALUES (?1, 1, 2, ?2)", params![m.key("url", "https://a.example/"), body]).unwrap();
        drop(m);
        let mut m = Memory::open(&path, &[7; 32]).unwrap();
        assert_eq!(m.call("before", &json!({"url": "https://a.example/", "at": 9.0}), None).unwrap()["marks"], json!([5, 6]));
        assert_eq!(m.call("search", &json!({"q": "old words"}), None).unwrap().as_array().unwrap().len(), 1);
        visit(&mut m, "https://a.example/", "A", "new words", 20.0);
        assert_eq!(m.call("before", &json!({"url": "https://a.example/", "at": 99.0}), None).unwrap()["marks"], json!([1, 2]));
    }

    #[test]
    fn a_feed_knows_what_was_seen() {
        let (mut m, _) = fresh("feed");
        let f = "https://news.example/";
        m.call("seen", &json!({"feed": f, "items": ["a", "b"], "at": 10.0}), None).unwrap();
        m.call("seen", &json!({"feed": f, "items": ["b", "c"], "at": 20.0}), None).unwrap();
        let r = m.call("feed", &json!({"feed": f, "items": ["c", "b", "z"]}), None).unwrap();
        assert_eq!(r, json!({"last": 20.0, "seen": [20.0, 10.0, 0.0]}));
        assert_eq!(m.call("feed", &json!({"feed": "https://other.example/", "items": ["a"]}), None).unwrap()["seen"], json!([0.0]));
    }

    #[test]
    fn rewinds_to_the_strip_as_it_was() {
        let (mut m, _) = fresh("moment");
        let old = visit(&mut m, "https://a.example/", "A then", "", 95.0);
        let new = visit(&mut m, "https://a.example/", "A later", "", 500.0);
        for (at, title) in [(100.0, "A then"), (510.0, "A later")] {
            m.call("moment", &json!({"at": at, "space": "Home", "pages": [{"url": "https://a.example/", "title": title}, {"hidden": true}]}), None).unwrap();
        }
        assert_eq!(m.call("timeline", &Value::Null, None).unwrap(), json!([100.0, 510.0]));
        assert_eq!(m.call("at", &json!({"at": 50.0}), None).unwrap(), Value::Null);
        let then = m.call("at", &json!({"at": 300.0}), None).unwrap();
        assert_eq!((then["at"].as_f64(), then["pages"][0]["visit"].as_i64(), then["pages"][1]["visit"].as_i64()), (Some(100.0), Some(old), Some(0)));
        assert_eq!(m.call("at", &json!({"at": 510.0}), None).unwrap()["pages"][0]["visit"], new);
    }

    #[test]
    fn finds_a_page_by_what_it_said() {
        let (mut m, _) = fresh("search");
        let filler = "Nothing much here. ".repeat(40);
        visit(&mut m, "https://a.example/sleep", "Why we wake at night", &format!("{filler}Drinking coffee after noon cuts deep Sleep by an hour. {filler}"), 1000.0);
        visit(&mut m, "https://b.example/", "Coffee machines compared", "Pumps and grinders.", 2000.0);
        visit(&mut m, "https://a.example/sleep", "Why we wake at night", &format!("{filler}Drinking coffee after noon cuts deep Sleep. {filler}"), 3000.0);
        let hits = m.call("search", &json!({"q": "that article about sleep and coffee", "at": 4000.0}), None).unwrap();
        let hits = hits.as_array().unwrap();
        assert_eq!(hits.len(), 1, "the page with both words, once: {hits:?}");
        assert_eq!(hits[0]["at"], 3000.0);
        let s = hits[0]["snippet"].as_str().unwrap();
        assert!(s.contains("coffee after noon") && s.starts_with('…') && s.ends_with('…'), "{s}");
        // Most of the words will do when no page has them all.
        assert_eq!(m.call("search", &json!({"q": "coffee grinders zanzibar"}), None).unwrap()[0]["url"], "https://b.example/");
        // Letters beyond ASCII don't put the snippet off.
        visit(&mut m, "https://c.example/", "İstanbul", "Çok güzel İSTANBUL ve 東京 gezisi, deniz ve vapur", 1.0);
        assert!(m.call("search", &json!({"q": "vapur"}), None).unwrap()[0]["snippet"].as_str().unwrap().contains("vapur"));
        assert_eq!(m.call("search", &json!({"q": "  "}), None).unwrap(), json!([]));
    }

    #[test]
    fn forgets_a_site_everywhere() {
        let (mut m, _) = fresh("forget");
        visit(&mut m, "https://www.bad.example/x", "", "", 10.0);
        visit(&mut m, "https://mail.bad.example/", "", "", 11.0);
        visit(&mut m, "https://notbad.example/", "", "", 12.0);
        m.call("moment", &json!({"at": 13.0, "space": "S", "pages": [{"url": "https://mail.bad.example/", "title": "t", "w": 0.5}, {"url": "https://notbad.example/"}]}), None).unwrap();
        m.call("seen", &json!({"feed": "https://bad.example/", "items": ["a"], "at": 10.0}), None).unwrap();
        assert_eq!(m.call("forget", &json!({"site": "bad.example"}), None).unwrap()["visits"], 2);
        let at = m.call("at", &json!({"at": 20.0}), None).unwrap();
        assert_eq!((&at["pages"][0]["hidden"], &at["pages"][0]["url"], &at["pages"][1]["url"]), (&json!(true), &Value::Null, &json!("https://notbad.example/")));
        assert_eq!(m.call("feed", &json!({"feed": "https://bad.example/", "items": ["a"]}), None).unwrap(), json!({"last": 0.0, "seen": [0.0]}));
        // The last while, and everything; the never list outlives both.
        m.call("never", &json!({"add": "bank.example"}), None).unwrap();
        let one = visit(&mut m, "https://notbad.example/", "", "", 11.0);
        assert_eq!(m.call("forget", &json!({"visit": one}), None).unwrap()["visits"], 1);
        assert_eq!(m.call("forget", &json!({"since": 12.0}), None).unwrap()["visits"], 1);
        m.call("forget", &json!({}), None).unwrap();
        assert_eq!(m.call("timeline", &Value::Null, None).unwrap(), json!([]));
        assert_eq!(m.call("never", &Value::Null, None).unwrap(), json!(["bank.example"]));
        assert_eq!(m.call("never", &json!({"remove": "bank.example"}), None).unwrap(), json!([]));
    }

    /// How long a search takes over three months' reading (100 pages a day): run with --release
    /// --ignored --nocapture.
    #[test]
    #[ignore]
    fn searches_three_months() {
        let (mut m, path) = fresh("months");
        let body = "the harbour was quiet that morning and rain came in from the west ".repeat(100);
        let marks: Vec<u64> = (0..200).map(|i| 9_007_199_254_740_991 - i).collect();
        m.db.execute_batch("PRAGMA synchronous = OFF; BEGIN").unwrap();
        for i in 0..9000 {
            let text = if i % 1000 == 7 { format!("{body} coffee {body}") } else { body.clone() };
            m.call("visit", &json!({"url": format!("https://a.example/{i}"), "title": "A page", "text": text, "marks": marks, "at": f64::from(i)}), None).unwrap();
        }
        m.db.execute_batch("COMMIT").unwrap();
        let t = std::time::Instant::now();
        let n = m.call("search", &json!({"q": "coffee harbour", "at": 9000.0}), None).unwrap().as_array().unwrap().len();
        eprintln!("{n} found in {:?}", t.elapsed());
        assert_eq!(n, 9);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn lets_go_of_the_old() {
        let (mut m, _) = fresh("prune");
        let ids: Vec<i64> = (0..4).map(|i| visit(&mut m, &format!("https://a.example/{i}"), "", "", 100.0 * f64::from(i))).collect();
        m.call("prune", &json!({"before": 50.0, "pictures": 90}), None).unwrap();
        assert_eq!(m.call("stats", &Value::Null, None).unwrap()["visits"], 3);
        // 41 bytes each, sealed: the two newest fit.
        assert_eq!(ids.iter().map(|i| m.picture(*i).is_some()).collect::<Vec<_>>(), [false, false, true, true]);
    }
}
