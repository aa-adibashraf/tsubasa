//! The Windows test host: Tsubasa's window with real web pages from WebView2 (the Chromium Edge
//! ships on every Windows 11), so the interface can be used and checked before ungoogled-chromium
//! is built for Windows. Chromium itself drives the same window through `tsubasa_win.dll`.
//!
//!   tsubasa-win-test [--profile <dir>] [--selftest <out dir>] [url…]
//!
//! `--selftest` opens a few local pages, drives the strip, the panel, a popover and the switcher,
//! writes a screenshot of each to <out dir>, and quits.

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;

use webview2_com::Microsoft::Web::WebView2::Win32::*;
use webview2_com::*;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

use tsubasa_win::core::Suggestion;
use tsubasa_win::sys::{decode_bytes_bgra, wide};
use tsubasa_win::{Host, Win};

thread_local! {
    static WIN: Cell<*const Win> = const { Cell::new(std::ptr::null()) };
    static APP: RefCell<Option<Rc<App>>> = const { RefCell::new(None) };
}

fn win() -> Option<&'static Win> { WIN.with(|w| unsafe { w.get().as_ref() }) }
fn app() -> Option<Rc<App>> { APP.with(|a| a.borrow().clone()) }

#[path = "features.rs"]
mod features;

struct Page {
    controller: Option<ICoreWebView2Controller>,
    webview: Option<ICoreWebView2>,
    /// While asleep (or before its page is made): where it goes.
    url: String,
    title: String,
    size: (i32, i32),
    shown: bool,
    /// An agent works on it: it runs as if seen.
    working: bool,
    asleep: bool,
}

struct Visit {
    url: String,
    title: String,
    time: f64,
    visits: u32,
}

/// A permission request waiting for the person's answer.
struct Asking {
    args: ICoreWebView2PermissionRequestedEventArgs,
    deferral: ICoreWebView2Deferral,
}

struct App {
    asking: RefCell<HashMap<u64, Asking>>,
    env: RefCell<Option<ICoreWebView2Environment>>,
    pages: RefCell<HashMap<u64, Page>>,
    next: Cell<u64>,
    waiting: RefCell<Vec<Box<dyn FnOnce()>>>,
    history: RefCell<Vec<Visit>>,
    /// Pages the person closed, the last one last; and the bookmarks (title, address).
    closed: RefCell<Vec<String>>,
    bookmarks: RefCell<Vec<(String, String)>>,
    /// What was asked for that this host doesn't do.
    wanted: RefCell<Vec<String>>,
}

fn now() -> f64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64()) }

/// Text from the command panel as an address: a URL, a host, or a search.
fn address(text: &str) -> String {
    let t = text.trim();
    if t.is_empty() {
        return "about:blank".into();
    }
    let lower = t.to_ascii_lowercase();
    if lower.contains("://") || lower.starts_with("about:") || lower.starts_with("data:") || lower.starts_with("file:") {
        return t.into();
    }
    let hostish = !t.contains(char::is_whitespace) && (t.contains('.') || t.starts_with("localhost")) && !t.ends_with('.');
    if hostish {
        return format!("https://{t}");
    }
    let q: String = t
        .bytes()
        .map(|b| match b {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            b' ' => "+".into(),
            _ => format!("%{b:02X}"),
        })
        .collect();
    format!("https://duckduckgo.com/?q={q}")
}

fn pwstr(p: PWSTR) -> String { webview2_com::take_pwstr(p) }

impl App {
    fn when_ready(&self, f: impl FnOnce() + 'static) {
        if self.env.borrow().is_some() {
            f();
        } else {
            self.waiting.borrow_mut().push(Box::new(f));
        }
    }

    /// A new tab in Tsubasa's window; its page is made now (or when woken, if `asleep`).
    fn new_tab(self: &Rc<Self>, url: &str, title: &str, append: bool, active: bool, asleep: bool, opener: u64) -> u64 {
        let id = self.next.get();
        self.next.set(id + 1);
        self.pages
            .borrow_mut()
            .insert(id, Page { controller: None, webview: None, url: url.into(), title: title.into(), size: (0, 0), shown: false, working: false, asleep });
        let Some(w) = win() else { return id };
        w.add_tab(id, HWND::default(), append, active);
        w.update_tab(id, Some(title), Some(url), -1.0, 0);
        if opener != 0 {
            w.tab_opened(id, opener);
        }
        if asleep {
            w.set_tab_asleep(id, true);
        } else {
            self.make_page(id);
        }
        id
    }

    fn make_page(self: &Rc<Self>, id: u64) {
        let me = self.clone();
        self.when_ready(move || {
            let Some(w) = win() else { return };
            let column = w.column(id);
            let Some(env) = me.env.borrow().clone() else { return };
            let me2 = me.clone();
            let handler = CreateCoreWebView2ControllerCompletedHandler::create(Box::new(move |r, controller| {
                if r.is_err() {
                    return Ok(());
                }
                if let Some(c) = controller {
                    me2.page_made(id, c);
                }
                Ok(())
            }));
            unsafe {
                let _ = env.CreateCoreWebView2Controller(column, &handler);
            }
        });
    }

