//! A self test that runs inside the browser itself (Chromium with `tsubasa_win.dll`, not the
//! WebView2 test host): `TSUBASA_SELFTEST=<dir>` in the environment. Once the store is open it
//! drives the interface through what the browser really does (pages opened from the panel, real
//! clicks into pages, real keys while a page has the keyboard), checks every page window fills
//! its column, and writes a screenshot per step and `selftest.txt` to <dir>. The browser stays
//! open afterwards.

use std::cell::{Cell, RefCell};

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Threading::{AttachThreadInput, GetCurrentThreadId};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::Storage::Xps::{PRINT_WINDOW_FLAGS, PrintWindow};
use windows::core::PCWSTR;

use crate::gfx::R;
use crate::win::{Hit, Win};

pub const WM_PROBE: u32 = WM_APP + 4;

struct Probe {
    out: String,
    step: Cell<u32>,
    log: RefCell<Vec<String>>,
}

thread_local! {
    static PROBE: RefCell<Option<std::rc::Rc<Probe>>> = const { RefCell::new(None) };
    /// The private window opened last, for a script's `private` steps.
    static PRIVATE: Cell<*const Win> = const { Cell::new(std::ptr::null()) };
}

/// Starts the self test if the environment asks for one (after the store is open).
pub fn maybe_start(w: &Win) {
    let Ok(out) = std::env::var("TSUBASA_SELFTEST") else { return };
    let _ = std::fs::create_dir_all(&out);
    PROBE.with(|p| *p.borrow_mut() = Some(std::rc::Rc::new(Probe { out, step: Cell::new(0), log: RefCell::new(vec![]) })));
    later(w.hwnd, 3000);
}

/// A private window opened.
pub fn maybe_start_private(w: &Win) { PRIVATE.with(|p| p.set(w)); }

/// A window went.
pub fn gone(w: &Win) {
    if PRIVATE.with(|p| p.get()) == w as *const Win {
        PRIVATE.with(|p| p.set(std::ptr::null()));
    }
}

/// A line in the self test's log from anywhere in the interface (nothing without a test).
pub fn note(s: impl FnOnce() -> String) {
    PROBE.with(|p| {
        if let Some(p) = p.borrow().as_ref() {
            p.log.borrow_mut().push(format!("    . {}", s()));
        }
    });
}

thread_local! {
    /// The wheels over a page that came on to Tsubasa's window, and were left alone.
    static LEFT: Cell<u32> = const { Cell::new(0) };
}

/// Over every other window or not, without the keyboard.
fn on_top(hwnd: HWND, on: bool) {
    let _ = unsafe { SetWindowPos(hwnd, Some(if on { HWND_TOPMOST } else { HWND_NOTOPMOST }), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE) };
}

pub fn left_to_page() { LEFT.with(|n| n.set(n.get() + 1)); }

fn later(hwnd: HWND, ms: u32) {
    let h = hwnd.0 as isize;
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(ms as u64));
        unsafe {
            let _ = PostMessageW(Some(HWND(h as *mut _)), WM_PROBE, WPARAM(0), LPARAM(0));
        }
    });
}

fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain(std::iter::once(0)).collect() }

