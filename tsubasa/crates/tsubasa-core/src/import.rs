//! Arc's spaces, pinned tabs and favorites, into Tsubasa (the browser imports bookmarks and
//! history; Tsubasa's own model takes these).
//!
//! Arc keeps its sidebar in `~/Library/Application Support/Arc/StorableSidebar.json`:
//! `sidebar.containers[1]` has `spaces` and `items`, each a flat list alternating ids and objects.
//! A space names its pinned container (`containerIDs: ["pinned", <id>, "unpinned", <id>]`); items
//! form a tree by `parentID` / `childrenIds`: a tab (`data.tab.savedURL`, `savedTitle`) or a
//! folder (`data.list`, its `title`). `topAppsContainerIDs` names the favorites' container.
//!
//! Each Arc space becomes a Tsubasa space: its pinned tabs pinned pages, its pinned folders
//! folders (nested ones flattened into their top folder), all asleep until opened. Today's
//! (unpinned) tabs are left: Arc archives them itself. Favorites become ⌘T's pinned sites.

use std::collections::HashMap;

use serde_json::Value;

use crate::model::{Folder, Width};
use crate::state::{Command, Tsubasa};
use crate::store::SavedPage;

/// A page from Arc: its title and address.
#[derive(Clone, Debug, PartialEq)]
pub struct ArcTab {
    pub title: String,
    pub url: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ArcPinned {
    Tab(ArcTab),
    /// A folder's name and every tab inside it (nested folders flattened).
    Folder(String, Vec<ArcTab>),
}

#[derive(Clone, Debug, PartialEq)]
pub struct ArcSpace {
    pub name: String,
    pub pinned: Vec<ArcPinned>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ArcSidebar {
    pub spaces: Vec<ArcSpace>,
    pub favorites: Vec<ArcTab>,
}

/// The objects in one of Arc's alternating id/object lists.
fn objects(v: Option<&Value>) -> impl Iterator<Item = &serde_json::Map<String, Value>> {
    v.and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object)
}

fn tab_of(item: &serde_json::Map<String, Value>) -> Option<ArcTab> {
    let tab = item.get("data")?.get("tab")?;
    let url = tab.get("savedURL")?.as_str()?.to_string();
    if !(url.starts_with("http://") || url.starts_with("https://")) {
        return None;
    }
    let title = item
        .get("title")
        .and_then(Value::as_str)
        .filter(|t| !t.is_empty())
        .or_else(|| tab.get("savedTitle").and_then(Value::as_str))
        .unwrap_or("")
        .to_string();
    Some(ArcTab { title, url })
}

/// Reads Arc's sidebar. None if it isn't one.
pub fn parse_arc(json: &str) -> Option<ArcSidebar> {
    let root: Value = serde_json::from_str(json).ok()?;
    let containers = root.get("sidebar")?.get("containers")?.as_array()?;
    let c = containers.iter().find(|c| c.get("spaces").is_some() && c.get("items").is_some())?;
    let items: HashMap<&str, &serde_json::Map<String, Value>> =
        objects(c.get("items")).filter_map(|o| Some((o.get("id")?.as_str()?, o))).collect();
    let children = |id: &str| -> Vec<&serde_json::Map<String, Value>> {
        items
            .get(id)
            .and_then(|o| o.get("childrenIds"))
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|c| items.get(c.as_str()?).copied())
            .collect()
    };
    // Every tab under an item, depth first.
    fn tabs_under<'a>(
        item: &serde_json::Map<String, Value>,
        children: &dyn Fn(&str) -> Vec<&'a serde_json::Map<String, Value>>,
        out: &mut Vec<ArcTab>,
    ) {
        let Some(id) = item.get("id").and_then(Value::as_str) else { return };
        for c in children(id) {
            if let Some(t) = tab_of(c) {
                out.push(t);
            } else {
                tabs_under(c, children, out);
            }
        }
    }
    let mut out = ArcSidebar::default();
    for space in objects(c.get("spaces")) {
        let name = space.get("title").and_then(Value::as_str).filter(|t| !t.trim().is_empty()).unwrap_or("Arc").to_string();
        let ids: Vec<&str> = space.get("containerIDs").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).collect();
        let pinned_id = ids.windows(2).find(|w| w[0] == "pinned").map(|w| w[1]);
        let mut pinned = Vec::new();
        if let Some(pid) = pinned_id {
            for item in children(pid) {
                if let Some(t) = tab_of(item) {
                    pinned.push(ArcPinned::Tab(t));
                } else if item.get("data").and_then(|d| d.get("list")).is_some() {
                    let title = item.get("title").and_then(Value::as_str).filter(|t| !t.is_empty()).unwrap_or("Folder").to_string();
                    let mut tabs = Vec::new();
                    tabs_under(item, &children, &mut tabs);
                    if !tabs.is_empty() {
                        pinned.push(ArcPinned::Folder(title, tabs));
                    }
                }
            }
        }
        out.spaces.push(ArcSpace { name, pinned });
    }
    let favorites_ids: Vec<&str> = c.get("topAppsContainerIDs").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).collect();
    for id in favorites_ids {
        for item in children(id) {
            if let Some(t) = tab_of(item) {
                out.favorites.push(t);
            }
        }
    }
    Some(out)
}

