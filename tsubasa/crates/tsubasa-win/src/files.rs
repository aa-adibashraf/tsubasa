//! Tsubasa's file picker (tsubasa_files.mm): when a page asks for a file, a panel like Search opens
//! instead of Windows' dialog. It lists likely files (Downloads, Desktop, recently used), finds
//! others as you type, previews the selected one, and hands over to Windows' dialog on Ctrl+Enter or
//! its button. Saves stay Windows'.
//!
//! Folders: a bar under the field has the places (Home, Desktop, Documents, Downloads, OneDrive, the
//! disks); in a folder it's the path, each part a button. Enter or → (or a double click) goes into the
//! selected folder; ← or Backspace in an empty field, or Alt+↑, goes up. Typing filters the folder
//! (then looks inside it); a typed path (C:\… or ~\…) lists that folder.
//!
//! The disk is only read on two threads of its own: one for lists, one for pictures.

use std::collections::{HashMap, HashSet, VecDeque};
use std::os::windows::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use windows::Win32::Foundation::SIZE;
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap1;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Storage::FileSystem::*;
use windows::Win32::System::Com::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Shell::*;
use windows::core::{GUID, HSTRING, Interface};

use crate::gfx::{Align, C, Font, R};
use crate::sys;
use crate::ui;
use crate::win::{Focus, Hit, Out, State};

const FIELD: &str = "files/q";
const RADIUS: f32 = 34.0;
const INPUT_H: f32 = 62.0;
const CRUMB_H: f32 = 34.0;
const ROW_H: f32 = 44.0;
const GROUP_H: f32 = 28.0;
const FOOTER_H: f32 = 54.0;
const PREVIEW_W: f32 = 300.0;
/// A folder lists this many at most.
const FOLDER_MAX: usize = 600;
const ACCENT: C = C(0.36, 0.51, 1.0, 1.0);

#[derive(Clone, Debug, PartialEq)]
struct Item {
    path: PathBuf,
    group: String,
    /// When it last changed, or was last used.
    at: f64,
    size: u64,
    folder: bool,
}

impl Item {
    fn name(&self) -> String { self.path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| self.path.display().to_string()) }
}

/// What the page takes: extensions in lower case without dots (none: anything).
type Kinds = Arc<HashSet<String>>;

fn takes(kinds: &Kinds, p: &Path) -> bool {
    let ext = p.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    // A shortcut isn't the file it leads to.
    if kinds.is_empty() { ext != "lnk" && ext != "url" } else { kinds.contains(&ext) }
}

fn same(a: &Path, b: &Path) -> bool { a.as_os_str().to_string_lossy().trim_end_matches('\\').eq_ignore_ascii_case(b.as_os_str().to_string_lossy().trim_end_matches('\\')) }

// --- Reading the disk (its own threads) ---

enum Job {
    Places,
    Likely(Kinds),
    Folder(PathBuf, Kinds),
    /// Files whose name has these words, in these folders and those inside them.
    Find(String, Vec<PathBuf>, String, Kinds),
}

enum Done {
    Places(Vec<(String, char, PathBuf)>),
    /// The items, and whether there may be more.
    Items(Vec<Item>, bool),
    /// A small icon or the preview's picture, by its key.
    Picture(String, Option<crate::extras::Pixels>),
    /// The selected file's kind ("PDF document").
    Kind(PathBuf, String),
}

fn test_dir() -> Option<PathBuf> { std::env::var_os("TSUBASA_FILES_DIR").map(PathBuf::from) }

fn known(id: &GUID) -> Option<PathBuf> {
    unsafe {
        let p = SHGetKnownFolderPath(id, KF_FLAG_DEFAULT, None).ok()?;
        let s = p.to_string().ok();
        CoTaskMemFree(Some(p.0 as *const _));
        s.map(PathBuf::from)
    }
}

fn places() -> Vec<(String, char, PathBuf)> {
    if let Some(t) = test_dir() {
        return vec![("Test".into(), '\u{E8B7}', t)];
    }
    let mut out = vec![];
    for (id, name, glyph) in [
        (&FOLDERID_Profile, "Home", '\u{E80F}'),
        (&FOLDERID_Desktop, "Desktop", '\u{E7F4}'),
        (&FOLDERID_Documents, "Documents", '\u{E8A5}'),
        (&FOLDERID_Downloads, "Downloads", '\u{E896}'),
        (&FOLDERID_SkyDrive, "OneDrive", '\u{E753}'),
    ] {
        if let Some(p) = known(id).filter(|p| p.is_dir()) {
            out.push((name.to_string(), glyph, p));
        }
    }
    let drives = unsafe { GetLogicalDrives() };
    for i in 0..26 {
        if drives & (1 << i) == 0 {
            continue;
        }
        let root = format!("{}:\\", (b'A' + i as u8) as char);
        let kind = unsafe { GetDriveTypeW(&HSTRING::from(root.as_str())) };
        // 2 removable, 3 fixed, 4 network. A reader with nothing in it isn't somewhere to go.
        let mut name = [0u16; 64];
        let ready = unsafe { GetVolumeInformationW(&HSTRING::from(root.as_str()), Some(&mut name), None, None, None, None) }.is_ok();
        if !(2..=4).contains(&kind) || !ready {
            continue;
        }
        let label = sys::from_wide(&name);
        let title = if label.is_empty() { format!("{}:", &root[..1]) } else { format!("{label} ({}:)", &root[..1]) };
        out.push((title, if kind == 2 { '\u{E88E}' } else { '\u{EDA2}' }, PathBuf::from(root)));
    }
    out
}

fn since(m: &std::fs::Metadata) -> f64 { m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0.0, |d| d.as_secs_f64()) }

/// What's in a folder that isn't hidden.
fn read(dir: &Path) -> Vec<(PathBuf, std::fs::Metadata)> {
    let Ok(all) = std::fs::read_dir(dir) else { return vec![] };
    all.flatten()
        .filter(|e| !e.file_name().to_string_lossy().starts_with('.'))
        .filter_map(|e| Some((e.path(), e.metadata().ok()?)))
        .filter(|(_, m)| m.file_attributes() & (FILE_ATTRIBUTE_HIDDEN.0 | FILE_ATTRIBUTE_SYSTEM.0) == 0)
        .collect()
}

/// A folder's: its folders, then the files the page takes, each by name as Explorer orders them.
fn folder(dir: &Path, kinds: &Kinds) -> Vec<Item> {
    let mut items: Vec<Item> = read(dir)
        .into_iter()
        .filter(|(p, m)| m.is_dir() || takes(kinds, p))
        .map(|(path, m)| Item { group: if m.is_dir() { "Folders" } else { "Files" }.into(), at: since(&m), size: m.len(), folder: m.is_dir(), path })
        .collect();
    items.sort_by(|a, b| b.folder.cmp(&a.folder).then_with(|| unsafe { StrCmpLogicalW(&HSTRING::from(a.name()), &HSTRING::from(b.name())) }.cmp(&0)));
    items.truncate(FOLDER_MAX);
    items
}