pub fn step(w: &Win) {
    let Some(p) = PROBE.with(|p| p.borrow().clone()) else { return };
    let n = p.step.get();
    p.step.set(n + 1);
    match run_step(w, &p, n) {
        Some(ms) => later(w.hwnd, ms),
        None => {
            let log = p.log.borrow().join("\n");
            let _ = std::fs::write(format!("{}\\selftest.txt", p.out), log);
            let _ = std::fs::write(format!("{}\\done", p.out), "");
            // TSUBASA_SELFTEST_CLOSE=1: then close the window, as a person would (the browser quits).
            if std::env::var("TSUBASA_SELFTEST_CLOSE").is_ok_and(|v| v == "1") {
                unsafe {
                    let _ = PostMessageW(Some(w.hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
                }
            }
        }
    }
}

/// The screen as it shows the window (the pages are the browser's own windows: a capture of
/// Tsubasa's window alone wouldn't have them).
pub fn save_window_png(hwnd: HWND, path: &str) -> bool { save_png(hwnd, path, real()) }

/// What's on screen over the window (other windows over it included: Chrome's bubbles).
pub fn save_screen_png(hwnd: HWND, path: &str) -> bool { save_png(hwnd, path, true) }

fn save_png(hwnd: HWND, path: &str, from_screen: bool) -> bool {
    unsafe {
        let mut r = RECT::default();
        if GetWindowRect(hwnd, &mut r).is_err() {
            return false;
        }
        let (w, h) = (r.right - r.left, r.bottom - r.top);
        let screen = GetDC(None);
        let mem = CreateCompatibleDC(Some(screen));
        let bmp = CreateCompatibleBitmap(screen, w, h);
        let old = SelectObject(mem, bmp.into());
        if from_screen {
            let _ = BitBlt(mem, 0, 0, w, h, Some(screen), r.left, r.top, SRCCOPY);
        } else {
            // The window's own content, whatever covers it on screen (PW_RENDERFULLCONTENT).
            let _ = PrintWindow(hwnd, mem, PRINT_WINDOW_FLAGS(2));
        }
        let mut bi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w,
                biHeight: -h,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut px = vec![0u8; (w * h * 4) as usize];
        GetDIBits(mem, bmp, 0, h as u32, Some(px.as_mut_ptr() as _), &mut bi, DIB_RGB_COLORS);
        SelectObject(mem, old);
        let _ = DeleteObject(bmp.into());
        let _ = DeleteDC(mem);
        ReleaseDC(None, screen);
        for p in px.chunks_exact_mut(4) {
            p[3] = 255;
        }
        let Ok(factory) = CoCreateInstance::<_, IWICImagingFactory>(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER) else { return false };
        let Ok(stream) = factory.CreateStream() else { return false };
        let wp = wide(path);
        if stream.InitializeFromFilename(PCWSTR(wp.as_ptr()), GENERIC_WRITE.0).is_err() {
            return false;
        }
        let Ok(enc) = factory.CreateEncoder(&GUID_ContainerFormatPng, std::ptr::null()) else { return false };
        let _ = enc.Initialize(&stream, WICBitmapEncoderNoCache);
        let mut frame = None;
        let _ = enc.CreateNewFrame(&mut frame, std::ptr::null_mut());
        let Some(frame) = frame else { return false };
        let _ = frame.Initialize(None);
        let _ = frame.SetSize(w as u32, h as u32);
        let mut fmt = GUID_WICPixelFormat32bppBGRA;
        let _ = frame.SetPixelFormat(&mut fmt);
        let _ = frame.WritePixels(h as u32, (w * 4) as u32, &px);
        let _ = frame.Commit();
        enc.Commit().is_ok()
    }
}

/// TSUBASA_SELFTEST_REAL=1: real input (SendInput, the window brought to the front) and screen
/// captures. Without it the test leaves the person's mouse, keyboard and windows alone: clicks and
/// keys are posted to the windows under the point and with the keyboard, the way Windows would
/// deliver them.
fn real() -> bool { std::env::var("TSUBASA_SELFTEST_REAL").is_ok_and(|v| v == "1") }

fn scale_of(w: &Win) -> f32 {
    let mut rc = RECT::default();
    unsafe {
        let _ = GetClientRect(w.hwnd, &mut rc);
    }
    (rc.right - rc.left) as f32 / w.size_dip().0.max(1.0)
}

/// Tsubasa's window in front (a background process may not take the foreground: borrow the
/// foreground thread's input state for the call).
fn in_front(w: &Win) -> bool {
    if !real() {
        return true;
    }
    unsafe {
        let fg = GetForegroundWindow();
        if fg == w.hwnd || GetAncestor(fg, GA_ROOT) == w.hwnd {
            return true;
        }
        let other = GetWindowThreadProcessId(fg, None);
        let me = GetCurrentThreadId();
        let _ = AttachThreadInput(me, other, true);
        let _ = BringWindowToTop(w.hwnd);
        let _ = SetForegroundWindow(w.hwnd);
        let _ = AttachThreadInput(me, other, false);
        let fg = GetForegroundWindow();
        fg == w.hwnd || GetAncestor(fg, GA_ROOT) == w.hwnd
    }
}

fn screen_point(w: &Win, x: f32, y: f32) -> POINT {
    let s = scale_of(w);
    let mut p = POINT { x: (x * s) as i32, y: (y * s) as i32 };
    unsafe {
        let _ = ClientToScreen(w.hwnd, &mut p);
    }
    p
}

fn send(inputs: &[INPUT]) -> bool { unsafe { SendInput(inputs, std::mem::size_of::<INPUT>() as i32) as usize == inputs.len() } }

fn mouse(flags: MOUSE_EVENT_FLAGS) -> INPUT { INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dwFlags: flags, ..Default::default() } } } }

fn real_move(w: &Win, x: f32, y: f32) -> bool {
    let p = screen_point(w, x, y);
    if !real() {
        return post_mouse(w.hwnd, p, WM_MOUSEMOVE, 0).is_some();
    }
    unsafe { SetCursorPos(p.x, p.y).is_ok() }
}

/// Tsubasa's own window under a screen point, deepest first (a hit window, a page's, Tsubasa's
/// itself), whatever other app's window is over it on screen.
fn own_window_at(top: HWND, p: POINT) -> HWND {
    let mut h = top;
    unsafe {
        loop {
            let mut c = p;
            let _ = ScreenToClient(h, &mut c);
            let child = ChildWindowFromPointEx(h, c, CWP_SKIPINVISIBLE | CWP_SKIPDISABLED);
            if child.is_invalid() || child == h {
                return h;
            }
            h = child;
        }
    }
}

/// A mouse message to Tsubasa's window under a screen point (never another app's).
fn post_mouse(top: HWND, p: POINT, msg: u32, buttons: usize) -> Option<HWND> {
    unsafe {
        let target = own_window_at(top, p);
        let mut c = p;
        let _ = ScreenToClient(target, &mut c);
        let l = LPARAM(((c.y as u16 as isize) << 16) | (c.x as u16 as isize));
        PostMessageW(Some(target), msg, WPARAM(buttons), l).ok()?;
        Some(target)
    }
}

/// A real click (SendInput), wherever Windows sends it.
fn real_click(w: &Win, x: f32, y: f32) -> String {
    if !in_front(w) || !real_move(w, x, y) {
        return "not in front".into();
    }
    let p = screen_point(w, x, y);
    if !real() {
        // As Windows does first: the click activates (WM_MOUSEACTIVATE goes up the parents).
        let target = own_window_at(w.hwnd, p);
        unsafe {
            let ht = SendMessageW(target, WM_NCHITTEST, None, Some(LPARAM(((p.y as u16 as isize) << 16) | (p.x as u16 as isize))));
            let _ = SendMessageW(target, WM_MOUSEACTIVATE, Some(WPARAM(GetAncestor(target, GA_ROOT).0 as usize)), Some(LPARAM((WM_LBUTTONDOWN as isize) << 16 | (ht.0 & 0xffff))));
        }
        post_mouse(w.hwnd, p, WM_LBUTTONDOWN, 1);
        return post_mouse(w.hwnd, p, WM_LBUTTONUP, 0).map(class_of).unwrap_or_default();
    }
    let target = unsafe { WindowFromPoint(p) };
    send(&[mouse(MOUSEEVENTF_LEFTDOWN), mouse(MOUSEEVENTF_LEFTUP)]);
    class_of(target)
}

