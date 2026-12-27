//! What Tsubasa's downloads need thinking about, apart from the network (host/tsubasa_flights.mm):
//! the links in what was pasted (and patterns of them), a file's name from what its server says,
//! what kind of file it is and which folder it goes to, how a file is split between connections,
//! checksums as sites write them, and the list itself, kept in a file of its own.

use rusqlite::{Connection, params};
use serde_json::{Value, json};
use std::collections::HashSet;

type Res<T> = Result<T, Box<dyn std::error::Error>>;

/// As many links as one paste (or pattern) gives at most.
pub const LINKS_MAX: usize = 2000;
/// A part this small isn't split further: another connection costs more than it saves.
pub const PART_MIN: u64 = 1 << 20;

// --- Links ---

/// The web links in `text`, patterns expanded, each once, in order.
pub fn links(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    let starts = |s: &str| {
        let l = s.get(..8.min(s.len())).unwrap_or("").to_ascii_lowercase();
        l.starts_with("http://") || l.starts_with("https://")
    };
    let mut at = 0;
    while at < text.len() && out.len() < LINKS_MAX {
        let Some(rest) = text.get(at..) else { break };
        if !starts(rest) {
            at += rest.chars().next().map_or(1, char::len_utf8);
            continue;
        }
        let end = rest
            .find(|c: char| c.is_whitespace() || matches!(c, '"' | '<' | '>' | '`' | '\\' | '|'))
            .unwrap_or(rest.len());
        // One link straight after another ("…a.ziphttps://…") is two; one inside a query isn't.
        let mut link = &rest[..end];
        if let Some(next) = link.char_indices().skip(8).find(|(i, _)| {
            starts(&link[*i..])
                && !matches!(link.as_bytes()[i - 1], b'=' | b'/' | b':' | b'?' | b'&')
        }) {
            link = &link[..next.0];
        }
        at += link.len();
        let link = trim_link(link);
        for one in expand(link) {
            if out.len() == LINKS_MAX {
                break;
            }
            if host_of(&one).is_empty() {
                continue;
            }
            if seen.insert(one.clone()) {
                out.push(one);
            }
        }
    }
    out
}

/// What a sentence puts after a link isn't the link's: a full stop, a closing bracket it didn't open.
fn trim_link(mut s: &str) -> &str {
    while let Some(c) = s.chars().last() {
        let unopened = |open: char, close: char| {
            c == close && s.matches(close).count() > s.matches(open).count()
        };
        if matches!(
            c,
            '.' | ',' | ';' | ':' | '!' | '?' | '\'' | '’' | '”' | '…'
        ) || unopened('(', ')')
            || unopened('[', ']')
            || unopened('{', '}')
        {
            s = &s[..s.len() - c.len_utf8()];
        } else {
            break;
        }
    }
    s
}

/// `photo[001-120].jpg` and `{small,large}.png`, each spelled out (several in one link too). What
/// isn't a pattern stays as it is.
pub fn expand(link: &str) -> Vec<String> {
    let mut done = Vec::new();
    let mut todo = vec![(String::new(), link.to_string())];
    while let Some((head, rest)) = todo.pop() {
        if done.len() >= LINKS_MAX {
            break;
        }
        // Not in the host: there [ ] is an IPv6 address.
        let from = if head.is_empty() {
            rest.find("://")
                .and_then(|i| rest[i + 3..].find('/').map(|j| i + 3 + j))
                .unwrap_or(rest.len())
        } else {
            0
        };
        match next_pattern(&rest, from) {
            None => done.push(head + &rest),
            Some((a, b, words)) => {
                for w in words.into_iter().rev() {
                    todo.push((format!("{head}{}{w}", &rest[..a]), rest[b..].to_string()));
                }
            }
        }
    }
    done
}

/// The first pattern in `s` from `from`: where it begins and ends, and what it stands for.
fn next_pattern(s: &str, from: usize) -> Option<(usize, usize, Vec<String>)> {
    let mut at = from;
    while let Some(i) = s.get(at..)?.find(['[', '{']).map(|i| i + at) {
        let (open, close) = if s.as_bytes()[i] == b'[' {
            ('[', ']')
        } else {
            ('{', '}')
        };
        let end = s[i..].find(close).map(|j| i + j)?;
        let inner = &s[i + open.len_utf8()..end];
        let words = if open == '[' {
            range(inner)
        } else {
            list(inner)
        };
        if let Some(words) = words {
            return Some((i, end + 1, words));
        }
        at = i + 1;
    }
    None
}

