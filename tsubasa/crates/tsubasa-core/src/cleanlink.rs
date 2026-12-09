//! Links without their trackers: the query parameters sites and ad networks add to a link to follow
//! who shared it and where the click came from (`utm_source`, `fbclid`, YouTube's `si`, …). ⌘⇧C
//! copies the focused page's link with them taken out; everything else in the link stays as it was.

/// Parameters that only track, on any site.
const ANYWHERE: &[&str] = &[
    // Ads and click ids.
    "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "msclkid", "yclid", "twclid",
    "ttclid", "li_fat_id", "epik", "rdt_cid", "srsltid", "irclickid", "rb_clickid", "wickedid",
    // Mail and marketing tools.
    "mc_cid", "mc_eid", "mkt_tok", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking", "vero_id", "vero_conv",
    "oly_anon_id", "oly_enc_id", "s_cid", "sc_cid", "ml_subscriber", "ml_subscriber_hash",
    // Analytics hand-offs between sites.
    "_ga", "_gl", "_kx",
    // Instagram's share id.
    "igshid", "igsh",
];

/// Parameter name starts that only track.
const PREFIXES: &[&str] = &["utm_", "pk_", "mtm_", "hsa_", "oly_"];

/// Parameters that track on some sites only (elsewhere the same name can mean something).
const BY_SITE: &[(&[&str], &[&str])] = &[
    (&["youtube.com", "youtu.be"], &["si", "feature", "pp"]),
    (&["open.spotify.com"], &["si", "context", "nd", "dlsi"]),
    (&["x.com", "twitter.com"], &["s", "t", "ref_src", "ref_url"]),
    (&["linkedin.com"], &["trackingid", "refid", "lipi", "trk", "trkinfo", "originalsubdomain"]),
    (&["facebook.com"], &["mibextid", "__tn__", "__cft__", "rdid", "share_url"]),
    (&["instagram.com"], &["img_index"]),
    (&["tiktok.com"], &["_r", "_t", "is_from_webapp", "sender_device", "is_copy_url", "web_id"]),
    (&["reddit.com"], &["share_id", "rdt"]),
    (&["amazon."], &["ref", "ref_", "pd_rd_w", "pd_rd_wg", "pd_rd_r", "pd_rd_i", "pf_rd_p", "pf_rd_r", "pf_rd_s", "pf_rd_t", "pf_rd_i",
                     "pf_rd_m", "_encoding", "qid", "sr", "sprefix", "crid", "dib", "dib_tag", "content-id", "psc", "th"]),
    (&["aliexpress."], &["spm", "scm", "pvid", "algo_pvid", "algo_exp_id", "aff_platform", "sk", "aff_trace_key", "terminal_id"]),
    (&["bing.com"], &["form", "cvid", "ocid", "pc"]),
    (&["msn.com"], &["ocid", "cvid", "pc"]),
];

/// Whether `host` is `site` or under it (`site` ending in "." matches any of its countries:
/// "amazon." is amazon.com, amazon.co.uk, …).
fn on(host: &str, site: &str) -> bool {
    let host = host.strip_prefix("www.").unwrap_or(host);
    if let Some(stem) = site.strip_suffix('.') {
        return host.split('.').any(|label| label == stem);
    }
    host == site || host.ends_with(&format!(".{site}"))
}

fn tracks(host: &str, name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    ANYWHERE.contains(&name.as_str())
        || PREFIXES.iter().any(|p| name.starts_with(p))
        || BY_SITE.iter().any(|(sites, names)| names.contains(&name.as_str()) && sites.iter().any(|s| on(host, s)))
}

/// The link without its trackers, and how many parameters went. Only http(s) links are touched;
/// an Amazon product link also loses its `/ref=…` path part.
pub fn clean_link(url: &str) -> (String, usize) {
    let lower = url.to_ascii_lowercase();
    let Some(rest) = lower.strip_prefix("https://").or_else(|| lower.strip_prefix("http://")) else {
        return (url.to_string(), 0);
    };
    let host = rest.split(['/', '?', '#']).next().unwrap_or("").split('@').next_back().unwrap_or("");
    let host = host.split(':').next().unwrap_or("");
    let (before_hash, hash) = match url.find('#') {
        Some(i) => (&url[..i], &url[i..]),
        None => (url, ""),
    };
    let (path, query) = match before_hash.find('?') {
        Some(i) => (&before_hash[..i], Some(&before_hash[i + 1..])),
        None => (before_hash, None),
    };
    let mut removed = 0;
    let mut path = path.to_string();
    if on(host, "amazon.")
        && let Some(i) = path.find("/ref=")
    {
        path.truncate(i);
        removed += 1;
    }
    let mut kept = Vec::new();
    for part in query.unwrap_or("").split('&').filter(|p| !p.is_empty()) {
        let name = part.split('=').next().unwrap_or("");
        if tracks(host, name) {
            removed += 1;
        } else {
            kept.push(part);
        }
    }
    let mut out = path;
    if !kept.is_empty() {
        out.push('?');
        out.push_str(&kept.join("&"));
    } else if query.is_some() && removed == 0 {
        out.push('?');  // a bare "?" stays as it was
    }
    out.push_str(hash);
    (out, removed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trackers_go_and_the_rest_stays() {
        assert_eq!(
            clean_link("https://example.com/a?id=7&utm_source=news&utm_medium=email&fbclid=xyz#top"),
            ("https://example.com/a?id=7#top".to_string(), 3)
        );
        // All of them: no "?" left.
        assert_eq!(clean_link("https://example.com/?gclid=1&utm_campaign=x"), ("https://example.com/".to_string(), 2));
        // Nothing to take: the same link.
        assert_eq!(clean_link("https://example.com/search?q=si&page=2"), ("https://example.com/search?q=si&page=2".to_string(), 0));
        assert_eq!(clean_link("about:blank"), ("about:blank".to_string(), 0));
    }

    #[test]
    fn some_names_track_only_on_their_sites() {
        assert_eq!(clean_link("https://youtu.be/dQw4w9WgXcQ?si=abc&t=42"), ("https://youtu.be/dQw4w9WgXcQ?t=42".to_string(), 1));
        assert_eq!(
            clean_link("https://www.youtube.com/watch?v=dQw4w9WgXcQ&feature=shared&si=abc"),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ".to_string(), 2)
        );
        assert_eq!(clean_link("https://x.com/user/status/1?s=20&t=abc"), ("https://x.com/user/status/1".to_string(), 2));
        // `t` on another site is left alone.
        assert_eq!(clean_link("https://example.com/v?t=42").1, 0);
        assert_eq!(
            clean_link("https://www.amazon.co.uk/dp/B0CX/ref=sr_1_3?crid=2&keywords=mug&qid=17&sr=8-3"),
            ("https://www.amazon.co.uk/dp/B0CX?keywords=mug".to_string(), 4)
        );
    }
}
