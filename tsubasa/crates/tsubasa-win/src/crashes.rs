//! Crash reports (the Mac's `tsubasa_crashes.mm`). macOS writes one for every app; Windows keeps
//! nothing with the code it was in, so Tsubasa writes its own as it goes down: the versions, the
//! kind of crash and where in which file of the browser it was. The next time, the bar says so, and
//! a click shows it. Nothing is sent by itself, and nothing at all until the person has seen the text
//! and chooses to open it as an issue on GitHub (or copies it). It holds no page, address, folder,
//! or name of the PC or of the person.

use std::ffi::c_void;
use std::fmt::Write as _;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use windows::Win32::Foundation::{CloseHandle, GENERIC_WRITE, HMODULE};
use windows::Win32::Storage::FileSystem::{CREATE_ALWAYS, CreateFileW, FILE_ATTRIBUTE_NORMAL, FILE_SHARE_NONE, WriteFile};
use windows::Win32::System::Diagnostics::Debug::*;
use windows::Win32::System::LibraryLoader::{GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, GetModuleFileNameW, GetModuleHandleExW};
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::core::PCWSTR;

use crate::ui::Ask;
use crate::win::State;

const FILE: &str = "Crash.txt";
/// The most frames a report holds.
const FRAMES: usize = 24;

/// What was found of the last time: when, and its report.
#[derive(Clone)]
pub struct Crash {
    pub when: String,
    pub text: String,
}

/// What a crash needs, made beforehand: the file (as Windows takes it), the versions, whose thread
/// the interface's is.
struct Ready {
    path: Vec<u16>,
    head: String,
    ui: u32,
}
static READY: OnceLock<Ready> = OnceLock::new();
static BEFORE: AtomicUsize = AtomicUsize::new(0);
static WROTE: AtomicBool = AtomicBool::new(false);

/// Text in a buffer of its own: the heap may be what broke.
struct Text {
    buf: [u8; 6000],
    n: usize,
}

impl std::fmt::Write for Text {
    fn write_str(&mut self, s: &str) -> std::fmt::Result {
        let b = s.as_bytes();
        let n = b.len().min(self.buf.len() - self.n);
        self.buf[self.n..self.n + n].copy_from_slice(&b[..n]);
        self.n += n;
        Ok(())
    }
}

/// The browser's own words for the ends a program comes to.
fn kind(code: u32) -> &'static str {
    match code {
        0xC000_0005 => "Access violation",
        0xC000_00FD => "Stack overflow",
        0xC000_001D => "Illegal instruction",
        0x8000_0003 => "Breakpoint (a check failed)",
        0xC000_0094 => "Integer division by zero",
        0xC000_0374 => "Heap corruption",
        0xC000_0409 => "Fast fail",
        0xE000_0008 => "Out of memory",
        0xE06D_7363 => "C++ exception",
        _ => "Exception",
    }
}

/// The file code is in, without its folders, and how far into it: "chrome.dll", 0x1234.
fn place(at: u64, name: &mut [u16; 260]) -> Option<(usize, usize, u64, HMODULE)> {
    let mut m = HMODULE::default();
    unsafe {
        GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, PCWSTR(at as *const u16), &mut m).ok()?;
        let n = GetModuleFileNameW(Some(m), name) as usize;
        let from = name[..n].iter().rposition(|c| *c == u16::from(b'\\')).map_or(0, |i| i + 1);
        Some((from, n, at - m.0 as u64, m))
    }
}

/// A build's stamp (its PE header's): which one an offset is in.
unsafe fn stamp(m: HMODULE) -> u32 {
    let base = m.0 as *const u8;
    unsafe {
        let pe = (base.add(0x3C) as *const u32).read_unaligned() as usize;
        (base.add(pe + 8) as *const u32).read_unaligned()
    }
}

fn put_name(out: &mut Text, name: &[u16]) {
    for c in char::decode_utf16(name.iter().copied()) {
        let _ = out.write_char(c.unwrap_or('?'));
    }
}

