//! What makes the store sync-able (iPhone plan M1): ids that never change, an order that a move
//! changes in one place only, and a clock to tell which of two edits is newer.
//!
//! - `uid()`: a UUID v7 (time-ordered, random) for every space, folder and page, kept for life.
//! - `key_between` / `keys_for`: fractional order keys ("a0", "a0V", …) that sort as text. Moving a
//!   page gives it one new key between its neighbours; every other key stays as it was.
//! - `Hlc`: a hybrid logical clock. Its stamps sort as text, are wall time when they can be and a
//!   counter when two edits land in the same millisecond, and carry the device so stamps from two
//!   devices never tie. The store stamps every field it sees change (last writer wins per field).

use std::collections::hash_map::RandomState;
use std::hash::{BuildHasher, Hasher};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

fn now_ms() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64) }

/// 64 random-enough bits (std only: a fresh RandomState's keys, the time and a counter). For ids,
/// not secrets.
fn random_u64() -> u64 {
    static N: AtomicU64 = AtomicU64::new(0);
    let mut h = RandomState::new().build_hasher();
    h.write_u128(SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_nanos()));
    h.write_u64(N.fetch_add(1, Ordering::Relaxed));
    h.finish()
}

/// A UUID v7: 48 bits of Unix milliseconds, then random bits (version 7, variant 10).
pub fn uid() -> String {
    let ms = now_ms() & 0xFFFF_FFFF_FFFF;
    let a = random_u64();
    let b = random_u64();
    let hi: u64 = (ms << 16) | 0x7000 | (a & 0x0FFF);
    let lo: u64 = 0x8000_0000_0000_0000 | (b & 0x3FFF_FFFF_FFFF_FFFF);
    format!(
        "{:08x}-{:04x}-{:04x}-{:04x}-{:012x}",
        hi >> 32,
        (hi >> 16) & 0xFFFF,
        hi & 0xFFFF,
        lo >> 48,
        lo & 0xFFFF_FFFF_FFFF
    )
}

// MARK: Order keys

/// Digits in ASCII order, so keys compare as plain strings.
const DIGITS: &[u8] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const BASE: usize = 62;

fn val(c: u8) -> usize { DIGITS.iter().position(|d| *d == c).unwrap_or(0) }
fn ch(v: usize) -> char { DIGITS[v] as char }

/// A key between `a` (or the start) and `b` (or the end), as a base-62 fraction. `a < b` when both
/// are given. Keys never end in '0', so there's always room between two of them.
pub fn key_between(a: Option<&str>, b: Option<&str>) -> String {
    let a = a.unwrap_or("");
    debug_assert!(b.is_none_or(|b| a < b), "key_between({a:?}, {b:?})");
    // Appending (the strip's usual case) steps the first digit up rather than halving the gap,
    // so keys grow one character per ~30 appends instead of per ~6.
    if b.is_none() && !a.is_empty() {
        return after(a);
    }
    midpoint(a, b)
}

fn after(a: &str) -> String {
    let d = val(a.as_bytes()[0]);
    if d < BASE - 1 {
        ch(d + 1).to_string()
    } else {
        let rest = &a[1..];
        format!("{}{}", ch(d), if rest.is_empty() { midpoint("", None) } else { after(rest) })
    }
}

fn midpoint(a: &str, b: Option<&str>) -> String {
    if let Some(b) = b {
        // A shared prefix (with `a` padded by zeros) stays.
        let (ab, bb) = (a.as_bytes(), b.as_bytes());
        let mut n = 0;
        while n < bb.len() && ab.get(n).copied().unwrap_or(b'0') == bb[n] {
            n += 1;
        }
        if n > 0 {
            return format!("{}{}", &b[..n], midpoint(&a[n.min(a.len())..], Some(&b[n..])));
        }
    }
    let da = a.bytes().next().map_or(0, val);
    let db = b.and_then(|b| b.bytes().next()).map_or(BASE, val);
    if db - da > 1 {
        return ch((da + db) / 2).to_string();
    }
    // Neighbouring first digits: `b`'s first digit alone sorts between when `b` goes on.
    if let Some(b) = b.filter(|b| b.len() > 1) {
        return b[..1].to_string();
    }
    format!("{}{}", ch(da), midpoint(a.get(1..).unwrap_or(""), None))
}

/// Keys for a list in its new order, keeping as many of the old keys as can stay (the longest run
/// that is still in order); the rest get new keys between their kept neighbours. `prev[i]` is item
/// i's old key, if it had one.
pub fn keys_for(prev: &[Option<String>]) -> Vec<String> {
    let n = prev.len();
    // Longest strictly increasing subsequence of the keys present (patience sorting, O(n log n)).
    let mut tails: Vec<usize> = Vec::new();
    let mut back: Vec<Option<usize>> = vec![None; n];
    for i in 0..n {
        let Some(k) = prev[i].as_deref() else { continue };
        let pos = tails.partition_point(|&t| prev[t].as_deref().unwrap() < k);
        back[i] = pos.checked_sub(1).map(|p| tails[p]);
        if pos == tails.len() { tails.push(i) } else { tails[pos] = i }
    }
    let mut keep = vec![false; n];
    let mut at = tails.last().copied();
    while let Some(i) = at {
        keep[i] = true;
        at = back[i];
    }
    let mut out: Vec<Option<String>> = (0..n).map(|i| if keep[i] { prev[i].clone() } else { None }).collect();
    let mut i = 0;
    while i < n {
        if out[i].is_some() {
            i += 1;
            continue;
        }
        let start = i;
        while i < n && out[i].is_none() {
            i += 1;
        }
        let right = out.get(i).cloned().flatten();
        let mut left = start.checked_sub(1).and_then(|j| out[j].clone());
        for slot in out.iter_mut().take(i).skip(start) {
            let k = key_between(left.as_deref(), right.as_deref());
            *slot = Some(k.clone());
            left = Some(k);
        }
    }
    out.into_iter().map(|k| k.unwrap()).collect()
}