    fn page_made(self: &Rc<Self>, id: u64, c: ICoreWebView2Controller) {
        let Some(w) = win() else { return };
        let Ok(wv) = (unsafe { c.CoreWebView2() }) else { return };
        let (url, size, shown, working) = {
            let mut pages = self.pages.borrow_mut();
            let Some(p) = pages.get_mut(&id) else {
                unsafe {
                    let _ = c.Close();
                }
                return;
            };
            p.controller = Some(c.clone());
            p.webview = Some(wv.clone());
            p.asleep = false;
            (p.url.clone(), if p.size.0 > 0 { p.size } else { (1000, 760) }, p.shown, p.working)
        };
        unsafe {
            if size.0 > 0 {
                let _ = c.SetBounds(RECT { left: 0, top: 0, right: size.0, bottom: size.1 });
            }
            let _ = c.SetIsVisible(shown || working);
            if let Ok(c2) = c.cast::<ICoreWebView2Controller2>() {
                let _ = c2.SetDefaultBackgroundColor(COREWEBVIEW2_COLOR { A: 255, R: 255, G: 255, B: 255 });
            }
            let mut token = 0i64;
            let _ = wv.add_DocumentTitleChanged(
                &DocumentTitleChangedEventHandler::create(Box::new(move |sender, _| {
                    if let (Some(s), Some(w)) = (sender, win()) {
                        let mut t = PWSTR::null();
                        let _ = s.DocumentTitle(&mut t);
                        let title = pwstr(t);
                        if let Some(a) = app() {
                            if let Some(p) = a.pages.borrow_mut().get_mut(&id) {
                                p.title = title.clone();
                            }
                            a.note_title(&title, id);
                        }
                        w.update_tab(id, Some(&title), None, -2.0, 0);
                    }
                    Ok(())
                })),
                &mut token,
            );
            let _ = wv.add_SourceChanged(
                &SourceChangedEventHandler::create(Box::new(move |sender, _| {
                    if let (Some(s), Some(w)) = (sender, win()) {
                        let mut u = PWSTR::null();
                        let _ = s.Source(&mut u);
                        let url = pwstr(u);
                        if let Some(a) = app() {
                            if let Some(p) = a.pages.borrow_mut().get_mut(&id) {
                                p.url = url.clone();
                            }
                        }
                        w.update_tab(id, None, Some(&url), -2.0, 0);
                    }
                    Ok(())
                })),
                &mut token,
            );
            let _ = wv.add_NavigationStarting(
                &NavigationStartingEventHandler::create(Box::new(move |_, _| {
                    if let Some(w) = win() {
                        w.update_tab(id, None, None, 0.15, 0);
                    }
                    Ok(())
                })),
                &mut token,
            );
            let _ = wv.add_NavigationCompleted(
                &NavigationCompletedEventHandler::create(Box::new(move |sender, _| {
                    if let Some(w) = win() {
                        w.update_tab(id, None, None, -1.0, 0);
                    }
                    if let (Some(s), Some(a)) = (sender, app()) {
                        let mut u = PWSTR::null();
                        let _ = s.Source(&mut u);
                        let mut t = PWSTR::null();
                        let _ = s.DocumentTitle(&mut t);
                        a.visit(&pwstr(u), &pwstr(t));
                    }
                    Ok(())
                })),
                &mut token,
            );
            let _ = wv.add_NewWindowRequested(
                &NewWindowRequestedEventHandler::create(Box::new(move |_, args| {
                    if let Some(args) = args {
                        let mut u = PWSTR::null();
                        let _ = args.Uri(&mut u);
                        let url = pwstr(u);
                        let _ = args.SetHandled(true);
                        if let Some(a) = app() {
                            a.new_tab(&url, "", false, true, false, id);
                        }
                    }
                    Ok(())
                })),
                &mut token,
            );
            let _ = wv.add_WindowCloseRequested(
                &WindowCloseRequestedEventHandler::create(Box::new(move |_, _| {
                    if let Some(a) = app() {
                        a.close(id);
                    }
                    Ok(())
                })),
                &mut token,
            );
            if let Ok(wv8) = wv.cast::<ICoreWebView2_8>() {
                let _ = wv8.add_IsDocumentPlayingAudioChanged(
                    &IsDocumentPlayingAudioChangedEventHandler::create(Box::new(move |sender, _| {
                        if let (Some(s), Some(w)) = (sender, win()) {
                            if let Ok(s8) = s.cast::<ICoreWebView2_8>() {
                                let mut playing = BOOL(0);
                                let _ = s8.IsDocumentPlayingAudio(&mut playing);
                                w.update_tab(id, None, None, -2.0, u32::from(playing.as_bool()));
                            }
                        }
                        Ok(())
                    })),
                    &mut token,
                );
            }
            if let Ok(wv15) = wv.cast::<ICoreWebView2_15>() {
                let _ = wv15.add_FaviconChanged(
                    &FaviconChangedEventHandler::create(Box::new(move |sender, _| {
                        let Some(s) = sender.and_then(|s| s.cast::<ICoreWebView2_15>().ok()) else { return Ok(()) };
                        let _ = s.GetFavicon(
                            COREWEBVIEW2_FAVICON_IMAGE_FORMAT_PNG,
                            &GetFaviconCompletedHandler::create(Box::new(move |r, stream| {
                                if r.is_err() {
                                    return Ok(());
                                }
                                let Some(stream) = stream else { return Ok(()) };
                                let mut bytes = vec![];
                                let mut buf = [0u8; 8192];
                                loop {
                                    let mut n = 0u32;
                                    let hr = stream.Read(buf.as_mut_ptr() as _, buf.len() as u32, Some(&mut n));
                                    if hr.is_err() || n == 0 {
                                        break;
                                    }
                                    bytes.extend_from_slice(&buf[..n as usize]);
                                }
                                if let (Some((px, w, h)), Some(win)) = (decode_bytes_bgra(&bytes, 64), win()) {
                                    win.set_favicon(id, &px, w, h);
                                }
                                Ok(())
                            })),
                        );
                        Ok(())
                    })),
                    &mut token,
                );
            }
            // A site asks for a permission: Tsubasa's card under the page's grip.
            let _ = wv.add_PermissionRequested(
                &PermissionRequestedEventHandler::create(Box::new(move |_, args| {
                    let (Some(args), Some(w), Some(a)) = (args, win(), app()) else { return Ok(()) };
                    let mut kind = COREWEBVIEW2_PERMISSION_KIND::default();
                    let _ = args.PermissionKind(&mut kind);
                    let mut u = PWSTR::null();
                    let _ = args.Uri(&mut u);
                    let uri = pwstr(u);
                    let site = uri.split("://").nth(1).and_then(|r| r.split('/').next()).unwrap_or(&uri).to_string();
                    let text = match kind {
                        COREWEBVIEW2_PERMISSION_KIND_MICROPHONE => "Use your microphone",
                        COREWEBVIEW2_PERMISSION_KIND_CAMERA => "Use your camera",
                        COREWEBVIEW2_PERMISSION_KIND_GEOLOCATION => "Know your location",
                        COREWEBVIEW2_PERMISSION_KIND_NOTIFICATIONS => "Show notifications",
                        COREWEBVIEW2_PERMISSION_KIND_CLIPBOARD_READ => "See what you copy",
                        COREWEBVIEW2_PERMISSION_KIND_OTHER_SENSORS => "Use motion sensors",
                        _ => "Use a feature of your device",
                    };
                    if let Ok(deferral) = args.GetDeferral() {
                        a.asking.borrow_mut().insert(id, Asking { args: args.clone(), deferral });
                        w.show_permission(id, tsubasa_win::win::Prompt { site, items: vec![text.into()], once: true, quiet: false, app: None });
                    }
                    Ok(())
                })),
                &mut token,
            );
            // A page's fullscreen (a video's button): the window fills the screen with it.
            let _ = wv.add_ContainsFullScreenElementChanged(
                &ContainsFullScreenElementChangedEventHandler::create(Box::new(move |sender, _| {
                    if let (Some(s), Some(w)) = (sender, win()) {
                        let mut full = BOOL(0);
                        let _ = s.ContainsFullScreenElement(&mut full);
                        w.set_tab_fullscreen(id, full.as_bool());
                    }
                    Ok(())
                })),
                &mut token,
            );
            // Tsubasa's keys come first, as the macOS host's event monitor has them first.
            let _ = c.add_AcceleratorKeyPressed(
                &AcceleratorKeyPressedEventHandler::create(Box::new(move |_, args| {
                    let Some(args) = args else { return Ok(()) };
                    let mut kind = COREWEBVIEW2_KEY_EVENT_KIND::default();
                    let _ = args.KeyEventKind(&mut kind);
                    let mut vk = 0u32;
                    let _ = args.VirtualKey(&mut vk);
                    let Some(w) = win() else { return Ok(()) };
                    let taken = if kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN {
                        w.page_key(vk as u16)
                    } else {
                        w.page_key_up(vk as u16)
                    };
                    if taken {
                        let _ = args.SetHandled(true);
                    }
                    Ok(())
                })),
                &mut token,
            );
            // An agent's dialogs, file pickers and downloads (the DevTools protocol's events).
            for event in ["Page.javascriptDialogOpening", "Page.javascriptDialogClosed", "Page.fileChooserOpened", "Page.downloadWillBegin", "Page.downloadProgress"] {
                let name = wide(event);
                if let Ok(r) = wv.GetDevToolsProtocolEventReceiver(PCWSTR(name.as_ptr())) {
                    let _ = r.add_DevToolsProtocolEventReceived(
                        &DevToolsProtocolEventReceivedEventHandler::create(Box::new(move |_, args| {
                            if let (Some(args), Some(w)) = (args, win()) {
                                let mut j = PWSTR::null();
                                let _ = args.ParameterObjectAsJson(&mut j);
                                w.answer("protocol-event", id, &format!("{{\"method\":\"{event}\",\"params\":{}}}", pwstr(j)));
                            }
                            Ok(())
                        })),
                        &mut token,
                    );
                }
            }
            let _ = c.add_GotFocus(
                &FocusChangedEventHandler::create(Box::new(move |_, _| {
                    if let Some(w) = win() {
                        if w.focused_tab() != Some(id) {
                            w.tab_activated(id);
                        }
                    }
                    Ok(())
                })),
                &mut token,
            );
            let u = wide(&url);
            let _ = wv.Navigate(PCWSTR(u.as_ptr()));
        }
        w.set_tab_asleep(id, false);
    }

    fn visit(&self, url: &str, title: &str) {
        if url.is_empty() || url.starts_with("about:") || url.starts_with("data:") {
            return;
        }
        let mut h = self.history.borrow_mut();
        if let Some(v) = h.iter_mut().find(|v| v.url == url) {
            v.visits += 1;
            v.time = now();
            if !title.is_empty() {
                v.title = title.into();
            }
        } else {
            h.push(Visit { url: url.into(), title: title.into(), time: now(), visits: 1 });
        }
    }