/// `001-120`, `1-99:2` (every other), `a-f`.
fn range(s: &str) -> Option<Vec<String>> {
    let (s, step) = match s.split_once(':') {
        Some((a, b)) => (a, b.parse::<usize>().ok().filter(|n| *n > 0)?),
        None => (s, 1),
    };
    let (a, b) = s.split_once('-')?;
    if let (Ok(x), Ok(y)) = (a.parse::<u64>(), b.parse::<u64>()) {
        if a.len() > 18 || b.len() > 18 {
            return None;
        }
        // Zeros in front keep the width: 001, 002.
        let width = if a.starts_with('0') && a.len() > 1 {
            a.len()
        } else {
            0
        };
        let one = |n: u64| format!("{n:0width$}");
        return Some(if x <= y {
            (x..=y).step_by(step).take(LINKS_MAX).map(one).collect()
        } else {
            (y..=x)
                .rev()
                .step_by(step)
                .take(LINKS_MAX)
                .map(one)
                .collect()
        });
    }
    let (x, y) = (single(a)?, single(b)?);
    (x.is_ascii_alphabetic()
        && y.is_ascii_alphabetic()
        && x <= y
        && x.is_ascii_lowercase() == y.is_ascii_lowercase())
    .then(|| (x..=y).step_by(step).map(String::from).collect())
}

fn single(s: &str) -> Option<char> {
    let mut c = s.chars();
    let one = c.next()?;
    c.next().is_none().then_some(one)
}

fn list(s: &str) -> Option<Vec<String>> {
    (s.contains(',') && s.len() < 4000)
        .then(|| s.split(',').map(|w| w.trim().to_string()).collect())
}

/// A link's host, without www. and a port, in lower case.
pub fn host_of(url: &str) -> String {
    let Some((_, rest)) = url.split_once("://") else {
        return String::new();
    };
    let rest = rest.split(['/', '?', '#']).next().unwrap_or("");
    let rest = rest.rsplit('@').next().unwrap_or("");
    let host = if rest.starts_with('[') {
        rest.split(']').next().unwrap_or("").trim_start_matches('[')
    } else {
        rest.split(':').next().unwrap_or("")
    };
    let host = host.to_ascii_lowercase();
    host.strip_prefix("www.")
        .map(str::to_string)
        .unwrap_or(host)
}

// --- Names ---

fn unescape(s: &str) -> Vec<u8> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let hex = |c: u8| (c as char).to_digit(16);
        if b[i] == b'%'
            && let (Some(h), Some(l)) = (
                b.get(i + 1).copied().and_then(hex),
                b.get(i + 2).copied().and_then(hex),
            )
        {
            out.push((h * 16 + l) as u8);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    out
}

/// Bytes a server sent as a name: UTF-8 where it is, else Latin-1.
fn words(bytes: Vec<u8>) -> String {
    String::from_utf8(bytes).unwrap_or_else(|e| e.into_bytes().iter().map(|b| *b as char).collect())
}

/// The file name in a Content-Disposition header (RFC 6266; `filename*` wins).
pub fn disposition_name(header: &str) -> Option<String> {
    let mut plain = None;
    for (key, value) in params_of(header) {
        match key.as_str() {
            "filename*" => {
                // charset'language'percent-encoded
                let mut parts = value.splitn(3, '\'');
                let (charset, _, text) = (parts.next()?, parts.next(), parts.next());
                if let Some(text) = text {
                    let raw = unescape(text);
                    let name = if charset.eq_ignore_ascii_case("utf-8") {
                        words(raw)
                    } else {
                        raw.iter().map(|b| *b as char).collect()
                    };
                    if !name.trim().is_empty() {
                        return Some(name);
                    }
                }
            }
            "filename" if plain.is_none() && !value.trim().is_empty() => {
                // Not by the book, but common: percent-encoded in the plain one.
                plain = Some(if value.contains('%') {
                    words(unescape(&value))
                } else {
                    value
                });
            }
            _ => {}
        }
    }
    plain
}

/// A header's `key=value` parts, quotes taken off.
fn params_of(header: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let c: Vec<char> = header.chars().collect();
    let mut i = 0;
    while i < c.len() {
        let from = i;
        while i < c.len() && c[i] != '=' && c[i] != ';' {
            i += 1;
        }
        let key: String = c[from..i]
            .iter()
            .collect::<String>()
            .trim()
            .to_ascii_lowercase();
        if i >= c.len() || c[i] == ';' {
            i += 1;
            continue;
        }
        i += 1;
        while i < c.len() && c[i] == ' ' {
            i += 1;
        }
        let mut value = String::new();
        if i < c.len() && c[i] == '"' {
            i += 1;
            while i < c.len() && c[i] != '"' {
                if c[i] == '\\' && i + 1 < c.len() {
                    i += 1;
                }
                value.push(c[i]);
                i += 1;
            }
            while i < c.len() && c[i] != ';' {
                i += 1;
            }
        } else {
            while i < c.len() && c[i] != ';' {
                value.push(c[i]);
                i += 1;
            }
            value = value.trim().to_string();
        }
        out.push((key, value));
        i += 1;
    }
    out
}