// MARK: The clock

/// A hybrid logical clock for one device. Stamps look like `0001764672000000-0000-<device>`.
#[derive(Clone, Debug)]
pub struct Hlc {
    pub device: String,
    pub last_ms: u64,
    pub counter: u32,
}

impl Hlc {
    pub fn new(device: String) -> Hlc { Hlc { device, last_ms: 0, counter: 0 } }

    /// Back from a stamp it gave before (so a restart never goes back in time).
    pub fn resume(device: String, last: Option<&str>) -> Hlc {
        let mut h = Hlc::new(device);
        if let Some((ms, c)) = last.and_then(parse) {
            h.last_ms = ms;
            h.counter = c;
        }
        h
    }

    /// A new stamp, later than every stamp this clock gave before.
    pub fn tick(&mut self) -> String { self.tick_at(now_ms()) }

    pub fn tick_at(&mut self, wall_ms: u64) -> String {
        if wall_ms > self.last_ms {
            self.last_ms = wall_ms;
            self.counter = 0;
        } else {
            self.counter += 1;
        }
        format!("{:016}-{:04x}-{}", self.last_ms, self.counter, self.device)
    }

    /// Seen a stamp from another device: later stamps from here sort after it.
    pub fn observe(&mut self, stamp: &str) {
        if let Some((ms, c)) = parse(stamp) {
            if (ms, c) > (self.last_ms, self.counter) {
                self.last_ms = ms;
                self.counter = c;
            }
        }
    }
}

fn parse(stamp: &str) -> Option<(u64, u32)> {
    let mut it = stamp.splitn(3, '-');
    let ms = it.next()?.parse().ok()?;
    let c = u32::from_str_radix(it.next()?, 16).ok()?;
    Some((ms, c))
}

/// A device id for the clock: short, random, kept in the store.
pub fn device_id() -> String { format!("{:012x}", random_u64() & 0xFFFF_FFFF_FFFF) }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uids_are_v7_and_distinct() {
        let a = uid();
        let b = uid();
        assert_ne!(a, b);
        assert_eq!(a.len(), 36);
        assert_eq!(&a[14..15], "7");
        assert!(matches!(&a[19..20], "8" | "9" | "a" | "b"));
    }

    #[test]
    fn keys_sort_and_always_leave_room() {
        let a = key_between(None, None);
        let b = key_between(Some(&a), None);
        let z = key_between(None, Some(&a));
        assert!(z < a && a < b);
        // Insert again and again at random places: always in order, never ending in '0'.
        let mut keys = vec![a];
        for i in 0..2000u64 {
            let at = (random_u64() % (keys.len() as u64 + 1)) as usize;
            let left = at.checked_sub(1).map(|j| keys[j].as_str());
            let right = keys.get(at).map(String::as_str);
            let k = key_between(left, right);
            assert!(left.is_none_or(|l| l < k.as_str()) && right.is_none_or(|r| k.as_str() < r), "{left:?} {k} {right:?} at {i}");
            assert!(!k.ends_with('0'));
            keys.insert(at, k);
        }
        // Always appending stays short.
        let mut last = key_between(None, None);
        for _ in 0..500 {
            last = key_between(Some(&last), None);
        }
        assert!(last.len() <= 18, "{last}");
    }

    #[test]
    fn moving_one_item_changes_only_its_key() {
        let first = keys_for(&[None, None, None, None, None]);
        assert!(first.windows(2).all(|w| w[0] < w[1]));
        // Move item 0 to the end.
        let mut prev: Vec<Option<String>> = first[1..].iter().cloned().map(Some).collect();
        prev.push(Some(first[0].clone()));
        let next = keys_for(&prev);
        assert!(next.windows(2).all(|w| w[0] < w[1]));
        assert_eq!(&next[..4], &first[1..]);
        assert_ne!(next[4], first[0]);
        // A new item in the middle: one new key.
        let mut prev: Vec<Option<String>> = first.iter().cloned().map(Some).collect();
        prev.insert(2, None);
        let next = keys_for(&prev);
        assert!(next.windows(2).all(|w| w[0] < w[1]));
        assert_eq!(next.iter().filter(|k| !first.contains(k)).count(), 1);
    }

    #[test]
    fn the_clock_only_goes_forward() {
        let mut h = Hlc::new("dev1".into());
        let a = h.tick_at(1000);
        let b = h.tick_at(1000);
        let c = h.tick_at(900); // the wall clock went back
        let d = h.tick_at(2000);
        assert!(a < b && b < c && c < d, "{a} {b} {c} {d}");
        let mut other = Hlc::new("dev2".into());
        other.observe(&d);
        assert!(other.tick_at(1500) > d);
        let resumed = Hlc::resume("dev1".into(), Some(&d)).tick_at(10);
        assert!(resumed > d);
    }
}