    fn note_title(&self, title: &str, id: u64) {
        let url = self.pages.borrow().get(&id).map(|p| p.url.clone()).unwrap_or_default();
        if let Some(v) = self.history.borrow_mut().iter_mut().find(|v| v.url == url) {
            v.title = title.into();
        }
    }

    fn matches(&self, query: &str, before: f64, limit: usize) -> Vec<Suggestion> {
        let q = query.to_lowercase();
        let mut v: Vec<&Visit> =
            self.history.borrow().iter().filter(|v| (q.is_empty() || v.url.to_lowercase().contains(&q) || v.title.to_lowercase().contains(&q)) && (before == 0.0 || v.time < before)).map(|v| unsafe { &*(v as *const Visit) }).collect();
        v.sort_by(|a, b| b.time.partial_cmp(&a.time).unwrap_or(std::cmp::Ordering::Equal));
        v.into_iter().take(limit).map(|v| Suggestion { title: v.title.clone(), url: v.url.clone(), search: false, visits: v.visits, time: v.time }).collect()
    }

    fn close(&self, id: u64) {
        if let Some(p) = self.pages.borrow_mut().remove(&id) {
            self.closed.borrow_mut().push(p.url);
            if let Some(c) = p.controller {
                unsafe {
                    let _ = c.Close();
                }
            }
        }
        if let Some(w) = win() {
            w.remove_tab(id);
        }
    }

    fn with_view(&self, id: u64, f: impl FnOnce(&ICoreWebView2)) {
        let wv = self.pages.borrow().get(&id).and_then(|p| p.webview.clone());
        if let Some(wv) = wv {
            f(&wv);
        }
    }
}

type Picture = (Vec<u8>, u32, u32);

/// A page as it's drawn.
fn capture(wv: &ICoreWebView2, done: impl FnOnce(Option<Picture>) + 'static) {
    use windows::Win32::System::Com::StructuredStorage::{CreateStreamOnHGlobal, GetHGlobalFromStream};
    use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
    unsafe {
        let Ok(s) = CreateStreamOnHGlobal(HGLOBAL::default(), true) else { return done(None) };
        let s2 = s.clone();
        let _ = wv.CapturePreview(
            COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG,
            &s,
            &CapturePreviewCompletedHandler::create(Box::new(move |_| {
                let mut got = None;
                if let Ok(g) = GetHGlobalFromStream(&s2) {
                    let p = GlobalLock(g) as *const u8;
                    if !p.is_null() {
                        got = decode_bytes_bgra(std::slice::from_raw_parts(p, GlobalSize(g)), 4000);
                        let _ = GlobalUnlock(g);
                    }
                }
                done(got);
                Ok(())
            })),
        );
    }
}

/// The picture `w` by `h`, the nearest pixel for each.
fn resized(p: &Picture, w: u32, h: u32) -> Vec<u8> {
    let mut px = Vec::with_capacity((w * h * 4) as usize);
    for y in 0..h {
        for x in 0..w {
            let i = ((y * p.2 / h * p.1 + x * p.1 / w) * 4) as usize;
            px.extend_from_slice(&p.0[i..i + 4]);
        }
    }
    px
}

/// What this host can do of Tsubasa's extras: scripts and the DevTools protocol for agents, and a
/// page's zoom.
fn extra(what: &str, tab: u64, json: &str) {
    let (Some(a), Ok(q)) = (app(), serde_json::from_str::<serde_json::Value>(json)) else { return };
    let id = q["id"].clone();
    match what {
        "script" => {
            let s = wide(q["script"].as_str().unwrap_or(""));
            let mut sent = false;
            let i2 = id.clone();
            a.with_view(tab, |wv| unsafe {
                sent = wv
                    .ExecuteScript(
                        PCWSTR(s.as_ptr()),
                        &ExecuteScriptCompletedHandler::create(Box::new(move |_, result| {
                            if let Some(w) = win() {
                                w.answer("script", tab, &format!("{{\"id\":{i2},\"result\":{}}}", if result.is_empty() { "null" } else { &result }));
                            }
                            Ok(())
                        })),
                    )
                    .is_ok();
            });
            if let (false, Some(w)) = (sent, win()) {
                w.answer("script", tab, &format!("{{\"id\":{id},\"result\":null}}"));
            }
        }
        "protocol" => {
            let (m, p) = (wide(q["method"].as_str().unwrap_or("")), wide(&q["params"].to_string()));
            let mut sent = false;
            let i2 = id.clone();
            a.with_view(tab, |wv| unsafe {
                sent = wv
                    .CallDevToolsProtocolMethod(
                        PCWSTR(m.as_ptr()),
                        PCWSTR(p.as_ptr()),
                        &CallDevToolsProtocolMethodCompletedHandler::create(Box::new(move |r, result| {
                            if let Some(w) = win() {
                                let said = match r {
                                    Ok(()) => format!("{{\"id\":{i2},\"result\":{}}}", if result.is_empty() { "{}" } else { &result }),
                                    Err(_) => serde_json::json!({"id": i2, "error": if result.is_empty() { "the page refused it".to_string() } else { result }}).to_string(),
                                };
                                w.answer("protocol", tab, &said);
                            }
                            Ok(())
                        })),
                    )
                    .is_ok();
            });
            if let (false, Some(w)) = (sent, win()) {
                w.answer("protocol", tab, &format!("{{\"id\":{id},\"error\":\"no page\"}}"));
            }
        }
        // The page as it's seen, at the size asked for (a picture of nothing if there's none).
        "snapshot" => {
            let (iw, ih) = (q["w"].as_u64().unwrap_or(0) as u32, q["h"].as_u64().unwrap_or(0) as u32);
            a.with_view(tab, move |wv| capture(wv, move |p| {
                if let (Some(w), Some(p)) = (win(), p) {
                    w.image("snapshot", &tab.to_string(), &resized(&p, iw, ih), iw, ih);
                }
            }));
        }
        // A cutting as its page is now: found in the page that's open there (Chromium loads one of
        // its own), with a picture to stand for it.
        "piece" => {
            let (url, find) = (q["url"].as_str().unwrap_or("").to_string(), wide(q["find"].as_str().unwrap_or("")));
            let wv = a.pages.borrow().values().find(|p| p.url == url).and_then(|p| p.webview.clone());
            let said = move |v: serde_json::Value| {
                let mut v = v;
                v["id"] = id.clone();
                if let Some(w) = win() {
                    w.answer("piece", 0, &v.to_string());
                }
            };
            let Some(wv) = wv else { return said(serde_json::json!({"error": "load"})) };
            let id = q["id"].as_str().unwrap_or("").to_string();
            unsafe {
                let _ = wv.ExecuteScript(
                    PCWSTR(find.as_ptr()),
                    &ExecuteScriptCompletedHandler::create(Box::new(move |_, result| {
                        let at: serde_json::Value = serde_json::from_str(&result).unwrap_or_default();
                        if !at.is_object() {
                            said(serde_json::json!({"error": "lost"}));
                            return Ok(());
                        }
                        // (Drawn here: WebView2 doesn't picture a page that's off the window.)
                        let n = |k: &str| at[k].as_f64().unwrap_or(0.0).max(1.0) as u32;
                        let (pw, ph) = (n("w") * 2, n("h") * 2);
                        let px: Vec<u8> = (0..pw * ph).flat_map(|i| if (i / pw / 12) % 4 == 2 && (24..pw / 2).contains(&(i % pw)) { [230, 230, 230, 255] } else { [90, 60, 30, 255] }).collect();
                        if let Some(w) = win() {
                            w.image("piece", &id, &px, pw, ph);
                        }
                        said(at);
                        Ok(())
                    })),
                );
            }
        }
        // An agent's page keeps running as if seen, wherever the person is.
        "agent-tab" => {
            let c = {
                let mut pages = a.pages.borrow_mut();
                let Some(p) = pages.get_mut(&tab) else { return };
                p.working = q["working"] == true;
                p.controller.clone().map(|c| (c, p.shown || p.working))
            };
            if let Some((c, on)) = c {
                unsafe {
                    let _ = c.SetIsVisible(on);
                }
            }
        }
        "site" | "zoom" => {
            let c = a.pages.borrow().get(&tab).and_then(|p| p.controller.clone());
            let Some(c) = c else { return };
            let mut z = 1.0;
            unsafe {
                let _ = c.ZoomFactor(&mut z);
                if what == "zoom" {
                    z = if q["step"] == 0 { 1.0 } else { (z + 0.1 * q["step"].as_f64().unwrap_or(0.0)).clamp(0.3, 5.0) };
                    let _ = c.SetZoomFactor(z);
                }
            }
            let secure = u32::from(a.pages.borrow().get(&tab).is_some_and(|p| p.url.starts_with("https://")));
            if let Some(w) = win() {
                w.answer("site", tab, &serde_json::json!({"secure": secure, "zoom": (z * 100.0).round(), "permissions": []}).to_string());
            }
        }
        "undo-close" => {
            let url = q["url"].as_str().unwrap_or("");
            let at = {
                let mut c = a.closed.borrow_mut();
                c.iter().rposition(|u| url.is_empty() || u == url).map(|i| c.remove(i))
            };
            if let Some(url) = &at {
                a.new_tab(url, "", true, q["front"] == true, false, 0);
            }
            if let Some(w) = win() {
                w.answer(what, 0, &serde_json::json!({"back": at.is_some()}).to_string());
            }
        }
        "bookmark" => {
            let Some((title, url)) = a.pages.borrow().get(&tab).map(|p| (p.title.clone(), p.url.clone())) else { return };
            let mut b = a.bookmarks.borrow_mut();
            let mut on = b.iter().any(|b| b.1 == url);
            if q["toggle"] == true {
                b.retain(|b| b.1 != url);
                if !on {
                    b.push((title, url));
                }
                on = !on;
            }
            if let Some(w) = win() {
                w.answer(what, tab, &serde_json::json!({"on": on, "toggled": q["toggle"] == true}).to_string());
            }
        }
        "bookmarks" => {
            let text = q["query"].as_str().unwrap_or("").to_lowercase();
            let items: Vec<_> = a.bookmarks.borrow().iter().filter(|b| b.0.to_lowercase().contains(&text) || b.1.contains(&text)).map(|b| serde_json::json!({"title": b.0, "url": b.1, "folder": "Other bookmarks"})).collect();
            if let Some(w) = win() {
                w.answer(what, 0, &serde_json::json!({"query": q["query"], "items": items}).to_string());
            }
        }
        "remove-bookmark" => a.bookmarks.borrow_mut().retain(|b| q["url"] != b.1.as_str()),
        "may-sleep" => {
            if let Some(w) = win() {
                w.answer(what, 0, &serde_json::json!({"tabs": q["tabs"]}).to_string());
            }
        }
        "preload" => {
            if let Some(w) = win() {
                w.answer(what, 0, &serde_json::json!({"on": q["on"].as_bool().unwrap_or(true)}).to_string());
            }
        }
        _ => a.wanted.borrow_mut().push(format!("{what} {tab}")),
    }
}