fn class_of(h: HWND) -> String {
    let mut cls = [0u16; 96];
    let n = unsafe { GetClassNameW(h, &mut cls) };
    String::from_utf16_lossy(&cls[..n.max(0) as usize])
}

/// The window with this thread's keyboard (Tsubasa's or a page's).
fn key_target(w: &Win) -> HWND {
    let f = unsafe { GetFocus() };
    if f.is_invalid() { w.hwnd } else { f }
}

fn real_keys(w: &Win, keys: &[(VIRTUAL_KEY, bool)]) -> bool {
    if !real() {
        // Posted keys pass the message hook as typed ones do; Alt makes them system keys.
        let alt = keys.iter().any(|(k, d)| *k == VK_MENU && *d);
        for (vk, down) in keys {
            let target = key_target(w);
            let sys = alt && *vk != VK_MENU || *vk == VK_MENU;
            let msg = match (down, sys) {
                (true, false) => WM_KEYDOWN,
                (false, false) => WM_KEYUP,
                (true, true) => WM_SYSKEYDOWN,
                (false, true) => WM_SYSKEYUP,
            };
            let l = if *down { 1 } else { 0xC000_0001u32 as isize };
            unsafe {
                // GetKeyState follows posted keys only once they're read: set the modifiers too.
                let mut ks = [0u8; 256];
                let _ = GetKeyboardState(&mut ks);
                ks[vk.0 as usize] = if *down { 0x80 } else { 0 };
                let _ = SetKeyboardState(&ks);
                let _ = PostMessageW(Some(target), msg, WPARAM(vk.0 as usize), LPARAM(l));
            }
        }
        return true;
    }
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
    send(&inputs)
}

fn real_chord(w: &Win, mods: &[VIRTUAL_KEY], key: VIRTUAL_KEY) -> bool {
    let mut k: Vec<(VIRTUAL_KEY, bool)> = mods.iter().map(|m| (*m, true)).collect();
    k.push((key, true));
    k.push((key, false));
    k.extend(mods.iter().rev().map(|m| (*m, false)));
    real_keys(w, &k)
}

fn real_text(w: &Win, text: &str) -> bool {
    if !real() {
        for u in text.encode_utf16() {
            unsafe {
                let _ = PostMessageW(Some(key_target(w)), WM_CHAR, WPARAM(u as usize), LPARAM(1));
            }
        }
        return true;
    }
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
    send(&inputs)
}

fn hit_rect(w: &Win, want: impl Fn(&Hit) -> bool) -> Option<R> {
    w.frame_now();
    w.test_hits().into_iter().rev().find(|(_, h)| want(h)).map(|(r, _)| r)
}

/// Which window has the keyboard, by class (and whether it's inside Tsubasa's window).
fn focus_info(w: &Win) -> String {
    unsafe {
        // The browser's thread (this one): whatever app is in front, which of its windows is
        // active and has the keyboard.
        let fg = if real() { GetForegroundWindow() } else { GetActiveWindow() };
        let tid = if real() { GetWindowThreadProcessId(fg, None) } else { GetCurrentThreadId() };
        let mut gi = GUITHREADINFO { cbSize: std::mem::size_of::<GUITHREADINFO>() as u32, ..Default::default() };
        let _ = GetGUIThreadInfo(tid, &mut gi);
        let f = gi.hwndFocus;
        let mine = f == w.hwnd || IsChild(w.hwnd, f).as_bool();
        let root = GetAncestor(f, GA_ROOT);
        let mut title = [0u16; 128];
        let n = GetWindowTextW(root, &mut title);
        let mut r = RECT::default();
        let _ = GetWindowRect(root, &mut r);
        format!(
            "{} ({}; root {} '{}' visible {} at {},{} {}x{}; foreground {} '{}')",
            class_of(f),
            if mine { "inside Tsubasa" } else { "elsewhere" },
            class_of(root),
            String::from_utf16_lossy(&title[..n.max(0) as usize]),
            IsWindowVisible(root).as_bool(),
            r.left,
            r.top,
            r.right - r.left,
            r.bottom - r.top,
            class_of(fg),
            if fg == w.hwnd { "Tsubasa" } else { "other" }
        )
    }
}

/// Every page window against its column: placed at 0,0 and the column's height, at least its
/// width (wider while the column animates).
/// Chromium's window for a page's contents, and whether it shows (none in the WebView2 host).
fn contents_window(page: HWND) -> Option<(HWND, bool)> {
    let h = unsafe { FindWindowExW(Some(page), None, windows::core::w!("Chrome_RenderWidgetHostHWND"), PCWSTR::null()) }.ok()?;
    Some((h, unsafe { IsWindowVisible(h) }.as_bool()))
}

