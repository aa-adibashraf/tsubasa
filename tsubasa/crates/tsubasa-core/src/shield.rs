//! The shield: Tsubasa's built-in ad and tracker blocker (Brave's adblock-rust, with EasyList,
//! EasyPrivacy and uBlock's lists) and its list of dangerous sites (malware, phishing), from
//! public lists, nothing asked of anyone while browsing.
//!
//! It's one global, apart from the model: the browser asks it from its network code for every
//! request, on whatever thread that runs; the UI loads the lists (downloaded by the host) and the
//! core pushes the person's settings in (on/off, the sites it's off for).

use std::collections::{HashMap, HashSet};
use std::ffi::{CStr, CString, c_char};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{LazyLock, RwLock};

use adblock::Engine;
use adblock::lists::{FilterFormat, FilterSet, ParseOptions};
use adblock::request::Request;

/// What a list is for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// Ads and trackers, in adblock syntax: into the engine.
    Block,
    /// Ads and trackers as a hosts file: into the engine.
    BlockHosts,
    /// Sites that spread malware: a warning before they open (one domain or hosts line each).
    Malware,
    /// Sites that phish for passwords and cards: a warning before they open.
    Phishing,
}

/// A list the host downloads (into the shield's folder as `file`) and refreshes now and then.
pub struct List {
    pub name: &'static str,
    pub url: &'static str,
    pub file: &'static str,
    pub kind: Kind,
}

pub const LISTS: &[List] = &[
    List { name: "EasyList", url: "https://easylist.to/easylist/easylist.txt", file: "easylist.txt", kind: Kind::Block },
    List { name: "EasyPrivacy", url: "https://easylist.to/easylist/easyprivacy.txt", file: "easyprivacy.txt", kind: Kind::Block },
    List {
        name: "uBlock filters",
        url: "https://ublockorigin.github.io/uAssets/filters/filters.min.txt",
        file: "ublock-filters.txt",
        kind: Kind::Block,
    },
    List {
        name: "uBlock privacy",
        url: "https://ublockorigin.github.io/uAssets/filters/privacy.min.txt",
        file: "ublock-privacy.txt",
        kind: Kind::Block,
    },
    List {
        name: "uBlock unbreak",
        url: "https://ublockorigin.github.io/uAssets/filters/unbreak.min.txt",
        file: "ublock-unbreak.txt",
        kind: Kind::Block,
    },
    List {
        name: "Peter Lowe's",
        url: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext",
        file: "peter-lowe.txt",
        kind: Kind::BlockHosts,
    },
    List {
        name: "uBlock badware risks",
        url: "https://ublockorigin.github.io/uAssets/filters/badware.min.txt",
        file: "ublock-badware.txt",
        kind: Kind::Block,
    },
    // URLhaus's own downloads need a key since October 2026; malware-filter mirrors it daily.
    List {
        name: "URLhaus (malware-filter)",
        url: "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-hosts.txt",
        file: "urlhaus.txt",
        kind: Kind::Malware,
    },
    List {
        name: "Phishing Army",
        url: "https://phishing.army/download/phishing_army_blocklist.txt",
        file: "phishing-army.txt",
        kind: Kind::Phishing,
    },
];

/// The engine's cache in the shield's folder (adblock-rust's own format, quick to load).
pub const CACHE: &str = "engine.dat";

/// What a site is, for the warning page.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum Danger {
    None = 0,
    Malware = 1,
    Phishing = 2,
}

static ENGINE: LazyLock<RwLock<Option<Engine>>> = LazyLock::new(|| RwLock::new(None));
/// Dangerous hosts as (hash of the host, what it is), sorted: ~150,000 hosts in ~2 MB, not ~15 as
/// strings. A 64-bit hash makes a false warning about one in 10^14.
static DANGER: LazyLock<RwLock<Vec<(u64, Danger)>>> = LazyLock::new(|| RwLock::new(Vec::new()));

fn hash(host: &str) -> u64 {
    use std::hash::{BuildHasher, BuildHasherDefault};
    // Fixed keys: the same host hashes the same in every run.
    BuildHasherDefault::<std::collections::hash_map::DefaultHasher>::default().hash_one(host)
}