struct TestHost;

impl Host for TestHost {
    fn activate(&self, tab: u64, wake: bool) {
        let Some(a) = app() else { return };
        let (asleep, controller) = a.pages.borrow().get(&tab).map(|p| (p.asleep, p.controller.clone())).unwrap_or((false, None));
        if asleep && wake {
            a.make_page(tab);
            return;
        }
        if let Some(c) = controller {
            unsafe {
                let _ = c.MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
            }
        }
    }
    fn close(&self, tab: u64) {
        if let Some(a) = app() {
            a.close(tab);
        }
    }
    fn navigate(&self, tab: u64, action: u32) {
        if let Some(a) = app() {
            a.with_view(tab, |wv| unsafe {
                let _ = match action {
                    0 => wv.GoBack(),
                    1 => wv.GoForward(),
                    _ => wv.Reload(),
                };
            });
        }
    }
    fn open_text(&self, text: &str, tab: u64, _partition: u64) {
        let Some(a) = app() else { return };
        let url = address(text);
        if tab != 0 {
            let u = wide(&url);
            a.with_view(tab, |wv| unsafe {
                let _ = wv.Navigate(PCWSTR(u.as_ptr()));
            });
        } else {
            a.new_tab(&url, "", false, true, false, 0);
        }
    }
    fn restore(&self, url: &str, title: &str, _partition: u64, asleep: bool) {
        if let Some(a) = app() {
            a.new_tab(url, title, true, false, asleep, 0);
        }
    }
    fn sleep(&self, tab: u64) {
        let Some(a) = app() else { return };
        let c = {
            let mut pages = a.pages.borrow_mut();
            let Some(p) = pages.get_mut(&tab) else { return };
            p.asleep = true;
            p.webview = None;
            p.controller.take()
        };
        if let Some(c) = c {
            unsafe {
                let _ = c.Close();
            }
        }
        if let Some(w) = win() {
            w.set_tab_asleep(tab, true);
        }
    }
    fn panel_query(&self, query: &str, history: bool) {
        let (Some(a), Some(w)) = (app(), win()) else { return };
        let items = a.matches(query, 0.0, if history { 40 } else { 6 });
        w.set_suggestions(query, &items);
    }
    fn history_query(&self, query: &str, before: f64) {
        let (Some(a), Some(w)) = (app(), win()) else { return };
        let items = a.matches(query, before, 60);
        let more = items.len() == 60;
        w.set_history(query, &items, before != 0.0, more);
    }
    fn delete_history(&self, url: &str) {
        if let Some(a) = app() {
            a.history.borrow_mut().retain(|v| v.url != url);
        }
    }
    fn find(&self, tab: u64, text: &str, forward: bool, next: bool) {
        let Some(a) = app() else { return };
        let js_text = serde_json_escape(text);
        let script = format!(
            "(function(){{var t={js_text};if(!t){{window.getSelection().removeAllRanges();return [0,0];}}\
             var b=(document.body&&document.body.innerText||'').toLowerCase(),n=0,i=0,q=t.toLowerCase();\
             while((i=b.indexOf(q,i))>=0){{n++;i+=q.length;}}\
             {reset}var f=window.find(t,false,{back},true,false,false,false);\
             window.__tsubasaFind=(window.__tsubasaFind||0)+({step});if(window.__tsubasaFind<1)window.__tsubasaFind=n;if(window.__tsubasaFind>n)window.__tsubasaFind=1;\
             return [f?window.__tsubasaFind:0,n];}})()",
            reset = if next { "" } else { "window.getSelection().removeAllRanges();window.__tsubasaFind=0;" },
            back = !forward,
            step = if !next { 1 } else if forward { 1 } else { -1 },
        );
        let s = wide(&script);
        a.with_view(tab, move |wv| unsafe {
            let _ = wv.ExecuteScript(
                PCWSTR(s.as_ptr()),
                &ExecuteScriptCompletedHandler::create(Box::new(move |_, result| {
                    let nums: Vec<i32> = result.trim_matches(|c| c == '[' || c == ']').split(',').filter_map(|x| x.trim().parse().ok()).collect();
                    if let (Some(w), [ord, count]) = (win(), nums.as_slice()) {
                        w.set_find_result(tab, *ord, *count);
                    }
                    Ok(())
                })),
            );
        });
    }
    fn stop_find(&self, _tab: u64) {}
    fn browser_page(&self, which: u32) {
        let text = match which {
            1 => "Downloads go to your Downloads folder in the test host.",
            2 => "Extensions come with the Chromium build.",
            _ => "Browser settings come with the Chromium build.",
        };
        if let Some(w) = win() {
            w.with(|st| st.toast = Some((text.into(), std::time::Instant::now())));
        }
    }
    fn page_resized(&self, tab: u64, w: i32, h: i32) {
        let Some(a) = app() else { return };
        let c = {
            let mut pages = a.pages.borrow_mut();
            let Some(p) = pages.get_mut(&tab) else { return };
            p.size = (w, h);
            p.controller.clone()
        };
        if let Some(c) = c {
            unsafe {
                let _ = c.SetBounds(RECT { left: 0, top: 0, right: w, bottom: h });
            }
        }
    }
    fn page_shown(&self, tab: u64, shown: bool) {
        let Some(a) = app() else { return };
        let c = {
            let mut pages = a.pages.borrow_mut();
            let Some(p) = pages.get_mut(&tab) else { return };
            p.shown = shown;
            p.controller.clone().map(|c| (c, shown || p.working))
        };
        if let Some((c, shown)) = c {
            unsafe {
                let _ = c.SetIsVisible(shown);
            }
        }
    }
    fn permission_answer(&self, tab: u64, answer: u32) {
        let Some(a) = app() else { return };
        if let Some(ask) = a.asking.borrow_mut().remove(&tab) {
            let state = match answer {
                1 | 2 => COREWEBVIEW2_PERMISSION_STATE_ALLOW,
                0 => COREWEBVIEW2_PERMISSION_STATE_DENY,
                _ => COREWEBVIEW2_PERMISSION_STATE_DEFAULT,
            };
            unsafe {
                let _ = ask.args.SetState(state);
                let _ = ask.deferral.Complete();
            }
        }
    }
    fn closed(&self) {
        unsafe { PostQuitMessage(0) };
    }
}