/// What a file from `url` is called: its server's word, else the address's last part (or a part of
/// its query that looks like a file), with an extension its type goes by if it has none.
pub fn name(url: &str, disposition: &str, mime: &str) -> String {
    let mut n = disposition_name(disposition)
        .map(|n| clean(&n))
        .unwrap_or_default();
    if n.is_empty() {
        let after = url.split_once("://").map_or(url, |(_, r)| r);
        let after = after.split('#').next().unwrap_or("");
        let (path, query) = after.split_once('?').unwrap_or((after, ""));
        let last = path
            .split_once('/')
            .map_or("", |(_, p)| p)
            .trim_end_matches('/')
            .rsplit('/')
            .next()
            .unwrap_or("");
        n = clean(&words(unescape(last)));
        // download.php?file=report.pdf
        if ext_of(&n)
            .is_none_or(|e| matches!(e.as_str(), "php" | "asp" | "aspx" | "cgi" | "jsp" | "do"))
        {
            let named = query
                .split('&')
                .filter_map(|p| p.split_once('='))
                .map(|(_, v)| clean(&words(unescape(v)).replace('+', " ")));
            if let Some(q) = named
                .rev()
                .find(|v| ext_of(v).is_some_and(|e| kind_of_ext(&e).is_some()))
            {
                n = q;
            }
        }
        if n.is_empty() {
            n = host_of(url);
            if n.is_empty() {
                n = "Download".into();
            }
        }
    }
    let known = ext_of(&n).is_some_and(|e| kind_of_ext(&e).is_some());
    match ext_of_mime(mime) {
        Some(ext) if !known && ext_of(&n).as_deref() != Some(ext) => {
            // "archive.tar.gz" and "v1.2" keep what they have; a page's script name doesn't.
            if ext_of(&n).is_some_and(|e| {
                matches!(e.as_str(), "php" | "asp" | "aspx" | "cgi" | "jsp" | "do")
            }) {
                n.truncate(n.rfind('.').unwrap_or(n.len()));
            }
            format!("{n}.{ext}")
        }
        _ => n,
    }
}