fn danger_table(map: HashMap<String, Danger>) -> Vec<(u64, Danger)> {
    let mut v: Vec<(u64, Danger)> = map.into_iter().map(|(h, d)| (hash(&h), d)).collect();
    v.sort_unstable_by_key(|e| e.0);
    v.dedup_by_key(|e| e.0);
    v.shrink_to_fit();
    v
}
/// Sites the person turned the shield off for (hosts without www.).
static OFF: LazyLock<RwLock<HashSet<String>>> = LazyLock::new(|| RwLock::new(HashSet::new()));
/// Dangerous sites the person chose to open anyway (this run only).
static PASSED: LazyLock<RwLock<HashSet<String>>> = LazyLock::new(|| RwLock::new(HashSet::new()));
/// Ad and tracker blocking (off: uBlock Origin, built in, does it; the warnings stay on).
static ON: AtomicBool = AtomicBool::new(false);
static BLOCKED: AtomicU64 = AtomicU64::new(0);

/// The host of an address, lower case, without `www.` (None if it has none).
pub fn host_of(url: &str) -> Option<String> {
    let rest = url.split_once("://").map_or(url, |(_, r)| r);
    let host = rest.split(['/', '?', '#']).next()?.rsplit('@').next()?;
    let host = if host.starts_with('[') { host.split(']').next()?.trim_start_matches('[') } else { host.split(':').next()? };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    let host = host.strip_prefix("www.").map(str::to_string).unwrap_or(host);
    (!host.is_empty()).then_some(host)
}

/// The host and each domain above it (`a.b.example.com`, `b.example.com`, `example.com`; not
/// `com`).
fn suffixes(host: &str) -> impl Iterator<Item = &str> {
    let mut rest = Some(host);
    std::iter::from_fn(move || {
        let h = rest?;
        rest = h.split_once('.').map(|(_, r)| r).filter(|r| r.contains('.'));
        Some(h)
    })
}

/// Whether the shield is on for pages of the site whose page is at `top` (the address in the
/// window's address bar, not the request's).
pub fn on_for(top: &str) -> bool {
    if !ON.load(Ordering::Relaxed) {
        return false;
    }
    let Some(host) = host_of(top) else { return true };
    let off = OFF.read().unwrap();
    !suffixes(&host).any(|h| off.contains(h))
}

/// Whether to block a request for `url`, made by a frame at `source`, on a page at `top`.
/// `kind` is the request's type in adblock terms: script, image, stylesheet, font, media,
/// xmlhttprequest, sub_frame, websocket, ping, object, other.
pub fn should_block(url: &str, source: &str, top: &str, kind: &str) -> bool {
    if !(url.starts_with("http://") || url.starts_with("https://") || url.starts_with("ws")) || !on_for(top) {
        return false;
    }
    let engine = ENGINE.read().unwrap();
    let Some(engine) = engine.as_ref() else { return false };
    let Ok(req) = Request::new(url, source, kind, "GET") else { return false };
    let block = engine.check_network_request(&req).should_block();
    if block {
        BLOCKED.fetch_add(1, Ordering::Relaxed);
    }
    block
}

/// CSS that hides the page's ads (`selectors { display: none !important }`), from the rules for
/// this site and, given the classes and ids found on the page, the lists' general rules. Empty
/// when there's nothing to hide or the shield is off here.
pub fn cosmetic_css(url: &str, classes: &[String], ids: &[String]) -> String {
    if !on_for(url) {
        return String::new();
    }
    let engine = ENGINE.read().unwrap();
    let Some(engine) = engine.as_ref() else { return String::new() };
    let res = engine.url_cosmetic_resources(url);
    let mut selectors: Vec<String> = res.hide_selectors.into_iter().collect();
    if !res.generichide && (!classes.is_empty() || !ids.is_empty()) {
        selectors.extend(engine.hidden_class_id_selectors(classes, ids, &res.exceptions));
    }
    if selectors.is_empty() {
        return String::new();
    }
    selectors.sort();
    // In chunks: one bad selector only drops its own rule, not every other one.
    selectors.chunks(200).map(|c| format!("{} {{ display: none !important; }}\n", c.join(", "))).collect()
}