/// The report: `code` and the frames of `context` (the crash's), else of here.
fn write(ready: &Ready, what: &dyn Fn(&mut Text), context: Option<&CONTEXT>) {
    if WROTE.swap(true, Ordering::SeqCst) {
        return;
    }
    let mut out = Text { buf: [0; 6000], n: 0 };
    let _ = out.write_str(&ready.head);
    what(&mut out);
    let id = unsafe { GetCurrentThreadId() };
    let _ = write!(out, "\n\nThread {}\n", if id == ready.ui { "of the interface" } else { "of the browser's own" });
    let mut frames = [0u64; FRAMES];
    let n = walk(context, &mut frames);
    let mut name = [0u16; 260];
    let mut ours: [(u64, u32); 4] = [(0, 0); 4];
    for (i, at) in frames[..n].iter().enumerate() {
        let _ = write!(out, "{i:2}  ");
        match place(*at, &mut name) {
            Some((from, to, offset, m)) => {
                put_name(&mut out, &name[from..to]);
                let _ = writeln!(out, " + {offset:#x}");
                if let Some(slot) = ours.iter_mut().find(|(b, _)| *b == 0 || *b == m.0 as u64) {
                    *slot = (m.0 as u64, unsafe { stamp(m) });
                }
            }
            None => {
                let _ = out.write_str("?\n");
            }
        }
    }
    // Which builds those are, to find the lines by.
    let _ = out.write_str("\n");
    for (base, stamp) in ours.into_iter().filter(|(b, _)| *b != 0) {
        if let Some((from, to, ..)) = place(base, &mut name) {
            put_name(&mut out, &name[from..to]);
            let _ = writeln!(out, " {stamp:08X}");
        }
    }
    unsafe {
        if let Ok(f) = CreateFileW(PCWSTR(ready.path.as_ptr()), GENERIC_WRITE.0, FILE_SHARE_NONE, None, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, None) {
            let _ = WriteFile(f, Some(&out.buf[..out.n]), None, None);
            let _ = CloseHandle(f);
        }
    }
}

/// The code each frame was in, the innermost first.
#[cfg(target_arch = "x86_64")]
fn walk(context: Option<&CONTEXT>, out: &mut [u64; FRAMES]) -> usize {
    let mut c = CONTEXT::default();
    match context {
        Some(from) => c = *from,
        None => unsafe { RtlCaptureContext(&mut c) },
    }
    let mut n = 0;
    while n < FRAMES && c.Rip != 0 {
        out[n] = c.Rip;
        n += 1;
        unsafe {
            let mut base = 0u64;
            let f = RtlLookupFunctionEntry(c.Rip, &mut base, None);
            if f.is_null() {
                // A leaf (or a call to nowhere): its caller is on top of the stack.
                if n > 1 && context.is_some() || c.Rsp == 0 {
                    break;
                }
                c.Rip = *(c.Rsp as *const u64);
                c.Rsp += 8;
            } else {
                let (mut data, mut frame) = (std::ptr::null_mut::<c_void>(), 0u64);
                let _ = RtlVirtualUnwind(RTL_VIRTUAL_UNWIND_HANDLER_TYPE(0), base, c.Rip, f, &mut c, &mut data, &mut frame, None);
            }
        }
    }
    n
}

#[cfg(not(target_arch = "x86_64"))]
fn walk(_: Option<&CONTEXT>, _: &mut [u64; FRAMES]) -> usize { 0 }

unsafe extern "system" fn crashed(info: *const EXCEPTION_POINTERS) -> i32 {
    if let (Some(ready), Some(info)) = (READY.get(), unsafe { info.as_ref() }) {
        let code = unsafe { info.ExceptionRecord.as_ref() }.map_or(0, |r| r.ExceptionCode.0 as u32);
        write(ready, &|out| drop(write!(out, "{} {code:#010x}", kind(code))), unsafe { info.ContextRecord.as_ref() });
    }
    // On to the one before: Chromium's own.
    let before = BEFORE.load(Ordering::SeqCst);
    if before != 0 {
        let f: unsafe extern "system" fn(*const EXCEPTION_POINTERS) -> i32 = unsafe { std::mem::transmute(before) };
        return unsafe { f(info) };
    }
    0
}

/// From now on, a crash of the browser leaves its report in `folder` (once).
fn watch(folder: &std::path::Path, head: String) {
    let path: Vec<u16> = folder.join(FILE).as_os_str().to_string_lossy().encode_utf16().chain([0]).collect();
    let ui = unsafe { GetCurrentThreadId() };
    if READY.set(Ready { path, head, ui }).is_err() {
        return;
    }
    unsafe {
        if let Some(f) = SetUnhandledExceptionFilter(Some(crashed)) {
            BEFORE.store(f as usize, Ordering::SeqCst);
        }
    }
    // A mistake in Tsubasa's own code ends the browser past that filter. (Where it was, not what it
    // said: that may quote a page.)
    let said = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        said(info);
        // One on another thread ends that thread alone.
        if let Some(ready) = READY.get().filter(|r| r.ui == unsafe { GetCurrentThreadId() }) {
            let at = info.location();
            let file = at.map_or("?", |l| l.file().rsplit(['\\', '/']).next().unwrap_or("?"));
            write(ready, &|out| drop(write!(out, "Panic at {file}:{}", at.map_or(0, |l| l.line()))), None);
        }
    }));
}

