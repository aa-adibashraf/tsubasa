//! The shield for WebKit (the iPhone): the same lists as the Mac's shield, turned into what WebKit
//! can use.
//!
//! - **Network blocking and plain hiding** go into WebKit content-blocker rule lists
//!   (`WKContentRuleList` JSON), made by adblock-rust's `content-blocking` conversion. WebKit runs
//!   them itself, so no request ever reaches Tsubasa's code. They're made at build time (bundled,
//!   so the first page of the first launch is blocked) and again on the phone when the lists
//!   refresh.
//! - **What rule lists can't do** (scriptlets, procedural hiding such as `:has-text`, `:style`,
//!   `:remove`, rules for `example.*`) comes from a small engine holding only the lists' cosmetic
//!   rules: the host asks it for each page (`page_resources`) and injects the result at document
//!   start.
//! - **Dangerous sites** come from the shield's own malware and phishing lists, as on the Mac.

use std::collections::HashMap;
use std::path::Path;

use adblock::Engine;
use adblock::content_blocking::{CbRule, CbType};
use adblock::lists::{FilterFormat, FilterSet, ParseOptions};
use adblock::resources::{PermissionMask, Resource};

use crate::shield::{self, Kind, LISTS};
#[cfg(test)]
use crate::shield::Danger;

/// Rules per rule list. WebKit refuses lists over 150,000 rules; compile time and memory grow with
/// size, so the lists are split well under that.
pub const MAX_RULES: usize = 50_000;

/// The engine's cache for WebKit (cosmetic rules only) in the shield's folder.
pub const WEBKIT_CACHE: &str = "engine-webkit.dat";

/// The scriptlets (uBlock Origin's, as adblock-rust resources) in the shield's folder.
pub const SCRIPTLETS: &str = "scriptlets.json";

/// uBlock Origin's own lists may use its trusted scriptlets (uBlock trusts them the same way).
const TRUSTED: PermissionMask = PermissionMask::from_bits(1);

fn trusted(l: &shield::List) -> bool { l.file.starts_with("ublock-") }

fn parse_options(l: &shield::List) -> ParseOptions {
    let format = if l.kind == Kind::BlockHosts { FilterFormat::Hosts } else { FilterFormat::Standard };
    ParseOptions { format, permissions: if trusted(l) { TRUSTED } else { PermissionMask::default() }, ..ParseOptions::default() }
}

/// What `rule_lists` made.
#[derive(Debug, Default)]
pub struct RuleLists {
    /// Each part's JSON, an array of WebKit content-blocker rules.
    pub parts: Vec<String>,
    /// Rules in all (exceptions counted once).
    pub rules: usize,
    /// Of those, exceptions, repeated at the end of every part (an exception only lifts rules
    /// before it in its own list).
    pub exceptions: usize,
    /// Filters that turned into rules, of the lists' lines.
    pub filters_used: usize,
}

/// The rule lists for the ad and tracker lists in `dir`, each at most `max` rules plus the
/// exceptions. Takes a few seconds and a few hundred MB for the full lists: off the main thread.
pub fn rule_lists(dir: &Path, max: usize) -> RuleLists {
    let mut set = FilterSet::new(true);
    let mut unhide = Unhide::default();
    for l in LISTS.iter().filter(|l| matches!(l.kind, Kind::Block | Kind::BlockHosts)) {
        if let Ok(text) = std::fs::read_to_string(dir.join(l.file)) {
            set.add_filter_list(unhide.take(&text), parse_options(l));
        }
    }
    let Ok((rules, used)) = set.into_content_blocking() else { return RuleLists::default() };
    split(unhide.apply(rules), used.len(), max)
}

/// The same from filter text (tests).
pub fn rule_lists_from(rules: &str, max: usize) -> RuleLists {
    let mut set = FilterSet::new(true);
    let mut unhide = Unhide::default();
    set.add_filter_list(unhide.take(rules), ParseOptions::default());
    let Ok((rules, used)) = set.into_content_blocking() else { return RuleLists::default() };
    split(unhide.apply(rules), used.len(), max)
}