fn serde_json_escape(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            c if (c as u32) < 0x20 || c == '\u{2028}' || c == '\u{2029}' => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

// --- The self test ---

const WM_STEP: u32 = WM_APP + 50;

fn sample_page(title: &str, hue: &str, body: &str) -> String {
    let html = format!(
        "<!doctype html><title>{title}</title><body style='margin:0;font:16px Segoe UI;background:{hue};color:#222'>\
         <div style='padding:56px 40px'><h1 style='font-size:40px;margin:0 0 16px'>{title}</h1><p>{body}</p>\
         <p style='opacity:.6'>A local page in Tsubasa's Windows test host.</p></div>"
    );
    let enc: String = html
        .bytes()
        .map(|b| match b {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b' ' | b':' | b',' | b'=' | b'(' | b')' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect::<String>()
        .replace(' ', "%20");
    format!("data:text/html;charset=utf-8,{enc}")
}

/// The window as drawn (pages too), whatever covers it on screen: the in-browser test's capture.
fn save_window_png(hwnd: HWND, path: &str) -> bool { tsubasa_win::probe::save_window_png(hwnd, path) }

/// The self test's parts, by their steps: all of it; the strip, the panel and real input; cards,
/// colours, prompts and full screen; the dock; settings, menus and boosts; agents; the agent chat, importing and other apps' addresses; what was closed,
/// bookmarks, Reader and sleep; Memory with Rewind, and Cuttings.
const PARTS: [(u32, u32); 9] = [(1, 33), (1, 16), (17, 25), (26, 33), (100, 118), (200, 203), (300, 330), (400, 430), (500, 540)];

struct SelfTest {
    out: String,
    step: Cell<u32>,
    log: RefCell<Vec<String>>,
    /// A page a step picked for a later one.
    other: Cell<u64>,
    /// The command panel's own window (search from anywhere).
    search: Cell<isize>,
    /// The first and last steps of the part this run does (the parts don't depend on each other:
    /// scripts/win.ps1 selftest runs them side by side).
    part: (u32, u32),
}

thread_local! {
    static TEST: RefCell<Option<Rc<SelfTest>>> = const { RefCell::new(None) };
}

/// The window's device pixels per DIP.
fn scale_of(w: &Win) -> f32 {
    let mut rc = RECT::default();
    unsafe {
        let _ = GetClientRect(w.hwnd, &mut rc);
    }
    (rc.right - rc.left) as f32 / w.size_dip().0.max(1.0)
}

fn in_front(w: &Win) -> bool {
    unsafe {
        let _ = SetForegroundWindow(w.hwnd);
        let fg = GetForegroundWindow();
        fg == w.hwnd || GetAncestor(fg, GA_ROOT) == w.hwnd
    }
}

fn real_move(w: &Win, x: f32, y: f32) -> bool {
    if !in_front(w) {
        return false;
    }
    let s = scale_of(w);
    let mut p = POINT { x: (x * s) as i32, y: (y * s) as i32 };
    unsafe {
        let _ = ClientToScreen(w.hwnd, &mut p);
        SetCursorPos(p.x, p.y).is_ok()
    }
}

/// A click as Windows delivers it: to whichever window is under the point (a hit window over a
/// page, a page, or Tsubasa's window itself), in that window's coordinates.
fn real_click(w: &Win, x: f32, y: f32) -> bool {
    if !real_move(w, x, y) {
        return false;
    }
    let s = scale_of(w);
    let mut p = POINT { x: (x * s) as i32, y: (y * s) as i32 };
    unsafe {
        let _ = ClientToScreen(w.hwnd, &mut p);
        let target = WindowFromPoint(p);
        if target.is_invalid() {
            return false;
        }
        let mut c = p;
        let _ = ScreenToClient(target, &mut c);
        let l = LPARAM(((c.y as u16 as isize) << 16) | (c.x as u16 as isize));
        let ok = PostMessageW(Some(target), WM_LBUTTONDOWN, WPARAM(1), l).is_ok() && PostMessageW(Some(target), WM_LBUTTONUP, WPARAM(0), l).is_ok();
        let mut cls = [0u16; 64];
        let n = GetClassNameW(target, &mut cls);
        TEST.with(|t| {
            if let Some(t) = t.borrow().as_ref() {
                t.log.borrow_mut().push(format!("  click went to a {} window", String::from_utf16_lossy(&cls[..n as usize])));
            }
        });
        ok
    }
}

/// Keys down (true) or up, in order, only while Tsubasa is in front.
fn real_keys(w: &Win, keys: &[(VIRTUAL_KEY, bool)]) -> bool {
    if !in_front(w) {
        return false;
    }
    let inputs: Vec<INPUT> = keys
        .iter()
        .map(|(vk, down)| INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: *vk, dwFlags: if *down { KEYBD_EVENT_FLAGS(0) } else { KEYEVENTF_KEYUP }, ..Default::default() } },
        })
        .collect();
    unsafe { SendInput(&inputs, std::mem::size_of::<INPUT>() as i32) as usize == inputs.len() }
}

fn real_text(w: &Win, text: &str) -> bool {
    if !in_front(w) {
        return false;
    }
    let mut inputs = vec![];
    for u in text.encode_utf16() {
        for up in [false, true] {
            inputs.push(INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 { ki: KEYBDINPUT { wScan: u, dwFlags: KEYEVENTF_UNICODE | if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) }, ..Default::default() } },
            });
        }
    }
    unsafe { SendInput(&inputs, std::mem::size_of::<INPUT>() as i32) as usize == inputs.len() }
}

fn press(vk: VIRTUAL_KEY, ctrl: bool, shift: bool, alt: bool) -> bool {
    let r = win().map(|w| w.test_key(vk.0, ctrl, shift, alt)).unwrap_or(false);
    // A frame, so what's drawn (and hit-tested) follows.
    if let Some(w) = win() {
        w.frame_now();
    }
    r
}

fn hit_rect(want: impl Fn(&tsubasa_win::win::Hit) -> bool) -> Option<tsubasa_win::gfx::R> {
    let w = win()?;
    w.frame_now();
    let r = w.test_hits().into_iter().rev().find(|(_, h)| want(h)).map(|(r, _)| r);
    if r.is_none() {
        TEST.with(|t| {
            if let Some(t) = t.borrow().as_ref() {
                t.log.borrow_mut().push("a control the test wanted isn't there".into());
            }
        });
    }
    r
}