fn newest(dir: &Path, group: &str, limit: usize, kinds: &Kinds) -> Vec<Item> {
    let mut items: Vec<Item> = read(dir)
        .into_iter()
        .filter(|(p, m)| m.is_file() && takes(kinds, p))
        .map(|(path, m)| Item { path, group: group.into(), at: since(&m), size: m.len(), folder: false })
        .collect();
    items.sort_by(|a, b| b.at.total_cmp(&a.at));
    items.truncate(limit);
    items
}

/// Where a shortcut leads, as it says (nothing is looked for if it isn't there any more).
fn target(link: &Path) -> Option<PathBuf> {
    unsafe {
        let l: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER).ok()?;
        l.cast::<IPersistFile>().ok()?.Load(&HSTRING::from(link), STGM_READ).ok()?;
        let mut buf = [0u16; 1024];
        l.GetPath(&mut buf, std::ptr::null_mut(), 0).ok()?;
        let p = sys::from_wide(&buf);
        // (Another computer's may take a minute to say it isn't there.)
        (!p.is_empty() && !p.starts_with(r"\\")).then(|| PathBuf::from(p))
    }
}

/// Files used lately, from what Windows remembers of them.
fn recent(have: &[Item], kinds: &Kinds) -> Vec<Item> {
    let Some(dir) = known(&FOLDERID_Recent) else { return vec![] };
    let mut links: Vec<(PathBuf, f64)> = std::fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| Some((e.path(), since(&e.metadata().ok()?)))).filter(|(p, _)| p.extension().is_some_and(|e| e.eq_ignore_ascii_case("lnk"))).collect();
    links.sort_by(|a, b| b.1.total_cmp(&a.1));
    let mut out: Vec<Item> = vec![];
    for (link, at) in links.into_iter().take(120) {
        let Some(path) = target(&link).filter(|p| takes(kinds, p)) else { continue };
        if have.iter().chain(&out).any(|i| same(&i.path, &path)) {
            continue;
        }
        let Some(m) = std::fs::metadata(&path).ok().filter(|m| m.is_file()) else { continue };
        out.push(Item { path, group: "Recently used".into(), at, size: m.len(), folder: false });
        if out.len() == 20 {
            break;
        }
    }
    out
}

fn likely(kinds: &Kinds, tell: &dyn Fn(Vec<Item>, bool)) {
    if let Some(t) = test_dir() {
        return tell(newest(&t, "Downloads", 30, kinds), false);
    }
    let mut items = vec![];
    if let Some(d) = known(&FOLDERID_Downloads) {
        items.extend(newest(&d, "Downloads", 12, kinds));
    }
    if let Some(d) = known(&FOLDERID_Desktop) {
        items.extend(newest(&d, "Desktop", 8, kinds));
    }
    tell(items.clone(), true);
    let r = recent(&items, kinds);
    items.extend(r);
    tell(items, false);
}

fn matches(name: &str, words: &str) -> bool {
    let name = name.to_lowercase();
    words.to_lowercase().split_whitespace().all(|w| name.contains(w))
}

/// Looks through folders, the nearest first, for a few seconds at most.
fn find(words: &str, roots: &[PathBuf], group: &str, kinds: &Kinds, stale: &dyn Fn() -> bool, tell: &dyn Fn(Vec<Item>, bool)) {
    let began = Instant::now();
    let mut told = Instant::now();
    let mut items: Vec<Item> = vec![];
    let mut dirs: VecDeque<PathBuf> = roots.iter().cloned().collect();
    let mut seen: HashSet<String> = HashSet::new();
    while let Some(dir) = dirs.pop_front() {
        if stale() {
            return;
        }
        if items.len() >= 60 || began.elapsed() > Duration::from_secs(8) {
            break;
        }
        if !seen.insert(dir.to_string_lossy().to_lowercase()) {
            continue;
        }
        for (path, m) in read(&dir) {
            let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            // A link to a folder may lead back to where it is.
            if m.is_dir() && m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT.0 == 0 && !["AppData", "node_modules", "$RECYCLE.BIN", "Windows"].contains(&name.as_str()) {
                dirs.push_back(path);
            } else if m.is_file() && takes(kinds, &path) && matches(&name, words) {
                items.push(Item { path, group: group.into(), at: since(&m), size: m.len(), folder: false });
            }
        }
        if told.elapsed() > Duration::from_millis(250) && !items.is_empty() {
            tell(items.clone(), true);
            told = Instant::now();
        }
    }
    tell(items, false);
}

/// A file's picture (or its kind's icon) from the shell: premultiplied BGRA.
fn shell_picture(p: &Path, w: i32, h: i32, icon: bool) -> Option<crate::extras::Pixels> {
    unsafe {
        let item: IShellItemImageFactory = SHCreateItemFromParsingName(&HSTRING::from(p), None).ok()?;
        let bmp = item.GetImage(SIZE { cx: w, cy: h }, if icon { SIIGBF_ICONONLY } else { SIIGBF_RESIZETOFIT }).ok()?;
        let mut b = BITMAP::default();
        let got = GetObjectW(bmp.into(), size_of::<BITMAP>() as i32, Some(&mut b as *mut _ as *mut _));
        let (bw, bh) = (b.bmWidth, b.bmHeight);
        let mut out = None;
        if got != 0 && bw > 0 && bh > 0 {
            let mut px = vec![0u8; (bw * bh * 4) as usize];
            let mut info = BITMAPINFO { bmiHeader: BITMAPINFOHEADER { biSize: size_of::<BITMAPINFOHEADER>() as u32, biWidth: bw, biHeight: -bh, biPlanes: 1, biBitCount: 32, ..Default::default() }, ..Default::default() };
            let dc = GetDC(None);
            if GetDIBits(dc, bmp, 0, bh as u32, Some(px.as_mut_ptr() as *mut _), &mut info, DIB_RGB_COLORS) > 0 {
                // A picture with nothing in its alpha is opaque; one that isn't premultiplied is made so.
                if px.chunks_exact(4).all(|c| c[3] == 0) {
                    px.chunks_exact_mut(4).for_each(|c| c[3] = 255);
                } else if px.chunks_exact(4).any(|c| c[0].max(c[1]).max(c[2]) > c[3]) {
                    for c in px.chunks_exact_mut(4) {
                        let a = c[3] as u32;
                        c[..3].iter_mut().for_each(|v| *v = (*v as u32 * a / 255) as u8);
                    }
                }
                out = Some((px, bw as u32, bh as u32));
            }
            ReleaseDC(None, dc);
        }
        let _ = DeleteObject(bmp.into());
        out
    }
}