/// Hiding exceptions (`site.test#@#.ad`). adblock-rust turns each into a rule of its own that
/// hides the selector everywhere but on that site, rather than lifting the hiding rule it answers
/// (so `open.fm#@#style + div[class]` hid Google's search box, and `redtube.com#@#svg` every SVG):
/// they're taken out of the lists before conversion and put on the matching rules after it.
#[derive(Default)]
struct Unhide {
    /// Selector → where it's lifted: on these sites, or (None) everywhere.
    lifted: HashMap<String, Option<Vec<String>>>,
}

impl Unhide {
    /// The list without its hiding exceptions, which are kept.
    fn take(&mut self, text: &str) -> String {
        let mut out = String::with_capacity(text.len());
        for line in text.lines() {
            let l = line.trim();
            let Some(at) = l.find("#@#").filter(|_| !l.starts_with('!')) else {
                out.push_str(line);
                out.push('\n');
                continue;
            };
            let (before, selector) = (&l[..at], &l[at + 3..]);
            // Scriptlet exceptions belong to the page engine, which has its own copy of the lists.
            if selector.is_empty() || selector.starts_with("+js(") {
                continue;
            }
            let entry = self.lifted.entry(selector.to_string()).or_insert_with(|| Some(vec![]));
            let sites: Vec<&str> = before.split(',').map(str::trim).filter(|d| !d.is_empty()).collect();
            if sites.is_empty() {
                *entry = None;
            } else if let Some(list) = entry {
                // `~site` and `site.*` can't be said with unless-domain: left out (the rule stays).
                list.extend(
                    sites.into_iter().filter(|d| !d.starts_with('~') && !d.ends_with(".*") && d.is_ascii()).map(str::to_ascii_lowercase),
                );
            }
        }
        out
    }

    /// `rules` with the exceptions on the hiding rules they lift: a rule for every site gains
    /// their sites as `unless-domain`; one lifted everywhere goes.
    fn apply(self, rules: Vec<CbRule>) -> Vec<CbRule> {
        rules
            .into_iter()
            .filter_map(|mut r| {
                if !matches!(r.action.typ, CbType::CssDisplayNone) || r.trigger.if_domain.is_some() {
                    return Some(r);
                }
                match r.action.selector.as_ref().and_then(|s| self.lifted.get(s)) {
                    None => Some(r),
                    Some(None) => None,
                    // Only sites unless-domain can't say (`~site`, `site.*`): the rule stays as it was.
                    Some(Some(sites)) if sites.is_empty() => Some(r),
                    Some(Some(sites)) => {
                        let unless = r.trigger.unless_domain.get_or_insert_with(Vec::new);
                        for d in sites {
                            if !unless.contains(d) {
                                unless.push(d.clone());
                            }
                        }
                        Some(r)
                    }
                }
            })
            .collect()
    }
}

fn split(mut rules: Vec<CbRule>, filters_used: usize, max: usize) -> RuleLists {
    // A site's hiding rule (`news.test##.promo`) applies to its subdomains too, as in uBlock;
    // WebKit only does that with a `*` in front (adblock-rust adds it for network rules only).
    for r in &mut rules {
        for d in [&mut r.trigger.if_domain, &mut r.trigger.unless_domain].into_iter().flatten().flatten() {
            if !d.starts_with('*') {
                d.insert(0, '*');
            }
        }
    }
    // adblock-rust orders them blocks first, then exceptions (ignore-previous-rules), the
    // first-party-document exception last; keep that order inside every part.
    let (exceptions, blocks): (Vec<CbRule>, Vec<CbRule>) =
        rules.into_iter().partition(|r| matches!(r.action.typ, CbType::IgnorePreviousRules));
    let mut out = RuleLists { rules: blocks.len() + exceptions.len(), exceptions: exceptions.len(), filters_used, ..Default::default() };
    let tail = serde_json::to_string(&exceptions).unwrap_or_else(|_| "[]".into());
    let tail = tail.trim_start_matches('[').trim_end_matches(']');
    for chunk in blocks.chunks(max.max(1)) {
        let mut json = serde_json::to_string(chunk).unwrap_or_else(|_| "[]".into());
        if !tail.is_empty() {
            json.pop(); // ]
            json.push(',');
            json.push_str(tail);
            json.push(']');
        }
        out.parts.push(json);
    }
    out
}