/// What an import made.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Imported {
    pub spaces: usize,
    pub pages: usize,
    pub pins: usize,
}

impl Tsubasa {
    /// Makes Arc's spaces here (after Tsubasa's own) with their pinned tabs and folders, asleep;
    /// Arc's favorites become ⌘T's pinned sites (up to its nine, skipping ones already there).
    /// Spaces without pinned tabs come too (empty, to fill).
    pub fn import_arc(&mut self, arc: &ArcSidebar) -> Imported {
        let mut done = Imported::default();
        let now = crate::state::wall_clock();
        for space in &arc.spaces {
            let si = self.m.new_space(&space.name);
            done.spaces += 1;
            let mut ord = 0;
            let mut add = |me: &mut Tsubasa, t: &ArcTab, pinned: bool, folder: Option<u64>| {
                me.restoring.push(SavedPage {
                    space: si,
                    ord,
                    url: t.url.clone(),
                    title: t.title.clone(),
                    width: Width::Half,
                    pinned,
                    folder,
                    last_used: now,
                    focused: false,
                    asleep: true,
                    pin_url: if pinned { t.url.clone() } else { String::new() },
                    name: String::new(),
                    uid: crate::sync::uid(),
                    okey: None,
                });
                me.commands.push(Command::Restore(t.url.clone()));
                ord += 1;
            };
            for p in &space.pinned {
                match p {
                    ArcPinned::Tab(t) => {
                        add(self, t, true, None);
                        done.pages += 1;
                    }
                    ArcPinned::Folder(name, tabs) => {
                        let fid = self.m.id();
                        let folder = Folder { id: fid, uid: crate::sync::uid(), name: name.clone(), hue: crate::theme::new_folder_hue(fid), collapsed: false };
                        // Kept aside until its first page comes back (an empty folder isn't kept).
                        self.saved_folders.push((si, folder));
                        for t in tabs {
                            add(self, t, false, Some(fid));
                            done.pages += 1;
                        }
                    }
                }
            }
        }
        let pins = &mut self.m.settings.pins;
        for f in &arc.favorites {
            if pins.len() >= crate::panel::MAX_PINS {
                break;
            }
            if pins.iter().any(|p| p.url == f.url) {
                continue;
            }
            pins.push(crate::panel::Pin::new(&f.title, &f.url));
            done.pins += 1;
        }
        self.dirty = true;
        self.changed = true;
        done
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ARC: &str = r#"{"sidebar":{"containers":[{"global":{}},{
      "spaces":["s1",{"id":"s1","title":"Work","containerIDs":["pinned","p1","unpinned","u1"]},
                "s2",{"id":"s2","title":"","containerIDs":["unpinned","u2","pinned","p2"]}],
      "topAppsContainerIDs":["default",{"default":true},"top"],
      "items":[
        "top",{"id":"top","childrenIds":["fav1"]},
        "fav1",{"id":"fav1","parentID":"top","data":{"tab":{"savedURL":"https://mail.example.com/","savedTitle":"Mail"}}},
        "p1",{"id":"p1","childrenIds":["t1","f1","t9"],"data":{"itemContainer":{}}},
        "t1",{"id":"t1","parentID":"p1","title":"Docs (renamed)","data":{"tab":{"savedURL":"https://docs.example.com/","savedTitle":"Docs"}}},
        "f1",{"id":"f1","parentID":"p1","title":"Design","childrenIds":["t2","f2"],"data":{"list":{}}},
        "t2",{"id":"t2","parentID":"f1","data":{"tab":{"savedURL":"https://figma.com/file/1","savedTitle":"Figma"}}},
        "f2",{"id":"f2","parentID":"f1","title":"Inner","childrenIds":["t3"],"data":{"list":{}}},
        "t3",{"id":"t3","parentID":"f2","data":{"tab":{"savedURL":"https://dribbble.com/","savedTitle":"Dribbble"}}},
        "t9",{"id":"t9","parentID":"p1","data":{"tab":{"savedURL":"arc://settings","savedTitle":"Settings"}}},
        "u1",{"id":"u1","childrenIds":["t4"]},
        "t4",{"id":"t4","parentID":"u1","data":{"tab":{"savedURL":"https://news.example.com/","savedTitle":"Today"}}},
        "p2",{"id":"p2","childrenIds":[]}
      ]}]}}"#;

    #[test]
    fn reads_arcs_sidebar() {
        let arc = parse_arc(ARC).unwrap();
        assert_eq!(arc.spaces.len(), 2);
        let work = &arc.spaces[0];
        assert_eq!(work.name, "Work");
        // The renamed tab keeps Arc's name; the folder holds its nested folder's tab too; arc://
        // pages and today's tabs are left.
        assert_eq!(
            work.pinned,
            vec![
                ArcPinned::Tab(ArcTab { title: "Docs (renamed)".into(), url: "https://docs.example.com/".into() }),
                ArcPinned::Folder(
                    "Design".into(),
                    vec![
                        ArcTab { title: "Figma".into(), url: "https://figma.com/file/1".into() },
                        ArcTab { title: "Dribbble".into(), url: "https://dribbble.com/".into() },
                    ]
                ),
            ]
        );
        assert_eq!(arc.spaces[1].name, "Arc");
        assert!(arc.spaces[1].pinned.is_empty());
        assert_eq!(arc.favorites, vec![ArcTab { title: "Mail".into(), url: "https://mail.example.com/".into() }]);
        assert!(parse_arc("{}").is_none());
    }

    #[test]
    fn imports_spaces_asleep_with_folders_and_pins() {
        let mut r = Tsubasa::new(crate::sample::model((1440.0, 900.0)));
        let before = r.m.spaces.len();
        r.commands.clear();
        let done = r.import_arc(&parse_arc(ARC).unwrap());
        assert_eq!(done, Imported { spaces: 2, pages: 3, pins: 1 });
        assert_eq!(r.m.spaces.len(), before + 2);
        assert_eq!(r.m.spaces[before].name, "Work");
        // The browser is asked for each page; they come back asleep where they belong.
        assert_eq!(r.commands.iter().filter(|c| matches!(c, Command::Restore(_))).count(), 3);
        let docs = r.restoring.iter().find(|p| p.url == "https://docs.example.com/").unwrap();
        assert!(docs.pinned && docs.asleep && docs.space == before && docs.folder.is_none());
        let figma = r.restoring.iter().find(|p| p.url.contains("figma")).unwrap();
        let (_, folder) = r.saved_folders.iter().find(|(si, f)| *si == before && Some(f.id) == figma.folder).unwrap();
        assert_eq!(folder.name, "Design");
        assert!(r.m.settings.pins.iter().any(|p| p.url == "https://mail.example.com/"));
    }
}