/// A name that's only a name: no folders, nothing hidden or invisible, no longer than a disk takes.
pub fn clean(name: &str) -> String {
    let last = name.rsplit(['/', '\\']).next().unwrap_or("");
    let mut n: String = last
        .chars()
        .map(|c| if c == ':' { '-' } else { c })
        // Direction marks can make "gpj.exe" read as "exe.jpg".
        .filter(|c| !c.is_control() && !matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{feff}'))
        .collect();
    n = n.split_whitespace().collect::<Vec<_>>().join(" ");
    n = n
        .trim_start_matches('.')
        .trim_end_matches(['.', ' '])
        .to_string();
    // 255 bytes is the disk's limit; room for " (12)" and ".tsubasa".
    const MOST: usize = 230;
    if n.len() > MOST {
        let ext = ext_of(&n).map(|e| format!(".{e}")).unwrap_or_default();
        let mut to = MOST - ext.len();
        while !n.is_char_boundary(to) {
            to -= 1;
        }
        n = format!("{}{ext}", n[..to].trim_end());
    }
    n
}

/// "Photo.jpg" the third time is "Photo (3).jpg"; "x.tar.gz" keeps both its extensions.
pub fn numbered(name: &str, n: u32) -> String {
    if n < 2 {
        return name.to_string();
    }
    let mut dot = name.rfind('.').filter(|d| *d > 0).unwrap_or(name.len());
    if name[..dot].to_ascii_lowercase().ends_with(".tar") {
        dot -= 4;
    }
    format!("{} ({n}){}", &name[..dot], &name[dot..])
}

/// A name's extension, in lower case: letters and digits, 1–8 of them.
pub fn ext_of(name: &str) -> Option<String> {
    let (stem, ext) = name.rsplit_once('.')?;
    (!stem.is_empty()
        && (1..=8).contains(&ext.len())
        && ext.bytes().all(|b| b.is_ascii_alphanumeric()))
    .then(|| ext.to_ascii_lowercase())
}

/// (extension, kind, type)
const TYPES: &[(&str, &str, &str)] = &[
    ("jpg", "picture", "image/jpeg"),
    ("jpeg", "picture", ""),
    ("png", "picture", "image/png"),
    ("gif", "picture", "image/gif"),
    ("webp", "picture", "image/webp"),
    ("avif", "picture", "image/avif"),
    ("heic", "picture", "image/heic"),
    ("svg", "picture", "image/svg+xml"),
    ("tiff", "picture", "image/tiff"),
    ("tif", "picture", ""),
    ("bmp", "picture", "image/bmp"),
    ("ico", "picture", "image/x-icon"),
    ("psd", "picture", "image/vnd.adobe.photoshop"),
    ("raw", "picture", ""),
    ("dng", "picture", "image/x-adobe-dng"),
    ("cr2", "picture", ""),
    ("nef", "picture", ""),
    ("arw", "picture", ""),
    ("mp4", "film", "video/mp4"),
    ("m4v", "film", "video/x-m4v"),
    ("mov", "film", "video/quicktime"),
    ("mkv", "film", "video/x-matroska"),
    ("webm", "film", "video/webm"),
    ("avi", "film", "video/x-msvideo"),
    ("mpg", "film", "video/mpeg"),
    ("mpeg", "film", ""),
    ("ts", "film", "video/mp2t"),
    ("mp3", "music", "audio/mpeg"),
    ("m4a", "music", "audio/mp4"),
    ("aac", "music", "audio/aac"),
    ("flac", "music", "audio/flac"),
    ("wav", "music", "audio/wav"),
    ("aiff", "music", "audio/aiff"),
    ("ogg", "music", "audio/ogg"),
    ("opus", "music", "audio/opus"),
    ("m4b", "music", ""),
    ("pdf", "paper", "application/pdf"),
    ("epub", "paper", "application/epub+zip"),
    ("mobi", "paper", ""),
    ("doc", "paper", "application/msword"),
    (
        "docx",
        "paper",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ),
    ("xls", "paper", "application/vnd.ms-excel"),
    (
        "xlsx",
        "paper",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ),
    ("ppt", "paper", "application/vnd.ms-powerpoint"),
    (
        "pptx",
        "paper",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ),
    ("pages", "paper", ""),
    ("numbers", "paper", ""),
    ("key", "paper", ""),
    ("txt", "paper", "text/plain"),
    ("md", "paper", "text/markdown"),
    ("rtf", "paper", "application/rtf"),
    ("csv", "paper", "text/csv"),
    ("json", "paper", "application/json"),
    ("xml", "paper", "application/xml"),
    ("html", "paper", "text/html"),
    ("ics", "paper", "text/calendar"),
    ("zip", "archive", "application/zip"),
    ("gz", "archive", "application/gzip"),
    ("tgz", "archive", ""),
    ("bz2", "archive", "application/x-bzip2"),
    ("xz", "archive", "application/x-xz"),
    ("zst", "archive", "application/zstd"),
    ("7z", "archive", "application/x-7z-compressed"),
    ("rar", "archive", "application/vnd.rar"),
    ("tar", "archive", "application/x-tar"),
    ("dmg", "app", "application/x-apple-diskimage"),
    ("pkg", "app", "application/x-newton-compatible-pkg"),
    ("iso", "app", "application/x-iso9660-image"),
    ("img", "app", ""),
    ("exe", "app", "application/x-msdownload"),
    ("msi", "app", "application/x-msi"),
    ("deb", "app", "application/vnd.debian.binary-package"),
    ("apk", "app", "application/vnd.android.package-archive"),
    ("ipa", "app", ""),
    ("jar", "app", "application/java-archive"),
    ("appimage", "app", ""),
    ("ttf", "other", "font/ttf"),
    ("otf", "other", "font/otf"),
    ("woff2", "other", "font/woff2"),
    ("torrent", "other", "application/x-bittorrent"),
    ("gguf", "other", ""),
    ("safetensors", "other", ""),
    ("bin", "other", ""),
];

fn kind_of_ext(ext: &str) -> Option<&'static str> {
    TYPES.iter().find(|t| t.0 == ext).map(|t| t.1)
}

fn ext_of_mime(mime: &str) -> Option<&'static str> {
    let m = mime
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    let m = match m.as_str() {
        "" => return None,
        "application/x-zip-compressed" => "application/zip",
        "audio/x-wav" => "audio/wav",
        "audio/x-m4a" => "audio/mp4",
        "application/x-gzip" => "application/gzip",
        "application/x-rar-compressed" => "application/vnd.rar",
        "text/xml" => "application/xml",
        "image/jpg" => "image/jpeg",
        _ => m.as_str(),
    };
    TYPES.iter().find(|t| t.2 == m).map(|t| t.0)
}

/// picture, film, music, paper, archive, app or other.
pub fn kind(name: &str, mime: &str) -> &'static str {
    if let Some(k) = ext_of(name).and_then(|e| kind_of_ext(&e)) {
        return k;
    }
    let m = mime.to_ascii_lowercase();
    if let Some(k) = ext_of_mime(&m).and_then(kind_of_ext) {
        return k;
    }
    match m.split('/').next().unwrap_or("") {
        "image" => "picture",
        "video" => "film",
        "audio" => "music",
        "text" => "paper",
        _ => "other",
    }
}

// --- Folders ---