/// Writes `rule_lists(dir)` into `out` as `shield-1.json`, `shield-2.json`, … (older parts past
/// the new count removed) and `shield.json`, saying how many and when. Returns the parts written.
pub fn write_rule_lists(dir: &Path, out: &Path, max: usize) -> std::io::Result<RuleLists> {
    let lists = rule_lists(dir, max);
    std::fs::create_dir_all(out)?;
    for (i, json) in lists.parts.iter().enumerate() {
        let path = out.join(format!("shield-{}.json", i + 1));
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, json)?;
        std::fs::rename(&tmp, &path)?;
    }
    for i in lists.parts.len() + 1.. {
        if std::fs::remove_file(out.join(format!("shield-{i}.json"))).is_err() {
            break;
        }
    }
    let made = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let manifest = format!(
        "{{\"parts\":{},\"rules\":{},\"exceptions\":{},\"filters\":{},\"made\":{made}}}",
        lists.parts.len(),
        lists.rules,
        lists.exceptions,
        lists.filters_used
    );
    std::fs::write(out.join("shield.json"), manifest)?;
    Ok(lists)
}

/// Whether a filter line can matter to the WebKit engine: cosmetic rules, scriptlets, and the
/// exceptions that switch hiding off for a site. Network rules are WebKit's (rule lists).
fn cosmetic_line(l: &str) -> bool {
    if l.starts_with('!') || l.starts_with('[') {
        return false;
    }
    if l.starts_with("@@") {
        return ["generichide", "elemhide", "ghide", "ehide", "document"].iter().any(|o| l.contains(o));
    }
    l.contains("##") || l.contains("#@#") || l.contains("#?#") || l.contains("#@?#") || l.contains("#$#") || l.contains("#@$#")
}

/// Loads the shield for WebKit from `dir`: the cosmetic-only engine (from its cache unless
/// `rebuild`), the scriptlets, and the dangerous sites. Ad blocking off: no engine. Off the main
/// thread (a second or so when building).
pub fn load(dir: &Path, rebuild: bool) -> shield::Loaded {
    let mut out = shield::Loaded::default();
    let ads = shield::ads();
    let cache = dir.join(WEBKIT_CACHE);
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
        let Ok(text) = std::fs::read_to_string(dir.join(l.file)) else { continue };
        out.lists += 1;
        match l.kind {
            Kind::Block if ads && engine.is_none() => {
                let lines: Vec<&str> = text.lines().map(str::trim).filter(|l| cosmetic_line(l)).collect();
                set.add_filter_list(lines.join("\n"), parse_options(l));
            }
            Kind::Malware | Kind::Phishing => shield::add_danger(&mut danger, &text, l.kind),
            _ => {}
        }
    }
    let mut engine = if !ads {
        None
    } else {
        engine.or_else(|| {
            let e = Engine::new_with_filter_set(set);
            let tmp = dir.join(format!("{WEBKIT_CACHE}.tmp"));
            if std::fs::write(&tmp, e.serialize()).is_ok() {
                let _ = std::fs::rename(&tmp, &cache);
            }
            Some(e)
        })
    };
    if let Some(e) = engine.as_mut() {
        if let Some(res) = read_scriptlets(&dir.join(SCRIPTLETS)) {
            e.use_resources(res);
        }
    }
    out.dangerous = danger.len() as u32;
    shield::install(engine, danger);
    out
}

