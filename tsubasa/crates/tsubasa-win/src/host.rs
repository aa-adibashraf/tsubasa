//! What Tsubasa's window asks of the browser it sits in: the Windows counterpart of the macOS
//! host's `TsubasaWindowDelegate` (tsubasa/host/tsubasa_window.h). Chromium implements it through
//! the C ABI (`include/tsubasa_win.h`); the test host implements it with WebView2 pages.

pub trait Host {
    /// Make the tab active and give its page the keyboard. `wake` false: an asleep page stays
    /// asleep (it gets the keyboard and wakes on a later call with true).
    fn activate(&self, tab: u64, wake: bool);
    fn close(&self, tab: u64);
    /// 0 back, 1 forward, 2 reload.
    fn navigate(&self, tab: u64, action: u32);
    /// Text from the command panel: an address or a search (the browser decides). `tab` 0: a new
    /// tab right of the focused page; otherwise load it there. Empty: a new tab page. `partition`
    /// 0: the shared storage, otherwise a space's own.
    fn open_text(&self, text: &str, tab: u64, partition: u64);
    /// A saved page coming back at launch: a tab at the end of the strip; `asleep`: one that knows
    /// its address and title but loads nothing until it's woken.
    fn restore(&self, url: &str, title: &str, partition: u64, asleep: bool);
    /// Free a tab's memory (it reloads when activated).
    fn sleep(&self, tab: u64);
    /// Load the tab's page again with `partition`'s storage.
    fn reopen(&self, _tab: u64, _partition: u64) {}
    /// The command panel's query changed: answer with `set_suggestions`.
    fn panel_query(&self, _query: &str, _history: bool) {}
    /// The History scope: pages matching `query`, visited before `before` (s since 1970; 0 now).
    fn history_query(&self, _query: &str, _before: f64) {}
    fn delete_history(&self, _url: &str) {}
    /// Find in page: a new search, or with `next` the next or previous match. Empty text clears.
    fn find(&self, _tab: u64, _text: &str, _forward: bool, _next: bool) {}
    fn stop_find(&self, _tab: u64) {}
    /// The browser's own pages: 0 settings, 1 downloads, 2 extensions, 3 history.
    fn browser_page(&self, _which: u32) {}
    /// A page's size changed (device pixels), for hosts that size their pages themselves.
    fn page_resized(&self, _tab: u64, _w: i32, _h: i32) {}
    /// A page went on or off screen (hosts throttle hidden pages).
    fn page_shown(&self, _tab: u64, _shown: bool) {}
    /// The answer to a permission prompt (Win::show_permission): 0 block, 1 allow, 2 allow this
    /// time, 3 closed without an answer.
    fn permission_answer(&self, _tab: u64, _answer: u32) {}
    /// Separate logins: sign a space's own storage out of everything (delete its cookies and site
    /// data). The shared storage (0) is never asked for.
    fn clear_partition(&self, _partition: u64) {}
    /// The person closed the window.
    fn closed(&self);
}