fn geometry(w: &Win, p: &Probe) -> bool {
    let mut ok = true;
    for (id, column, page) in w.test_tab_windows() {
        if page.is_invalid() {
            continue;
        }
        unsafe {
            let (mut c, mut r) = (RECT::default(), RECT::default());
            let _ = GetClientRect(column, &mut c);
            let _ = GetWindowRect(page, &mut r);
            let mut tl = POINT { x: r.left, y: r.top };
            let _ = ScreenToClient(column, &mut tl);
            let visible = IsWindowVisible(column).as_bool();
            let good = !visible || (tl.x == 0 && tl.y == 0 && r.bottom - r.top == c.bottom && r.right - r.left >= c.right);
            // And what's in it: Chromium's own window for the page's contents, where they are and
            // showing (a page whose view something else moved or hid leaves a band, or a blank).
            let inner = if visible { contents_window(page) } else { None };
            if let Some((h, there)) = inner {
                let mut i = RECT::default();
                let _ = GetWindowRect(h, &mut i);
                if !there || i.top != r.top || i.left != r.left {
                    ok = false;
                    p.log.borrow_mut().push(format!("  BAD contents of {id}: at {},{} in the page's window, showing {there}", i.left - r.left, i.top - r.top));
                }
            }
            if !good {
                ok = false;
                p.log.borrow_mut().push(format!(
                    "  BAD page {id}: column {}x{}, page at {},{} {}x{}",
                    c.right,
                    c.bottom,
                    tl.x,
                    tl.y,
                    r.right - r.left,
                    r.bottom - r.top
                ));
            }
        }
    }
    ok
}

