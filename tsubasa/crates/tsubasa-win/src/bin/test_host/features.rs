//! The self test's later parts: the settings, menus and cards (4), and agents working through the
//! pipe with real pages from a small local server (5).

use std::cell::{Cell, RefCell};
use std::io::{BufRead, BufReader, Read, Write};
use std::sync::Mutex;
use std::sync::mpsc::{Receiver, channel};

use serde_json::{Value, json};
use tsubasa_win::win::{Hit, Pop, State};

use std::result::Result;

use super::*;

/// Whether the popover that's open is over (or as far under the window's edge as it goes) the button that opens it.
fn over(button: Hit) -> bool {
    let (Some(b), Some(card)) = (hit_rect(|h| *h == button), hit_rect(|h| *h == Hit::PopBody)) else { return false };
    let w = win().map_or(0.0, |w| w.size_dip().0);
    (card.cx() - b.cx()).abs() < 2.0 || (card.right() - (w - 10.0)).abs() < 2.0
}

/// The local pages: a shop whose price drops after a few visits, a form, things that ask.
pub fn serve() -> u16 {
    let l = std::net::TcpListener::bind("127.0.0.1:0").expect("a local port");
    let port = l.local_addr().map(|a| a.port()).unwrap_or(0);
    std::thread::spawn(move || {
        let prices = std::sync::Arc::new(Mutex::new(0u32));
        for s in l.incoming().flatten() {
            let prices = prices.clone();
            std::thread::spawn(move || answer(s, &prices));
        }
    });
    port
}