fn kind_of(p: &Path) -> String {
    let mut info = SHFILEINFOW::default();
    unsafe { SHGetFileInfoW(&HSTRING::from(p), FILE_ATTRIBUTE_NORMAL, Some(&mut info), size_of::<SHFILEINFOW>() as u32, SHGFI_TYPENAME) };
    sys::from_wide(&info.szTypeName)
}

/// Most files of a kind look the same small; programs and shortcuts have icons of their own.
fn icon_key(i: &Item) -> String {
    let ext = i.path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    if i.folder {
        "folder".into()
    } else if matches!(ext.as_str(), "exe" | "ico" | "lnk" | "scr" | "cur" | "url") {
        format!("icon/{}", i.path.display())
    } else {
        format!("ext/{ext}")
    }
}

struct Threads {
    lists: Sender<(u64, Job)>,
    pictures: Sender<(String, PathBuf, i32, i32)>,
    done: Receiver<(u64, Done)>,
    /// The question whose answer still matters.
    now: Arc<AtomicU64>,
}

impl Threads {
    fn new() -> Threads {
        let (lists, jobs) = channel::<(u64, Job)>();
        let (pictures, wanted) = channel::<(String, PathBuf, i32, i32)>();
        let (tell, done) = channel();
        let now = Arc::new(AtomicU64::new(0));
        let (current, tell2) = (now.clone(), tell.clone());
        std::thread::spawn(move || {
            unsafe {
                let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
            }
            for (turn, job) in jobs {
                let stale = || current.load(Ordering::Relaxed) != turn;
                let items = |items, more| {
                    let _ = tell.send((turn, Done::Items(items, more)));
                };
                match job {
                    Job::Places => {
                        let _ = tell.send((turn, Done::Places(places())));
                    }
                    _ if stale() => {}
                    Job::Likely(kinds) => likely(&kinds, &items),
                    Job::Folder(dir, kinds) => items(folder(&dir, &kinds), false),
                    Job::Find(words, roots, group, kinds) => find(&words, &roots, &group, &kinds, &stale, &items),
                }
            }
        });
        std::thread::spawn(move || {
            unsafe {
                let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
            }
            while let Ok(mut next) = wanted.recv() {
                // The selected file's picture and kind: only the latest one's.
                let mut icons = vec![];
                loop {
                    if !next.0.starts_with("big/") {
                        icons.push(next);
                        break;
                    }
                    match wanted.try_recv() {
                        Ok(n) if n.0.starts_with("big/") => next = n,
                        Ok(n) => {
                            icons.push(n);
                        }
                        Err(_) => {
                            icons.push(next);
                            break;
                        }
                    }
                }
                for (key, path, w, h) in icons {
                    let big = key.starts_with("big/");
                    let _ = tell2.send((0, Done::Picture(key, shell_picture(&path, w, h, !big))));
                    if big {
                        let kind = kind_of(&path);
                        let _ = tell2.send((0, Done::Kind(path, kind)));
                    }
                }
            }
        });
        Threads { lists, pictures, done, now }
    }
}

// --- The picker ---

pub struct Files {
    id: i64,
    opened: Instant,
    closing: Option<Instant>,
    asked_kinds: Kinds,
    /// The page would take any file too: its kinds can be switched off.
    any_too: bool,
    any: bool,
    multiple: bool,
    title: String,
    places: Vec<(String, char, PathBuf)>,
    /// Where: none, the likely files; else this folder.
    dir: Option<PathBuf>,
    /// A typed path's folder, listed without going there, and what its names start with.
    typed: Option<(PathBuf, String)>,
    /// What `dir` (or none) has, all of it.
    base: Vec<Item>,
    found: Vec<Item>,
    items: Vec<Item>,
    /// The folder just left, selected when its parent is listed.
    left: Option<PathBuf>,
    sel: usize,
    reveal: bool,
    checked: Vec<Item>,
    turn: u64,
    busy: bool,
    finding: bool,
    icons: HashMap<String, Option<ID2D1Bitmap1>>,
    big: Option<(PathBuf, Option<ID2D1Bitmap1>)>,
    kind: Option<(PathBuf, String)>,
    clicked: Option<(usize, Instant)>,
    pointer: (f32, f32),
    threads: Threads,
}

fn size_words(n: u64) -> String {
    let n = n as f64;
    match n {
        n if n < 1000.0 => format!("{n:.0} bytes"),
        n if n < 1e6 => format!("{:.0} KB", n / 1e3),
        n if n < 1e9 => format!("{:.1} MB", n / 1e6),
        n => format!("{:.2} GB", n / 1e9),
    }
}

fn ago(at: f64) -> String {
    let s = sys::now() - at;
    let day = |d: f64| sys::same_day(&sys::local(at), &sys::local(sys::now() - d));
    if at <= 0.0 {
        String::new()
    } else if s < 60.0 {
        "just now".into()
    } else if s < 3600.0 {
        format!("{} min ago", (s / 60.0) as u32)
    } else if day(0.0) {
        format!("{} h ago", (s / 3600.0) as u32)
    } else if day(86400.0) {
        "yesterday".into()
    } else if sys::local(at).wYear == sys::local(sys::now()).wYear {
        sys::date_words(&sys::local(at), "d MMM")
    } else {
        sys::date_words(&sys::local(at), "d MMM yyyy")
    }
}

/// A folder as said: "~\Downloads".
fn short(p: &Path) -> String {
    let s = p.display().to_string();
    match std::env::var("USERPROFILE") {
        Ok(h) if s.len() >= h.len() && s.is_char_boundary(h.len()) && s[..h.len()].eq_ignore_ascii_case(&h) => format!("~{}", &s[h.len()..]),
        _ => s,
    }
}

/// A typed path: the folder it's in, and what comes after its last slash.
fn typed_path(text: &str) -> Option<(PathBuf, String)> {
    let t = text.trim().trim_matches('"').replace('/', "\\");
    let full = if let Some(rest) = t.strip_prefix('~') {
        format!("{}{}", std::env::var("USERPROFILE").ok()?, if rest.is_empty() { "\\" } else { rest })
    } else if t.len() >= 2 && t.as_bytes()[0].is_ascii_alphabetic() && t.as_bytes()[1] == b':' {
        if t.len() == 2 { format!("{t}\\") } else { t }
    } else {
        return None;
    };
    let (dir, rest) = full.rsplit_once('\\')?;
    Some((PathBuf::from(format!("{dir}\\")), rest.to_string()))
}

impl Files {
    fn kinds(&self) -> Kinds { if self.any { Default::default() } else { self.asked_kinds.clone() } }

