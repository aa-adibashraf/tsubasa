//! What a tab in the bar shows for its page's title when every tab has one (Settings › Layout ›
//! Tab titles): the site's own name and counts like "(3)" come off. The macOS host's
//! `TsubasaTidyTitle` (tsubasa/host/tsubasa_titles.mm), rule for rule.

/// Letters and digits only, lower case: "Hacker News" and "hackernews" match.
fn squash(s: &str) -> String { s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect() }

/// The part of a host that names the site: en.wikipedia.org → wikipedia, github.com → github.
fn site_label(domain: &str) -> String {
    let parts: Vec<&str> = domain.split('.').collect();
    let n = parts.len();
    if n < 2 {
        return squash(domain);
    }
    let mut label = parts[n - 2];
    // co.uk, com.au…: one further in.
    if n >= 3 && label.len() <= 3 && parts[n - 1].len() == 2 {
        label = parts[n - 3];
    }
    squash(label)
}

fn is_site_name(part: &str, label: &str, domain: &str) -> bool {
    let p = squash(part);
    if p.is_empty() || (label.len() >= 3 && p == label) || p == squash(domain) {
        return true;
    }
    // "Wikipedia, the free encyclopedia": short and naming the site.
    label.len() >= 4 && part.split_whitespace().count() <= 4 && p.contains(label)
}

/// Unread counts that lead some titles: "(3) Inbox", "• Slack".
fn without_count(t: &str) -> &str {
    if let Some(rest) = t.strip_prefix('(') {
        if let Some(end) = rest.find(')') {
            let n = rest[..end].strip_suffix('+').unwrap_or(&rest[..end]);
            if !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()) {
                return rest[end + 1..].trim_start();
            }
        }
    }
    t.strip_prefix('•').or_else(|| t.strip_prefix('*')).map_or(t, str::trim_start)
}

/// The title's parts and the separators between them (" - ", " | ", " · "…).
fn split(t: &str) -> (Vec<String>, Vec<String>) {
    let (mut parts, mut between) = (vec![], vec![]);
    let (mut at, mut i) = (0, 0);
    let chars: Vec<char> = t.chars().collect();
    while i < chars.len() {
        if i > at && "-–—|·•".contains(chars[i]) && chars[i - 1].is_whitespace() && chars.get(i + 1).is_some_and(|c| c.is_whitespace()) {
            let (mut a, mut b) = (i, i + 1);
            while a > at && chars[a - 1].is_whitespace() {
                a -= 1;
            }
            while b < chars.len() && chars[b].is_whitespace() {
                b += 1;
            }
            parts.push(chars[at..a].iter().collect());
            between.push(chars[a..b].iter().collect());
            at = b;
            i = b;
        } else {
            i += 1;
        }
    }
    parts.push(chars[at..].iter().collect());
    (parts, between)
}

pub fn tidy(title: &str, domain: &str) -> String {
    let t = without_count(title.trim());
    if t.is_empty() {
        return title.to_string();
    }
    if domain.is_empty() {
        return t.to_string();
    }
    let host = domain.strip_prefix("www.").unwrap_or(domain);
    let label = site_label(host);
    let (mut parts, mut between) = split(t);
    // The site's own name comes off the end; off the front only when it's the name alone
    // ("GitHub - owner/repo", but not "Apple (UK) - Official Site").
    while parts.len() > 1 && is_site_name(&parts[parts.len() - 1], &label, host) {
        parts.pop();
        between.pop();
    }
    while parts.len() > 1 && [label.clone(), squash(host)].contains(&squash(&parts[0])) {
        parts.remove(0);
        between.remove(0);
    }
    let mut out = parts[0].clone();
    for (b, p) in between.iter().zip(&parts[1..]) {
        out.push_str(b);
        out.push_str(p);
    }
    if out.is_empty() { title.to_string() } else { out }
}

#[cfg(test)]
mod tests {
    use super::tidy;

    #[test]
    fn the_site_s_name_and_counts_come_off() {
        assert_eq!(tidy("Squircle - Wikipedia", "en.wikipedia.org"), "Squircle");
        assert_eq!(tidy("GitHub - owner/repo: a thing", "github.com"), "owner/repo: a thing");
        assert_eq!(tidy("(3) Inbox | Fastmail", "app.fastmail.com"), "Inbox");
        assert_eq!(tidy("Home - BBC News", "www.bbc.co.uk"), "Home - BBC News");
        assert_eq!(tidy("Apple (UK) - Official Site", "apple.com"), "Apple (UK) - Official Site");
        assert_eq!(tidy("A - B testing", "example.com"), "A - B testing");
        assert_eq!(tidy("Example", "example.com"), "Example");
        assert_eq!(tidy("(3)", "example.com"), "(3)");
    }
}