/// One step of the self test; returns the delay before the next (None: done).
fn self_test_step(t: &SelfTest, step: u32) -> Option<u32> {
    use tsubasa_win::win::Hit;
    let w = win()?;
    let shot = |name: &str| {
        if name.ends_with("flying") { w.frame_now() } else { w.settle() }
        let path = format!("{}\\{name}.png", t.out);
        let ok = save_window_png(w.hwnd, &path);
        t.log.borrow_mut().push(format!("shot {name}: {}", if ok { "ok" } else { "failed" }));
    };
    let log = |s: String| t.log.borrow_mut().push(s);
    if step == 1 && t.part.0 != 1 {
        // What the skipped steps would have left for this part's first one.
        press(VK_ESCAPE, false, false, false);
        match t.part.0 {
            17 => {
                press(VK_O, true, false, true);
            }
            26 => {
                let id = w.focused_tab()?;
                w.test_core(|c| c.page_do(id, 1));
                w.frame_now();
                let folder = w.test_folds().first().map(|f| f.id)?;
                w.test_core(|c| c.folder_rename(folder, "Research"));
            }
            _ => {}
        }
        t.step.set(t.part.0);
        return Some(700);
    }
    if step > t.part.1 {
        return None;
    }
    if step >= 100 {
        return features::step(t, step);
    }
    match step {
        0 => {
            // An empty space opens the panel; the test starts from the strip.
            press(VK_ESCAPE, false, false, false);
            let a = app()?;
            a.new_tab(&sample_page("Tsubasa on Windows", "#fdfaf3", "Pages sit side by side on a strip; spaces stack. Ctrl+T opens the command panel."), "", false, true, false, 0);
            a.new_tab(&sample_page("Second page", "#eef4ff", "The focused page has the ring; the grip at the top opens its controls."), "", false, true, false, 0);
            a.new_tab(&sample_page("Third page", "#f3fff1", "Ctrl+Alt+← and → move between pages."), "", false, true, false, 0);
            Some(2500)
        }
        1 => {
            press(VK_ESCAPE, false, false, false);
            shot("1-strip");
            let pages = w.test_pages();
            log(format!("pages {} focused {:?}", pages.len(), w.focused_tab()));
            for p in &pages {
                log(format!("  page {} '{}' rect {:.0},{:.0} {:.0}x{:.0} flags {}", p.id, p.title, p.rect.x, p.rect.y, p.rect.w, p.rect.h, p.flags));
            }
            // Ctrl+Alt+← focuses the page before.
            let before = w.focused_tab();
            let took = press(VK_LEFT, true, false, true);
            log(format!("ctrl+alt+left taken {took}: focus {:?} -> {:?}", before, w.focused_tab()));
            Some(900)
        }
        2 => {
            shot("2-moved");
            // Hover the focused page's grip: it opens.
            let id = w.focused_tab()?;
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_hover(r.cx(), r.cy());
            Some(600)
        }
        3 => {
            shot("3-grip");
            let took = press(VK_T, true, false, false);
            log(format!("ctrl+t taken {took}"));
            w.test_type("second");
            Some(700)
        }
        4 => {
            shot("4-panel");
            let (info, rows) = w.test_panel();
            log(format!("panel open {} query '{}' rows {}", info.open, info.query, rows.len()));
            for r in rows.iter().take(6) {
                log(format!("  row kind {} '{}' keys '{}'", r.kind, r.title, r.keys));
            }
            press(VK_ESCAPE, false, false, false);
            let r = hit_rect(|h| *h == Hit::Settings)?;
            w.test_click(r.cx(), r.cy());
            Some(500)
        }
        5 => {
            shot("5-settings");
            log(format!("popover {:?}", w.test_pop()));
            // Bar to the top, then back.
            w.test_act("layout/Tab bar/1");
            Some(900)
        }
        6 => {
            shot("6-bar-top");
            w.test_act("layout/Tab bar/0");
            press(VK_ESCAPE, false, false, false);
            let r = hit_rect(|h| *h == Hit::Space)?;
            w.test_click(r.cx(), r.cy());
            Some(500)
        }
        7 => {
            shot("7-spaces");
            let r = hit_rect(|h| *h == Hit::PopNewSpace)?;
            w.test_click(r.cx(), r.cy());
            Some(900)
        }
        8 => {
            shot("8-new-space");
            // An empty space opens the panel; close it, then back to the first space.
            press(VK_ESCAPE, false, false, false);
            press(VK_1, false, false, true);
            Some(900)
        }
        9 => {
            log(format!("space back: focus {:?}", w.focused_tab()));
            press(VK_TAB, true, false, false);
            Some(500)
        }
        10 => {
            shot("9-switcher");
            w.page_key_up(VK_CONTROL.0);
            Some(800)
        }
        11 => {
            shot("10-switched");
            log(format!("focus after switcher {:?}", w.focused_tab()));
            // Real input from here: a click on the first page's tile in the dock.
            let first = w.test_pages().first().map(|p| p.id)?;
            let r = hit_rect(|h| *h == Hit::Dock(first))?;
            let front = in_front(w);
            let clicked = real_click(w, r.cx(), r.cy());
            log(format!("real click on dock tile {first} at {:.0},{:.0}: in front {front}, sent {clicked}", r.cx(), r.cy()));
            Some(900)
        }
        12 => {
            log(format!("focus after the real click {:?}", w.focused_tab()));
            // Real keys: Ctrl+T while the page has the keyboard (WebView2 hands Tsubasa its keys
            // first), then typing into the panel's field.
            real_keys(w, &[(VK_CONTROL, true), (VK_T, true), (VK_T, false), (VK_CONTROL, false)]);
            Some(500)
        }
        13 => {
            real_text(w, "third");
            Some(700)
        }
        14 => {
            shot("11-real-typing");
            let (info, rows) = w.test_panel();
            log(format!("real typing: panel open {} query '{}' first row '{}'", info.open, info.query, rows.first().map(|r| r.title.clone()).unwrap_or_default()));
            real_keys(w, &[(VK_ESCAPE, true), (VK_ESCAPE, false)]);
            Some(600)
        }
        15 => {
            // A real pointer over the focused page's grip: its hit window takes it and it opens.
            let id = w.focused_tab()?;
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            real_move(w, r.cx(), r.cy());
            Some(700)
        }
        16 => {
            shot("12-real-grip");
            let id = w.focused_tab()?;
            let open = hit_rect(|h| *h == Hit::GripClose(id)).is_some();
            log(format!("real hover opened the grip: {open}"));
            w.test_hover(5.0, 400.0);
            // Overview: Ctrl+Alt+O.
            let took = press(VK_O, true, false, true);
            log(format!("ctrl+alt+o taken {took}: overview {}", w.test_overview()));
            Some(500)
        }
        17 => {
            shot("13-overview");
            let last = w.test_pages().last().map(|p| p.id)?;
            let r = hit_rect(|h| *h == Hit::Overview(last))?;
            w.test_click(r.cx(), r.cy());
            Some(700)
        }
        18 => {
            log(format!("overview card: overview {} focus {:?}", w.test_overview(), w.focused_tab()));
            // Drag the last tab in the dock before the first.
            let order = |w: &Win| w.test_pages().iter().map(|p| p.id).collect::<Vec<_>>();
            let before = order(w);
            let (first, last) = (*before.first()?, *before.last()?);
            let a = hit_rect(|h| *h == Hit::Dock(last))?;
            let b = hit_rect(|h| *h == Hit::Dock(first))?;
            w.test_drag((a.cx(), a.cy()), (b.x + 2.0, b.cy()));
            w.frame_now();
            log(format!("dock drag: {before:?} -> {:?}", order(w)));
            Some(700)
        }
        19 => {
            // A page's right edge, 140 points wider.
            let id = w.focused_tab()?;
            let wid = |w: &Win| w.test_pages().iter().find(|p| p.id == id).map(|p| (p.rect.w, p.width)).unwrap_or_default();
            let _before = wid(w);
            let e = hit_rect(|h| *h == Hit::Edge(id))?;
            w.test_drag((e.cx(), e.cy()), (e.cx() + 140.0, e.cy()));
            Some(800)
        }
        20 => {
            let id = w.focused_tab()?;
            let p = w.test_pages().into_iter().find(|p| p.id == id)?;
            log(format!("edge drag: page {id} now {:.0} wide (width code {})", p.rect.w, p.width));
            shot("14-resized");
            // A wheel over a page is the page's: only over the bar does it move the strip.
            let moved = |y: f32| {
                let at = || w.test_pages().first().map_or(0.0, |p| p.rect.x);
                let was = at();
                w.test_hover(p.rect.x + p.rect.w / 2.0, y);
                w.with(|st| st.wheel(-2.0, 0.0));
                for _ in 0..40 {
                    std::thread::sleep(std::time::Duration::from_millis(8));
                    w.frame_now();
                }
                (at() - was).abs() > 20.0
            };
            let bar = hit_rect(|h| *h == Hit::Space)?.cy();
            log(format!("wheel: over a page moves the strip {}, over the bar {}", moved(p.rect.y + 200.0), moved(bar)));
            w.with(|st| st.wheel(2.0, 0.0));
            // A space's name and colours: Spaces, then its edit button.
            let r = hit_rect(|h| *h == Hit::Space)?;
            w.test_click(r.cx(), r.cy());
            let e = hit_rect(|h| *h == Hit::PopEditSpace(0))?;
            w.test_click(e.cx(), e.cy());
            Some(500)
        }
        21 => {
            shot("15-theme");
            log(format!("theme: icons {}", w.test_act("theme/icon")));
            w.frame_now();
            shot("15b-icons");
            w.test_act("theme/icon");
            w.frame_now();
            log(format!("theme popover {:?}", w.test_pop()));
            let before = w.test_theme(0);
            w.with(|st| st.space_picture(0, 2));
            let k = hit_rect(|h| *h == Hit::Pad)?;
            w.test_click(k.x + k.w * 0.72, k.y + k.h * 0.3);
            log(format!("theme: halftone {}", w.test_act("theme/dither/1")));
            let after = w.test_theme(0);
            log(format!("theme: source {} -> {}, hue {:.0} -> {:.0}, dither {} -> {}", before.source, after.source, before.hue[0], after.hue[0], before.dither, after.dither));
            // Rename it: the field has the name selected.
            w.test_type("Reading");
            press(VK_RETURN, false, false, false);
            log(format!("space name now '{}'", w.test_spaces().first().map(|s| s.name.clone()).unwrap_or_default()));
            Some(1500)
        }
        22 => {
            shot("16-theme-applied");
            // Separate logins, at the end: its own, asked first (the space has pages, they'd reload).
            let pad = hit_rect(|h| *h == Hit::Pad)?;
            w.test_wheel(pad.cx(), pad.cy(), -20.0);
            for _ in 0..40 {
                std::thread::sleep(std::time::Duration::from_millis(8));
                w.frame_now();
            }
            let r = hit_rect(|h| *h == Hit::PopLogins(1))?;
            w.test_click(r.cx(), r.cy());
            w.frame_now();
            log(format!("logins: asked {:?}", w.test_pop()));
            shot("16b-logins-ask");
            if let Some(r) = hit_rect(|h| *h == Hit::AskYes) {
                w.test_click(r.cx(), r.cy());
            }
            w.frame_now();
            log(format!("logins: own now {}", w.test_spaces().first().is_some_and(|s| s.isolated)));
            if let Some(r) = hit_rect(|h| *h == Hit::PopDone) {
                w.test_click(r.cx(), r.cy());
            }
            // A folder from the focused page, renamed.
            let id = w.focused_tab()?;
            w.test_core(|c| c.page_do(id, 1));
            w.frame_now();
            let folder = w.test_folds().first().map(|f| f.id)?;
            w.test_open_folder(folder);
            w.test_type("Research");
            press(VK_RETURN, false, false, false);
            log(format!("folders: {:?}", w.test_folds().iter().map(|f| f.name.clone()).collect::<Vec<_>>()));
            Some(800)
        }
        23 => {
            shot("17-folder");
            // A site asking for permissions.
            let id = w.focused_tab()?;
            w.show_permission(id, tsubasa_win::win::Prompt {
                site: "maps.example.com".into(),
                items: vec!["Know your location".into(), "Show notifications".into()],
                once: true,
                quiet: false, app: None
            });
            Some(500)
        }
        24 => {
            shot("18-permission");
            let id = w.focused_tab()?;
            let r = hit_rect(|h| *h == Hit::Prompt(id, 1))?;
            w.test_click(r.cx(), r.cy());
            log(format!("permission answered: prompts left {}", w.test_prompts()));
            w.set_tab_fullscreen(id, true);
            Some(900)
        }
        25 => {
            shot("19-fullscreen");
            log(format!("fullscreen {:?}", w.test_fullscreen()));
            let id = w.focused_tab()?;
            w.set_tab_fullscreen(id, false);
            Some(900)
        }
        26 => {
            shot("20-back-from-fullscreen");
            log(format!("fullscreen after {:?}", w.test_fullscreen()));
            // Rename the focused page: a double-click on its tab, a name, Enter.
            let id = w.focused_tab()?;
            let r = hit_rect(|h| *h == Hit::Dock(id))?;
            w.test_double_click(r.cx(), r.cy());
            log(format!("rename: popover {:?}", w.test_pop()));
            w.test_type("Notes");
            press(VK_RETURN, false, false, false);
            w.frame_now();
            let title = w.test_pages().into_iter().find(|p| p.id == id).map(|p| p.title).unwrap_or_default();
            log(format!("renamed page title '{title}'"));
            Some(600)
        }
        27 => {
            shot("21-renamed");
            // The folder's label in the dock closes it: its pages' tabs go, the label stays.
            let folder = w.test_folds().first().map(|f| f.id)?;
            let r = hit_rect(|h| *h == Hit::DockFold(folder))?;
            w.test_click(r.cx(), r.cy());
            w.frame_now();
            let tabs = w.test_hits().iter().filter(|(_, h)| matches!(h, Hit::Dock(_))).count();
            let label = w.test_hits().iter().any(|(_, h)| *h == Hit::DockFold(folder));
            log(format!("folder closed: collapsed {}, dock tabs {tabs}, label shown {label}", w.test_folds().first().is_some_and(|f| f.collapsed)));
            Some(700)
        }
        28 => {
            shot("22-folder-closed");
            let folder = w.test_folds().first().map(|f| f.id)?;
            if let Some(r) = hit_rect(|h| *h == Hit::DockFold(folder)) {
                w.test_click(r.cx(), r.cy());
            }
            // + at the dock's end opens Ctrl+T's panel.
            let r = hit_rect(|h| *h == Hit::DockPlus)?;
            w.test_click(r.cx(), r.cy());
            w.frame_now();
            log(format!("plus: panel open {}", w.test_panel().0.open));
            Some(600)
        }
        29 => {
            shot("23-plus");
            press(VK_ESCAPE, false, false, false);
            // An asleep page in front: its cover, then Enter wakes it.
            let focused = w.focused_tab()?;
            let other = w.test_pages().into_iter().find(|p| p.id != focused && !p.has(tsubasa_win::core::PAGE_PEEK))?.id;
            w.test_core(|c| {
                c.set(13, 0);
                c.sleep(other);
            });
            w.frame_now();
            TEST.with(|t| {
                if let Some(t) = t.borrow().as_ref() {
                    t.other.set(other);
                }
            });
            Some(700)
        }
        30 => {
            let other = TEST.with(|t| t.borrow().as_ref().map(|t| t.other.get()))?;
            w.test_core(|c| c.focus(other));
            log(format!("focus the asleep page {other}: now {:?}", w.focused_tab()));
            Some(900)
        }
        31 => {
            shot("24-asleep-cover");
            let id = w.focused_tab()?;
            let asleep = |w: &tsubasa_win::win::Win| w.test_pages().into_iter().find(|p| p.id == id).is_some_and(|p| p.has(tsubasa_win::core::PAGE_ASLEEP));
            log(format!("asleep in front: {}", asleep(w)));
            w.test_key(VK_RETURN.0, false, false, false);
            w.frame_now();
            log(format!("after Enter asleep: {}", asleep(w)));
            Some(900)
        }
        32 => {
            shot("25-woken");
            // Pick two pages in the dock (Ctrl-click: the page in front comes too), then sleep them
            // from the picked pages' bar.
            let front = w.focused_tab()?;
            let other = w.test_pages().into_iter().find(|p| p.id != front && !p.has(tsubasa_win::core::PAGE_ASLEEP))?.id;
            w.test_pick(other, false);
            w.frame_now();
            log(format!("picked {:?}", w.test_picked()));
            Some(500)
        }
        33 => {
            shot("26-picked");
            let picked = w.test_picked();
            let r = hit_rect(|h| *h == Hit::PickDo(1))?;
            w.test_click(r.cx(), r.cy());
            w.frame_now();
            let asleep: Vec<bool> = picked.iter().map(|id| w.test_pages().into_iter().find(|p| p.id == *id).is_some_and(|p| p.has(tsubasa_win::core::PAGE_ASLEEP))).collect();
            log(format!("slept picked: {asleep:?}, picked now {:?}", w.test_picked()));
            None
        }
        _ => None,
    }
}

