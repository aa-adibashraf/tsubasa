//! Where agents reach Tsubasa: a named pipe only this Windows account can open (the Mac's
//! `agent.sock`), a JSON object a line each way. A thread per connection; each request goes to the
//! window's thread and its answer comes back over a channel.

use std::io::{BufRead, BufReader, Write};
use std::os::windows::io::{FromRawHandle, RawHandle};
use std::sync::Mutex;
use std::sync::mpsc::{Receiver, Sender, channel};

use serde_json::Value;
use windows::Win32::Foundation::*;
use windows::Win32::Security::Authorization::*;
use windows::Win32::Security::*;
use windows::Win32::Storage::FileSystem::{FILE_FLAG_FIRST_PIPE_INSTANCE, PIPE_ACCESS_DUPLEX};
use windows::Win32::System::Diagnostics::ToolHelp::*;
use windows::Win32::System::Pipes::*;
use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
use windows::Win32::UI::WindowsAndMessaging::PostMessageW;
use windows::core::{PCWSTR, PWSTR};

use crate::sys::{from_wide, wide};

pub struct Request {
    pub name: Option<String>,
    pub json: Value,
    pub reply: Sender<String>,
}

/// The pipe's name: TSUBASA_AGENT_SOCKET, else this account's (crates/tsubasa-cli has the same).
pub fn name() -> String {
    if let Ok(n) = std::env::var("TSUBASA_AGENT_SOCKET") {
        return n;
    }
    let user: String = std::env::var("USERNAME").unwrap_or_default().to_lowercase().chars().map(|c| if c.is_alphanumeric() { c } else { '-' }).collect();
    format!(r"\\.\pipe\tsubasa-agent-{user}")
}

/// This account's SID, as text.
fn owner() -> Option<String> {
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token).ok()?;
        let mut need = 0;
        let _ = GetTokenInformation(token, TokenUser, None, 0, &mut need);
        // As u64s, so the TOKEN_USER in it is aligned.
        let mut buf = vec![0u64; (need as usize).div_ceil(8)];
        let ok = GetTokenInformation(token, TokenUser, Some(buf.as_mut_ptr() as *mut _), need, &mut need);
        let _ = CloseHandle(token);
        ok.ok()?;
        let user = &*(buf.as_ptr() as *const TOKEN_USER);
        let mut s = PWSTR::null();
        ConvertSidToStringSidW(user.User.Sid, &mut s).ok()?;
        let out = s.to_string().ok();
        let _ = LocalFree(Some(HLOCAL(s.0 as *mut _)));
        out
    }
}

/// Listens, posting `msg` to `hwnd` when requests wait in the queue it returns. None: another
/// Tsubasa has the pipe already.
pub fn listen(hwnd: HWND, msg: u32) -> Option<Receiver<Request>> {
    let (tx, rx) = channel::<Request>();
    let path = wide(&name());
    let sddl = wide(&format!("D:P(A;;GA;;;{})", owner()?));
    let window = hwnd.0 as isize;
    let first = instance(&path, &sddl, true)?;
    let tx = Mutex::new(tx);
    std::thread::Builder::new()
        .name("tsubasa-agents".into())
        .spawn(move || {
            let mut pipe = Some(first);
            loop {
                let Some(h) = pipe.take().or_else(|| instance(&path, &sddl, false).map(|h| h)) else {
                    std::thread::sleep(std::time::Duration::from_secs(1));
                    continue;
                };
                let connected = unsafe { ConnectNamedPipe(HANDLE(h as *mut _), None) };
                if connected.is_err() && unsafe { GetLastError() } != ERROR_PIPE_CONNECTED {
                    unsafe {
                        let _ = CloseHandle(HANDLE(h as *mut _));
                    }
                    continue;
                }
                let tx = tx.lock().map(|t| t.clone());
                let Ok(tx) = tx else { return };
                let _ = std::thread::Builder::new().name("tsubasa-agent".into()).spawn(move || serve(h, tx, window, msg));
            }
        })
        .ok()?;
    Some(rx)
}

fn instance(path: &[u16], sddl: &[u16], first: bool) -> Option<isize> {
    unsafe {
        let mut sd = PSECURITY_DESCRIPTOR::default();
        ConvertStringSecurityDescriptorToSecurityDescriptorW(PCWSTR(sddl.as_ptr()), SDDL_REVISION_1, &mut sd, None).ok()?;
        let sa = SECURITY_ATTRIBUTES { nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32, lpSecurityDescriptor: sd.0, bInheritHandle: false.into() };
        let mode = if first { PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE } else { PIPE_ACCESS_DUPLEX };
        let h = CreateNamedPipeW(PCWSTR(path.as_ptr()), mode, PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, PIPE_UNLIMITED_INSTANCES, 65536, 65536, 0, Some(&sa));
        let _ = LocalFree(Some(HLOCAL(sd.0)));
        (!h.is_invalid()).then_some(h.0 as isize)
    }
}

fn serve(h: isize, tx: Sender<Request>, window: isize, msg: u32) {
    let mut pid = 0;
    unsafe {
        let _ = GetNamedPipeClientProcessId(HANDLE(h as *mut _), &mut pid);
    }
    let name = agent_name(pid);
    // Closes the pipe when it goes.
    let file = unsafe { std::fs::File::from_raw_handle(h as RawHandle) };
    let Ok(mut out) = file.try_clone() else { return };
    let mut lines = BufReader::new(file);
    loop {
        // A line's length has a limit: nothing an agent says is longer than this.
        let mut line = String::new();
        match std::io::Read::take(&mut lines, 16 << 20).read_line(&mut line) {
            Ok(n) if n > 0 => {}
            _ => return,
        }
        if line.trim().is_empty() {
            continue;
        }
        let Ok(json) = serde_json::from_str::<Value>(&line) else {
            let _ = out.write_all(b"{\"ok\":false,\"error\":\"not JSON\"}\n");
            continue;
        };
        let (reply, answer) = channel();
        if tx.send(Request { name: name.clone(), json, reply }).is_err() {
            return;
        }
        unsafe {
            let _ = PostMessageW(Some(HWND(window as *mut _)), msg, WPARAM(0), LPARAM(0));
        }
        let Ok(a) = answer.recv() else { return };
        if out.write_all(a.as_bytes()).and_then(|_| out.write_all(b"\n")).is_err() {
            return;
        }
    }
}

/// Which agent is asking: the first program above the `tsubasa` command that's one.
fn agent_name(pid: u32) -> Option<String> {
    let mut all = std::collections::HashMap::new();
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0).ok()?;
        let mut e = PROCESSENTRY32W { dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32, ..Default::default() };
        if Process32FirstW(snap, &mut e).is_ok() {
            loop {
                all.insert(e.th32ProcessID, (e.th32ParentProcessID, from_wide(&e.szExeFile).to_lowercase()));
                if Process32NextW(snap, &mut e).is_err() {
                    break;
                }
            }
        }
        let _ = CloseHandle(snap);
    }
    let mut at = pid;
    for _ in 0..12 {
        let (parent, exe) = all.get(&at)?;
        for (word, name) in [("claude", "Claude"), ("codex", "Codex"), ("opencode", "OpenCode"), ("antigravity", "Antigravity"), ("gemini", "Gemini"), ("cursor", "Cursor"), ("goose", "Goose"), ("aider", "Aider")] {
            if exe.contains(word) {
                return Some(name.into());
            }
        }
        at = *parent;
    }
    None
}