/// What `url` is: a site on the malware or phishing lists, unless the person chose to open it
/// anyway.
pub fn danger_of(url: &str) -> Danger {
    let Some(host) = host_of(url) else { return Danger::None };
    let passed = PASSED.read().unwrap();
    if suffixes(&host).any(|h| passed.contains(h)) {
        return Danger::None;
    }
    let danger = DANGER.read().unwrap();
    suffixes(&host)
        .find_map(|h| danger.binary_search_by_key(&hash(h), |e| e.0).ok().map(|i| danger[i].1))
        .unwrap_or(Danger::None)
}

/// The person opens a dangerous site anyway: until the browser quits, it opens without a warning.
pub fn pass(url: &str) {
    if let Some(host) = host_of(url) {
        PASSED.write().unwrap().insert(host);
    }
}

pub fn set_on(on: bool) { ON.store(on, Ordering::Relaxed); }

/// Whether ad and tracker blocking is on at all (its lists are fetched and loaded only then).
pub fn ads() -> bool { ON.load(Ordering::Relaxed) }

/// Whether a list is needed now: the dangerous-site lists always, the ad lists with ad blocking on.
pub fn wanted(l: &List) -> bool { ads() || matches!(l.kind, Kind::Malware | Kind::Phishing) }

pub fn set_off_sites<'a>(sites: impl IntoIterator<Item = &'a String>) {
    *OFF.write().unwrap() = sites.into_iter().filter_map(|s| host_of(s)).collect();
}

/// Requests blocked since launch.
pub fn blocked() -> u64 { BLOCKED.load(Ordering::Relaxed) }

/// The hosts in a malware or phishing list: one per line, as a bare domain or a hosts-file line
/// (`0.0.0.0 example.com`); comments (#, !) and blank lines skipped.
fn danger_hosts(text: &str) -> impl Iterator<Item = String> + '_ {
    text.lines().filter_map(|l| {
        let l = l.split('#').next()?.trim();
        if l.is_empty() || l.starts_with('!') {
            return None;
        }
        let host = l.split_whitespace().last()?;
        if host == "localhost" || host.parse::<std::net::IpAddr>().is_ok() || !host.contains('.') {
            return None;
        }
        host_of(host)
    })
}

/// What `load` found.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Loaded {
    /// Lists that were there (of `LISTS`).
    pub lists: u32,
    /// Hosts on the malware and phishing lists.
    pub dangerous: u32,
    /// The engine came from the cache (not rebuilt from the lists).
    pub cached: bool,
}

/// Loads the lists in `dir` (the host downloads them there): the engine from its cache when
/// `rebuild` is false and the cache is there, else built from the lists (and cached); the
/// dangerous sites from their lists. With ad blocking off there's no engine (nothing in memory). Takes a second or two when building: call it off the main
/// thread. Browsing goes on with the engine before it until it's done.
pub fn load(dir: &Path, rebuild: bool) -> Loaded {
    let read = |l: &List| std::fs::read_to_string(dir.join(l.file)).ok();
    let mut out = Loaded::default();
    let cache = dir.join(CACHE);
    let ads = ads();
    let mut engine = None;
    if ads && !rebuild {
        if let Ok(bytes) = std::fs::read(&cache) {
            let mut e = Engine::default();
            if e.deserialize(&bytes).is_ok() {
                engine = Some(e);
                out.cached = true;
            }
        }
    }
    let mut danger = HashMap::new();
    let mut set = FilterSet::new(false);
    for l in LISTS {
        let Some(text) = read(l) else { continue };
        out.lists += 1;
        match l.kind {
            Kind::Block | Kind::BlockHosts if ads && engine.is_none() => {
                let format = if l.kind == Kind::BlockHosts { FilterFormat::Hosts } else { FilterFormat::Standard };
                set.add_filter_list(text, ParseOptions { format, ..ParseOptions::default() });
            }
            Kind::Malware | Kind::Phishing => add_danger(&mut danger, &text, l.kind),
            _ => {}
        }
    }
    let engine = ads.then(|| engine).flatten().or_else(|| ads.then(|| {
        let e = Engine::new_with_filter_set(set);
        let tmp = dir.join(format!("{CACHE}.tmp"));
        if std::fs::write(&tmp, e.serialize()).is_ok() {
            let _ = std::fs::rename(&tmp, &cache);
        }
        e
    }));
    out.dangerous = danger.len() as u32;
    install(engine, danger);
    out
}