    fn kinds_text(&self) -> String {
        if self.any || self.asked_kinds.is_empty() {
            return if self.multiple { "Any files" } else { "Any file" }.into();
        }
        let mut all: Vec<&String> = self.asked_kinds.iter().collect();
        all.sort();
        let mut said: Vec<String> = all.iter().take(5).map(|e| format!(".{e}")).collect();
        if all.len() > 5 {
            said.push("\u{2026}".into());
        }
        said.join(" ")
    }

    fn name_of(&self, p: &Path) -> String {
        self.places.iter().find(|x| same(&x.2, p)).map(|x| x.0.clone()).unwrap_or_else(|| p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| p.display().to_string()))
    }

    fn send(&mut self, job: Job) {
        self.turn += 1;
        self.busy = true;
        self.threads.now.store(self.turn, Ordering::Relaxed);
        let _ = self.threads.lists.send((self.turn, job));
    }

    /// The list from what's known: the folder's (or likely) files that match, then what was found.
    fn relist(&mut self, words: &str) {
        let was = self.items.get(self.sel).map(|i| i.path.clone());
        let words = words.trim();
        self.items = if let Some((_, rest)) = &self.typed {
            let rest = rest.to_lowercase();
            self.found.iter().filter(|i| i.name().to_lowercase().starts_with(&rest)).cloned().collect()
        } else if words.is_empty() {
            self.base.clone()
        } else {
            let mut v: Vec<Item> = self.base.iter().filter(|i| matches(&i.name(), words)).cloned().collect();
            for f in &self.found {
                if !v.iter().any(|i| same(&i.path, &f.path)) {
                    v.push(f.clone());
                }
            }
            v
        };
        let to = self.left.take().or(was);
        self.sel = to.and_then(|p| self.items.iter().position(|i| same(&i.path, &p))).unwrap_or(0);
        self.reveal = true;
    }
}

impl State {
    pub fn files_shown(&self) -> bool { self.files.as_ref().is_some_and(|f| f.closing.is_none()) }

    /// The browser can ask from now on.
    pub fn files_ready(&mut self) { self.ask_host("pick", 0, json!({"ready": true})); }

    /// A page asks for files, or doesn't any more.
    pub fn files_asked(&mut self, v: &Value) {
        let id = v["id"].as_i64().unwrap_or(0);
        if v["close"] == true {
            if self.files.as_ref().is_some_and(|f| f.id == id) {
                self.files_away();
            }
            return;
        }
        // Asked again while one is open: that one is cancelled.
        if self.files_shown() {
            self.files_finish(json!({}));
        }
        let kinds: HashSet<String> = v["extensions"].as_array().into_iter().flatten().filter_map(Value::as_str).map(|e| e.trim_matches(['.', '*', ' ']).to_lowercase()).filter(|e| !e.is_empty()).collect();
        self.close_pop();
        self.overview = false;
        self.switcher = None;
        if self.panel.open {
            self.core.panel_close();
        }
        let f = Files {
            id,
            opened: Instant::now(),
            closing: None,
            any_too: v["all"] == true && !kinds.is_empty(),
            asked_kinds: Arc::new(kinds),
            any: false,
            multiple: v["multiple"] == true,
            title: v["title"].as_str().unwrap_or("").into(),
            places: vec![],
            dir: None,
            typed: None,
            base: vec![],
            found: vec![],
            items: vec![],
            left: None,
            sel: 0,
            reveal: false,
            checked: vec![],
            turn: 0,
            busy: true,
            finding: false,
            icons: HashMap::new(),
            big: None,
            kind: None,
            clicked: None,
            pointer: self.pointer,
            threads: Threads::new(),
        };
        let _ = f.threads.lists.send((0, Job::Places));
        self.files = Some(Box::new(f));
        self.ui.set_text(FIELD, "");
        self.files_go(None);
        self.ui_focus(ui::key(FIELD));
        self.files_listen(id);
    }

    /// What the threads say, while the picker is there.
    fn files_listen(&mut self, id: i64) {
        self.after(0.03, move |st| {
            if st.files.as_ref().is_some_and(|f| f.id == id && f.closing.is_none()) {
                st.files_heard();
                st.files_listen(id);
            }
        });
    }

    fn files_heard(&mut self) {
        let words = self.ui.text(FIELD);
        loop {
            let Some(f) = self.files.as_mut() else { return };
            let Ok((turn, done)) = f.threads.done.try_recv() else { return };
            match done {
                Done::Places(p) => f.places = p,
                Done::Items(items, more) if turn == f.turn => {
                    f.busy = more;
                    if f.finding || f.typed.is_some() { f.found = items } else { f.base = items }
                    f.relist(&words);
                }
                Done::Items(..) => {}
                Done::Kind(p, k) => f.kind = Some((p, k)),
                Done::Picture(key, px) => {
                    let b = px.and_then(|(px, w, h)| self.g.bitmap(&px, w, h));
                    let Some(f) = self.files.as_mut() else { return };
                    match key.strip_prefix("big/") {
                        Some(p) => f.big = Some((PathBuf::from(p), b)),
                        None => drop(f.icons.insert(key, b)),
                    }
                }
            }
        }
    }

    /// Into a folder, or back to the likely files.
    fn files_go(&mut self, dir: Option<PathBuf>) {
        self.ui.set_text(FIELD, "");
        self.ui.scroll.remove(&ui::key("files/list"));
        let Some(f) = self.files.as_mut() else { return };
        let from = std::mem::replace(&mut f.dir, dir);
        f.left = from.filter(|p| f.dir.as_ref().is_some_and(|d| p.starts_with(d)));
        (f.typed, f.finding) = (None, false);
        (f.base, f.found, f.items, f.sel, f.clicked) = (vec![], vec![], vec![], 0, None);
        let kinds = f.kinds();
        f.send(match &f.dir {
            Some(d) => Job::Folder(d.clone(), kinds),
            None => Job::Likely(kinds),
        });
    }

    fn files_up(&mut self) {
        let Some(d) = self.files.as_ref().and_then(|f| f.dir.clone()) else { return };
        self.files_go(d.parent().map(Path::to_path_buf));
    }

    fn files_enter(&mut self) -> bool {
        let Some(d) = self.files.as_ref().and_then(|f| f.items.get(f.sel)).filter(|i| i.folder).map(|i| i.path.clone()) else { return false };
        self.files_go(Some(d));
        true
    }

