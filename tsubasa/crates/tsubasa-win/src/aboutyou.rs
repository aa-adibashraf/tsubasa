//! About you (tsubasa_aboutyou.mm): what the person tells their agents once so they needn't again
//! (a phone number, a delivery address), kept encrypted for their Windows account (DPAPI), never
//! synced. Never passwords, card numbers or one-time codes: those are refused.

use serde_json::{Value, json};
use windows::Win32::Foundation::{HLOCAL, LocalFree};
use windows::Win32::Security::Cryptography::*;

use crate::prefs::write_whole;

#[derive(Clone, Default)]
pub struct Entry {
    pub label: String,
    pub value: String,
    pub by: String,
    time: f64,
}

#[derive(Default)]
pub struct AboutYou {
    path: Option<std::path::PathBuf>,
    pub all: Vec<Entry>,
    /// It's there and couldn't be read: never written over.
    unread: bool,
}

/// Encrypts or decrypts for this Windows account.
fn protect(data: &[u8], on: bool) -> Option<Vec<u8>> {
    unsafe {
        let from = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut to = CRYPT_INTEGER_BLOB::default();
        if on { CryptProtectData(&from, None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut to) } else { CryptUnprotectData(&from, None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut to) }.ok()?;
        let out = std::slice::from_raw_parts(to.pbData, to.cbData as usize).to_vec();
        let _ = LocalFree(Some(HLOCAL(to.pbData as *mut _)));
        Some(out)
    }
}

/// A card number: 13-19 digits (spaces and dashes aside) passing Luhn's check.
fn looks_like_card(s: &str) -> bool {
    if s.chars().any(|c| !c.is_ascii_digit() && c != ' ' && c != '-') {
        return false;
    }
    let digits: Vec<u32> = s.chars().filter_map(|c| c.to_digit(10)).collect();
    let sum: u32 = digits.iter().rev().enumerate().map(|(i, d)| if i % 2 == 1 { if d * 2 > 9 { d * 2 - 9 } else { d * 2 } } else { *d }).sum();
    (13..=19).contains(&digits.len()) && sum % 10 == 0
}

pub fn problem(label: &str, value: &str) -> Option<&'static str> {
    let l = label.to_lowercase();
    for word in ["password", "passcode", "cvv", "cvc", "security code", "one-time", "otp", "2fa", "secret", "api key", "token"] {
        if l == word || l.contains(&format!("{word} ")) || l.ends_with(word) {
            return Some("passwords, codes and keys aren't kept here (ask the person at the page)");
        }
    }
    if value.lines().any(|p| looks_like_card(p.trim())) {
        return Some("card numbers aren't kept here");
    }
    if label.is_empty() {
        return Some("it needs a name (phone, delivery address\u{2026})");
    }
    (label.chars().count() > 80 || value.chars().count() > 2000).then_some("that's too long to keep")
}

impl AboutYou {
    pub fn open(folder: Option<std::path::PathBuf>) -> AboutYou {
        let path = folder.map(|f| f.join("AboutYou.dat"));
        let bytes = path.as_ref().and_then(|p| std::fs::read(p).ok());
        let list = bytes.as_ref().and_then(|b| protect(b, false)).and_then(|b| serde_json::from_slice::<Vec<Value>>(&b).ok());
        let unread = bytes.is_some() && list.is_none();
        let s = |v: &Value, k: &str| v[k].as_str().unwrap_or("").to_string();
        let all = list.unwrap_or_default().iter().map(|v| Entry { label: s(v, "label"), value: s(v, "value"), by: s(v, "by"), time: v["time"].as_f64().unwrap_or(0.0) }).collect();
        AboutYou { path, all, unread }
    }
    fn save(&self) -> Result<(), String> {
        if self.unread {
            return Err("what's saved couldn't be read on this account, so it's left alone".into());
        }
        let v: Vec<Value> = self.all.iter().map(|e| json!({"label": e.label, "value": e.value, "by": e.by, "time": e.time})).collect();
        let path = self.path.as_ref().ok_or("nowhere to keep it")?;
        let b = protect(&serde_json::to_vec(&v).unwrap_or_default(), true).ok_or("Windows refused to encrypt it")?;
        if write_whole(path, &b) { Ok(()) } else { Err("couldn't write it".into()) }
    }
    fn at(&self, label: &str) -> Option<usize> { self.all.iter().position(|e| e.label.to_lowercase() == label.trim().to_lowercase()) }
    pub fn set(&mut self, label: &str, value: &str, by: &str) -> Result<(), String> {
        let (label, value) = (label.trim(), value.trim());
        if let Some(p) = problem(label, value) {
            return Err(p.into());
        }
        let e = Entry { label: label.into(), value: value.into(), by: by.into(), time: crate::boosts::now() };
        match self.at(label) {
            Some(i) => self.all[i] = e,
            None => self.all.push(e),
        }
        self.save()
    }
    pub fn remove(&mut self, label: &str) -> bool {
        let Some(i) = self.at(label) else { return false };
        self.all.remove(i);
        self.save().is_ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn secrets_are_refused() {
        assert!(problem("Bank password", "x").is_some() && problem("card", "4242 4242 4242 4242").is_some());
        assert!(problem("phone", "+44 7700 900123").is_none() && problem("", "x").is_some());
    }

    #[test]
    fn kept_encrypted_and_read_back() {
        let dir = std::env::temp_dir().join(format!("tsubasa-aboutyou-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut y = AboutYou::open(Some(dir.clone()));
        y.set("Phone", "12345", "you").unwrap();
        let raw = std::fs::read(dir.join("AboutYou.dat")).unwrap();
        assert!(!raw.windows(5).any(|w| w == b"12345"));
        assert_eq!(AboutYou::open(Some(dir.clone())).all[0].value, "12345");
        // A file it can't read is never written over.
        std::fs::write(dir.join("AboutYou.dat"), b"not ours").unwrap();
        assert!(AboutYou::open(Some(dir.clone())).set("a", "b", "you").is_err());
        assert_eq!(std::fs::read(dir.join("AboutYou.dat")).unwrap(), b"not ours");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