/// Adds a malware or phishing list's hosts (malware wins over phishing: its warning is the
/// stronger one).
pub(crate) fn add_danger(danger: &mut HashMap<String, Danger>, text: &str, kind: Kind) {
    let d = if kind == Kind::Malware { Danger::Malware } else { Danger::Phishing };
    for h in danger_hosts(text) {
        let e = danger.entry(h).or_insert(d);
        if d == Danger::Malware {
            *e = d;
        }
    }
}

/// Puts a newly loaded engine and dangerous-site list in place.
pub(crate) fn install(engine: Option<Engine>, danger: HashMap<String, Danger>) {
    *ENGINE.write().unwrap() = engine;
    *DANGER.write().unwrap() = danger_table(danger);
}

/// Runs `f` with the engine, if there is one.
pub(crate) fn with_engine<T>(f: impl FnOnce(&Engine) -> T) -> Option<T> { ENGINE.read().unwrap().as_ref().map(f) }

/// Lists for tests and benches: the engine from these rules, no files.
pub fn load_rules(rules: &str, dangerous: &[(&str, Danger)]) {
    let mut set = FilterSet::new(false);
    set.add_filter_list(rules.to_string(), ParseOptions::default());
    *ENGINE.write().unwrap() = Some(Engine::new_with_filter_set(set));
    *DANGER.write().unwrap() = danger_table(dangerous.iter().map(|(h, d)| (h.to_string(), *d)).collect());
}

// --- C ABI (any thread) ---

pub(crate) fn arg<'a>(p: *const c_char) -> &'a str {
    if p.is_null() {
        return "";
    }
    // SAFETY: the caller passes a NUL-terminated string that outlives the call.
    unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("")
}

/// 1: block the request for `url` (made by a frame at `source`, on a page at `top`); `kind` as
/// `should_block` takes it.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_check(url: *const c_char, source: *const c_char, top: *const c_char, kind: *const c_char) -> u32 {
    u32::from(should_block(arg(url), arg(source), arg(top), arg(kind)))
}

/// CSS hiding the page's ads (see `cosmetic_css`); `classes` and `ids` are the page's, separated
/// by spaces (or NULL). Free it with `tsubasa_shield_free`; NULL when there's nothing to hide.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_cosmetic(url: *const c_char, classes: *const c_char, ids: *const c_char) -> *mut c_char {
    let words = |p| arg(p).split_whitespace().take(5000).map(str::to_string).collect::<Vec<_>>();
    let css = cosmetic_css(arg(url), &words(classes), &words(ids));
    if css.is_empty() {
        return std::ptr::null_mut();
    }
    CString::new(css).map_or(std::ptr::null_mut(), CString::into_raw)
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: made by CString::into_raw above.
        drop(unsafe { CString::from_raw(s) });
    }
}

/// 0 safe, 1 malware, 2 phishing.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_danger(url: *const c_char) -> u32 { danger_of(arg(url)) as u32 }

/// Opens a dangerous site anyway (until the browser quits).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_pass(url: *const c_char) { pass(arg(url)) }

/// Whether the shield is on for a page at `url` (1) or off (the person's choice for its site, or
/// everywhere).
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_on_for(url: *const c_char) -> u32 { u32::from(on_for(arg(url))) }

/// 1 when ad and tracker blocking is on at all.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_ads() -> u32 { u32::from(ads()) }

/// Requests blocked since launch.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_blocked() -> u64 { blocked() }

#[repr(C)]
pub struct TsubasaShieldList {
    pub name: *const c_char,
    pub url: *const c_char,
    pub file: *const c_char,
    pub kind: u32,
}