/// The folder a file goes to by the person's rules (the first that fits), or None: the usual one.
/// A rule's `match`: `kind:picture`, `space:12`, `*.pdf` (an extension), or a site (it and what's
/// under it).
pub fn folder(
    rules: &Value,
    name: &str,
    mime: &str,
    url: &str,
    page: &str,
    space: u64,
) -> Option<String> {
    let k = kind(name, mime);
    let (host, page) = (host_of(url), host_of(page));
    let ext = ext_of(name).unwrap_or_default();
    for r in rules.as_array()? {
        let (Some(m), Some(to)) = (r["match"].as_str(), r["folder"].as_str()) else {
            continue;
        };
        if to.is_empty() {
            continue;
        }
        let fits = if let Some(want) = m.strip_prefix("kind:") {
            want == k
        } else if let Some(want) = m.strip_prefix("space:") {
            want.parse() == Ok(space)
        } else if let Some(want) = m.strip_prefix("*.") {
            !ext.is_empty() && want.eq_ignore_ascii_case(&ext)
        } else {
            let want = m.to_ascii_lowercase();
            let under =
                |h: &str| h == want || h.strip_suffix(&want).is_some_and(|x| x.ends_with('.'));
            !want.is_empty() && (under(&host) || under(&page))
        };
        if fits {
            return Some(to.to_string());
        }
    }
    None
}

// --- Parts ---

/// A part of a file: bytes from..to (not including `to`), the first `got` of them here already.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Part {
    pub from: u64,
    pub to: u64,
    pub got: u64,
}

impl Part {
    fn left(&self) -> u64 {
        (self.to - self.from).saturating_sub(self.got)
    }
    fn json(&self) -> Value {
        json!([self.from, self.to, self.got])
    }
    fn read(v: &Value) -> Option<Part> {
        let p = Part {
            from: v.get(0)?.as_u64()?,
            to: v.get(1)?.as_u64()?,
            got: v.get(2)?.as_u64()?,
        };
        (p.to >= p.from && p.got <= p.to - p.from).then_some(p)
    }
}

/// The parts for `want` connections: what's left of the ones there are, the largest halved until
/// there's one each (or they're too small to halve). Together they always cover the file once.
pub fn split(total: u64, parts: &[Part], want: usize) -> Vec<Part> {
    let mut all: Vec<Part> = if parts.is_empty() {
        vec![Part {
            from: 0,
            to: total,
            got: 0,
        }]
    } else {
        parts.to_vec()
    };
    all.sort_by_key(|p| p.from);
    while all.iter().filter(|p| p.left() > 0).count() < want {
        let Some(i) = (0..all.len())
            .filter(|i| all[*i].left() >= 2 * PART_MIN)
            .max_by_key(|i| all[*i].left())
        else {
            break;
        };
        let p = all[i];
        // On a 64 KB step, as files are written.
        let at = (p.from + p.got + p.left() / 2) & !0xffff;
        if at <= p.from + p.got || at >= p.to {
            break;
        }
        all[i].to = at;
        all.insert(
            i + 1,
            Part {
                from: at,
                to: p.to,
                got: 0,
            },
        );
    }
    all
}

/// Whether parts read back from the list still make up a file of `total` bytes: end to end, no gaps.
pub fn whole(total: u64, parts: &[Part]) -> bool {
    let mut at = 0;
    for p in parts {
        if p.from != at {
            return false;
        }
        at = p.to;
    }
    at == total
}

// --- Checksums ---

/// The checksum in `text` for the file `name`: a bare one, `sha256:…`, or its line in a SHA256SUMS
/// file. (algorithm, lower-case hex)
pub fn checksum(text: &str, name: &str) -> Option<(&'static str, String)> {
    let algo = |hex: &str| match hex.len() {
        32 => Some("md5"),
        40 => Some("sha1"),
        64 => Some("sha256"),
        128 => Some("sha512"),
        _ => None,
    };
    let hexes = |line: &str| -> Vec<(&'static str, String)> {
        line.split(|c: char| !c.is_ascii_alphanumeric())
            .filter(|w| w.bytes().all(|b| b.is_ascii_hexdigit()))
            .filter_map(|w| algo(w).map(|a| (a, w.to_ascii_lowercase())))
            .collect()
    };
    if !name.is_empty() {
        // A name's own line first: "x.zip" isn't "xx.zip".
        let mine = |line: &&str| {
            line.split(|c: char| c.is_whitespace() || matches!(c, '*' | '(' | ')' | '/' | '='))
                .any(|w| w == name)
        };
        if let Some(found) = text
            .lines()
            .filter(mine)
            .find_map(|l| hexes(l).into_iter().last())
        {
            return Some(found);
        }
    }
    let all = hexes(text);
    // Several files' sums and none of them named: it could be any.
    let different: HashSet<_> = all.iter().collect();
    (different.len() == 1).then(|| all[0].clone())
}

// --- The list ---

pub struct Downloads {
    db: Connection,
}