/// TSUBASA_SELFTEST_SCRIPT=<file>: its lines instead, one a step (`#`: not one), for what the browser
/// gives beyond pages. `open <url>`, `wait <ms>`, `shot <name>`, `act <control>`, `ask <what>
/// [json]` (about the page in front), `key [ctrl+][alt+][shift+]<vk in hex>`, `site`, `downloads`,
/// `mini <url>`, `minikey [ctrl+]<vk>`, `minitype <text>`, `minishot <name>` (the mini window's),
/// `grab <x>`, `hold <x>`, `drop` (the front page along the strip), `drawers` (beside it), `crash`, `crashed` (its report, the next time), `type <text>`, `reader`, `translate`, `show <n>` (the core's Show), `pages`, `rows` (the panel's), `note` (words in
/// a grip), `cut <css selector>` (out of the front page), `cuttings [open, update, remove, undo]` (and how they are), `rewind` (how
/// it is), `news` (on the front page), `close`, `private <step>` (in the private window), `extensions`, `over <hit>` and `press <hit>` (a control by its `Hit`), `theme [source dither two-tone grain darkness]`,
/// `pin [n]` (a pinned site's card, in the panel), `pagewheel <notches> [ms]` (over the front page, and how long to wait), `pagepoint <from the right> <down>` (the pointer on it), `pageclick <x> <y> [n]`, `tab <n>`, `keys <letters>`, `keyboard` (whose it is), `strip` (where that has it), `settings [page]`, `import`, `developer <n>`, `said` (what the browser last told).
fn run_script(w: &Win, file: &str, n: u32, shot: &dyn Fn(&Win, &str), log: &dyn Fn(String)) -> Option<u32> {
    let text = std::fs::read_to_string(file).unwrap_or_default();
    let line = text.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')).nth(n as usize)?;
    let (mut verb, mut rest) = line.split_once(' ').unwrap_or((line, ""));
    let mut w = w;
    if verb == "private" {
        match PRIVATE.with(|p| unsafe { p.get().as_ref() }) {
            Some(p) => w = p,
            None => {
                log(format!("> {line}: no private window"));
                return Some(100);
            }
        }
        (verb, rest) = rest.split_once(' ').unwrap_or((rest, ""));
    }
    let rest = rest.trim();
    let front = w.test_pages().iter().find(|p| p.flags & crate::core::PAGE_FOCUSED != 0).map_or(0, |p| p.id);
    log(format!("> {line} (page {front})"));
    let mut wait = 700;
    match verb {
        "open" => {
            w.with(|st| st.out.push_back(crate::win::Out::Open(rest.into(), 0, 0)));
            wait = 3000;
        }
        "mini" => {
            w.with(|st| st.core.open_mini(rest));
            wait = 3000;
        }
        // The front page in Peek; `now` a picture without waiting for what moves.
        "peek" => drop(w.with(|st| st.core.tab_float(front, 1))),
        "now" => {
            w.frame_now();
            let dir = std::env::var("TSUBASA_SELFTEST").unwrap_or_default();
            log(format!("  now: {}", save_window_png(w.hwnd, &format!("{dir}\\{rest}.png"))));
        }
        "prompt" => w.show_permission(front, crate::win::Prompt { site: "maps.example.com".into(), items: rest.split(',').map(String::from).collect(), once: true, quiet: false, app: None }),
        "said-note" => drop(w.with(|st| st.note(front, '\u{E73E}', rest))),
        // As an agent at work on the front page, pointing at the middle of it.
        "agent" => drop(w.with(|st| st.agent_seem(front, rest))),
        "minikey" => log(format!("  taken: {}", u16::from_str_radix(rest.trim_start_matches("ctrl+"), 16).is_ok_and(|vk| w.test_mini_key(vk, rest.starts_with("ctrl+"), false, false)))),
        "minitype" => {
            w.with(|st| rest.encode_utf16().for_each(|c| st.wm_char(c)));
        }
        "minishot" => {
            w.frame_now();
            let h = w.test_with(|st| st.mini_hwnd()).flatten().unwrap_or_default();
            let dir = std::env::var("TSUBASA_SELFTEST").unwrap_or_default();
            log(format!("  mini {}: {} {}", rest, save_window_png(h, &format!("{dir}\\{rest}.png")), w.test_with(|st| st.mini_state().to_string()).unwrap_or_default()));
        }
        "wait" => wait = rest.parse().unwrap_or(1000),
        "shot" => shot(w, rest),
        "type" => w.test_type(rest),
        "close" => unsafe {
            let _ = PostMessageW(Some(w.hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
        },
        "grab" | "hold" | "drop" => {
            let x = rest.parse().unwrap_or(0.0);
            w.with(|st| match verb {
                "grab" => {
                    // (The person's own pointer may be over the window, its button up.)
                    st.ui.hold = true;
                    st.picture_for_move();
                    st.begin_move(front, (x, 20.0));
                }
                "hold" => st.move_to(x, 40.0),
                _ => st.end_move(true),
            });
            w.frame_now();
            log(format!("  moving {}", w.test_with(|st| st.moving_state().to_string()).unwrap_or_default()));
        }
        // As a mistake in the browser would.
        "crash" => unsafe { std::ptr::null_mut::<u8>().write_volatile(1) },
        "crashed" => {
            log(format!("  {}", w.test_with(|st| st.crash.as_ref().map(|c| format!("{}\n{}", c.when, c.text))).flatten().unwrap_or("no report".into())));
            w.with(|st| st.show_crash());
        }
        "drawers" => {
            use crate::devtools::Kind;
            log(format!("  tools {:?} side {:?}", w.test_with(|st| st.drawer_state(Kind::Tools, front).to_string()), w.test_with(|st| st.drawer_state(Kind::Side, front).to_string())));
        }
        "cut" => drop(w.with(|st| st.cut_out(front, None, Some(rest)))),
        "cuttings" => log(format!("  {:?}", w.with(|st| st.cut_test(rest)))),
        "rewind" => log(format!("  {:?}", w.test_with(|st| st.rewind_test()))),
        "news" => log(format!("  memory {:?}, {:?} new", w.test_with(|st| st.memory_on()), w.test_with(|st| st.news(front)))),
        "reader" => drop(w.with(|st| st.toggle_reader(front))),
        "translate" => drop(w.with(|st| st.toggle_translation(front))),
        "show" => drop(w.with(|st| st.show(rest.parse().unwrap_or(0)))),
        "pages" => {
            for p in w.test_pages() {
                log(format!("  page {} '{}' {} flags {} bookmarked {:?} reading {:?}", p.id, p.title, p.url, p.flags, w.test_with(|st| st.bookmarked(p.id)).flatten(), w.test_with(|st| st.ev.reading.contains(&p.id))));
            }
        }
        "rows" => {
            let (info, rows) = w.test_panel();
            log(format!("  panel open {} scope {} query '{}'", info.open, info.scope, info.query));
            for r in rows.iter().take(12) {
                log(format!("    {} '{}' '{}'", r.kind, r.title, r.sub));
            }
        }
        "note" => log(format!("  note: {:?}", w.test_with(|st| st.ev.note.as_ref().map(|n| n.text.clone())).flatten())),
        "pagewheel" => {
            // `pagewheel <notches>`: the wheel over the middle of the front page, as Windows gives it
            // to the page's own window; then where the strip is, and what came back from the page.
            let front = w.test_pages().into_iter().find(|p| p.flags & crate::core::PAGE_FOCUSED != 0);
            if let Some(p) = front {
                let at = screen_point(w, p.rect.x + p.rect.w / 2.0, p.rect.y + p.rect.h / 2.0);
                let to = own_window_at(w.hwnd, at);
                // Chromium gives a wheel to whatever is on the screen there, which may be another
                // program's window: this one goes on top (not in front) until `strip`.
                let covered = |w: &Win| unsafe { GetAncestor(WindowFromPoint(at), GA_ROOT) } != w.hwnd;
                let was = covered(w);
                on_top(w.hwnd, true);
                if covered(w) {
                    log(format!("  not sent: another window is over the page ({was} before)"));
                    on_top(w.hwnd, false);
                    return Some(50);
                }
                let n: i32 = rest.split(' ').next().and_then(|n| n.parse().ok()).unwrap_or(-3);
                for _ in 0..n.abs() {
                    let turn = (120 * n.signum()) as i16 as u16 as usize;
                    let _ = unsafe { PostMessageW(Some(to), WM_MOUSEWHEEL, WPARAM(turn << 16), LPARAM(((at.y & 0xffff) << 16 | (at.x & 0xffff)) as isize)) };
                }
                log(format!("  {n} to {}{}", class_of(to), if was { ", which was covered" } else { "" }));
            }
            wait = rest.split(' ').nth(1).and_then(|ms| ms.parse().ok()).unwrap_or(900);
        }
        // `pagepoint <from its right edge> <down>`: the pointer there on the front page. (The real one is
        // elsewhere, so Windows soon says it left: once more for each picture.)
        "pagepoint" => {
            let front = w.test_pages().into_iter().find(|p| p.flags & crate::core::PAGE_FOCUSED != 0);
            let mut to = rest.split(' ').filter_map(|n| n.parse::<f32>().ok());
            if let (Some(p), Some(dx), Some(dy)) = (front, to.next(), to.next()) {
                let at = screen_point(w, p.rect.x + p.rect.w - dx, p.rect.y + dy);
                let to = own_window_at(w.hwnd, at);
                let mut c = at;
                unsafe {
                    let _ = ScreenToClient(to, &mut c);
                    let _ = PostMessageW(Some(to), WM_MOUSEMOVE, WPARAM(0), LPARAM(((c.y & 0xffff) << 16 | (c.x & 0xffff)) as isize));
                }
            }
            wait = 30;
        }
        // `pageclick <x> <y> [n]`: a click there on the front page (or the nth), as Windows gives it to
        // the page's window. `tab <n>`: the nth's, in the bar.
        "tab" => {
            if let Some(p) = rest.parse::<usize>().ok().and_then(|n| w.test_pages().get(n).cloned()) {
                if let Some(r) = hit_rect(w, |h| *h == Hit::Dock(p.id)) {
                    w.test_click(r.cx(), r.cy());
                }
            }
        }
        "pageclick" => {
            let mut to = rest.split(' ').filter_map(|n| n.parse::<f32>().ok());
            let (x, y, n) = (to.next(), to.next(), to.next());
            let page = match n {
                Some(n) => w.test_pages().get(n as usize).cloned(),
                None => w.test_pages().into_iter().find(|p| p.flags & crate::core::PAGE_FOCUSED != 0),
            };
            if let (Some(p), Some(x), Some(y)) = (page, x, y) {
                let at = screen_point(w, p.rect.x + x, p.rect.y + y);
                let to = own_window_at(w.hwnd, at);
                unsafe {
                    let _ = SendMessageW(to, WM_MOUSEACTIVATE, Some(WPARAM(GetAncestor(to, GA_ROOT).0 as usize)), Some(LPARAM((WM_LBUTTONDOWN as isize) << 16 | HTCLIENT as isize)));
                }
                post_mouse(w.hwnd, at, WM_MOUSEMOVE, 0);
                post_mouse(w.hwnd, at, WM_LBUTTONDOWN, 1);
                post_mouse(w.hwnd, at, WM_LBUTTONUP, 0);
            }
            wait = 400;
        }
        // `keys <letters>`: to the window with the keyboard. `keyboard`: which page's window that is, and
        // which one Windows' text service is on (they're to be the same).
        "keys" => {
            for c in rest.to_uppercase().bytes() {
                real_keys(w, &[(VIRTUAL_KEY(c as u16), true), (VIRTUAL_KEY(c as u16), false)]);
            }
            wait = 400;
        }
        "keyboard" => {
            let whose = |h: HWND| {
                let page = w.test_with(|st| st.tabs.iter().find(|(_, t)| t.page == h || unsafe { IsChild(t.page, h) }.as_bool()).map(|(id, _)| *id)).flatten();
                match page {
                    Some(id) => format!("page {id}"),
                    None if h == w.hwnd => "Tsubasa".into(),
                    None => format!("{h:?} {}", class_of(h)),
                }
            };
            let text = unsafe {
                use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
                use windows::Win32::UI::TextServices::{CLSID_TF_ThreadMgr, ITfThreadMgr};
                CoCreateInstance::<_, ITfThreadMgr>(&CLSID_TF_ThreadMgr, None, CLSCTX_INPROC_SERVER)
                    .and_then(|m| m.GetFocus())
                    .and_then(|d| d.GetTop())
                    .and_then(|c| c.GetActiveView())
                    .and_then(|v| v.GetWnd())
            };
            log(format!("  keyboard: {}; text: {}", whose(unsafe { GetFocus() }), text.map_or_else(|e| format!("none ({e})"), whose)));
            for p in w.test_pages() {
                log(format!("  page {} '{}' {}{}", p.id, p.title, if p.flags & crate::core::PAGE_FOCUSED != 0 { "in front" } else { "" }, if p.flags & crate::core::PAGE_ASLEEP != 0 { " asleep" } else { "" }));
            }
            wait = 30;
        }
        "strip" => {
            let at = w.test_pages().iter().find(|p| p.flags & crate::core::PAGE_FOCUSED != 0).map(|p| p.rect.x.round());
            on_top(w.hwnd, false);
            log(format!("  the front page at {at:?}; {} wheels came back from pages", LEFT.with(|n| n.replace(0))));
            wait = 50;
        }
        "over" | "press" => {
            // By how a `Hit` is written: `over Close`, `press PanelPin(0)`.
            let r = w.test_with(|st| st.hits.iter().rev().find(|(_, h)| format!("{h:?}") == rest).map(|(r, _)| *r)).flatten();
            match r {
                Some(r) if verb == "over" => w.test_hover(r.cx(), r.cy()),
                Some(r) => w.test_click(r.cx(), r.cy()),
                None => log("  not there".into()),
            }
        }
        "theme" => {
            // `theme`: the space's popover. `theme <source> <dither> <two-tone> <grain> <darkness>`: its look.
            let v: Vec<f32> = rest.split_whitespace().filter_map(|v| v.parse().ok()).collect();
            let space = w.test_with(|st| st.current_space()).unwrap_or(0);
            if let [source, dither, two_tone, grain, darkness] = v[..] {
                w.with(|st| {
                    st.space_picture(space, source as usize);
                    st.edit_space_theme(space, |t| (t.dither, t.two_tone, t.grain, t.darkness) = (dither as u32, two_tone > 0.0, grain, darkness));
                });
                wait = 2500;
            } else {
                w.with(|st| st.open_theme(space));
            }
        }
        "pin" => drop(w.with(|st| st.edit_pin(rest.parse().unwrap_or(u32::MAX)))),
        "act" => log(format!("  there: {}", w.test_act(rest))),
        "ask" => {
            let (what, json) = rest.split_once(' ').unwrap_or((rest, "{}"));
            let what: &'static str = Box::leak(what.to_string().into_boxed_str());
            w.with(|st| st.ask_host(what, front, serde_json::from_str(json).unwrap_or_default()));
        }
        "key" => {
            let vk = u16::from_str_radix(rest.rsplit('+').next().unwrap_or(""), 16).unwrap_or(0);
            log(format!("  taken: {}", w.test_key(vk, rest.contains("ctrl+"), rest.contains("shift+"), rest.contains("alt+"))));
        }
        "pick" => {
            // `pick <extensions,by,commas> [several] [only]`: as a page would ask.
            let mut words = rest.split(' ');
            let kinds: Vec<&str> = words.next().unwrap_or("").split(',').filter(|k| !k.is_empty()).collect();
            let v = serde_json::json!({"id": 9, "extensions": kinds, "all": !rest.contains("only"), "multiple": rest.contains("several"), "title": ""});
            w.with(|st| st.files_asked(&v));
        }
        "files" => log(format!("  {}", w.test_with(|st| st.files_test()).unwrap_or_default())),
        "site" => drop(w.with(|st| st.open_site(front))),
        "downloads" => drop(w.with(|st| st.open_downloads())),
        "extensions" => drop(w.with(|st| st.open_extensions())),
        "settings" => drop(w.with(|st| st.open_settings(rest))),
        "import" => drop(w.with(|st| st.open_import())),
        "developer" => drop(w.with(|st| st.developer(front, rest.parse().unwrap_or(0)))),
        "said" => {
            let s = w.with(|st| {
                let ex = &st.ex;
                let mut can: Vec<_> = ex.can.iter().cloned().collect();
                can.sort();
                let mut images: Vec<_> = ex.images.keys().cloned().collect();
                images.sort();
                serde_json::json!({
                    "can": can, "site": ex.site.get(&front), "blocked": ex.blocked.get(&front), "media": ex.media, "downloads": ex.downloads,
                    "extensions": ex.extensions, "engines": ex.engines, "developer": ex.developer.get(&front), "hover": ex.hover.as_ref().map(|h| &h.1),
                    "images": images, "devtools": st.devtools_state(front), "side": st.drawer_state(crate::devtools::Kind::Side, front), "import": st.import_state(),
                })
                .to_string()
            });
            log(format!("  {}", s.unwrap_or_default()));
        }
        _ => log(format!("  no such step: {verb}")),
    }
    Some(wait)
}

fn run_step(w: &Win, p: &Probe, n: u32) -> Option<u32> {
    let shot_of = |w: &Win, name: &str| {
        w.settle();
        if real() {
            unsafe {
                let _ = SetWindowPos(w.hwnd, Some(HWND_TOP), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
        }
        let path = format!("{}\\{name}.png", p.out);
        let ok = save_window_png(w.hwnd, &path);
        let g = geometry(w, p);
        let ps: Vec<String> = w.test_pages().iter().map(|x| format!("{}:{}", x.id, x.flags)).collect();
        p.log.borrow_mut().push(format!("  pages id:flags {}", ps.join(" ")));
        p.log.borrow_mut().push(format!("shot {name}: {} | pages fill columns: {g}", if ok { "ok" } else { "failed" }));
    };
    let shot = |name: &str| shot_of(w, name);
    let log = |s: String| p.log.borrow_mut().push(s);
    let pages = |w: &Win| w.test_pages();
    if let Ok(script) = std::env::var("TSUBASA_SELFTEST_SCRIPT") {
        return run_script(w, &script, n, &shot_of, &log);
    }
    match n {
        0 => {
            log(format!("front: {}", in_front(w)));
            shot("01-start");
            for pg in pages(w) {
                log(format!("  page {} '{}' {:.0},{:.0} {:.0}x{:.0} flags {}", pg.id, pg.title, pg.rect.x, pg.rect.y, pg.rect.w, pg.rect.h, pg.flags));
            }
            // A page from the panel, as a person opens one.
            log(format!("panel at start: open {}", w.test_panel().0.open));
            let esc = w.test_key(VK_ESCAPE.0, false, false, false);
            log(format!("esc taken {esc}: panel open {}", w.test_panel().0.open));
            let took = w.test_key(VK_T.0, true, false, false);
            log(format!("ctrl+t taken {took}: panel open {} query '{}'", w.test_panel().0.open, w.test_panel().0.query));
            // TSUBASA_SELFTEST_TYPE: what to open instead (a search, to check it isn't taken for an
            // address).
            let what = std::env::var("TSUBASA_SELFTEST_TYPE").unwrap_or_else(|_| "example.com".into());
            log(format!("pages at start: {}", pages(w).len()));
            w.test_type(&what);
            log(format!("typed: panel open {} query '{}'", w.test_panel().0.open, w.test_panel().0.query));
            let ent = w.test_key(VK_RETURN.0, false, false, false);
            log(format!("enter taken {ent}: panel open {}", w.test_panel().0.open));
            Some(3000)
        }
        1 => {
            if w.test_panel().0.open {
                w.test_key(VK_ESCAPE.0, false, false, false);
            }
            let ps = pages(w);
            log(format!("after opening: {} pages, focused {:?} '{}'", ps.len(), w.focused_tab(), ps.iter().find(|x| Some(x.id) == w.focused_tab()).map(|x| x.title.clone()).unwrap_or_default()));
            for x in &ps {
                log(format!("  page {} at {}", x.id, x.domain));
            }
            // TSUBASA_SELFTEST_LOGINS: the space gets its own logins (its page reloads in its
            // storage; the notes show the reopen and the storage the browser reports).
            if std::env::var_os("TSUBASA_SELFTEST_LOGINS").is_some() {
                let s = w.test_spaces().iter().position(|s| s.current).unwrap_or(0) as u32;
                w.test_core(|c| c.space_isolate(s, true));
                w.frame_now();
                log(format!("logins: space {s} own {}", w.test_spaces().get(s as usize).is_some_and(|x| x.isolated)));
            }
            shot("02-opened");
            // A real click into the focused page: the page gets the keyboard.
            let f = w.focused_tab()?;
            let r = ps.iter().find(|x| x.id == f)?.rect;
            let went = real_click(w, r.x + r.w * 0.5, r.y + r.h * 0.6);
            log(format!("real click in page {f}: went to {went}"));
            Some(800)
        }
        2 => {
            log(format!("keyboard after the click: {}", focus_info(w)));
            // Ctrl+T while the page has the keyboard: the hook hands it to Tsubasa.
            let sent = real_chord(w, &[VK_CONTROL], VK_T);
            log(format!("real ctrl+t sent {sent}"));
            Some(700)
        }
        3 => {
            let (info, rows) = w.test_panel();
            log(format!("panel after real ctrl+t: open {} rows {}; keyboard {}", info.open, rows.len(), focus_info(w)));
            real_text(w, "you");
            Some(700)
        }
        4 => {
            let (info, rows) = w.test_panel();
            log(format!("real typing: query '{}' first row '{}'", info.query, rows.first().map(|r| r.title.clone()).unwrap_or_default()));
            shot("03-panel-real");
            real_keys(w, &[(VK_ESCAPE, true), (VK_ESCAPE, false)]);
            Some(600)
        }
        5 => {
            log(format!("after esc: panel open {}; keyboard {}", w.test_panel().0.open, focus_info(w)));
            // Ctrl+Alt+Left from inside a page.
            real_chord(w, &[VK_CONTROL, VK_MENU], VK_LEFT);
            Some(800)
        }
        6 => {
            log(format!("real ctrl+alt+left: focus now {:?}; keyboard {}", w.focused_tab(), focus_info(w)));
            shot("04-moved");
            // The focused page's grip under the real pointer.
            let id = w.focused_tab()?;
            if let Some(r) = hit_rect(w, |h| *h == Hit::Grip(id)) {
                real_move(w, r.cx(), r.cy());
            }
            Some(700)
        }
        7 => {
            let id = w.focused_tab()?;
            log(format!("grip opened under the pointer: {}", hit_rect(w, |h| *h == Hit::GripClose(id)).is_some()));
            shot("05-grip");
            real_move(w, 5.0, 300.0);
            // Smaller window: everything follows.
            unsafe {
                let mut r = RECT::default();
                let _ = GetWindowRect(w.hwnd, &mut r);
                let _ = SetWindowPos(w.hwnd, None, r.left, r.top, 1100, 760, SWP_NOZORDER);
            }
            Some(900)
        }
        8 => {
            shot("06-smaller");
            unsafe {
                let _ = ShowWindow(w.hwnd, SW_MAXIMIZE);
            }
            Some(1000)
        }
        9 => {
            shot("07-maximized");
            unsafe {
                let _ = ShowWindow(w.hwnd, SW_RESTORE);
            }
            // The switcher.
            w.test_key(VK_TAB.0, true, false, false);
            Some(600)
        }
        10 => {
            shot("08-switcher");
            w.page_key_up(VK_CONTROL.0);
            Some(600)
        }
        11 => {
            log(format!("after switcher: focus {:?}", w.focused_tab()));
            let took = w.test_key(VK_O.0, true, false, true);
            log(format!("overview {took}: {}", w.test_overview()));
            Some(800)
        }
        12 => {
            shot("09-overview");
            w.test_key(VK_ESCAPE.0, false, false, false);
            // Settings popover.
            if let Some(r) = hit_rect(w, |h| *h == Hit::Settings) {
                w.test_click(r.cx(), r.cy());
            }
            Some(600)
        }
        13 => {
            shot("10-settings");
            w.test_key(VK_ESCAPE.0, false, false, false);
            // Chrome's extensions menu, from Tsubasa's button: under the focused page's grip.
            if let Some(r) = hit_rect(w, |h| *h == Hit::Extensions) {
                w.test_click(r.cx(), r.cy());
            }
            Some(1500)
        }
        14 => {
            let path = format!("{}\\10b-extensions-menu.png", p.out);
            // A screen capture shows whatever is in front, not only Tsubasa: only with real input
            // (TSUBASA_SELFTEST_REAL, which brings the window to the front first). Otherwise the
            // windows' places say where the menu went.
            let ok = real() && save_screen_png(w.hwnd, &path);
            let mine = std::process::id();
            // Chrome's bubbles are top-level windows of this process: the visible ones, and where.
            let mut found: Vec<String> = vec![];
            unsafe {
                let mut h = GetTopWindow(None).ok();
                while let Some(hw) = h {
                    let mut pid = 0u32;
                    GetWindowThreadProcessId(hw, Some(&mut pid));
                    if pid == mine && hw != w.hwnd && IsWindowVisible(hw).as_bool() {
                        let mut rc = RECT::default();
                        let _ = GetWindowRect(hw, &mut rc);
                        let mut buf = [0u16; 128];
                        let n = GetClassNameW(hw, &mut buf);
                        let class = String::from_utf16_lossy(&buf[..n.max(0) as usize]);
                        if (rc.right - rc.left) > 40 && (rc.bottom - rc.top) > 40 && !class.starts_with("Tsubasa") {
                            found.push(format!("{class} at {},{} {}x{}", rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top));
                        }
                    }
                    h = GetWindow(hw, GW_HWNDNEXT).ok();
                }
                let mut wr = RECT::default();
                let _ = GetWindowRect(w.hwnd, &mut wr);
                log(format!("extensions menu: shot {ok}; Tsubasa at {},{} {}x{}", wr.left, wr.top, wr.right - wr.left, wr.bottom - wr.top));
            }
            for f in found.iter().take(6) {
                log(format!("  window {f}"));
            }
            w.test_key(VK_ESCAPE.0, false, false, false);
            // Close the page this test opened (Ctrl+W).
            let before = pages(w).len();
            let took = w.test_key(VK_W.0, true, false, false);
            log(format!("ctrl+w {took}: pages {before} -> (next step)"));
            Some(1500)
        }
        15 => {
            log(format!("pages now {}", pages(w).len()));
            shot("11-closed");
            None
        }
        _ => None,
    }
}