unsafe extern "system" fn test_proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    if msg == WM_STEP {
        let t = TEST.with(|t| t.borrow().clone());
        if let Some(t) = t {
            let step = t.step.get();
            t.step.set(step + 1);
            match self_test_step(&t, step) {
                Some(ms) => {
                    let h = hwnd.0 as isize;
                    std::thread::spawn(move || {
                        std::thread::sleep(std::time::Duration::from_millis(ms as u64));
                        unsafe {
                            let _ = PostMessageW(Some(HWND(h as *mut _)), WM_STEP, WPARAM(0), LPARAM(0));
                        }
                    });
                }
                None => {
                    let log = t.log.borrow().join("\n");
                    let _ = std::fs::write(format!("{}\\selftest.txt", t.out), log);
                    unsafe { PostQuitMessage(0) };
                }
            }
        }
        return LRESULT(0);
    }
    unsafe { DefWindowProcW(hwnd, msg, w, l) }
}

pub fn main() {
    unsafe {
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    let args: Vec<String> = std::env::args().skip(1).collect();
    // Asked as the chat asks Claude Code: the self test's stand-in for it.
    if args.iter().any(|a| a == "--output-format") {
        return features::stand_in(&args);
    }
    let mut profile = std::env::var("LOCALAPPDATA").map(|d| format!("{d}\\Tsubasa\\TestHost")).unwrap_or_else(|_| ".tsubasa-profile".into());
    let mut selftest: Option<String> = None;
    let mut part = 0usize;
    let mut urls = vec![];
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--profile" if i + 1 < args.len() => {
                profile = args[i + 1].clone();
                i += 1;
            }
            "--selftest" if i + 1 < args.len() => {
                selftest = Some(args[i + 1].clone());
                i += 1;
            }
            "--part" if i + 1 < args.len() => {
                part = args[i + 1].parse().unwrap_or(0);
                i += 1;
            }
            u => urls.push(u.to_string()),
        }
        i += 1;
    }
    let _ = std::fs::create_dir_all(&profile);
    if let Some(out) = &selftest {
        let _ = std::fs::create_dir_all(out);
        // Its own pipe, its own idea of the person's folder, and watches that don't take an hour.
        unsafe {
            std::env::set_var("TSUBASA_AGENT_SOCKET", format!(r"\\.\pipe\tsubasa-selftest-{}", std::process::id()));
            std::env::set_var("TSUBASA_TEST_HOME", out);
            std::env::set_var("TSUBASA_TEST_WATCH", "1");
            std::env::set_var("TSUBASA_TEST_OFFSCREEN", "1");
        }
    }

    let app = Rc::new(App { closed: RefCell::default(), bookmarks: RefCell::default(), wanted: RefCell::default(), asking: RefCell::new(HashMap::new()), env: RefCell::new(None), pages: RefCell::new(HashMap::new()), next: Cell::new(1), waiting: RefCell::new(vec![]), history: RefCell::new(vec![]) });
    APP.with(|a| *a.borrow_mut() = Some(app.clone()));

    let (x, y, w, h) = if selftest.is_some() { (60, 60, 1360, 840) } else { (CW_USEDEFAULT, CW_USEDEFAULT, 1440, 900) };
    let window = match Win::create(Box::new(TestHost), x, y, w, h) {
        Ok(w) => w,
        Err(e) => {
            let m = wide(&format!("Tsubasa couldn't start its window: {e}"));
            unsafe { MessageBoxW(None, PCWSTR(m.as_ptr()), w!("Tsubasa"), MB_ICONERROR) };
            return;
        }
    };
    WIN.with(|c| c.set(&*window as *const Win));
    window.set_extras("script,protocol,agent-tab,site,zoom,undo-close,bookmark,bookmarks,remove-bookmark,may-sleep,preload,print,private-window", Rc::new(extra));

    // WebView2, then the pages waiting for it.
    let data = wide(&format!("{profile}\\WebView2"));
    let a2 = app.clone();
    let handler = CreateCoreWebView2EnvironmentCompletedHandler::create(Box::new(move |r, env| {
        if let (Ok(()), Some(env)) = (r, env) {
            *a2.env.borrow_mut() = Some(env);
            let waiting: Vec<Box<dyn FnOnce()>> = a2.waiting.borrow_mut().drain(..).collect();
            for f in waiting {
                f();
            }
        } else {
            let m = wide("WebView2 isn't available. Install the Microsoft Edge WebView2 Runtime to see pages in the test host.");
            unsafe { MessageBoxW(None, PCWSTR(m.as_ptr()), w!("Tsubasa"), MB_ICONWARNING) };
        }
        Ok(())
    }));
    unsafe {
        let _ = CreateCoreWebView2EnvironmentWithOptions(PCWSTR::null(), PCWSTR(data.as_ptr()), None, &handler);
    }

    if selftest.is_none() {
        window.open_store(&format!("{profile}\\Tsubasa.sqlite"));
    }
    // Only the part with real input (the first) needs to be in front.
    let scripted = selftest.is_none() && std::env::var("TSUBASA_SELFTEST").is_ok();
    window.show(if part > 1 || scripted { SW_SHOWNOACTIVATE } else { SW_SHOW });
    if scripted {
        // A script of the browser's own test (probe.rs), here.
        tsubasa_win::probe::maybe_start(&window);
    }
    if selftest.is_none() {
        let any = !app.pages.borrow().is_empty();
        for u in &urls {
            app.new_tab(&address(u), "", false, true, false, 0);
        }
        if !any && urls.is_empty() {
            app.new_tab("https://duckduckgo.com", "", false, true, false, 0);
        }
    }

    if let Some(out) = selftest {
        TEST.with(|t| *t.borrow_mut() = Some(Rc::new(SelfTest { out, step: Cell::new(0), log: RefCell::new(vec![]), other: Cell::new(0), search: Cell::new(0), part: PARTS[part.min(PARTS.len() - 1)] })));
        unsafe {
            let cls = wide("TsubasaSelfTest");
            let inst = GetModuleHandleW(None).unwrap_or_default();
            RegisterClassExW(&WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(test_proc),
                hInstance: inst.into(),
                lpszClassName: PCWSTR(cls.as_ptr()),
                ..Default::default()
            });
            let t = CreateWindowExW(WINDOW_EX_STYLE(0), PCWSTR(cls.as_ptr()), PCWSTR::null(), WINDOW_STYLE(0), 0, 0, 0, 0, Some(HWND_MESSAGE), None, Some(inst.into()), None).unwrap_or_default();
            if part <= 1 {
                let _ = SetForegroundWindow(window.hwnd);
            }
            let tt = t.0 as isize;
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_millis(1500));
                let _ = PostMessageW(Some(HWND(tt as *mut _)), WM_STEP, WPARAM(0), LPARAM(0));
            });
        }
    }

    unsafe {
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    window.save_now();
    // The pages first, then the window.
    for (_, p) in app.pages.borrow_mut().drain() {
        if let Some(c) = p.controller {
            unsafe {
                let _ = c.Close();
            }
        }
    }
    drop(window);
}