impl Downloads {
    pub fn open(path: &str) -> Res<Downloads> {
        let db = Connection::open(path)?;
        db.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;
             CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY, body TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL);",
        )?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
        }
        Ok(Downloads { db })
    }

    fn all(&self) -> Res<Value> {
        let mut q = self.db.prepare("SELECT id, body FROM items ORDER BY id")?;
        let rows = q.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
        let mut out = Vec::new();
        for row in rows {
            let (id, body) = row?;
            if let Ok(Value::Object(mut item)) = serde_json::from_str(&body) {
                item.insert("id".into(), json!(id));
                out.push(Value::Object(item));
            }
        }
        Ok(Value::Array(out))
    }

    fn put(&mut self, items: &Value) -> Res<Value> {
        let t = self.db.transaction()?;
        for item in items.as_array().ok_or("items")? {
            let id = item["id"].as_i64().ok_or("id")?;
            t.execute(
                "INSERT OR REPLACE INTO items VALUES (?1, ?2)",
                params![id, item.to_string()],
            )?;
        }
        t.commit()?;
        Ok(json!(true))
    }

    fn remove(&mut self, ids: &Value) -> Res<Value> {
        let t = self.db.transaction()?;
        for id in ids.as_array().ok_or("ids")? {
            t.execute(
                "DELETE FROM items WHERE id = ?1",
                params![id.as_i64().ok_or("id")?],
            )?;
        }
        t.commit()?;
        Ok(json!(true))
    }

    fn meta(&self, k: &str, v: Option<&Value>) -> Res<Value> {
        if let Some(v) = v {
            self.db.execute(
                "INSERT OR REPLACE INTO meta VALUES (?1, ?2)",
                params![k, v.to_string()],
            )?;
            return Ok(json!(true));
        }
        let mut q = self.db.prepare("SELECT v FROM meta WHERE k = ?1")?;
        let mut rows = q.query(params![k])?;
        Ok(match rows.next()? {
            Some(r) => serde_json::from_str(&r.get::<_, String>(0)?)?,
            None => Value::Null,
        })
    }

    pub fn call(&mut self, op: &str, a: &Value) -> Option<Value> {
        match op {
            "all" => self.all().ok(),
            "put" => self.put(&a["items"]).ok(),
            "remove" => self.remove(&a["ids"]).ok(),
            "meta" => self.meta(a["key"].as_str()?, a.get("value")).ok(),
            _ => think(op, a),
        }
    }
}

