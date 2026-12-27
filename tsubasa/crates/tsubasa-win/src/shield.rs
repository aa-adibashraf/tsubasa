//! The shield's lists (tsubasa_shield.mm): fetched into the profile's Shield folder, refreshed once
//! a day, and loaded into the core's engine away from the interface (the browser asks the engine
//! for every request).

use std::ffi::CStr;
use std::path::{Path, PathBuf};
use std::sync::Once;
use std::time::Duration;

use tsubasa_core::shield::{TsubasaShieldList, load, tsubasa_shield_lists};
use windows::Win32::Networking::WinHttp::*;
use windows::core::{PCWSTR, w};

/// Lists older than this are fetched again.
const STALE: Duration = Duration::from_secs(24 * 3600);
/// A list is a few MB; nothing near this is one.
const MOST: usize = 64 << 20;

fn say(t: impl FnOnce() -> String) {
    if std::env::var_os("TSUBASA_DEBUG_SHIELD").is_some() {
        eprintln!("tsubasa: shield {}", t());
    }
}

/// The lists the person wants, as (address, file).
fn lists() -> Vec<(String, String)> {
    let mut all: Vec<TsubasaShieldList> = Vec::with_capacity(32);
    // SAFETY: room for 32, and the strings live as long as the program.
    unsafe {
        let n = tsubasa_shield_lists(all.as_mut_ptr(), 32);
        all.set_len(n as usize);
        all.iter().map(|l| (CStr::from_ptr(l.url).to_string_lossy().into_owned(), CStr::from_ptr(l.file).to_string_lossy().into_owned())).collect()
    }
}

/// Keeps the lists in `dir` loaded and fresh, for as long as the browser runs.
pub fn start(dir: PathBuf) {
    static STARTED: Once = Once::new();
    STARTED.call_once(|| {
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::thread::Builder::new().name("tsubasa-shield".into()).spawn(move || {
            let read = |rebuild: bool| {
                let t = std::time::Instant::now();
                let l = load(&dir, rebuild);
                say(|| format!("loaded {} lists ({} dangerous sites) in {} ms{}", l.lists, l.dangerous, t.elapsed().as_millis(), if rebuild { ", rebuilt" } else { "" }));
            };
            read(false);
            loop {
                if refresh(&dir) {
                    read(true);
                }
                // A browser left open for days still gets fresh lists.
                std::thread::sleep(Duration::from_secs(3 * 3600));
            }
        });
    });
}

fn stale(p: &Path) -> bool { std::fs::metadata(p).and_then(|m| m.modified()).map_or(true, |t| t.elapsed().is_ok_and(|e| e > STALE)) }

/// Fetches the lists that are missing or old: whether any came.
fn refresh(dir: &Path) -> bool {
    let old: Vec<_> = lists().into_iter().filter(|(_, f)| stale(&dir.join(f))).collect();
    let got: Vec<bool> = std::thread::scope(|s| {
        let work: Vec<_> = old
            .iter()
            .map(|(url, file)| {
                s.spawn(move || match fetch(url) {
                    // A real list, not an error page: a 200 with some lines in it.
                    Ok(b) if b.len() > 512 => crate::prefs::write_whole(&dir.join(file), &b),
                    Ok(b) => {
                        say(|| format!("list {url}: only {} bytes", b.len()));
                        false
                    }
                    Err(e) => {
                        say(|| format!("list {url}: {e}"));
                        false
                    }
                })
            })
            .collect();
        work.into_iter().map(|w| w.join().unwrap_or(false)).collect()
    });
    got.iter().any(|g| *g)
}

/// One of WinHTTP's handles, closed as it goes.
struct Handle(*mut core::ffi::c_void);
impl Handle {
    fn new(h: *mut core::ffi::c_void) -> Result<Handle, String> { if h.is_null() { Err(windows::core::Error::from_thread().message()) } else { Ok(Handle(h)) } }
}
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe {
            let _ = WinHttpCloseHandle(self.0);
        }
    }
}

/// What's at an https address: no cookies, no name of whose browser it is.
fn fetch(url: &str) -> Result<Vec<u8>, String> {
    let rest = url.strip_prefix("https://").ok_or("not https")?;
    let (host, path) = rest.split_once('/').unwrap_or((rest, ""));
    let wide = |s: &str| s.encode_utf16().chain(Some(0)).collect::<Vec<u16>>();
    let (host, path) = (wide(host), wide(&format!("/{path}")));
    let e = |e: windows::core::Error| e.message();
    unsafe {
        let session = Handle::new(WinHttpOpen(w!("Mozilla/5.0"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0))?;
        WinHttpSetTimeouts(session.0, 20_000, 20_000, 60_000, 60_000).map_err(e)?;
        let server = Handle::new(WinHttpConnect(session.0, PCWSTR(host.as_ptr()), 443, 0))?;
        let ask = Handle::new(WinHttpOpenRequest(server.0, w!("GET"), PCWSTR(path.as_ptr()), PCWSTR::null(), PCWSTR::null(), std::ptr::null(), WINHTTP_FLAG_SECURE))?;
        let off = WINHTTP_DISABLE_COOKIES.to_le_bytes();
        let _ = WinHttpSetOption(Some(ask.0), WINHTTP_OPTION_DISABLE_FEATURE, Some(&off));
        // Packed on the way (they're text).
        let packed = (WINHTTP_DECOMPRESSION_FLAG_GZIP | WINHTTP_DECOMPRESSION_FLAG_DEFLATE).to_le_bytes();
        let _ = WinHttpSetOption(Some(ask.0), WINHTTP_OPTION_DECOMPRESSION, Some(&packed));
        WinHttpSendRequest(ask.0, None, None, 0, 0, 0).map_err(e)?;
        WinHttpReceiveResponse(ask.0, std::ptr::null_mut()).map_err(e)?;
        let (mut status, mut size) = (0u32, 4u32);
        WinHttpQueryHeaders(ask.0, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, PCWSTR::null(), Some((&raw mut status).cast()), &mut size, std::ptr::null_mut()).map_err(e)?;
        if status != 200 {
            return Err(format!("status {status}"));
        }
        let mut all = vec![];
        let mut part = vec![0u8; 64 << 10];
        loop {
            let mut n = 0;
            WinHttpReadData(ask.0, part.as_mut_ptr().cast(), part.len() as u32, &mut n).map_err(e)?;
            if n == 0 {
                return Ok(all);
            }
            all.extend_from_slice(&part[..n as usize]);
            if all.len() > MOST {
                return Err("too long".into());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn lists_have_somewhere_to_come_from_and_go() {
        let all = super::lists();
        assert!(!all.is_empty());
        assert!(all.iter().all(|(u, f)| u.starts_with("https://") && !f.is_empty() && !f.contains(['/', '\\'])));
    }
}