fn read_scriptlets(path: &Path) -> Option<Vec<Resource>> {
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

/// What to inject into a page at `url` before it runs (empty when there's nothing, or the shield
/// is off for its site), as JSON for the host's page script:
/// `{"css": "...", "procedural": [<adblock-rust procedural filters>], "scriptlets": "..."}`.
/// `css` is the site's hiding rules (also those WebKit's lists can't carry: `example.*`, non-ASCII,
/// `:style(...)`), `procedural` the rules that need the page's script (`:has-text`, `:upward`,
/// `:remove`, …), `scriptlets` the code to run in the page's own world.
pub fn page_resources(url: &str) -> String {
    if !shield::on_for(url) {
        return String::new();
    }
    let Some(res) = shield::with_engine(|e| e.url_cosmetic_resources(url)) else { return String::new() };
    let mut css: Vec<String> = Vec::new();
    let mut selectors: Vec<&String> = res.hide_selectors.iter().collect();
    selectors.sort();
    for chunk in selectors.chunks(200) {
        css.push(format!("{} {{ display: none !important; }}", chunk.iter().map(|s| s.as_str()).collect::<Vec<_>>().join(", ")));
    }
    let mut procedural = Vec::new();
    for p in &res.procedural_actions {
        match serde_json::from_str::<adblock::cosmetic_filter_cache::ProceduralOrActionFilter>(p).ok().and_then(|f| f.as_css()) {
            Some((sel, style)) => css.push(format!("{sel} {{ {style} }}")),
            None => procedural.push(p.as_str()),
        }
    }
    if css.is_empty() && procedural.is_empty() && res.injected_script.is_empty() {
        return String::new();
    }
    procedural.sort();
    format!(
        "{{\"css\":{},\"procedural\":[{}],\"scriptlets\":{}}}",
        serde_json::Value::String(css.join("\n")),
        procedural.join(","),
        serde_json::Value::String(res.injected_script)
    )
}

// --- C ABI (any thread) ---

use std::ffi::{CString, c_char};

use crate::shield::arg;

/// Writes the rule lists for the ad and tracker lists in `lists` into `out` (`shield-N.json` and
/// `shield.json`), at most `max` rules each (0: `MAX_RULES`). Returns the parts written (0 on
/// failure); `rules` (may be NULL) gets the rules in all. Seconds: off the main thread.
///
/// # Safety
/// `rules` is NULL or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_shield_webkit_rules(lists: *const c_char, out: *const c_char, max: u32, rules: *mut u32) -> u32 {
    let max = if max == 0 { MAX_RULES } else { max as usize };
    let Ok(l) = write_rule_lists(Path::new(arg(lists)), Path::new(arg(out)), max) else { return 0 };
    if !rules.is_null() {
        // SAFETY: as documented.
        unsafe { rules.write(l.rules as u32) };
    }
    l.parts.len() as u32
}

/// Loads the shield for WebKit from `dir` (see `load`; off the main thread). Returns the lists
/// found; `dangerous` (may be NULL) gets the number of dangerous hosts.
///
/// # Safety
/// `dangerous` is NULL or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsubasa_shield_webkit_load(dir: *const c_char, rebuild: u32, dangerous: *mut u32) -> u32 {
    let l = load(Path::new(arg(dir)), rebuild != 0);
    if !dangerous.is_null() {
        // SAFETY: as documented.
        unsafe { dangerous.write(l.dangerous) };
    }
    l.lists
}