/// What needs no list.
pub fn think(op: &str, a: &Value) -> Option<Value> {
    let s = |k: &str| a[k].as_str().unwrap_or("");
    let parts = || {
        a["parts"]
            .as_array()
            .map(|p| p.iter().filter_map(Part::read).collect::<Vec<_>>())
            .unwrap_or_default()
    };
    Some(match op {
        "links" => json!(links(s("text"))),
        "name" => json!(name(s("url"), s("disposition"), s("mime"))),
        "clean" => json!(clean(s("name"))),
        "numbered" => json!(numbered(s("name"), a["n"].as_u64()? as u32)),
        "kind" => json!(kind(s("name"), s("mime"))),
        "folder" => json!(folder(
            &a["rules"],
            s("name"),
            s("mime"),
            s("url"),
            s("page"),
            a["space"].as_u64().unwrap_or(0)
        )),
        "split" => {
            let (total, had) = (a["total"].as_u64()?, parts());
            // Parts that don't add up (a damaged list) aren't trusted: from the start.
            let had = if whole(total, &had) { had } else { Vec::new() };
            json!(
                split(total, &had, a["want"].as_u64()?.clamp(1, 32) as usize)
                    .iter()
                    .map(Part::json)
                    .collect::<Vec<_>>()
            )
        }
        "checksum" => {
            checksum(s("text"), s("name")).map_or(Value::Null, |(algo, hex)| json!([algo, hex]))
        }
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_come_out_of_whatever_was_pasted() {
        let l = links(
            "Get https://a.com/x.zip, then (https://b.org/y_(1).pdf). Again https://a.com/x.zip\nhttps://c.io/z?u=https://d.io/w \"http://e.dev/f\"",
        );
        assert_eq!(
            l,
            [
                "https://a.com/x.zip",
                "https://b.org/y_(1).pdf",
                "https://c.io/z?u=https://d.io/w",
                "http://e.dev/f"
            ]
        );
        assert_eq!(
            links("https://a.com/1.ziphttps://a.com/2.zip"),
            ["https://a.com/1.zip", "https://a.com/2.zip"]
        );
        assert!(links("nothing here, ftp://x/y, javascript:alert(1), http://").is_empty());
        assert_eq!(
            links("<a href=\"https://é.fr/é.jpg\">é</a>"),
            ["https://é.fr/é.jpg"]
        );
    }

    #[test]
    fn patterns_spell_themselves_out() {
        assert_eq!(
            expand("https://a.com/p[08-11].jpg"),
            [
                "https://a.com/p08.jpg",
                "https://a.com/p09.jpg",
                "https://a.com/p10.jpg",
                "https://a.com/p11.jpg"
            ]
        );
        assert_eq!(
            expand("https://a.com/{s,l}/[1-2].png"),
            [
                "https://a.com/s/1.png",
                "https://a.com/s/2.png",
                "https://a.com/l/1.png",
                "https://a.com/l/2.png"
            ]
        );
        assert_eq!(
            expand("https://a.com/[1-7:3]"),
            ["https://a.com/1", "https://a.com/4", "https://a.com/7"]
        );
        assert_eq!(expand("https://a.com/[c-a]"), ["https://a.com/[c-a]"]);
        assert_eq!(
            expand("https://a.com/[a-c]"),
            ["https://a.com/a", "https://a.com/b", "https://a.com/c"]
        );
        assert_eq!(expand("https://a.com/[3-1]").len(), 3);
        // Not patterns: an IPv6 host, brackets that are just brackets.
        assert_eq!(expand("http://[::1-2]:80/x"), ["http://[::1-2]:80/x"]);
        assert_eq!(
            expand("https://a.com/x[1080p].mkv"),
            ["https://a.com/x[1080p].mkv"]
        );
        assert_eq!(expand("https://a.com/{id}"), ["https://a.com/{id}"]);
        // Never more than a paste's worth, however it multiplies.
        assert!(expand("https://a.com/[1-99999]/[1-99999]").len() <= LINKS_MAX);
        assert_eq!(links("https://a.com/[1-99999999].jpg").len(), LINKS_MAX);
    }

    #[test]
    fn a_file_is_called_what_its_server_says() {
        assert_eq!(
            disposition_name("attachment; filename=\"a b.zip\"").as_deref(),
            Some("a b.zip")
        );
        assert_eq!(
            disposition_name("attachment; filename=plain.txt; size=3").as_deref(),
            Some("plain.txt")
        );
        assert_eq!(
            disposition_name("attachment; filename=\"x.pdf\"; filename*=UTF-8''%E7%BF%BC.pdf")
                .as_deref(),
            Some("翼.pdf")
        );
        assert_eq!(
            disposition_name("attachment; filename=\"q\\\"uote; semi.txt\"").as_deref(),
            Some("q\"uote; semi.txt")
        );
        assert_eq!(disposition_name("inline"), None);
        assert_eq!(
            name("https://a.com/files/My%20Report.pdf?x=1#p", "", ""),
            "My Report.pdf"
        );
        assert_eq!(
            name(
                "https://a.com/download.php?id=3&file=map.png",
                "",
                "text/html"
            ),
            "map.png"
        );
        assert_eq!(
            name("https://a.com/get", "", "application/pdf; charset=x"),
            "get.pdf"
        );
        assert_eq!(name("https://a.com/get.php", "", "image/png"), "get.png");
        assert_eq!(name("https://a.com/", "", "application/zip"), "a.com.zip");
        assert_eq!(
            name("https://a.com/x.tar.gz", "", "application/x-gzip"),
            "x.tar.gz"
        );
        assert_eq!(name("https://a.com/100%", "", ""), "100%");
        assert_eq!(name("https://a.com/50%25", "", ""), "50%");
    }

    #[test]
    fn a_name_cannot_leave_its_folder_or_hide() {
        assert_eq!(clean("../../.ssh/authorized_keys"), "authorized_keys");
        assert_eq!(clean("..\\..\\evil.exe"), "evil.exe");
        assert_eq!(clean(".bashrc"), "bashrc");
        assert_eq!(clean("invoice\u{202e}fdp.exe"), "invoicefdp.exe");
        assert_eq!(clean("a:b\n\tc.txt"), "a-bc.txt");
        assert_eq!(clean("..."), "");
        assert_eq!(
            name("https://a.com/x", "attachment; filename=\"../..\"", ""),
            "x"
        );
        let long = clean(&format!("{}.pdf", "翼".repeat(200)));
        assert!(long.len() <= 230 && long.ends_with("翼.pdf"), "{long}");
        assert_eq!(numbered("Photo.jpg", 3), "Photo (3).jpg");
        assert_eq!(numbered("x.tar.gz", 2), "x (2).tar.gz");
        assert_eq!(numbered("README", 2), "README (2)");
        assert_eq!(numbered("a.b", 1), "a.b");
    }

    #[test]
    fn rules_pick_the_folder() {
        assert_eq!(kind("A.JPG", ""), "picture");
        assert_eq!(kind("clip", "video/mp4"), "film");
        assert_eq!(kind("clip", "video/x-new"), "film");
        assert_eq!(kind("x.unknown", ""), "other");
        let rules = json!([
            {"match": "github.com", "folder": "/code"},
            {"match": "*.pdf", "folder": "/pdf"},
            {"match": "space:4", "folder": "/home"},
            {"match": "kind:picture", "folder": "/pics"},
            {"match": "kind:film", "folder": ""},
        ]);
        let to = |n: &str, u: &str, p: &str, s: u64| folder(&rules, n, "", u, p, s);
        assert_eq!(
            to("a.pdf", "https://codeload.github.com/x", "", 1).as_deref(),
            Some("/code")
        );
        assert_eq!(
            to("a.pdf", "https://notgithub.com/x", "", 1).as_deref(),
            Some("/pdf")
        );
        assert_eq!(
            to("a.png", "https://cdn.net/x", "https://github.com/y", 1).as_deref(),
            Some("/code")
        );
        assert_eq!(
            to("a.png", "https://x.com/x", "", 4).as_deref(),
            Some("/home")
        );
        assert_eq!(
            to("a.png", "https://x.com/x", "", 5).as_deref(),
            Some("/pics")
        );
        assert_eq!(to("a.mp4", "https://x.com/x", "", 5), None);
        assert_eq!(folder(&Value::Null, "a", "", "", "", 0), None);
    }

    #[test]
    fn parts_always_cover_the_file_once() {
        let mb = 1u64 << 20;
        let p = split(100 * mb, &[], 8);
        assert_eq!(p.len(), 8);
        assert!(whole(100 * mb, &p));
        // Too small to share out.
        assert_eq!(split(mb, &[], 8).len(), 1);
        assert_eq!(
            split(0, &[], 8),
            vec![Part {
                from: 0,
                to: 0,
                got: 0
            }]
        );
        // A connection done with its part takes half of the largest left; nobody's bytes are lost.
        let mut p = split(64 * mb, &[], 4);
        p[0].got = p[0].to - p[0].from;
        p[2].got = 3 * mb;
        let q = split(64 * mb, &p, 4);
        assert_eq!(q.len(), 5);
        assert!(whole(64 * mb, &q));
        assert_eq!(
            q.iter().map(|x| x.got).sum::<u64>(),
            p.iter().map(|x| x.got).sum::<u64>()
        );
        for x in &q {
            assert!(x.got <= x.to - x.from);
        }
        // Whatever has arrived in whatever order.
        let mut seed = 7u64;
        let mut roll = |n: u64| {
            seed = seed
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (seed >> 33) % n.max(1)
        };
        for _ in 0..300 {
            let total = roll(400 * mb) + 1;
            let mut p = split(total, &[], roll(16) as usize + 1);
            for _ in 0..12 {
                for x in &mut p {
                    x.got += roll(x.left() + 1);
                }
                let had: u64 = p.iter().map(|x| x.got).sum();
                p = split(total, &p, roll(16) as usize + 1);
                assert!(whole(total, &p));
                assert_eq!(p.iter().map(|x| x.got).sum::<u64>(), had);
            }
        }
        // A list that doesn't add up starts over.
        let bad = think(
            "split",
            &json!({"total": 10 * mb, "want": 1, "parts": [[0, 5, 5], [6, 10 * mb, 0]]}),
        )
        .unwrap();
        assert_eq!(bad, json!([[0, 10 * mb, 0]]));
    }

    #[test]
    fn checksums_as_sites_write_them() {
        let (a, b) = ("a".repeat(64), "b".repeat(64));
        assert_eq!(
            checksum(&a.to_uppercase(), "x.zip"),
            Some(("sha256", a.clone()))
        );
        assert_eq!(
            checksum(&format!("sha256:{a}"), ""),
            Some(("sha256", a.clone()))
        );
        let sums = format!("{a}  xx.zip\n{b} *x.zip\n");
        assert_eq!(checksum(&sums, "x.zip"), Some(("sha256", b.clone())));
        assert_eq!(checksum(&sums, "y.zip"), None);
        assert_eq!(
            checksum(&format!("SHA256 (x.zip) = {b}"), "x.zip"),
            Some(("sha256", b))
        );
        assert_eq!(
            checksum("d41d8cd98f00b204e9800998ecf8427e", ""),
            Some(("md5", "d41d8cd98f00b204e9800998ecf8427e".into()))
        );
        assert_eq!(checksum("not a sum", "x"), None);
    }

    #[test]
    fn the_list_is_kept() {
        let dir = std::env::temp_dir().join(format!("tsubasa-downloads-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("list.sqlite");
        let path = path.to_str().unwrap();
        let mut d = Downloads::open(path).unwrap();
        d.call(
            "put",
            &json!({"items": [{"id": 1, "name": "a"}, {"id": 2, "name": "b"}]}),
        )
        .unwrap();
        d.call("put", &json!({"items": [{"id": 1, "name": "a2"}]}))
            .unwrap();
        d.call("meta", &json!({"key": "settings", "value": {"wings": 6}}))
            .unwrap();
        drop(d);
        let mut d = Downloads::open(path).unwrap();
        assert_eq!(
            d.call("all", &Value::Null).unwrap(),
            json!([{"id": 1, "name": "a2"}, {"id": 2, "name": "b"}])
        );
        assert_eq!(
            d.call("meta", &json!({"key": "settings"})).unwrap()["wings"],
            6
        );
        assert_eq!(
            d.call("meta", &json!({"key": "none"})).unwrap(),
            Value::Null
        );
        d.call("remove", &json!({"ids": [1]})).unwrap();
        assert_eq!(
            d.call("all", &Value::Null)
                .unwrap()
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert!(
            d.call("put", &json!({"items": [{"name": "no id"}]}))
                .is_none()
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        drop(d);  // Windows deletes no file that's open.
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
