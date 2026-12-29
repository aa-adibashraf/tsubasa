//! Windows notifications for what happens out of sight (a page watch): a balloon from the
//! notification area, which Windows shows as one of its own. A click opens its page.

use windows::Win32::Foundation::{HWND, LPARAM};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::PCWSTR;

use crate::win::State;

/// What the icon tells the window (its lparam says what happened).
pub const WM_NOTICE: u32 = WM_APP + 6;
const ID: u32 = 1;

fn put(to: &mut [u16], text: &str) {
    // Whole characters only, and always ended.
    let mut n = 0;
    for c in text.chars() {
        let mut b = [0u16; 2];
        let u = c.encode_utf16(&mut b);
        if n + u.len() >= to.len() {
            break;
        }
        to[n..n + u.len()].copy_from_slice(u);
        n += u.len();
    }
    to[n] = 0;
}

fn data(hwnd: HWND) -> NOTIFYICONDATAW { NOTIFYICONDATAW { cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32, hWnd: hwnd, uID: ID, ..Default::default() } }

impl State {
    /// Tells the person something; `url` is where a click goes.
    pub fn notify(&mut self, title: &str, body: &str, url: &str) {
        self.notice = Some((title.into(), body.into(), url.into()));
        self.toast(title);
        // The self test reads it from here; nothing of its goes to the desktop.
        if self.ui.hold {
            return;
        }
        unsafe {
            let mut d = data(self.hwnd);
            d.uFlags = NIF_ICON | NIF_MESSAGE | NIF_INFO | NIF_TIP;
            d.uCallbackMessage = WM_NOTICE;
            let mut icon = HICON(SendMessageW(self.hwnd, WM_GETICON, None, None).0 as *mut _);
            if icon.is_invalid() {
                icon = HICON(GetClassLongPtrW(self.hwnd, GCLP_HICON) as *mut _);
            }
            if icon.is_invalid() {
                icon = LoadIconW(None, PCWSTR(IDI_APPLICATION.0)).unwrap_or_default();
            }
            d.hIcon = icon;
            put(&mut d.szTip, "Tsubasa");
            put(&mut d.szInfoTitle, title);
            put(&mut d.szInfo, body);
            if !Shell_NotifyIconW(NIM_ADD, &d).as_bool() {
                let _ = Shell_NotifyIconW(NIM_MODIFY, &d);
            }
        }
    }

    pub fn notice_said(&mut self, l: LPARAM) {
        let what = l.0 as u32 & 0xffff;
        if !matches!(what, NIN_BALLOONUSERCLICK | NIN_BALLOONTIMEOUT | NIN_BALLOONHIDE | WM_LBUTTONUP) {
            return;
        }
        self.notice_gone();
        if matches!(what, NIN_BALLOONUSERCLICK | WM_LBUTTONUP) {
            unsafe {
                if IsIconic(self.hwnd).as_bool() {
                    let _ = ShowWindow(self.hwnd, SW_RESTORE);
                }
                let _ = SetForegroundWindow(self.hwnd);
            }
            if let Some((_, _, url)) = self.notice.take() {
                self.go_or_open(&url);
            }
        }
    }

    /// The icon leaves the notification area.
    pub fn notice_gone(&self) {
        unsafe {
            let _ = Shell_NotifyIconW(NIM_DELETE, &data(self.hwnd));
        }
    }
}