/// What to inject into a page at `url` (see `page_resources`), JSON; NULL when nothing. Free it
/// with `tsubasa_shield_free`.
#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_shield_webkit_page(url: *const c_char) -> *mut c_char {
    let json = page_resources(arg(url));
    if json.is_empty() {
        return std::ptr::null_mut();
    }
    CString::new(json).map_or(std::ptr::null_mut(), CString::into_raw)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rule_lists_carry_blocks_hiding_and_exceptions_in_every_part() {
        let rules = "||ads.example^\n||tracker.test^$third-party\n/banner-ad.\n##.ad-slot\nnews.test##.promo\n@@||ads.example/ok.js\n";
        let one = rule_lists_from(rules, 1000);
        assert_eq!(one.parts.len(), 1);
        let v: Vec<serde_json::Value> = serde_json::from_str(&one.parts[0]).unwrap();
        let actions: Vec<&str> = v.iter().map(|r| r["action"]["type"].as_str().unwrap()).collect();
        assert!(actions.contains(&"block") && actions.contains(&"css-display-none") && actions.contains(&"ignore-previous-rules"));
        // Exceptions come after every block.
        let last_block = actions.iter().rposition(|a| *a != "ignore-previous-rules").unwrap();
        assert!(actions[..=last_block].iter().all(|a| *a != "ignore-previous-rules"));
        let site = v.iter().find(|r| r["action"]["selector"] == ".promo").unwrap();
        assert_eq!(site["trigger"]["if-domain"][0], "*news.test");

        // Split two blocks per part: each part ends with the same exceptions.
        let small = rule_lists_from(rules, 2);
        assert!(small.parts.len() >= 2);
        for p in &small.parts {
            let v: Vec<serde_json::Value> = serde_json::from_str(p).unwrap();
            let n_exc = v.iter().filter(|r| r["action"]["type"] == "ignore-previous-rules").count();
            assert_eq!(n_exc, small.exceptions);
            assert!(v.len() <= 2 + small.exceptions);
        }
    }

    #[test]
    fn hiding_exceptions_lift_their_rule_instead_of_hiding_everywhere() {
        let rules = "##.ad-box\nsite.test#@#.ad-box\nopen.test#@#style + div[class]\n##.gone\n#@#.gone\n~a.test##.keep\nb.test#@#.keep\n";
        let v: Vec<serde_json::Value> = serde_json::from_str(&rule_lists_from(rules, 1000).parts[0]).unwrap();
        let hides: Vec<&serde_json::Value> = v.iter().filter(|r| r["action"]["type"] == "css-display-none").collect();
        let sel = |s: &str| hides.iter().find(|r| r["action"]["selector"] == s).copied();
        // The exception alone makes no rule (it used to hide the selector on every other site).
        assert!(sel("style + div[class]").is_none());
        // It lifts the rule it answers on its site.
        assert_eq!(sel(".ad-box").unwrap()["trigger"]["unless-domain"], serde_json::json!(["*site.test"]));
        assert_eq!(sel(".keep").unwrap()["trigger"]["unless-domain"], serde_json::json!(["*a.test", "*b.test"]));
        // Lifted everywhere: gone.
        assert!(sel(".gone").is_none());
        assert_eq!(hides.len(), 2);
        // An exception only for sites unless-domain can't name leaves the rule alone (WebKit refuses
        // an empty unless-domain).
        let v: Vec<serde_json::Value> = serde_json::from_str(&rule_lists_from("##.x\nnews.*#@#.x\n", 1000).parts[0]).unwrap();
        let x = v.iter().find(|r| r["action"]["selector"] == ".x").unwrap();
        assert!(x["trigger"].get("unless-domain").is_none());
    }

    #[test]
    fn keeps_only_cosmetic_lines_for_the_webkit_engine() {
        assert!(cosmetic_line("##.ad"));
        assert!(cosmetic_line("example.com##+js(set-constant, a, 1)"));
        assert!(cosmetic_line("example.com#?#div:has-text(Sponsored)"));
        assert!(cosmetic_line("@@||example.com^$generichide"));
        assert!(!cosmetic_line("||ads.example^"));
        assert!(!cosmetic_line("@@||ads.example/ok.js"));
        assert!(!cosmetic_line("! comment ## not a rule"));
    }

    #[test]
    fn page_resources_give_site_css_procedural_rules_and_scriptlets() {
        let _turn = shield::TURN.lock().unwrap();
        let dir = std::env::temp_dir().join(format!("tsubasa-webkit-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("easylist.txt"),
            "||ads.example^\nnews.test##.promo\nnews.*##.entity-ad\nnews.test#?#div:has-text(Sponsored)\nnews.test##.box:style(height: 0 !important)\n",
        )
        .unwrap();
        std::fs::write(dir.join("ublock-filters.txt"), "news.test##+js(noop)\n").unwrap();
        let noop = base64_encode("function noop() { window.__tsubasaNoop = 1; }");
        std::fs::write(
            dir.join(SCRIPTLETS),
            // A scriptlet is application/javascript (a function); fn/javascript is only for what they depend on.
            format!("[{{\"name\":\"noop.js\",\"aliases\":[],\"kind\":{{\"mime\":\"application/javascript\"}},\"content\":\"{noop}\"}}]"),
        )
        .unwrap();
        std::fs::write(dir.join("phishing-army.txt"), "phish.test\n").unwrap();
        shield::set_on(true);
        shield::set_off_sites(&[]);
        let loaded = load(&dir, true);
        assert_eq!((loaded.lists, loaded.dangerous, loaded.cached), (3, 1, false));
        assert!(load(&dir, false).cached);

        let page = page_resources("https://news.test/story");
        let v: serde_json::Value = serde_json::from_str(&page).unwrap();
        let css = v["css"].as_str().unwrap();
        assert!(css.contains(".promo") && css.contains(".entity-ad") && css.contains("height: 0"), "{css}");
        assert_eq!(v["procedural"].as_array().unwrap().len(), 1, "{page}");
        assert!(v["scriptlets"].as_str().unwrap().contains("__tsubasaNoop"));
        assert_eq!(shield::danger_of("https://phish.test/login"), Danger::Phishing);
        assert!(page_resources("https://other.test/").is_empty());
        // Off for the site: nothing.
        shield::set_off_sites(&["news.test".to_string()]);
        assert!(page_resources("https://news.test/story").is_empty());
        shield::set_off_sites(&[]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn base64_encode(s: &str) -> String {
        const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let b = s.as_bytes();
        let mut out = String::new();
        for c in b.chunks(3) {
            let n = (u32::from(c[0]) << 16) | (u32::from(*c.get(1).unwrap_or(&0)) << 8) | u32::from(*c.get(2).unwrap_or(&0));
            for i in 0..4 {
                if i <= c.len() {
                    out.push(T[(n >> (18 - 6 * i) & 63) as usize] as char);
                } else {
                    out.push('=');
                }
            }
        }
        out
    }

    /// The real lists in $TSUBASA_SHIELD_LISTS: `cargo test -p tsubasa-core --release
    /// webkit_bench -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn webkit_bench() {
        let _turn = shield::TURN.lock().unwrap();
        let dir = std::path::PathBuf::from(std::env::var("TSUBASA_SHIELD_LISTS").expect("TSUBASA_SHIELD_LISTS"));
        let t = std::time::Instant::now();
        let lists = rule_lists(&dir, MAX_RULES);
        let bytes: usize = lists.parts.iter().map(String::len).sum();
        println!(
            "rule lists: {:?}, {} parts, {} rules ({} exceptions), {} filters, {} KB",
            t.elapsed(),
            lists.parts.len(),
            lists.rules,
            lists.exceptions,
            lists.filters_used,
            bytes / 1024
        );
        shield::set_on(true);
        let t = std::time::Instant::now();
        let l = load(&dir, true);
        println!("webkit engine: {:?} ({l:?}), cache {} KB", t.elapsed(), std::fs::metadata(dir.join(WEBKIT_CACHE)).unwrap().len() / 1024);
        let t = std::time::Instant::now();
        let l = load(&dir, false);
        println!("from cache: {:?} ({l:?})", t.elapsed());
        for u in ["https://www.youtube.com/watch?v=x", "https://www.theverge.com/", "https://www.google.com/search?q=x"] {
            let t = std::time::Instant::now();
            let r = page_resources(u);
            println!("  {u}: {:?}, {} bytes", t.elapsed(), r.len());
        }
    }
}
