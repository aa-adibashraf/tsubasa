//! Talking to an agent about a page (tsubasa_agent_chat.mm).

use crate::win::State;

impl State {
    pub fn open_chat(&mut self, _tab: u64, _words: &str, _send: bool) { self.toast("No agents found on this PC") }
    pub fn open_agents(&mut self, _what: u32) { self.open_settings("Agents") }
    pub fn open_import(&mut self) {}
    /// Alt+Shift+Space, from any app: the command panel.
    pub fn anywhere(&mut self) {
        use windows::Win32::UI::WindowsAndMessaging::*;
        unsafe {
            if IsIconic(self.hwnd).as_bool() {
                let _ = ShowWindow(self.hwnd, SW_RESTORE);
            }
            let _ = SetForegroundWindow(self.hwnd);
        }
        self.core.panel_open_anywhere(self.prefs.on("anywhere.browser", false));
    }
}
