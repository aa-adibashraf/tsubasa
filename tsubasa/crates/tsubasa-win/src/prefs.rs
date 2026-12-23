//! What belongs to this PC rather than to the saved spaces (the Mac's app defaults): a small JSON
//! file beside the store. Written as it changes.

use serde_json::{Map, Value};

#[derive(Default)]
pub struct Prefs {
    path: String,
    all: Map<String, Value>,
}

impl Prefs {
    /// The file beside `store` (…/Tsubasa.sqlite → …/Tsubasa.windows.json).
    pub fn open(store: &str) -> Prefs {
        let path = std::path::Path::new(store).with_extension("windows.json");
        let all = std::fs::read(&path).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()).and_then(|v| if let Value::Object(m) = v { Some(m) } else { None });
        Prefs { path: path.to_string_lossy().into_owned(), all: all.unwrap_or_default() }
    }
    /// The folder it's kept in (boosts, watches and pictures go beside it).
    pub fn folder(&self) -> Option<std::path::PathBuf> { (!self.path.is_empty()).then(|| std::path::Path::new(&self.path).parent().map(|p| p.to_path_buf())).flatten() }
    /// The same choices, kept nowhere (a private window's).
    pub fn unkept(&self) -> Prefs { Prefs { path: String::new(), all: self.all.clone() } }
    pub fn get(&self, key: &str) -> Option<&Value> { self.all.get(key) }
    pub fn on(&self, key: &str, otherwise: bool) -> bool { self.all.get(key).and_then(Value::as_bool).unwrap_or(otherwise) }
    pub fn int(&self, key: &str, otherwise: i64) -> i64 { self.all.get(key).and_then(Value::as_i64).unwrap_or(otherwise) }
    pub fn text(&self, key: &str) -> Option<&str> { self.all.get(key).and_then(Value::as_str) }
    pub fn set(&mut self, key: &str, v: impl Into<Value>) {
        let v = v.into();
        if self.all.get(key) == Some(&v) {
            return;
        }
        if v.is_null() { self.all.remove(key) } else { self.all.insert(key.to_string(), v) };
        if !self.path.is_empty() {
            write_whole(std::path::Path::new(&self.path), &serde_json::to_vec_pretty(&self.all).unwrap_or_default());
        }
    }
}

/// Writes a file whole or not at all (a crash midway leaves the old one).
pub fn write_whole(path: &std::path::Path, bytes: &[u8]) -> bool {
    let tmp = path.with_extension("tmp");
    if let Some(d) = path.parent() {
        let _ = std::fs::create_dir_all(d);
    }
    std::fs::write(&tmp, bytes).is_ok() && std::fs::rename(&tmp, path).is_ok()
}
