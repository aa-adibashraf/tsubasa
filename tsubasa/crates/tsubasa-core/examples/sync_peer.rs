//! A second device for trying sync without a second phone: a store, a model, the same core.
//!   sync_peer code                             a new pairing code
//!   sync_peer seed <store> <url>…              a device with these pages
//!   sync_peer message <store> <code> [<since> [<extra records>]]  {"blob", "latest"} of its changes, sealed
//!   sync_peer receive <store> <code> <blob>    merges a blob; prints what came and its pages
//!   sync_peer pages <store>                    its pages: space, uid, address
//!   sync_peer close <store> <url>              closes a page (a tombstone to send)
use tsubasa_core::state::{Command, Tsubasa, blank_page};
use tsubasa_core::{store, syncops};

fn load(path: &str) -> Tsubasa {
    let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
    if let Ok(Some(saved)) = store::load(path) {
        r.restore(saved);
    }
    // Plays the browser: every saved page gets a tab with its address back.
    let mut id = 1000;
    loop {
        let cmds = std::mem::take(&mut r.commands);
        if cmds.is_empty() {
            break;
        }
        for c in cmds {
            if let Command::Restore(u) = c {
                id += 1;
                r.add_tab(blank_page(id), true, false);
                r.page_mut(id).unwrap().url = u.clone();
                r.adopt_restored(id, &u);
                syncops::after_adopt(&mut r, id, Some(path));
            }
        }
    }
    r
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    match a.get(1).map(String::as_str) {
        Some("code") => println!("{}", syncops::code(&syncops::new_secret())),
        Some("seed") => {
            let mut r = Tsubasa::browser((1440.0, 900.0), 2.0);
            for (i, u) in a[3..].iter().enumerate() {
                let id = i as u64 + 1;
                r.add_tab(blank_page(id), true, id == 1);
                let p = r.page_mut(id).unwrap();
                p.url = u.clone();
                p.title = u.trim_start_matches("https://").trim_end_matches('/').to_string();
            }
            store::save(&r, &a[2]).unwrap();
        }
        Some("message") => {
            let s = syncops::secret_from_code(&a[3]).expect("a code");
            let k = syncops::keys(&s);
            let extra: Vec<serde_json::Value> = a.get(5).and_then(|e| serde_json::from_str(e).ok()).unwrap_or_default();
            match syncops::message(&a[2], &k.key, a.get(4).map_or("", String::as_str), "Mac (peer)", &extra) {
                Some((blob, latest)) => println!("{}", serde_json::json!({ "blob": blob, "latest": latest, "room": k.room, "token": k.token })),
                None => println!("{}", serde_json::json!({ "room": k.room, "token": k.token })),
            }
        }
        Some("receive") => {
            let s = syncops::secret_from_code(&a[3]).expect("a code");
            let mut r = load(&a[2]);
            let got = syncops::receive(&mut r, &a[2], &syncops::keys(&s).key, &a[4]);
            let mut id = 5000;
            for c in std::mem::take(&mut r.commands) {
                if let Command::Restore(u) = c {
                    id += 1;
                    r.add_tab(blank_page(id), true, false);
                    r.page_mut(id).unwrap().url = u.clone();
                    r.adopt_restored(id, &u);
                    syncops::after_adopt(&mut r, id, Some(&a[2]));
                }
            }
            store::save(&r, &a[2]).unwrap();
            println!("{got}");
        }
        Some("pages") => {
            let r = load(&a[2]);
            for s in &r.m.spaces {
                for p in &s.pages {
                    println!("{} {}\t{}\t{}{}", s.name, &s.uid[..8], p.url, if p.pinned { "pinned " } else { "" }, p.name);
                }
            }
        }
        Some("close") => {
            let mut r = load(&a[2]);
            let id = r.m.spaces.iter().flat_map(|s| &s.pages).find(|p| p.url == a[3]).map(|p| p.id).expect("that page");
            r.remove_tab(id);
            store::save(&r, &a[2]).unwrap();
        }
        _ => eprintln!("sync_peer seed|message|receive|pages|close …"),
    }
}
