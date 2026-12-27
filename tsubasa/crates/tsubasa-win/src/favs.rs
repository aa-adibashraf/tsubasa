//! Sites' icons, kept across launches (tsubasa_window.mm's keepFavicon): a page asleep since the last
//! run shows its site's own, not a letter, before it loads. A small PNG each, in the profile.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::hash::{Hash, Hasher};
use std::path::PathBuf;

use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;

use crate::sys;
use crate::win::State;

#[derive(Default)]
pub struct Favs {
    /// Each tab's: the site its icon came with, and which picture that was.
    of: HashMap<u64, (String, u64)>,
    /// By site: what's kept (None: looked, and there's none).
    kept: RefCell<HashMap<String, Option<ID2D1Bitmap1>>>,
    /// Written this run (once a site).
    saved: HashSet<String>,
}

/// The site an icon is filed under: the address's host without www., and its port when it has one
/// (each server on localhost is its own site).
fn site(url: &str) -> Option<String> {
    let rest = url.strip_prefix("https://").or_else(|| url.strip_prefix("http://"))?;
    let host = rest.split(['/', '?', '#']).next()?.rsplit('@').next()?.to_lowercase();
    let host = host.strip_prefix("www.").unwrap_or(&host);
    // (A name for a file: IPv6's colons and brackets too.)
    let name: String = host.chars().map(|c| if c.is_alphanumeric() || matches!(c, '.' | '-') { c } else { '_' }).collect();
    (!name.trim_matches(['.', '_']).is_empty()).then_some(name)
}

impl State {
    fn fav_folder(&self) -> Option<PathBuf> { self.prefs.folder().map(|f| f.join("Tsubasa Favicons")) }

    /// A page's icon: its own, or the one kept for its site.
    pub fn fav(&self, tab: u64) -> Option<ID2D1Bitmap1> {
        if let Some(b) = self.tabs.get(&tab).and_then(|t| t.favicon.clone()) {
            return Some(b);
        }
        let folder = self.fav_folder()?;
        let site = site(&self.pages.iter().chain(&self.all_pages).find(|p| p.id == tab)?.url)?;
        let mut kept = self.favs.kept.borrow_mut();
        kept.entry(site)
            .or_insert_with_key(|site| {
                let png = std::fs::read(folder.join(format!("{site}.png"))).ok()?;
                let (px, w, h) = sys::decode_bytes_bgra(&png, 64)?;
                self.g.bitmap(&px, w, h)
            })
            .clone()
    }

    /// A page's icon came: its site's from now on.
    pub fn fav_came(&mut self, tab: u64, bgra: &[u8], w: u32, h: u32, icon: Option<ID2D1Bitmap1>) {
        let Some(folder) = self.fav_folder() else { return };
        let Some(site) = self.core.pages(true).iter().find(|p| p.id == tab).and_then(|p| site(&p.url)) else { return };
        let mut hash = std::collections::hash_map::DefaultHasher::new();
        bgra.hash(&mut hash);
        let what = hash.finish();
        // Going from one site to another, the first one's icon is still there when the address has
        // changed: the same picture on another site isn't that site's.
        if self.favs.of.get(&tab).is_some_and(|(s, was)| *s != site && *was == what) {
            return;
        }
        self.favs.of.insert(tab, (site.clone(), what));
        if !self.favs.saved.insert(site.clone()) {
            return;
        }
        self.favs.kept.borrow_mut().insert(site.clone(), icon);
        let px = bgra.to_vec();
        std::thread::spawn(move || {
            if let Some(png) = sys::encode_image(&px, w, h, 32, None) {
                let _ = std::fs::create_dir_all(&folder);
                crate::prefs::write_whole(&folder.join(format!("{site}.png")), &png);
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::site;

    #[test]
    fn sites() {
        assert_eq!(site("https://www.example.com/a?b").as_deref(), Some("example.com"));
        assert_eq!(site("https://Example.com?x").as_deref(), Some("example.com"));
        assert_eq!(site("http://localhost:3000/").as_deref(), Some("localhost_3000"));
        assert_eq!(site("http://me:pw@host.dev/").as_deref(), Some("host.dev"));
        assert_eq!(site("http://[::1]:80/").as_deref(), Some("___1__80"));
        assert_eq!(site("https://../../x"), None);
        assert_eq!(site("about:blank"), None);
        assert_eq!(site("file:///C:/a.html"), None);
    }
}