fn answer(mut s: std::net::TcpStream, prices: &Mutex<u32>) {
    let mut line = String::new();
    let mut r = BufReader::new(match s.try_clone() {
        Ok(s) => s,
        Err(_) => return,
    });
    let _ = r.read_line(&mut line);
    loop {
        let mut h = String::new();
        if r.read_line(&mut h).unwrap_or(0) <= 2 {
            break;
        }
    }
    let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
    let page = |title: &str, body: &str| format!("<!doctype html><title>{title}</title><meta name=viewport content='width=device-width'><body style='font:16px Segoe UI;margin:32px;background:#fbfaf6'>{body}");
    let (kind, extra, body) = match path.split('?').next().unwrap_or("/") {
        "/" => ("text/html", "", page("The Shop", "<h1>The Shop</h1><form action=/found><input name=q placeholder='Search the shop' aria-label='Search the shop'><button>Search</button></form>\
            <p><a href=/second>The second page</a> \u{B7} <a href=/second target=_blank>In a new tab</a> \u{B7} <a href=/file.txt download>Get the file</a></p>\
            <button onclick=\"document.querySelector('#said').textContent=confirm('Sure?')?'yes':'no'\">Ask me</button> <span id=said></span>\
            <p><input type=file aria-label='Your photo' onchange=\"document.querySelector('#up').textContent='got '+this.files[0].name\"> <span id=up></span></p>\
            <select aria-label=Size><option>Small<option>Large</select> <div class=banner style='padding:20px;background:#fdd'>Sign up to our newsletter!</div>")),
        "/found" => ("text/html", "", page("Found", &format!("<h1>Results for {}</h1>", path.split("q=").nth(1).unwrap_or("nothing")))),
        "/second" => ("text/html", "", page("Second", "<h1>The second page</h1><p>Its words.</p>")),
        "/article" => ("text/html", "", page("The Swallow", &format!(
            "<nav><a href=/>Home</a> <a href=/second>More</a></nav><article><h1>The Swallow</h1><p class=byline>By A Writer</p>{}</article><aside>Sign up!</aside>",
            "<p>A swallow in flight turns in less than its own length, and it does so without seeming to slow. People who watch them for a while begin to see why: the wing gives a little, the tail opens, and the air does the rest.</p>".repeat(8)
        ))),
        "/price" => {
            let mut n = prices.lock().unwrap();
            *n += 1;
            ("text/html", "", page("A Lamp", &format!("<h1>Lamp</h1><p class=price>\u{A3}{}.00</p>", if *n > 3 { 39 } else { 59 })))
        }
        // Something new on it each time it's opened, and a piece that changes.
        "/news" => {
            let mut n = prices.lock().unwrap();
            *n += 1;
            let story = |i: u32| format!("<li style='margin:12px 0'><a href='/story/{i}'>Story number {i}: the {} came home early this year</a></li>", ["swallows", "geese", "swifts", "terns", "cranes", "storks"][i as usize % 6]);
            let mut stories: String = (1..=8).rev().map(story).collect();
            if *n > 1 {
                stories = format!("<li style='margin:12px 0'>A whale was seen from the old pier</li>{stories}<li style='margin:12px 0'>The library opens its garden to readers</li>");
            }
            ("text/html", "", page("The Morning News", &format!(
                "<h1>The Morning News</h1><div id=times style='width:260px;padding:6px;background:#17324d;color:#fff;border-radius:10px'><b>Next buses</b><p>12 \u{B7} {} min</p><p>40 \u{B7} {} min</p></div><ul>{stories}</ul>", *n * 3, *n * 7
            )))
        }
        "/file.txt" => ("application/octet-stream", "Content-Disposition: attachment; filename=\"tsubasa selftest.txt\"\r\n", "hello".to_string()),
        _ => ("text/plain", "", "ok".to_string()),
    };
    let _ = write!(s, "HTTP/1.1 200 OK\r\nContent-Type: {kind}; charset=utf-8\r\n{extra}Content-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
    let _ = s.flush();
    let _ = s.read(&mut [0u8; 1]);
}

thread_local! {
    static PORT: Cell<u16> = const { Cell::new(0) };
    static WORK: RefCell<Option<Receiver<String>>> = const { RefCell::new(None) };
    static WAITED: Cell<u32> = const { Cell::new(0) };
}

/// What the browser would say it can do, for the parts of the interface that need more than
/// WebView2 gives, with something to show.
fn pretend(w: &Win, tab: u64) {
    w.test_state(|st| {
        for c in ["downloads", "download", "extensions", "extension", "media", "shield", "shield-off", "pip", "permission", "engine", "import", "import-sources", "open-app", "zoom", "site"] {
            st.ex.can.insert(c.into());
        }
    });
    w.answer("engines", 0, &json!({"names": ["Google", "DuckDuckGo", "Bing"], "current": 1, "version": "158.0"}).to_string());
    w.answer("site", tab, &json!({"secure": 1, "zoom": 110, "permissions": [{"key": "camera", "name": "Camera", "setting": 1}, {"key": "notifications", "name": "Notifications", "setting": 2}]}).to_string());
    w.answer("shield", tab, &json!({"blocked": 12}).to_string());
    w.answer("media", tab, &json!({"title": "A Song About Rain", "artist": "The Weather", "source": "example.com", "playing": true, "muted": false, "actions": 15, "volume": 0.7}).to_string());
    w.answer("downloads", 0, &json!([
        {"id": 1, "name": "a long report about the weather in 2026.pdf", "progress": 0.4, "state": 0, "detail": "4 of 10 MB"},
        {"id": 2, "name": "photo.jpg", "progress": 1.0, "state": 1, "detail": "2.1 MB \u{B7} example.com"},
        {"id": 3, "name": "setup.zip", "progress": 0.0, "state": 2, "detail": "Failed"}
    ]).to_string());
    w.answer("extensions", 0, &json!([{"id": "abc", "name": "uBlock Origin Lite", "pinned": true}, {"id": "def", "name": "Dark Reader", "pinned": false}]).to_string());
}

pub fn step(t: &SelfTest, step: u32) -> Option<u32> {
    let w = win()?;
    let log = |s: String| t.log.borrow_mut().push(s);
    let shot = |name: &str| {
        if name.ends_with("flying") { w.frame_now() } else { w.settle() }
        let ok = save_window_png(w.hwnd, &format!("{}\\{name}.png", t.out));
        log(format!("shot {name}: {}", if ok { "ok" } else { "failed" }));
    };
    let act = |name: &str| {
        w.frame_now();
        let there = w.test_act(name);
        if !there {
            log(format!("MISSING control {name}"));
        }
        w.frame_now();
    };
    match step {
        // --- 4: settings, menus, cards, boosts ---
        100 => {
            press(VK_ESCAPE, false, false, false);
            w.test_hold_menus(true);
            let dir = format!("{}\\store", t.out);
            let _ = std::fs::create_dir_all(&dir);
            w.open_store(&format!("{dir}\\Tsubasa.sqlite"));
            let port = serve();
            PORT.with(|p| p.set(port));
            let a = app()?;
            let id = a.new_tab(&format!("http://127.0.0.1:{port}/"), "", false, true, false, 0);
            t.other.set(id);
            Some(1800)
        }
        101 => {
            let id = t.other.get();
            pretend(w, id);
            press(VK_ESCAPE, false, false, false);
            w.test_core(|c| c.focus(id));
            w.frame_now();
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_right_click(r.cx(), r.cy());
            log(format!("page menu: {}", w.test_menu().join(" | ")));
            w.test_menu_pick("");
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_hover(r.cx(), r.cy());
            Some(700)
        }
        102 => {
            shot("30-bar-and-grip");
            let id = t.other.get();
            let r = hit_rect(|h| *h == Hit::GripSite(id))?;
            w.test_click(r.x + 20.0, r.cy());
            log(format!("site card: {}", w.test_pop() == Some(Pop::Site(id))));
            Some(500)
        }
        103 => {
            shot("31-site-card");
            press(VK_ESCAPE, false, false, false);
            let r = hit_rect(|h| *h == Hit::Downloads)?;
            w.test_click(r.cx(), r.cy());
            Some(400)
        }
        104 => {
            shot("32-downloads");
            log(format!("downloads: over its button {}", over(Hit::Downloads)));
            press(VK_ESCAPE, false, false, false);
            let r = hit_rect(|h| *h == Hit::Extensions)?;
            w.test_click(r.cx(), r.cy());
            Some(400)
        }
        105 => {
            shot("33-extensions");
            log(format!("extensions: over its button {}", over(Hit::Extensions)));
            press(VK_ESCAPE, false, false, false);
            let k = tsubasa_win::ui::key("player/go");
            if let Some(r) = hit_rect(|h| *h == Hit::Act(k)) {
                w.test_hover(r.cx(), r.cy());
            }
            Some(600)
        }
        106 => {
            shot("34-player");
            w.test_hover(700.0, 400.0);
            w.test_settings("General");
            Some(500)
        }
        107 => {
            shot("40-settings-general");
            act("settings/Spaces");
            Some(450)
        }
        108 => {
            shot("41-settings-spaces");
            w.test_state(|st| st.ui.set_text("rule/new", "https://www.figma.com/file"));
            // (It's further down the page.)
            w.test_wheel(800.0, 500.0, -100.0);
            shot("41-settings-spaces-end");
            act("rule/add");
            log(format!("link rules: {:?}", w.test_core(|c| c.link_rules())));
            act("settings/Layout");
            Some(450)
        }
        109 => {
            shot("42-settings-layout");
            act("set/Tab bar/Position/1");
            Some(500)
        }
        110 => {
            shot("43-settings-bar-top");
            act("set/Tab bar/Position/0");
            act("settings/Agents");
            Some(450)
        }
        111 => {
            shot("44-settings-agents");
            act("set/What they may do/Your pages");
            log(format!("a picker's menu: {}", w.test_menu().join(" | ")));
            w.test_menu_pick("All your pages");
            Some(400)
        }
        112 => {
            shot("45-ask");
            let was = w.test_core(|c| c.settings().0.agent_pages);
            act("ask/no");
            log(format!("a step up asks first: {was:?}, after Cancel {:?}", w.test_core(|c| c.settings().0.agent_pages)));
            act("settings/About");
            Some(450)
        }
        113 => {
            shot("46-settings-about");
            w.test_state(|st| st.ui.set_text("settings/find", "corners"));
            Some(400)
        }
        114 => {
            shot("47-settings-search");
            press(VK_ESCAPE, false, false, false);
            w.frame_now();
            log(format!("Esc closes the settings: {}", w.test_state(|st| st.sheet.is_none())?));
            let id = t.other.get();
            w.test_state(|st| st.boost_edit(id, None));
            Some(400)
        }
        115 => {
            w.test_state(|st| {
                st.ui.set_text("boost/name", "No newsletter");
                st.ui.set_text("boost/code", ".banner {\n  display: none;\n}\nh1 { color: rebeccapurple; }");
            });
            act("boost/code");
            press(VK_UP, false, false, false);
            press(VK_END, false, true, false);
            Some(300)
        }
        116 => {
            shot("48-boost-editor");
            press(VK_ESCAPE, false, false, false);
            act("boost/save");
            Some(2500)
        }
        117 => {
            let list = w.test_state(|st| st.boosts.all.clone())?;
            log(format!("boost kept: {}", list.iter().map(|b| format!("{} on {}", b["name"], b["scope"])).collect::<Vec<_>>().join(", ")));
            log(format!("editor closed: {}", w.test_state(|st| st.boosts.editor.is_none())?));
            shot("49-boosted");
            w.test_settings("Boosts");
            Some(500)
        }
        118 => {
            shot("50-settings-boosts");
            press(VK_ESCAPE, false, false, false);
            None
        }

        // --- 5: agents, through the pipe ---
        200 => {
            press(VK_ESCAPE, false, false, false);
            w.test_hold_menus(true);
            let dir = format!("{}\\store", t.out);
            let _ = std::fs::create_dir_all(&dir);
            w.open_store(&format!("{dir}\\Tsubasa.sqlite"));
            let port = serve();
            let (tx, rx) = channel();
            WORK.with(|x| *x.borrow_mut() = Some(rx));
            let out = t.out.clone();
            std::thread::spawn(move || {
                let mut kept = std::fs::File::create(format!("{out}\\agent.txt")).ok();
                let kept = RefCell::new(kept.take());
                agent(port, &out, &|s| {
                    if let Some(f) = kept.borrow_mut().as_mut() {
                        let _ = writeln!(f, "{s}");
                    }
                    let _ = tx.send(s);
                })
            });
            Some(300)
        }
        201 => {
            // Until the agent is done: its log, and the answers a person would give.
            let mut over = false;
            WORK.with(|x| {
                if let Some(rx) = x.borrow().as_ref() {
                    loop {
                        match rx.try_recv() {
                            Ok(l) => log(l),
                            Err(std::sync::mpsc::TryRecvError::Empty) => break,
                            Err(_) => {
                                over = true;
                                break;
                            }
                        }
                    }
                }
            });
            let waiting = w.test_state(|st| st.agents.cards.keys().next().copied())?;
            if let Some(tab) = waiting {
                w.test_core(|c| c.go(tab));
                w.frame_now();
                if WAITED.with(|n| n.replace(n.get() + 1)) == 3 {
                    shot("60-handoff");
                    act(&format!("agent/{tab}/yes"));
                }
            }
            t.step.set(if over { 202 } else { 201 });
            Some(if over { 100 } else { 150 })
        }
        202 => {
            log(format!("notified: {:?}", w.test_state(|st| st.notice.clone())?));
            w.test_settings("Agents");
            Some(400)
        }
        203 => {
            shot("61-settings-agents");
            None
        }

        // --- 6: the agent chat, importing, other apps' addresses ---
        300 => {
            press(VK_ESCAPE, false, false, false);
            w.test_hold_menus(true);
            let dir = format!("{}\\store", t.out);
            let _ = std::fs::create_dir_all(&dir);
            w.open_store(&format!("{dir}\\Tsubasa.sqlite"));
            // SAFETY: nothing else reads the environment now.
            unsafe {
                std::env::set_var("TSUBASA_AGENT_CLAUDE", std::env::current_exe().unwrap_or_default());
            }
            let port = serve();
            let a = app()?;
            a.new_tab(&format!("http://127.0.0.1:{port}/second"), "", false, true, false, 0);
            t.other.set(a.new_tab(&format!("http://127.0.0.1:{port}/"), "", false, true, false, 0));
            Some(1500)
        }
        301 => {
            let id = t.other.get();
            w.test_core(|c| c.focus(id));
            w.frame_now();
            w.test_state(|st| st.open_agents(20));
            w.frame_now();
            chat("asked from a page", &log);
            shot("70-chat-empty");
            w.test_type("Compare this with @sec");
            w.frame_now();
            chat("typed @sec", &log);
            shot("71-chat-picker");
            press(VK_RETURN, false, false, false);
            chat("chose it", &log);
            Some(200)
        }
        302 => {
            shot("72-chat-asks");
            press(VK_RETURN, false, false, false);
            chat("allowed", &log);
            shot("73-chat-chips");
            press(VK_RETURN, false, false, false);
            chat("sent", &log);
            Some(700)
        }
        303 => {
            let busy = w.test_state(|st| st.chat_state()["running"] == true)?;
            if busy && WAITED.with(|n| n.replace(n.get() + 1)) < 80 {
                if WAITED.with(Cell::get) == 1 {
                    shot("74-chat-capsule");
                    chat("working", &log);
                }
                t.step.set(303);
                return Some(100);
            }
            Some(500)
        }
        304 => {
            chat("answered", &log);
            shot("75-chat-note");
            act("agent/pill");
            chat("opened again", &log);
            Some(400)
        }
        305 => {
            shot("76-chat-answer");
            act("chat/steps");
            Some(300)
        }
        306 => {
            shot("77-chat-steps");
            w.test_type("please sign in for me");
            press(VK_RETURN, false, false, false);
            WAITED.with(|n| n.set(0));
            Some(300)
        }
        307 => {
            let needs = w.test_state(|st| st.agent_needs().is_some())?;
            if !needs && WAITED.with(|n| n.replace(n.get() + 1)) < 80 {
                t.step.set(307);
                return Some(100);
            }
            chat("needs the person", &log);
            shot("78-chat-needs-away");
            act("agent/pill");
            shot("79-chat-needs");
            act("chat/done");
            Some(1500)
        }
        308 => {
            chat("after the sign-in", &log);
            press(VK_ESCAPE, false, false, false);
            w.test_state(|st| st.open_agents(19));
            w.test_type("wait for me");
            press(VK_RETURN, false, false, false);
            Some(900)
        }
        309 => {
            chat("waiting", &log);
            press(VK_OEM_PERIOD, true, false, false);
            Some(900)
        }
        310 => {
            chat("stopped", &log);
            press(VK_OEM_4, true, false, false);
            chat("the list", &log);
            Some(300)
        }
        311 => {
            shot("80-chat-list");
            press(VK_ESCAPE, false, false, false);
            press(VK_N, true, false, false);
            chat("new chat", &log);
            press(VK_OEM_4, true, false, false);
            press(VK_RETURN, false, false, false);
            chat("opened from the list", &log);
            Some(200)
        }
        312 => {
            shot("81-chat-opened");
            press(VK_ESCAPE, false, false, false);
            chat("closed", &log);
            log(format!("granted after: {:?}", w.test_state(|st| st.agent_may_use(t.other.get()))?));
            pretend(w, t.other.get());
            w.test_state(|st| st.open_import());
            w.frame_now();
            shot("82-import-looking");
            w.answer("import-sources", 0, &json!([
                {"id": "chrome/Default", "browser": "Chrome", "profile": "Default", "bookmarks": true, "history": true, "arc": ""},
                {"id": "arc", "browser": "Arc", "profile": "", "bookmarks": true, "history": false, "arc": "C:\\nowhere\\StorableSidebar.json"}
            ]).to_string());
            w.frame_now();
            shot("83-import");
            log(format!("import offers: {}", w.test_state(|st| st.import_state())?));
            w.test_state(|st| {
                if let Some(i) = &mut st.import {
                    i.at = 1;
                }
            });
            w.frame_now();
            shot("84-import-arc");
            act("import/go");
            log(format!("importing: {}", w.test_state(|st| st.import_state())?));
            Some(200)
        }
        313 => {
            shot("85-import-busy");
            w.answer("imported", 0, &json!({"bookmarks": 1, "pages": 1204, "error": ""}).to_string());
            w.frame_now();
            shot("86-imported");
            log(format!("imported: {}", w.test_state(|st| st.ui.ask.as_ref().map(|a| format!("{} / {}", a.title, a.detail)).unwrap_or_default())?));
            press(VK_RETURN, false, false, false);
            let id = t.other.get();
            w.answer("open-app", id, &json!({"site": "127.0.0.1", "app": "Mail", "url": "mailto:someone@example.com?subject=Hello", "always": true}).to_string());
            w.frame_now();
            log(format!("app prompts: {}", w.test_prompts()));
            Some(300)
        }
        314 => {
            shot("87-open-app");
            let r = hit_rect(|h| matches!(h, Hit::Prompt(_, 2)))?;
            w.test_click(r.cx(), r.cy());
            log(format!("app prompts after: {}", w.test_prompts()));
            // Pages' pictures: made up here (the real ones come from the browser).
            for (n, p) in w.test_pages().iter().enumerate() {
                let (iw, ih) = (286u32, 337u32);
                let px: Vec<u8> = (0..iw * ih).flat_map(|i| {
                    let (x, y) = (i % iw, i / iw);
                    if y < 60 { [(60 + 40 * n).min(250) as u8, 90, 200, 255] } else if (y / 14) % 2 == 0 && x > 20 && x < 220 { [90, 90, 90, 255] } else { [245, 248, 250, 255] }
                }).collect();
                w.image("snapshot", &p.id.to_string(), &px, iw, ih);
            }
            press(VK_TAB, true, false, false);
            w.frame_now();
            shot("88-switcher");
            press(VK_ESCAPE, false, false, false);
            press(VK_O, true, false, true);
            w.frame_now();
            Some(400)
        }
        315 => {
            shot("89-overview");
            press(VK_ESCAPE, false, false, false);
            let id = t.other.get();
            let r = hit_rect(|h| *h == Hit::Dock(id))?;
            w.test_hover(r.cx(), r.cy());
            Some(700)
        }
        316 => {
            shot("90-dock-preview");
            w.test_hover(400.0, 400.0);
            w.test_core(|c| c.sleep(t.other.get()));
            w.frame_now();
            Some(500)
        }
        317 => {
            shot("91-asleep-cover");
            // Developer tools beside a page: a plain window stands in for them.
            let id = w.test_pages()[3].id;
            w.test_core(|c| c.focus(id));
            w.answer("devtools", id, &format!("{{\"window\":{}}}", drawer_window("Elements  Console  Sources  Network")));
            w.answer("developer", id, r#"{"errors":3,"network":2,"scheme":2,"reduceMotion":false,"cacheOff":true}"#);
            Some(1200)
        }
        318 => {
            let id = w.test_pages()[3].id;
            log(format!("devtools open: {:?}", w.test_with(|st| st.devtools_state(id).to_string())));
            shot("92-devtools");
            w.answer("devtools", id, r#"{"window":0}"#);
            Some(1200)
        }
        319 => {
            log(format!("devtools left: {:?}", w.test_with(|st| st.devtools.len())));
            // The command panel in its own window, as over another app.
            t.search.set(w.test_search().0 as isize);
            w.frame_now();
            Some(400)
        }
        320 => {
            let h = HWND(t.search.get() as *mut _);
            for c in "sec".encode_utf16() {
                unsafe { SendMessageW(h, WM_CHAR, Some(WPARAM(c as usize)), Some(LPARAM(0))) };
            }
            w.frame_now();
            Some(500)
        }
        321 => {
            let h = HWND(t.search.get() as *mut _);
            w.frame_now();
            log(format!("search from anywhere: {:?}", w.test_with(|st| st.search_state().to_string())));
            log(format!("shot 93-search-window: {}", if tsubasa_win::probe::save_window_png(h, &format!("{}\\93-search-window.png", t.out)) { "ok" } else { "failed" }));
            shot("94-search-behind");
            unsafe { SendMessageW(h, WM_KEYDOWN, Some(WPARAM(VK_ESCAPE.0 as usize)), Some(LPARAM(0))) };
            w.frame_now();
            Some(400)
        }
        322 => {
            w.frame_now();
            log(format!("search after Esc: {:?}", w.test_with(|st| st.search_state().to_string())));
            // The mini window: a page in a window of its own.
            let url = w.test_pages().iter().map(|p| p.url.clone()).find(|u| u.ends_with("/second")).unwrap_or_default();
            w.test_with(|st| st.core.open_mini(&url));
            Some(2500)
        }
        323 => {
            w.frame_now();
            log(format!("mini: {:?}", w.test_with(|st| st.mini_state().to_string())));
            let h = w.test_with(|st| st.mini_hwnd()).flatten().unwrap_or_default();
            log(format!("shot 95-mini: {}", if tsubasa_win::probe::save_window_png(h, &format!("{}\\95-mini.png", t.out)) { "ok" } else { "failed" }));
            shot("96-mini-behind");
            log(format!("mini find: {}", w.test_mini_key(VK_F.0, true, false, false)));
            for c in "words".encode_utf16() {
                unsafe { SendMessageW(h, WM_CHAR, Some(WPARAM(c as usize)), Some(LPARAM(0))) };
            }
            let mut r = RECT::default();
            unsafe {
                let _ = GetWindowRect(h, &mut r);
                let _ = SetWindowPos(h, None, r.left - 60, r.top, r.right - r.left + 100, r.bottom - r.top - 60, SWP_NOZORDER | SWP_NOACTIVATE);
            }
            Some(900)
        }
        324 => {
            w.frame_now();
            log(format!("mini finding: {:?}", w.test_with(|st| st.mini_state().to_string())));
            let h = w.test_with(|st| st.mini_hwnd()).flatten().unwrap_or_default();
            log(format!("shot 97-mini-find: {}", if tsubasa_win::probe::save_window_png(h, &format!("{}\\97-mini-find.png", t.out)) { "ok" } else { "failed" }));
            log(format!("mini esc: {}", w.test_mini_key(VK_ESCAPE.0, false, false, false)));
            log(format!("mini ctrl+l: {}", w.test_mini_key(VK_L.0, true, false, false)));
            Some(500)
        }
        325 => {
            w.frame_now();
            log(format!("mini address: {:?}", w.test_with(|st| format!("{} {}", st.mini_state(), st.search_state()))));
            w.test_with(|st| st.core.panel_close());
            w.frame_now();
            // Out of it, into the space.
            let before = w.test_pages().len();
            log(format!("mini open: {} pages {before}", w.test_act("mini/open")));
            Some(1200)
        }
        326 => {
            w.frame_now();
            log(format!("mini kept: {:?}", w.test_with(|st| st.mini_state().to_string())));
            shot("98-mini-kept");
            // And one that's closed from its header.
            w.test_with(|st| st.core.open_mini("https://example.com/"));
            Some(2000)
        }
        327 => {
            w.frame_now();
            log(format!("mini again: {:?}", w.test_with(|st| st.mini_state().to_string())));
            w.test_mini_key(VK_W.0, true, false, false);
            Some(900)
        }
        328 => {
            w.frame_now();
            log(format!("mini closed: {:?}", w.test_with(|st| st.mini_state().to_string())));
            // The shortcut, recorded in Settings.
            w.test_settings("general");
            w.frame_now();
            w.test_state(State::hotkey_pressed);
            let keys = |w: &Win| w.test_with(|st| (st.hotkey_label(), st.hotkey_detail()));
            log(format!("shortcut asked: {:?}", keys(w)));
            w.test_key(VK_K.0, false, true, false);
            log(format!("shortcut Shift+K refused: {:?}", keys(w)));
            w.test_key(VK_K.0, true, true, true);
            log(format!("shortcut Ctrl+Alt+Shift+K: {:?}", keys(w)));
            Some(700)
        }
        329 => {
            shot("99-shortcut");
            None
        }
        // --- 7: what was closed, bookmarks, Reader, printing, sleep ---
        400 => {
            press(VK_ESCAPE, false, false, false);
            w.test_hold_menus(true);
            let dir = format!("{}\\store", t.out);
            let _ = std::fs::create_dir_all(&dir);
            w.open_store(&format!("{dir}\\Tsubasa.sqlite"));
            let port = serve();
            PORT.with(|p| p.set(port));
            let a = app()?;
            a.new_tab(&format!("http://127.0.0.1:{port}/second"), "", false, true, false, 0);
            t.other.set(a.new_tab(&format!("http://127.0.0.1:{port}/article"), "", false, true, false, 0));
            Some(1800)
        }
        401 => {
            press(VK_ESCAPE, false, false, false);
            w.test_core(|c| c.focus(t.other.get()));
            w.frame_now();
            log(format!("ctrl+w {}", press(VK_W, true, false, false)));
            Some(500)
        }
        402 => {
            log(format!("closed: {} pages, said {}", w.test_pages().len(), said_in_grip(w)));
            shot("a0-closed");
            log(format!("ctrl+shift+t {}", press(VK_T, true, true, false)));
            Some(1500)
        }
        403 => {
            let id = w.focused_tab()?;
            t.other.set(id);
            let p = w.test_pages().into_iter().find(|p| p.id == id)?;
            log(format!("back: {} pages, in front '{}' {}", w.test_pages().len(), p.title, if p.url.ends_with("/article") { "ok" } else { "FAILED" }));
            log(format!("ctrl+d {}", press(VK_D, true, false, false)));
            Some(400)
        }
        404 => {
            log(format!("bookmarked {:?}, said {}", w.test_with(|st| st.bookmarked(t.other.get())), said_in_grip(w)));
            shot("a1-bookmarked");
            log(format!("ctrl+alt+b {}", press(VK_B, true, false, true)));
            Some(500)
        }
        405 => {
            let (info, rows) = w.test_panel();
            log(format!("bookmarks: open {} scope {} rows {:?}", info.open, info.scope, rows.iter().map(|r| (r.kind, r.title.clone())).collect::<Vec<_>>()));
            shot("a2-bookmarks");
            press(VK_BACK, true, false, false);
            Some(400)
        }
        406 => {
            let (_, rows) = w.test_panel();
            log(format!("after Ctrl+Backspace: {} rows, {} bookmarks", rows.len(), app()?.bookmarks.borrow().len()));
            press(VK_ESCAPE, false, false, false);
            log(format!("ctrl+alt+r {}", press(VK_R, true, false, true)));
            Some(1500)
        }
        407 => {
            let id = t.other.get();
            log(format!("reader: {:?}", w.test_with(|st| st.ev.reading.contains(&id))));
            w.test_state(|st| st.open_site(id));
            Some(700)
        }
        408 => {
            shot("a3-reader");
            act("reader/theme/2");
            act("reader/larger");
            Some(700)
        }
        409 => {
            shot("a4-reader-sepia");
            press(VK_ESCAPE, false, false, false);
            let id = t.other.get();
            w.test_state(|st| st.toggle_reader(id));
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_right_click(r.cx(), r.cy());
            log(format!("page menu: {}", w.test_menu().join(" | ")));
            w.test_menu_pick("Print\u{2026}");
            // The browser's own keys, with Tsubasa's window having the keyboard.
            w.test_state(|st| {
                st.key_with(VK_P.0, true, false, false, false);
                st.key_with(VK_N.0, true, true, false, false);
            });
            Some(700)
        }
        410 => {
            let id = t.other.get();
            log(format!("reader off: {:?}; asked the browser for {:?}", w.test_with(|st| !st.ev.reading.contains(&id)), app()?.wanted.borrow()));
            // A page with nothing to read.
            let plain = app()?.new_tab(&format!("http://127.0.0.1:{}/found", PORT.with(|p| p.get())), "", false, true, false, 0);
            t.search.set(plain as _);
            Some(1500)
        }
        411 => {
            w.test_state(|st| if let Some(id) = st.focused_id() { st.toggle_reader(id) });
            Some(1000)
        }
        412 => {
            log(format!("no article: said {}", said_in_grip(w)));
            w.test_settings("general");
            w.frame_now();
            Some(600)
        }
        413 => {
            shot("a5-settings");
            press(VK_ESCAPE, false, false, false);
            // The commands a browser hasn't stay out of the panel.
            press(VK_T, true, false, false);
            w.test_type("rewind");
            w.frame_now();
            let (_, rows) = w.test_panel();
            log(format!("rewind isn't offered: {}", !rows.iter().any(|r| r.title.contains("Rewind"))));
            press(VK_ESCAPE, false, false, false);
            // Several closed at once come back together.
            let ids: Vec<u64> = w.test_pages().iter().map(|p| p.id).collect();
            log(format!("pages {}", ids.len()));
            for _ in 0..2 {
                press(VK_W, true, false, false);
            }
            Some(700)
        }
        414 => {
            log(format!("after two closes {}, said {}", w.test_pages().len(), said_in_grip(w)));
            press(VK_T, true, true, false);
            press(VK_T, true, true, false);
            Some(1500)
        }
        415 => {
            log(format!("after two undos {}", w.test_pages().len()));
            shot("a6-back");
            for _ in 0..12 {
                press(VK_T, true, true, false);
            }
            Some(1500)
        }
        416 => {
            log(format!("nothing left: said {}", said_in_grip(w)));
            // An extension's side panel beside a page, then developer tools before it.
            let id = w.test_pages()[0].id;
            w.test_core(|c| c.focus(id));
            t.other.set(id);
            t.search.set(drawer_window("An extension's side panel"));
            w.answer("side", id, &format!("{{\"window\":{}.0,\"extension\":\"none\",\"name\":\"Reading Notes\"}}", t.search.get()));
            Some(1200)
        }
        417 => {
            let id = t.other.get();
            log(format!("side {:?}", w.test_with(|st| st.drawer_state(tsubasa_win::devtools::Kind::Side, id).to_string())));
            shot("a7-side");
            w.answer("devtools", id, &format!("{{\"window\":{}}}", drawer_window("Elements  Console  Sources  Network")));
            Some(1300)
        }
        418 => {
            let id = t.other.get();
            log(format!("tools {:?} side {:?}", w.test_with(|st| st.devtools_state(id).to_string()), w.test_with(|st| st.drawer_state(tsubasa_win::devtools::Kind::Side, id).to_string())));
            shot("a8-side-and-tools");
            w.answer("devtools", id, r#"{"window":0}"#);
            Some(1300)
        }
        419 => {
            let id = t.other.get();
            log(format!("tools gone {:?} side {:?}", w.test_with(|st| st.devtools_state(id).to_string()), w.test_with(|st| st.drawer_state(tsubasa_win::devtools::Kind::Side, id).to_string())));
            w.answer("side", id, r#"{"window":0}"#);
            Some(1300)
        }
        420 => {
            log(format!("drawers left: {:?}", w.test_with(|st| (st.devtools.len(), st.sides.len()))));
            // A page by its grip: the grip opens, its dots take it along the strip.
            let id = t.other.get();
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_hover(r.cx(), r.cy());
            Some(400)
        }
        421 => {
            let id = t.other.get();
            let r = hit_rect(|h| *h == Hit::GripMove(id))?;
            shot("a9-grip");
            log(format!("order {:?}", w.test_pages().iter().map(|p| p.id).collect::<Vec<_>>()));
            w.test_with(|st| {
                st.press(r.cx(), r.cy());
                for i in 1..=6 {
                    st.pointer = (r.cx() + i as f32 * 60.0, r.cy() + 20.0);
                    st.drag(r.cx() + i as f32 * 60.0, r.cy() + 20.0);
                }
            });
            w.frame_now();
            Some(700)
        }
        422 => {
            log(format!("moving {:?}", w.test_with(|st| st.moving_state().to_string())));
            shot("b0-moving");
            w.test_with(|st| st.release(700.0, 40.0, false));
            w.frame_now();
            Some(900)
        }
        423 => {
            log(format!("moved {:?}, order {:?}", w.test_with(|st| st.moving_state().to_string()), w.test_pages().iter().map(|p| p.id).collect::<Vec<_>>()));
            shot("b1-moved");
            // Taken again and Esc: back where it was.
            let id = t.other.get();
            w.test_with(|st| {
                st.begin_move(id, (300.0, 30.0));
                st.move_to(20.0, 60.0);
            });
            w.frame_now();
            Some(500)
        }
        424 => {
            log(format!("moving again {:?}", w.test_with(|st| st.moving_state().to_string())));
            press(VK_ESCAPE, false, false, false);
            w.frame_now();
            Some(900)
        }
        425 => {
            log(format!("after Esc {:?}, order {:?}", w.test_with(|st| st.moving_state().to_string()), w.test_pages().iter().map(|p| p.id).collect::<Vec<_>>()));
            // The last time ended in a crash.
            w.test_with(|st| {
                let file = st.prefs.folder().unwrap_or_default().join("Crash.txt");
                let _ = std::fs::write(file, "Tsubasa 0.1.0\nWindows 10.0.26200\nAccess violation 0xc0000005\n\nThread of the browser's own\n 0  chrome.dll + 0x1a2b3c\n 1  chrome.dll + 0x4d5e6f\n 2  tsubasa_win.dll + 0x9988\n 3  user32.dll + 0x1234\n\nchrome.dll 6950A1B2\ntsubasa_win.dll 694F0011\n");
                st.crashes_ready();
            });
            w.frame_now();
            Some(500)
        }
        426 => {
            shot("b2-crash-in-bar");
            w.test_with(|st| st.show_crash());
            w.frame_now();
            Some(400)
        }
        427 => {
            shot("b3-crash-report");
            let r = hit_rect(|h| *h == Hit::Act(tsubasa_win::ui::key("ask/no")))?;
            w.test_click(r.cx(), r.cy());
            w.frame_now();
            Some(400)
        }
        428 => {
            log(format!("not reported: {:?}, its file left: {:?}", w.test_with(|st| st.crash.is_none()), w.test_with(|st| st.prefs.folder().unwrap_or_default().join("Crash.txt").exists())));
            w.test_with(|st| {
                st.set_app_icon(5);
                st.open_settings("general");
            });
            w.frame_now();
            w.test_with(|st| {
                st.pointer = (800.0, 500.0);
                st.wheel(-9.0, 0.0);
            });
            w.frame_now();
            Some(500)
        }
        429 => {
            log(format!("icon {:?}", w.test_with(|st| (st.app_icon(), st.icons.len()))));
            shot("b4-app-icon");
            // What a screen reader finds, asked from another thread as one would.
            let (hwnd, dir) = w.test_with(|st| (st.hwnd.0 as isize, st.prefs.folder().unwrap_or_default())).unwrap_or_default();
            let _ = std::fs::remove_file(dir.join("read.txt"));
            std::thread::spawn(move || {
                let _ = std::fs::write(dir.join("read.txt"), read_aloud(hwnd).unwrap_or_else(|e| format!("FAILED {e}")));
            });
            Some(4000)
        }
        430 => {
            let dir = w.test_with(|st| st.prefs.folder().unwrap_or_default()).unwrap_or_default();
            log(format!("read aloud: {}", std::fs::read_to_string(dir.join("read.txt")).unwrap_or("FAILED: nothing yet".into())));
            log(format!("the icon after pressing Sky there: {:?}", w.test_with(|st| st.app_icon())));
            w.test_with(|st| st.close_settings());
            None
        }
        // --- 8: Memory with Rewind, and Cuttings ---
        500 => {
            press(VK_ESCAPE, false, false, false);
            w.test_hold_menus(true);
            w.test_state(|st| {
                st.ex.can.extend(["snapshot".to_string(), "piece".to_string()]);
                st.without();
            });
            let dir = format!("{}\\store", t.out);
            let _ = std::fs::create_dir_all(&dir);
            w.open_store(&format!("{dir}\\Tsubasa.sqlite"));
            let port = serve();
            PORT.with(|p| p.set(port));
            let a = app()?;
            for path in ["second", "article", "news"] {
                t.other.set(a.new_tab(&format!("http://127.0.0.1:{port}/{path}"), "", false, true, false, 0));
            }
            Some(1500)
        }
        501 => {
            press(VK_ESCAPE, false, false, false);
            press(VK_T, true, false, false);
            w.test_type("rewind");
            w.frame_now();
            let (_, rows) = w.test_panel();
            log(format!("rewind offered: {:?}", rows.iter().filter(|r| r.title.contains("Rewind")).map(|r| (r.title.clone(), r.detail.clone())).collect::<Vec<_>>()));
            shot("c0-command");
            press(VK_RETURN, false, false, false);
            Some(600)
        }
        502 => {
            log(format!("rewind before Memory's on: {}", rewind(w)));
            shot("c1-intro");
            act("rewind/on");
            log(format!("memory on {:?}", w.test_with(|st| st.memory_on())));
            w.test_state(|st| st.close_rewind());
            Some(7000)
        }
        503 => {
            // Another strip, some time later.
            let first = w.test_pages().iter().find(|p| p.title == "The Swallow")?.id;
            w.test_core(|c| c.focus(first));
            Some(5500)
        }
        504 => {
            w.test_state(|st| st.show(27));
            Some(1200)
        }
        505 => {
            log(format!("rewind: {}", rewind(w)));
            shot("c2-rewind");
            press(VK_LEFT, false, false, false);
            Some(700)
        }
        506 => {
            log(format!("a moment back: {}", rewind(w)));
            shot("c3-back");
            w.test_type("geese");
            Some(1200)
        }
        507 => {
            log(format!("geese: {}", rewind(w)));
            shot("c4-results");
            press(VK_RETURN, false, false, false);
            Some(900)
        }
        508 => {
            log(format!("after Return: {}, in front {:?}", rewind(w), front(w)));
            // The news again, in another page (a reload isn't another visit): there's more on it now.
            if rewind(w) != "closed" {
                w.test_state(|st| st.close_rewind());
            }
            let was = t.other.get();
            t.other.set(app()?.new_tab(&format!("http://127.0.0.1:{}/news", PORT.with(|p| p.get())), "", false, true, false, 0));
            w.test_core(|c| c.page_do(was, 3));
            Some(5000)
        }
        509 => {
            let id = t.other.get();
            log(format!("new on the page: {:?}, said {}", w.test_with(|st| st.news(id)), said_in_grip(w)));
            w.test_core(|c| c.focus(id));
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_hover(r.cx(), r.cy());
            Some(700)
        }
        510 => {
            shot("c5-news");
            act(&format!("news/{}", t.other.get()));
            Some(1200)
        }
        511 => {
            shot("c6-next-new");
            w.test_settings("Memory");
            w.frame_now();
            Some(500)
        }
        512 => {
            shot("c7-settings");
            w.test_with(|st| st.close_settings());
            let id = t.other.get();
            w.test_core(|c| c.focus(id));
            // Nothing cut yet.
            w.test_state(|st| st.show(30));
            log(format!("no board yet: said {}", said_in_grip(w)));
            let r = hit_rect(|h| *h == Hit::Grip(id))?;
            w.test_right_click(r.cx(), r.cy());
            log(format!("page menu: {}", w.test_menu().iter().any(|m| m.contains("Cut out a piece"))));
            press(VK_ESCAPE, false, false, false);
            w.test_state(|st| st.cut_out(id, None, Some("#times")));
            Some(650)
        }
        513 => {
            shot("d0-flying");
            Some(1500)
        }
        514 => {
            log(format!("cut: {}", cut(w, "")));
            shot("d1-board");
            // Dragged somewhere else, and made larger by its corner.
            let r = hit_rect(|h| matches!(h, Hit::Card(_)))?;
            w.test_drag((r.cx(), r.y + 20.0), (r.cx() + 203.0, r.y + 131.0));
            log(format!("dragged: {}", cut(w, "")));
            let r = hit_rect(|h| matches!(h, Hit::CardCorner(_)))?;
            w.test_drag((r.cx(), r.cy()), (r.cx() + 90.0, r.cy() + 10.0));
            log(format!("resized: {}", cut(w, "update")));
            Some(1500)
        }
        515 => {
            log(format!("updated: {}", cut(w, "")));
            let r = hit_rect(|h| matches!(h, Hit::Card(_)))?;
            w.test_hover(r.cx(), r.cy());
            Some(900)
        }
        516 => {
            shot("d2-moved");
            let r = hit_rect(|h| matches!(h, Hit::Card(_)))?;
            w.test_right_click(r.cx(), r.cy());
            log(format!("card's menu: {}", w.test_menu().join(" | ")));
            w.test_menu_pick("Rename\u{2026}");
            w.frame_now();
            w.test_type("My buses");
            shot("d3-rename");
            press(VK_RETURN, false, false, false);
            log(format!("renamed: {}", cut(w, "")));
            log(format!("removed: {}", cut(w, "remove")));
            Some(500)
        }
        517 => {
            shot("d4-undo");
            act("cut/undo");
            log(format!("undone: {}", cut(w, "")));
            // An agent's own, by words on the page; and one that isn't there.
            let id = t.other.get();
            let say = |st: &mut State, r: Result<String, String>| said_by_agent(st, r);
            w.test_state(|st| st.agent_cut("Claude", id, None, "h1", Some("Headline".into()), None, std::rc::Rc::new(say)));
            w.test_state(|st| st.agent_cut("Claude", id, None, "#nothing-here", None, None, std::rc::Rc::new(say)));
            Some(2500)
        }
        518 => {
            shot("d5-two");
            log(format!("agents' list: {:?}", w.test_with(|st| st.agent_cuttings())));
            log(format!("uncut c9: {:?}; c1: {:?}; c1 again: {:?}", w.test_with(|st| st.agent_uncut("c9")), w.test_with(|st| st.agent_uncut("c1")), w.test_with(|st| st.agent_uncut("c1"))));
            log(format!("left: {}", cut(w, "open")));
            Some(1500)
        }
        519 => {
            log(format!("its page: in front {:?}; {}", front(w), cut(w, "")));
            shot("d6-its-page");
            // The piece goes from the page.
            app()?.with_view(t.other.get(), |wv| unsafe {
                let s = wide("document.querySelector('#times').remove()");
                let _ = wv.ExecuteScript(PCWSTR(s.as_ptr()), None);
            });
            w.test_state(|st| st.show(30));
            Some(900)
        }
        520 => {
            cut(w, "update");
            Some(1500)
        }
        521 => {
            log(format!("gone from its page: {}", cut(w, "")));
            shot("d7-lost");
            w.test_state(|st| st.cuttings_save());
            let dir = w.test_with(|st| st.prefs.folder().unwrap_or_default()).unwrap_or_default().join("Tsubasa Cuttings");
            log(format!("kept: {} bytes, files {:?}", std::fs::metadata(dir.join("cuttings.json")).map_or(0, |m| m.len()), std::fs::read_dir(&dir).map(|d| d.count()).ok()));
            None
        }
        _ => None,
    }
}

fn rewind(w: &Win) -> String { w.test_with(|st| st.rewind_test()).unwrap_or_default() }
fn cut(w: &Win, act: &str) -> String {
    let r = w.test_state(|st| st.cut_test(act)).unwrap_or_default();
    w.frame_now();
    r
}
fn front(w: &Win) -> Option<String> { w.focused_tab().and_then(|id| w.test_pages().into_iter().find(|p| p.id == id)).map(|p| p.title) }
/// What an agent would be told, for the log.
fn said_by_agent(_: &mut State, r: Result<String, String>) {
    TEST.with(|t| if let Some(t) = t.borrow().as_ref() { t.log.borrow_mut().push(format!("an agent is told {r:?}")) });
}

/// The words in a grip just now.
fn said_in_grip(w: &Win) -> String { format!("{:?}", w.test_with(|st| st.ev.note.as_ref().map(|n| n.text.clone())).flatten()) }

/// Where the chat stands, for the log.
fn chat(when: &str, log: &dyn Fn(String)) {
    if let Some(s) = win().and_then(|w| w.test_state(|st| st.chat_state())) {
        log(format!("chat {when}: {s}"));
    }
}

/// Stands in for Claude Code: reads the question as it would, uses the page it was given through
/// the real `tsubasa` command, and answers in its stream's shape.
pub fn stand_in(args: &[String]) {
    let mut q = String::new();
    let _ = std::io::stdin().read_to_string(&mut q);
    let line = |v: Value| {
        let mut o = std::io::stdout();
        let _ = writeln!(o, "{v}");
        let _ = o.flush();
    };
    let session = args.iter().position(|a| a == "--resume").and_then(|i| args.get(i + 1)).cloned();
    let resumed = session.is_some();
    line(json!({"type": "system", "subtype": "init", "session_id": session.unwrap_or_else(|| "stand-in-1".into())}));
    let nap = |ms| std::thread::sleep(std::time::Duration::from_millis(ms));
    let mut n = 0;
    let mut run = |cmd: &str, args: &[&str]| -> String {
        n += 1;
        let id = format!("tool{n}");
        line(json!({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": id, "name": "Bash", "input": {"command": cmd}}]}}));
        let r = std::process::Command::new("tsubasa").args(args).output();
        let (ok, out) = r.map_or_else(|e| (false, format!("couldn't run tsubasa: {e}")), |o| (o.status.success(), format!("{}{}", String::from_utf8_lossy(&o.stdout), String::from_utf8_lossy(&o.stderr))));
        line(json!({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": id, "is_error": !ok, "content": out}]}}));
        out
    };
    // Only the person's words after the preamble decide what it does.
    let asked = q.rsplit("\n\n").next().unwrap_or("").to_string();
    if asked.contains("wait for me") {
        line(json!({"type": "assistant", "message": {"content": [{"type": "text", "text": "Waiting."}]}}));
        nap(20_000);
    }
    let names: Vec<String> = q.split_whitespace().filter(|w| w.starts_with('t') && w.len() > 1 && w[1..].bytes().all(|b| b.is_ascii_digit())).map(str::to_string).collect();
    let mut said = vec![];
    if asked.contains("sign in") {
        said.push(run("tsubasa handoff Sign in to the shop", &["handoff", "Sign in to the shop"]));
    } else {
        line(json!({"type": "assistant", "message": {"content": [{"type": "text", "text": "I'll read both pages."}]}}));
        for t in &names {
            said.push(run(&format!("tsubasa text -t {t}"), &["text", "-t", t]));
        }
        said.push(run("tsubasa nonsense", &["nonsense"]));
        nap(600);
    }
    let first = |s: &String| s.lines().find(|l| l.trim().len() > 2 && !l.starts_with("<<")).unwrap_or("nothing").trim().chars().take(60).collect::<String>();
    let list: String = said.iter().map(|s| format!("- **{}**\n", first(s))).collect();
    let text = format!(
        "## What I found\n\nThe pages say (resumed: {resumed}):\n\n{list}  - a nested one, with `code` in it\n\n1. A numbered line\n2. Another, with [a link](https://example.com/) and *emphasis*\n\n> A quoted line.\n\n```js\nconst lamp = 59;\n```\n\n| Page | Price |\n|---|---|\n| Lamp | \u{A3}59 |\n"
    );
    line(json!({"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}}));
    line(json!({"type": "result", "is_error": false, "duration_ms": 2300, "session_id": "stand-in-1"}));
}

struct Pipe {
    out: std::fs::File,
    lines: BufReader<std::fs::File>,
}

impl Pipe {
    fn ask(&mut self, cmd: &str, args: &[&str]) -> Result<String, String> {
        let q = json!({"id": 1, "cmd": cmd, "args": args}).to_string() + "\n";
        self.out.write_all(q.as_bytes()).map_err(|e| e.to_string())?;
        let mut l = String::new();
        self.lines.read_line(&mut l).map_err(|e| e.to_string())?;
        let v: Value = serde_json::from_str(&l).map_err(|e| format!("{e}: {l}"))?;
        if v["ok"] == true { Ok(v["out"].as_str().unwrap_or("").into()) } else { Err(v["error"].as_str().unwrap_or("?").into()) }
    }
}

fn agent(port: u16, out: &str, say: &dyn Fn(String)) {
    let name = tsubasa_win::pipe::name();
    let mut pipe = None;
    for _ in 0..30 {
        if let Ok(f) = std::fs::OpenOptions::new().read(true).write(true).open(&name) {
            pipe = f.try_clone().ok().map(|c| Pipe { out: c, lines: BufReader::new(f) });
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    let Some(mut p) = pipe else { return say("FAILED: no pipe to talk to".into()) };
    let site = format!("http://127.0.0.1:{port}");
    let mut snap = String::new();
    let mut n = 0;
    let stuck = std::time::Instant::now();
    let mut go = |p: &mut Pipe, cmd: &str, args: &[&str], want: &str| -> String {
        n += 1;
        if stuck.elapsed().as_secs() > 45 {
            say(format!("FAILED {n}. {cmd}: no time left"));
            return String::new();
        }
        let t0 = std::time::Instant::now();
        let r = p.ask(cmd, args);
        let text = r.clone().unwrap_or_else(|e| format!("error: {e}"));
        let ok = text.contains(want);
        say(format!("{} {n}. {cmd} {} ({} ms){}", if ok { "ok" } else { "FAILED" }, args.join(" "), t0.elapsed().as_millis(), if ok { String::new() } else { format!(": wanted \u{201C}{want}\u{201D}, got: {}", text.replace('\n', " / ").chars().take(500).collect::<String>()) }));
        text
    };
    // The ref on the snapshot's line with these words.
    let find = |snap: &str, words: &str| -> String { snap.lines().find(|l| l.contains(words)).and_then(|l| l.split_whitespace().next()).unwrap_or("e0").trim_start_matches(['+', '-']).to_string() };

    go(&mut p, "tabs", &[], "no pages");
    go(&mut p, "mine", &[], "hasn't shared");
    snap += &go(&mut p, "open", &[&site], "Search the shop");
    let field = find(&snap, "Search the shop");
    go(&mut p, "fill", &[&field, "lamp"], "");
    go(&mut p, "eval", &["document.querySelector('input').value"], "lamp");
    go(&mut p, "press", &["Enter"], "Found");
    let s = go(&mut p, "back", &[], "Search the shop");
    let size = find(&s, "Size");
    go(&mut p, "select", &[&size, "Large"], "");
    go(&mut p, "eval", &["document.querySelector('select').value"], "Large");
    let ask = find(&s, "Ask me");
    go(&mut p, "click", &[&ask], "Sure?");
    go(&mut p, "text", &[], "it waits until you answer");
    go(&mut p, "dialog", &["accept"], "accepted");
    go(&mut p, "eval", &["document.querySelector('#said').textContent"], "yes");
    let file = format!("{out}\\photo.txt");
    let _ = std::fs::write(&file, "a photo");
    let photo = find(&s, "Your photo");
    go(&mut p, "upload", &[&photo, &file], "uploaded 1 file");
    go(&mut p, "text", &[], "got photo.txt");
    let tab = find(&s, "In a new tab");
    go(&mut p, "click", &[&tab], "opened a new page t2");
    go(&mut p, "snapshot", &[], "The second page");
    go(&mut p, "close", &[], "closed");
    go(&mut p, "open", &[&format!("{site}/price")], "Lamp");
    let shot = go(&mut p, "shot", &[], ".png");
    say(format!("{} the picture is {} bytes", if std::fs::metadata(&shot).is_ok_and(|m| m.len() > 1000) { "ok" } else { "FAILED" }, std::fs::metadata(&shot).map(|m| m.len()).unwrap_or(0)));
    let _ = std::fs::remove_file(&shot);
    go(&mut p, "size", &["390x600", "mobile"], "390\u{D7}600");
    go(&mut p, "size", &["reset"], "its own size");
    go(&mut p, "wait", &["Lamp"], "there");
    go(&mut p, "watch", &["The lamp under 50", "d.querySelector('.price').textContent", "below 50", "30m"], "watching (w");
    go(&mut p, "watches", &[], "The lamp under 50");
    go(&mut p, "boost", &["add", "Green lamp", "127.0.0.1", "--intent", "make the title green", "--css", "h1 { color: rgb(0, 128, 0) !important; }", "--check", "the title is green", "getComputedStyle(d.querySelector('h1')).color === 'rgb(0, 128, 0)'"], "checks pass");
    go(&mut p, "boost", &["list"], "Green lamp");
    go(&mut p, "me", &[], "nothing saved yet");
    go(&mut p, "remember", &["phone", "01234 567890"], "kept");
    go(&mut p, "remember", &["my password", "x"], "aren't kept here");
    go(&mut p, "me", &["phone"], "01234 567890");
    go(&mut p, "forget", &["phone"], "forgot");
    go(&mut p, "handoff", &["Sign in to the shop"], "the person is done");
    // Checked by Tsubasa itself (TSUBASA_TEST_WATCH: every few seconds) until the price drops.
    let mut fired = false;
    for _ in 0..60 {
        if p.ask("watches", &[]).is_ok_and(|w| w.contains("fired")) {
            fired = true;
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(500));
    }
    say(format!("{} the watch fired", if fired { "ok" } else { "FAILED" }));
    go(&mut p, "nonsense", &[], "unknown command");
}

/// A plain window that stands in for a page's in a drawer.
fn drawer_window(text: &str) -> isize {
    use windows::Win32::UI::WindowsAndMessaging::*;
    let text = windows::core::HSTRING::from(text);
    unsafe { CreateWindowExW(WS_EX_TOOLWINDOW, windows::core::w!("EDIT"), &text, WS_POPUP | WINDOW_STYLE(ES_MULTILINE as u32), 0, 0, 400, 300, None, None, None, None) }.unwrap_or_default().0 as isize
}

/// Everything UI Automation finds in the window; then presses the icon "Sky".
fn read_aloud(hwnd: isize) -> windows::core::Result<String> {
    use windows::Win32::System::Com::*;
    use windows::Win32::UI::Accessibility::*;
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let a: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)?;
        let root = a.ElementFromHandle(windows::Win32::Foundation::HWND(hwnd as *mut _))?;
        let all = root.FindAll(TreeScope_Children, &a.CreateTrueCondition()?)?;
        let mut out = format!("{} in {:?}", all.Length()?, root.CurrentName()?.to_string());
        let mut sky = None;
        for i in 0..all.Length()? {
            let e = all.GetElement(i)?;
            let (name, r) = (e.CurrentName()?.to_string(), e.CurrentBoundingRectangle()?);
            let on = e.GetCurrentPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId).and_then(|t| t.CurrentToggleState()).map(|t| if t == ToggleState_On { " on" } else { " off" }).unwrap_or("");
            out += &format!("\n  {} {name:?}{on} {},{} {}x{}", e.CurrentControlType()?.0 - 50000, r.left, r.top, r.right - r.left, r.bottom - r.top);
            if name == "Sky" {
                sky = Some(e);
            }
        }
        match sky {
            Some(e) => e.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)?.Invoke()?,
            None => out += "\nFAILED: no Sky",
        }
        Ok(out)
    }
}
