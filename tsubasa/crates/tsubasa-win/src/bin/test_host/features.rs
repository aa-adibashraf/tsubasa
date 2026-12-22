//! The self test's later parts: the settings, menus and cards (4), and agents working through the
//! pipe with real pages from a small local server (5).

use std::cell::{Cell, RefCell};
use std::io::{BufRead, BufReader, Read, Write};
use std::sync::Mutex;
use std::sync::mpsc::{Receiver, channel};

use serde_json::{Value, json};
use tsubasa_win::win::{Hit, Pop};

use std::result::Result;

use super::*;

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
        "/price" => {
            let mut n = prices.lock().unwrap();
            *n += 1;
            ("text/html", "", page("A Lamp", &format!("<h1>Lamp</h1><p class=price>\u{A3}{}.00</p>", if *n > 3 { 39 } else { 59 })))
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
        for c in ["downloads", "download", "extensions", "extension", "media", "shield", "shield-off", "pip", "permission", "engine", "import", "zoom", "site"] {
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
        w.frame_now();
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
            press(VK_ESCAPE, false, false, false);
            let r = hit_rect(|h| *h == Hit::Extensions)?;
            w.test_click(r.cx(), r.cy());
            Some(400)
        }
        105 => {
            shot("33-extensions");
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
        _ => None,
    }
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