static LIST_STRINGS: LazyLock<Vec<[CString; 3]>> = LazyLock::new(|| {
    LISTS.iter().map(|l| [CString::new(l.name).unwrap(), CString::new(l.url).unwrap(), CString::new(l.file).unwrap()]).collect()
});

/// The lists to download into the shield's folder (strings live as long as the process); the
/// count. `kind`: 0 block, 1 block (hosts), 2 malware, 3 phishing. Only the ones needed now: the
/// ad lists only with ad blocking on.
///
/// # Safety
/// `out` has room for `capacity` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_shield_lists(out: *mut TsubasaShieldList, capacity: u32) -> u32 {
    let mut n = 0;
    for (l, s) in LISTS.iter().zip(LIST_STRINGS.iter()).filter(|(l, _)| wanted(l)) {
        if n >= capacity as usize {
            break;
        }
        let i = n;
        n += 1;
        let kind = match l.kind {
            Kind::Block => 0,
            Kind::BlockHosts => 1,
            Kind::Malware => 2,
            Kind::Phishing => 3,
        };
        // SAFETY: as documented.
        unsafe { out.add(i).write(TsubasaShieldList { name: s[0].as_ptr(), url: s[1].as_ptr(), file: s[2].as_ptr(), kind }) };
    }
    n as u32
}

/// Loads the lists in `dir` (see `load`; off the main thread). Returns the number of lists found;
/// `dangerous` (may be NULL) gets the number of dangerous hosts.
///
/// # Safety
/// `dangerous` is NULL or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_shield_load(dir: *const c_char, rebuild: u32, dangerous: *mut u32) -> u32 {
    let l = load(Path::new(arg(dir)), rebuild != 0);
    if !dangerous.is_null() {
        // SAFETY: as documented.
        unsafe { dangerous.write(l.dangerous) };
    }
    l.lists
}