fn windows_build() -> String {
    use windows::Win32::System::SystemInformation::{GetVersionExW, OSVERSIONINFOW};
    let mut v = OSVERSIONINFOW { dwOSVersionInfoSize: size_of::<OSVERSIONINFOW>() as u32, ..Default::default() };
    #[allow(deprecated)]
    let ok = unsafe { GetVersionExW(&mut v) }.is_ok();
    if ok { format!("Windows {}.{}.{}", v.dwMajorVersion, v.dwMinorVersion, v.dwBuildNumber) } else { "Windows".into() }
}

/// An address part as a link has it.
fn encoded(text: &str) -> String {
    text.bytes().fold(String::new(), |mut s, b| {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { s.push(b as char) } else { drop(write!(s, "%{b:02X}")) }
        s
    })
}

pub fn issue(text: &str) -> String {
    let body = format!("What I was doing when it quit:\n\n\n```\n{}\n```\n", text.trim_end());
    format!("{}/issues/new?title={}&body={}", crate::settings::GITHUB, encoded("Tsubasa quit unexpectedly"), encoded(&body))
}

impl State {
    fn crash_file(&self) -> Option<PathBuf> { self.prefs.folder().map(|f| f.join(FILE)) }

    /// The last time's report, if there's one, and this time's to be.
    pub fn crashes_ready(&mut self) {
        let Some(file) = self.crash_file() else { return };
        if let Ok(text) = std::fs::read_to_string(&file) {
            let at = std::fs::metadata(&file).and_then(|m| m.modified()).ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0.0, |d| d.as_secs_f64());
            self.crash = (!text.trim().is_empty()).then(|| Crash { when: crate::agents::local_time(at), text });
        }
        if let Some(folder) = file.parent() {
            watch(folder, format!("Tsubasa {}\n{}\n", env!("CARGO_PKG_VERSION"), windows_build()));
        }
    }

    pub fn show_crash(&mut self) {
        let Some(c) = self.crash.clone() else { return };
        let (open, copy) = (c.text.clone(), c.text.clone());
        self.ask(Ask {
            title: "Tsubasa quit unexpectedly".into(),
            detail: format!("{}. This is all a report would say: no pages, addresses or names. Open on GitHub puts it in a new public issue for you to look over; it\u{2019}s posted only when you submit it there.", c.when),
            yes: "Open on GitHub".into(),
            act: Rc::new(move |st| {
                st.forget_crash();
                st.open_page(&issue(&open));
            }),
            no_words: "Don\u{2019}t Report".into(),
            no: Some(Rc::new(|st| st.forget_crash())),
            report: c.text.trim_end().into(),
            also: Some((
                "Copy".into(),
                Rc::new(move |st| {
                    st.copy(&copy, "Copied");
                    st.forget_crash();
                }),
            )),
            ..Default::default()
        });
    }

    fn forget_crash(&mut self) {
        self.crash = None;
        if let Some(f) = self.crash_file() {
            let _ = std::fs::remove_file(f);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_report_says_where_and_nothing_else() {
        let dir = std::env::temp_dir().join(format!("tsubasa-crash-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path: Vec<u16> = dir.join(FILE).to_string_lossy().encode_utf16().chain([0]).collect();
        let ready = Ready { path, head: "Tsubasa 1\nWindows 10.0.1\n".into(), ui: unsafe { GetCurrentThreadId() } };
        write(&ready, &|out| drop(write!(out, "{} 0xc0000005", kind(0xC000_0005))), None);
        let text = std::fs::read_to_string(dir.join(FILE)).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(text.starts_with("Tsubasa 1\nWindows 10.0.1\nAccess violation 0xc0000005\n\nThread of the interface\n 0  "), "{text}");
        // This test's own program, by name alone, some frames deep.
        assert!(text.contains(".exe + 0x") && text.matches(" + 0x").count() > 3, "{text}");
        assert!(!text.contains('\\') && !text.contains(':'), "{text}");
    }

    #[test]
    fn an_issue_holds_the_report() {
        let url = issue("Tsubasa 1\n 0  chrome.dll + 0x10\n");
        assert!(url.starts_with("https://github.com/aa-adibashraf/tsubasa/issues/new?title=Tsubasa%20quit%20unexpectedly&body="));
        assert!(url.contains("chrome.dll%20%2B%200x10%0A%60%60%60"), "{url}");
    }
}