    fn files_typed(&mut self, text: String) {
        let Some(f) = self.files.as_mut() else { return };
        let words = text.trim().to_string();
        let was = f.typed.take();
        if let Some((dir, rest)) = typed_path(&words) {
            let listed = was.is_some_and(|(d, _)| same(&d, &dir));
            f.finding = false;
            f.typed = Some((dir.clone(), rest));
            if !listed {
                f.found.clear();
                let kinds = f.kinds();
                f.send(Job::Folder(dir, kinds));
            }
            return f.relist(&words);
        }
        f.found.clear();
        f.finding = !words.is_empty();
        f.relist(&words);
        // (What was being looked for doesn't matter any more.)
        f.turn += 1;
        f.threads.now.store(f.turn, Ordering::Relaxed);
        f.busy = f.finding;
        if !f.finding {
            // The likely files (or the folder) may not have been read to the end.
            let kinds = f.kinds();
            let job = f.dir.clone().map_or(Job::Likely(kinds.clone()), |d| Job::Folder(d, kinds));
            return f.send(job);
        }
        let (id, turn) = (f.id, f.turn);
        self.after(0.18, move |st| {
            let Some(f) = st.files.as_mut().filter(|f| f.id == id && f.turn == turn) else { return };
            let (roots, group) = match &f.dir {
                Some(d) => (vec![d.clone()], format!("Inside {}", f.name_of(d))),
                // The places people keep files first, then the rest of their folder.
                None => {
                    let order = ["Downloads", "Desktop", "Documents", "OneDrive", "Home", "Test"];
                    (order.iter().filter_map(|n| f.places.iter().find(|p| p.0 == *n)).map(|p| p.2.clone()).collect(), "On this PC".to_string())
                }
            };
            let kinds = f.kinds();
            f.send(Job::Find(words.clone(), roots, group, kinds));
        });
    }

    fn files_toggle_any(&mut self) {
        let Some(f) = self.files.as_mut().filter(|f| f.any_too) else { return };
        f.any = !f.any;
        let (dir, words) = (f.dir.clone(), self.ui.text(FIELD));
        self.files_go(dir);
        if !words.is_empty() {
            self.ui.set_text(FIELD, &words);
            self.files_typed(words);
        }
    }

    fn files_check(&mut self, i: usize) {
        let Some(f) = self.files.as_mut().filter(|f| f.multiple) else { return };
        let Some(item) = f.items.get(i).filter(|i| !i.folder).cloned() else { return };
        match f.checked.iter().position(|c| same(&c.path, &item.path)) {
            Some(at) => drop(f.checked.remove(at)),
            None => f.checked.push(item),
        }
    }

    /// Enter: into the folder selected, or the page gets the file (or those checked).
    fn files_open(&mut self) {
        let Some(f) = self.files.as_ref() else { return };
        let chosen: Vec<String> = if f.checked.is_empty() {
            if self.files_enter() {
                return;
            }
            let f = self.files.as_ref().unwrap();
            f.items.get(f.sel).map(|i| i.path.display().to_string()).into_iter().collect()
        } else {
            f.checked.iter().map(|i| i.path.display().to_string()).collect()
        };
        if chosen.is_empty() {
            return self.beep();
        }
        self.files_finish(json!({"files": chosen}));
    }

    fn files_finish(&mut self, mut answer: Value) {
        let Some(f) = self.files.as_ref().filter(|f| f.closing.is_none()) else { return };
        answer["id"] = json!(f.id);
        self.files_away();
        self.ask_host("pick", 0, answer);
    }

    fn files_away(&mut self) {
        self.ui_blur();
        if let Some(f) = self.files.as_mut().filter(|f| f.closing.is_none()) {
            f.closing = Some(Instant::now());
            // (A search under way stops.)
            f.threads.now.store(u64::MAX, Ordering::Relaxed);
            self.focus = Focus::Page;
            if let Some(id) = self.focused_id() {
                self.out.push_back(Out::Activate(id, false));
            }
        }
    }

    /// A key while it's up: all of them are its.
    pub fn files_key(&mut self, v: VIRTUAL_KEY, ctrl: bool, shift: bool, alt: bool) -> bool {
        self.ui_focus(ui::key(FIELD));
        let empty = self.ui.text(FIELD).is_empty();
        let Some(f) = self.files.as_mut() else { return false };
        let n = f.items.len();
        match v {
            VK_ESCAPE => self.files_finish(json!({})),
            VK_RETURN if ctrl => self.files_finish(json!({"system": true})),
            VK_RETURN => self.files_open(),
            VK_UP if alt || ctrl => self.files_up(),
            VK_DOWN if alt || ctrl => drop(self.files_enter()),
            VK_UP | VK_DOWN if n > 0 => {
                f.sel = (f.sel + if v == VK_DOWN { 1 } else { n - 1 }) % n;
                (f.reveal, f.clicked) = (true, None);
            }
            VK_NEXT | VK_PRIOR if n > 0 => {
                f.sel = if v == VK_NEXT { (f.sel + 8).min(n - 1) } else { f.sel.saturating_sub(8) };
                f.reveal = true;
            }
            VK_TAB => {
                let sel = f.sel;
                self.files_check(sel);
            }
            VK_RIGHT if empty => drop(self.files_enter()),
            VK_LEFT | VK_BACK if empty => self.files_up(),
            VK_F4 if alt => return false,
            _ if !alt => {
                self.ui_key(v, ctrl, shift);
            }
            _ => {}
        }
        true
    }

    /// Typing is always the field's.
    pub fn files_type(&mut self, s: &str) {
        self.ui_focus(ui::key(FIELD));
        self.ui_char(s);
    }

    fn files_click(&mut self, i: usize) {
        let Some(f) = self.files.as_mut() else { return };
        let again = f.clicked.is_some_and(|(c, t)| c == i && t.elapsed() < Duration::from_millis(unsafe { GetDoubleClickTime() } as u64));
        (f.sel, f.clicked) = (i, if again { None } else { Some((i, Instant::now())) });
        let (folder, multiple) = (f.items.get(i).is_some_and(|i| i.folder), f.multiple);
        if folder {
            if again {
                self.files_enter();
            }
        } else if multiple {
            self.files_check(i);
        } else if again {
            self.files_open();
        }
        if self.files_shown() {
            self.ui_focus(ui::key(FIELD));
        }
    }

    /// For the tests: how it is.
    pub fn files_test(&self) -> String {
        let Some(f) = self.files.as_ref() else { return "closed".into() };
        format!(
            "{} in {:?}, {} listed, {} checked, \"{}\", {}{}",
            if f.closing.is_some() { "closing" } else { "open" },
            f.typed.as_ref().map(|t| &t.0).or(f.dir.as_ref()).and_then(|d| d.file_name()).unwrap_or_default(),
            f.items.len(),
            f.checked.len(),
            f.items.get(f.sel).map(Item::name).unwrap_or_default(),
            f.kinds_text(),
            if f.busy { ", busy" } else { "" }
        )
    }
}

// --- Drawing ---