/// The shield is a global: tests that load it (here and in `webkit`) take turns.
#[cfg(test)]
pub(crate) static TURN: std::sync::Mutex<()> = std::sync::Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;


    #[test]
    fn blocks_ads_hides_them_and_warns_of_dangerous_sites() {
        let _turn = TURN.lock().unwrap();
        load_rules(
            "||ads.example^\n||tracker.test^$third-party\n@@||ads.example/ok.js\nnews.test##.banner-ad\n##.sponsored",
            &[("bad.test", Danger::Malware), ("phish.test", Danger::Phishing)],
        );
        set_on(true);
        set_off_sites(&[]);
        let page = "https://news.test/story";
        assert!(should_block("https://ads.example/a.js", page, page, "script"));
        assert!(!should_block("https://ads.example/ok.js", page, page, "script"));
        assert!(should_block("https://tracker.test/p.gif", page, page, "image"));
        // First party: not third-party, so not blocked.
        assert!(!should_block("https://tracker.test/p.gif", "https://tracker.test/", "https://tracker.test/", "image"));
        assert!(!should_block("https://cdn.news.test/app.js", page, page, "script"));
        // The site's own hiding rule, and the general one for a class on the page.
        let css = cosmetic_css(page, &["sponsored".into(), "story".into()], &[]);
        assert!(css.contains(".banner-ad") && css.contains(".sponsored") && !css.contains(".story"));
        // Off for the site (www. or not): nothing blocked or hidden there, elsewhere still.
        set_off_sites(&["www.news.test".to_string()]);
        assert!(!should_block("https://ads.example/a.js", page, page, "script"));
        assert!(cosmetic_css(page, &["sponsored".into()], &[]).is_empty());
        assert!(should_block("https://ads.example/a.js", "https://other.test/", "https://other.test/", "script"));
        set_off_sites(&[]);
        set_on(false);
        assert!(!should_block("https://ads.example/a.js", page, page, "script"));
        set_on(true);
        // Dangerous sites, and their subdomains; passed ones open.
        assert_eq!(danger_of("https://www.bad.test/x"), Danger::Malware);
        assert_eq!(danger_of("http://login.phish.test/"), Danger::Phishing);
        assert_eq!(danger_of("https://test/"), Danger::None);
        assert_eq!(danger_of("https://notbad.test/"), Danger::None);
        pass("https://login.phish.test/");
        assert_eq!(danger_of("https://login.phish.test/"), Danger::None);
        assert_eq!(danger_of("https://phish.test/"), Danger::Phishing);
        assert!(blocked() >= 2);
    }

    /// With the real lists in $TSUBASA_SHIELD_LISTS: `cargo test -p tsubasa-core --release
    /// shield_bench -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn shield_bench() {
        let _turn = TURN.lock().unwrap();
        let dir = std::path::PathBuf::from(std::env::var("TSUBASA_SHIELD_LISTS").expect("TSUBASA_SHIELD_LISTS"));
        let _ = std::fs::remove_file(dir.join(CACHE));
        let t = std::time::Instant::now();
        let built = load(&dir, true);
        println!("build: {:?} ({built:?})", t.elapsed());
        let t = std::time::Instant::now();
        let cached = load(&dir, false);
        println!("load from cache: {:?} ({cached:?}), cache {} KB", t.elapsed(), std::fs::metadata(dir.join(CACHE)).unwrap().len() / 1024);
        set_on(true);
        set_off_sites(&[]);
        let page = "https://www.theverge.com/2026/11/26/story";
        let reqs = [
            ("https://securepubads.g.doubleclick.net/tag/js/gpt.js", "script"),
            ("https://www.google-analytics.com/analytics.js", "script"),
            ("https://cdn.vox-cdn.com/thumbor/abc.jpg", "image"),
            ("https://connect.facebook.net/en_US/fbevents.js", "script"),
            ("https://www.theverge.com/_next/static/chunks/main.js", "script"),
            ("https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js", "script"),
        ];
        for (u, k) in reqs {
            println!("  {} {u}", if should_block(u, page, page, k) { "BLOCK" } else { "allow" });
        }
        let n = 20_000;
        let t = std::time::Instant::now();
        for i in 0..n {
            let (u, k) = reqs[i % reqs.len()];
            std::hint::black_box(should_block(u, page, page, k));
        }
        println!("check: {:?} each", t.elapsed() / n as u32);
        let t = std::time::Instant::now();
        let css = cosmetic_css(page, &["ad-container".into(), "sponsored".into(), "story".into()], &["ad".into()]);
        println!("cosmetic: {:?}, {} bytes", t.elapsed(), css.len());
        println!("phishing sample: {:?}", danger_of(&format!("https://{}/", std::fs::read_to_string(dir.join("phishing-army.txt")).unwrap().lines().find(|l| !l.is_empty() && !l.starts_with('#')).unwrap())));
    }

    #[test]
    fn hosts_and_danger_lists_parse() {
        assert_eq!(host_of("https://User@WWW.Example.com:8080/a?b"), Some("example.com".into()));
        let hosts: Vec<String> = danger_hosts("# c\n127.0.0.1 localhost\n0.0.0.0 evil.test # x\nphish.test\n! c\n\n1.2.3.4\n").collect();
        assert_eq!(hosts, vec!["evil.test", "phish.test"]);
        assert_eq!(suffixes("a.b.example.com").collect::<Vec<_>>(), vec!["a.b.example.com", "b.example.com", "example.com"]);
    }

    #[test]
    fn loads_lists_from_a_folder_and_caches_the_engine() {
        let _turn = TURN.lock().unwrap();
        set_on(true);
        let dir = std::env::temp_dir().join(format!("tsubasa-shield-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("easylist.txt"), "||ads.example^\n").unwrap();
        std::fs::write(dir.join("urlhaus.txt"), "127.0.0.1 evil.test\n").unwrap();
        let first = load(&dir, false);
        assert_eq!(first, Loaded { lists: 2, dangerous: 1, cached: false });
        assert!(dir.join(CACHE).exists());
        let again = load(&dir, false);
        assert!(again.cached);
        // Ad blocking off: only the dangerous sites load, and no engine.
        set_on(false);
        let warnings_only = load(&dir, false);
        assert_eq!(warnings_only.dangerous, 1);
        assert!(ENGINE.read().unwrap().is_none());
        assert!(!wanted(&LISTS[0]) && wanted(LISTS.iter().find(|l| l.kind == Kind::Phishing).unwrap()));
        set_on(true);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