pub fn draw(st: &mut State) {
    let Some(mut f) = st.files.take() else { return };
    let fade_in = (f.opened.elapsed().as_secs_f32() / if sys::calm() { 0.1 } else { 0.22 }).min(1.0);
    let fade_out = f.closing.map_or(0.0, |t| t.elapsed().as_secs_f32() / 0.16);
    if fade_out >= 1.0 {
        return;
    }
    let ease = 1.0 - (1.0 - fade_in).powi(3);
    let alpha = ease * (1.0 - fade_out);
    st.drew_moving |= alpha < 1.0;
    let full = R::new(0.0, 0.0, st.w, st.h);
    let first = st.hits.len();
    if alpha < 1.0 {
        st.g.push_fade(full, alpha);
        if !sys::calm() && f.closing.is_none() {
            st.g.zoom(0.975 + 0.025 * ease, full.cx(), full.cy());
        }
    }
    let mut wants = vec![];
    view(st, &mut f, &mut wants);
    if alpha < 1.0 {
        st.g.zoom(1.0, 0.0, 0.0);
        st.g.pop_layer();
    }
    if f.closing.is_some() {
        st.hits.truncate(first);
        wants.clear();
    }
    for w in wants {
        let _ = f.threads.pictures.send(w);
    }
    st.files = Some(f);
}

fn view(st: &mut State, f: &mut Files, wants: &mut Vec<(String, PathBuf, i32, i32)>) {
    let full = R::new(0.0, 0.0, st.w, st.h);
    ui::act(st, full, "files/outside", |st| st.files_finish(json!({})));
    let reach = (st.w * st.w + st.h * st.h).sqrt() * 0.62;
    st.g.radial(full, st.w / 2.0, st.h * 0.25, reach, reach, &[(0.0, C::black(0.22)), (0.6, C::black(0.34)), (1.0, C::black(0.46))]);
    let pw = (st.w - 24.0).min(860.0);
    let top = (st.h * 0.13).min(116.0);
    let ph = (st.h - top - 24.0).min(540.0).max(260.0);
    let pr = R::new(((st.w - pw) / 2.0).round(), top.round(), pw, ph);
    for i in 1..=10 {
        let d = i as f32 * 3.0;
        st.g.round(R::new(pr.x - d, pr.y - d * 0.5, pr.w + 2.0 * d, pr.h + 1.5 * d), RADIUS + d, C::black(0.026));
    }
    st.g.round_vgrad(pr, RADIUS, &[(0.0, C(0.075, 0.075, 0.085, 1.0)), (0.55, C(0.095, 0.095, 0.105, 1.0)), (1.0, C(0.145, 0.145, 0.16, 1.0))]);
    st.g.stroke_round(pr.inset(0.5, 0.5), RADIUS - 0.5, C::white(0.12), 1.0);
    st.hits.push((pr, Hit::PanelBody));

    // The field, and what the page takes.
    st.g.icon('\u{E721}', R::new(pr.x + 22.0, pr.y, 24.0, INPUT_H), 17.0, C::white(0.55));
    let kinds = f.kinds_text();
    let kw = (st.g.text_w(&kinds, Font::Semi, 12.0) + if f.any_too { 24.0 } else { 0.0 }).min(230.0);
    let kr = R::new(pr.right() - if f.any_too { 18.0 } else { 24.0 } - kw, pr.y + (INPUT_H - 26.0) / 2.0, kw, 26.0);
    if f.any_too {
        // The page says it takes these, but any file can be tried (Windows' dialog has "All files").
        let h = ui::act(st, kr, "files/kinds", |st| st.files_toggle_any());
        ui::tip(st, h, if f.any { "Show only what the page asks for" } else { "Show every file" });
        st.g.round(kr, 13.0, C::white(if ui::hover(st, h) { 0.15 } else { 0.08 }));
        st.g.text(&kinds, kr.inset(10.0, 0.0), Font::Semi, 12.0, C::white(0.7), Align::Center);
    } else {
        st.g.text(&kinds, kr, Font::Semi, 12.0, C::white(0.5), Align::Right);
    }
    let holder = if !f.title.is_empty() { f.title.clone() } else if f.multiple { "Choose files".into() } else { "Choose a file".into() };
    ui::bare_edit(st, R::new(pr.x + 56.0, pr.y + 8.0, kr.x - 12.0 - pr.x - 56.0, INPUT_H - 16.0), FIELD, None, &holder, 22.0, Some(Rc::new(|st, t| st.files_typed(t))), None);
    crumbs(st, f, R::new(pr.x + 14.0, pr.y + INPUT_H - 6.0, pw - 28.0, CRUMB_H));

    let body_y = pr.y + INPUT_H + CRUMB_H - 4.0;
    let body_h = pr.bottom() - body_y - FOOTER_H;
    let side = if pw >= 640.0 { PREVIEW_W } else { 0.0 };
    list(st, f, R::new(pr.x + 8.0, body_y, pw - side - if side > 0.0 { 24.0 } else { 16.0 }, body_h), wants);
    if side > 0.0 {
        preview(st, f, R::new(pr.right() - side - 12.0, body_y + 6.0, side, body_h - 6.0), wants);
    }

    // The buttons.
    let y = pr.bottom() - FOOTER_H + (FOOTER_H - 30.0) / 2.0 + 2.0;
    foot(st, pr.x + 16.0, y, "files/system", '\u{E838}', "Use Windows\u{2019} picker", &["Ctrl", "Enter"], None, true, |st| st.files_finish(json!({"system": true})));
    let word = if f.checked.len() > 1 { format!("Open {}", f.checked.len()) } else { "Open".into() };
    foot(st, pr.right() - 16.0, y, "files/open", '\u{E898}', &word, &["Enter"], Some(ACCENT), !f.items.is_empty() || !f.checked.is_empty(), |st| st.files_open());
}

/// A button of the footer; one with a fill has its right edge at `x`.
#[allow(clippy::too_many_arguments)]
fn foot(st: &mut State, x: f32, y: f32, name: &str, glyph: char, word: &str, keys: &[&str], fill: Option<C>, on: bool, act: impl Fn(&mut State) + 'static) {
    let keys: Vec<String> = keys.iter().map(|k| k.to_string()).collect();
    let tw = st.g.text_w(word, Font::Semi, 12.5);
    let caps = crate::draw::keys_w_h(st, &keys, 17.0);
    let w = 32.0 + tw + 8.0 + caps + 9.0;
    let r = R::new(if fill.is_some() { x - w } else { x }, y, w, 30.0);
    let h = if on { ui::act(st, r, name, act) } else { Hit::None };
    let hover = on && ui::hover(st, h);
    let a = if on { 1.0 } else { 0.5 };
    st.g.round(r, 15.0, match fill {
        Some(c) => c.a(if hover { 1.0 } else { 0.9 } * a),
        None => C::white(if hover { 0.15 } else { 0.08 }),
    });
    st.g.icon(glyph, R::new(r.x + 10.0, r.y, 18.0, r.h), 12.5, C::white(0.95 * a));
    st.g.text(word, R::new(r.x + 32.0, r.y, tw + 4.0, r.h), Font::Semi, 12.5, C::white(0.95 * a), Align::Left);
    crate::draw::keycaps(st, &keys, r.right() - 9.0, r.cy(), 17.0, a);
}

/// Recent and the places; in a folder, Recent then its path (its start dropped when it doesn't fit).
fn crumbs(st: &mut State, f: &Files, r: R) {
    let shown = f.typed.as_ref().map(|t| &t.0).or(f.dir.as_ref());
    let mut chips: Vec<(String, Option<char>, bool, Option<PathBuf>)> = vec![("Recent".into(), Some('\u{E81C}'), shown.is_none(), None)];
    match shown {
        None => chips.extend(f.places.iter().map(|(n, g, p)| (n.clone(), Some(*g), false, Some(p.clone())))),
        Some(d) => {
            let mut path = vec![];
            for p in d.ancestors() {
                path.insert(0, p.to_path_buf());
                // What's above a disk or OneDrive (or a test's folder) isn't somewhere people go.
                if f.places.iter().any(|x| (x.0 == "OneDrive" || x.0 == "Test") && same(&x.2, p)) {
                    break;
                }
            }
            let last = path.len() - 1;
            chips.extend(path.into_iter().enumerate().map(|(i, p)| (f.name_of(&p), None, i == last, Some(p))));
        }
    }
    let widths: Vec<f32> = chips.iter().map(|c| st.g.text_w(&c.0, Font::Semi, 12.0).min(180.0).ceil() + if c.1.is_some() { 40.0 } else { 20.0 }).collect();
    let gap = if shown.is_some() { 12.0 } else { 4.0 };
    let mut need: f32 = widths.iter().map(|w| w + gap).sum();
    let mut from = 1;
    if shown.is_some() {
        while need > r.w - 30.0 && from < chips.len() - 1 {
            need -= widths[from] + gap;
            from += 1;
        }
    }
    let mut x = r.x;
    let n = chips.len();
    for (i, (name, glyph, on, to)) in chips.into_iter().enumerate() {
        // (Places that don't fit are left out: Home has them.)
        if i > 0 && i < from || x + widths[i] > r.right() {
            continue;
        }
        let c = R::new(x, r.y + (r.h - 24.0) / 2.0, widths[i], 24.0);
        let h = ui::act(st, c, &format!("files/crumb/{i}"), move |st| {
            st.files_go(to.clone());
            st.ui_focus(ui::key(FIELD));
        });
        let over = ui::hover(st, h);
        if on || over {
            st.g.round(c, 12.0, C::white(if on && over { 0.18 } else if on { 0.14 } else { 0.09 }));
        }
        let mut tx = c.x + 10.0;
        if let Some(g) = glyph {
            st.g.icon(g, R::new(c.x + 9.0, c.y, 16.0, c.h), 12.0, C::white(if on { 0.9 } else { 0.6 }));
            tx = c.x + 29.0;
        }
        st.g.text(&name, R::new(tx, c.y, c.right() - tx - 8.0, c.h), Font::Semi, 12.0, C::white(if on { 0.95 } else { 0.62 }), Align::Left);
        x = c.right();
        if i + 1 < n {
            if shown.is_some() {
                let g = if i == 0 && from > 1 { '\u{E712}' } else { '\u{E76C}' };
                st.g.icon(g, R::new(x, c.y, gap, c.h), 8.0, C::white(0.35));
            }
            x += gap;
        }
    }
}

fn list(st: &mut State, f: &mut Files, area: R, wants: &mut Vec<(String, PathBuf, i32, i32)>) {
    if f.items.is_empty() {
        let typed = !st.ui.text(FIELD).trim().is_empty();
        let words = if f.busy {
            if typed { "Looking\u{2026}" } else { "" }
        } else if typed {
            "Nothing found. Ctrl+Enter opens Windows\u{2019} picker."
        } else if f.dir.is_some() {
            "Nothing here the page can take."
        } else {
            "No files here yet. Ctrl+Enter opens Windows\u{2019} picker."
        };
        st.g.text(words, R::new(area.x, area.y + 56.0, area.w, 24.0), Font::Medium, 13.0, C::white(0.45), Align::Center);
        return;
    }
    // Where each row is, from the list's top.
    let mut tops = Vec::with_capacity(f.items.len());
    let (mut y, mut group) = (6.0f32, "");
    for i in &f.items {
        if i.group != group {
            group = &i.group;
            y += GROUP_H;
        }
        tops.push(y);
        y += ROW_H;
    }
    let tall = y + 6.0;
    // The row the pointer came to is selected.
    if st.pointer != f.pointer {
        f.pointer = st.pointer;
        if let Some(i) = (0..f.items.len()).find(|i| st.hover == Hit::Act(ui::key(&format!("files/row/{i}")))) {
            f.sel = i;
        }
    }
    if std::mem::take(&mut f.reveal) {
        let at = st.ui.scroll.entry(ui::key("files/list")).or_insert(0.0);
        let t = tops[f.sel.min(tops.len() - 1)];
        *at = if f.sel == 0 { 0.0 } else { at.min(t - GROUP_H - 6.0).max(t + ROW_H + 6.0 - area.h).max(0.0) };
    }
    let light = tops[f.sel.min(tops.len() - 1)];
    let light = if sys::calm() { light } else { st.ease(ui::key("files/sel"), light, 26.0) };
    let f = &mut *f;
    ui::scroll(st, area, "files/list", |st, y0| {
        let s = R::new(area.x + 8.0, y0 + light, area.w - 16.0, ROW_H);
        st.g.round(s, 11.0, C::white(0.11));
        st.g.stroke_round(s.inset(0.5, 0.5), 10.5, C::white(0.10), 1.0);
        for (i, item) in f.items.iter().enumerate() {
            let r = R::new(area.x + 8.0, y0 + tops[i], area.w - 16.0, ROW_H);
            if r.bottom() < area.y || r.y - GROUP_H > area.bottom() {
                continue;
            }
            if i == 0 || f.items[i - 1].group != item.group {
                st.g.text(&item.group, R::new(area.x + 18.0, r.y - GROUP_H + 8.0, area.w - 36.0, 16.0), Font::Semi, 12.0, C::white(0.42), Align::Left);
            }
            ui::act(st, r, &format!("files/row/{i}"), move |st| st.files_click(i));
            let key = icon_key(item);
            let at = R::new(r.x + 12.0, r.y + 8.0, 28.0, 28.0);
            match f.icons.get(&key) {
                Some(Some(b)) => st.g.draw_fine(b, at, 1.0),
                Some(None) => {}
                None => {
                    // (Twice its size on a sharper screen; it's scaled down finely.)
                    wants.push((key.clone(), item.path.clone(), 64, 64));
                    f.icons.insert(key, None);
                }
            }
            let checks = f.multiple && !item.folder;
            let w = r.w - 50.0 - if checks { 40.0 } else { 12.0 };
            let name = if item.folder { f.places.iter().find(|p| same(&p.2, &item.path)).map_or_else(|| item.name(), |p| p.0.clone()) } else { item.name() };
            st.g.text(&name, R::new(r.x + 50.0, r.y + 5.0, w, 19.0), Font::Medium, 13.5, C::white(0.95), Align::Left);
            // When first; the folder only where the group (or the bar) doesn't say it.
            let when = ago(item.at);
            let named = matches!(item.group.as_str(), "Downloads" | "Desktop" | "Files");
            let place = item.path.parent().map(short).unwrap_or_default();
            let sub = match (item.folder, named, when.is_empty()) {
                (true, _, true) => "Folder".into(),
                (true, _, false) => format!("Folder \u{B7} {when}"),
                (_, true, _) => when,
                (_, _, true) => place,
                _ => format!("{when} \u{B7} {place}"),
            };
            st.g.text(&sub, R::new(r.x + 50.0, r.y + 23.0, w, 15.0), Font::Ui, 11.5, C::white(0.48), Align::Left);
            if checks {
                let on = f.checked.iter().any(|c| same(&c.path, &item.path));
                let (cx, cy) = (r.right() - 22.0, r.cy());
                if on {
                    st.g.circle(cx, cy, 9.0, ACCENT);
                    st.g.icon('\u{E73E}', R::new(cx - 9.0, cy - 9.0, 18.0, 18.0), 10.0, C::WHITE);
                } else {
                    st.g.stroke_round(R::new(cx - 8.5, cy - 8.5, 17.0, 17.0), 8.5, C::white(0.35), 1.3);
                }
            }
        }
        y0 + tall
    });
}

/// The selected file: its picture, name, kind, size and date.
fn preview(st: &mut State, f: &mut Files, r: R, wants: &mut Vec<(String, PathBuf, i32, i32)>) {
    st.g.round(r, 20.0, C::white(0.05));
    st.g.stroke_round(r.inset(0.5, 0.5), 19.5, C::white(0.07), 1.0);
    let Some(item) = f.items.get(f.sel).cloned() else { return };
    let w = r.w - 32.0;
    let th = (r.h - 170.0).clamp(80.0, 200.0);
    let at = R::new(r.x + 16.0, r.y + 16.0, w, th);
    if f.big.as_ref().is_none_or(|(p, _)| p != &item.path) {
        let k = (st.dpi / 96.0).max(1.0);
        wants.push((format!("big/{}", item.path.display()), item.path.clone(), (w * k) as i32, (200.0 * k) as i32));
        f.big = Some((item.path.clone(), None));
    }
    if let Some((_, Some(b))) = &f.big {
        let s = unsafe { b.GetSize() };
        let k = (at.w / s.width.max(1.0)).min(at.h / s.height.max(1.0)).min(1.0);
        let (iw, ih) = (s.width * k, s.height * k);
        let p = R::new(at.cx() - iw / 2.0, at.cy() - ih / 2.0, iw, ih);
        st.g.push_round_clip(p, 10.0f32.min(iw / 4.0));
        st.g.draw_fine(b, p, 1.0);
        st.g.pop_layer();
    }
    let mut y = at.bottom() + 14.0;
    let name = item.name();
    let nh = st.g.wrap_h(&name, w, Font::Semi, 15.0).min(62.0);
    st.g.clip(R::new(at.x, y, w, nh));
    st.g.text_wrap(&name, R::new(at.x, y, w, nh + 20.0), Font::Semi, 15.0, C::white(0.96));
    st.g.unclip();
    y += nh + 6.0;
    let mut info = vec![];
    if item.folder {
        info.push("Folder".to_string());
    } else {
        info.extend(f.kind.as_ref().filter(|k| k.0 == item.path && !k.1.is_empty()).map(|k| k.1.clone()));
        info.push(size_words(item.size));
    }
    info.push(ago(item.at));
    info.extend(item.path.parent().map(short));
    for line in info.iter().filter(|l| !l.is_empty()) {
        if y + 17.0 > r.bottom() - 6.0 {
            break;
        }
        st.g.text(line, R::new(at.x, y, w, 17.0), Font::Ui, 12.0, C::white(0.55), Align::Left);
        y += 18.0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kinds(k: &[&str]) -> Kinds { Arc::new(k.iter().map(|s| s.to_string()).collect()) }

    #[test]
    fn a_folder_lists_what_the_page_takes_in_explorers_order() {
        let d = std::env::temp_dir().join(format!("tsubasa-files-{}", std::process::id()));
        std::fs::create_dir_all(d.join("Photos").join("Old")).unwrap();
        for n in ["shot 10.PNG", "shot 2.png", "notes.txt", ".hidden.png", "link.lnk"] {
            std::fs::write(d.join(n), "x").unwrap();
        }
        std::fs::write(d.join("Photos").join("Old").join("deep shot.png"), "x").unwrap();
        let names = |v: Vec<Item>| v.iter().map(Item::name).collect::<Vec<_>>();
        assert_eq!(names(folder(&d, &kinds(&["png"]))), ["Photos", "shot 2.png", "shot 10.PNG"]);
        assert_eq!(names(folder(&d, &kinds(&[]))), ["Photos", "notes.txt", "shot 2.png", "shot 10.PNG"]);
        let last = std::cell::RefCell::new(vec![]);
        find("SHOT deep", &[d.clone()], "Inside", &kinds(&["png"]), &|| false, &|v, _| *last.borrow_mut() = v);
        assert_eq!(names(last.into_inner()), ["deep shot.png"]);
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn typed_paths_are_a_folder_and_a_start() {
        assert_eq!(typed_path(r"C:\Users\Pub"), Some((PathBuf::from(r"C:\Users\"), "Pub".into())));
        assert_eq!(typed_path("c:/"), Some((PathBuf::from(r"c:\"), "".into())));
        assert_eq!(typed_path("c:"), Some((PathBuf::from(r"c:\"), "".into())));
        assert!(typed_path("~").unwrap().0.is_dir());
        assert_eq!(typed_path("holiday photos"), None);
    }

    #[test]
    fn sizes_read_well() {
        assert_eq!([size_words(12), size_words(3_400), size_words(2_560_000)], ["12 bytes", "3 KB", "2.6 MB"]);
    }
}
