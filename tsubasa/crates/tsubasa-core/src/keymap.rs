//! One keymap: every shortcut Tsubasa shows, which of them Tsubasa handles itself and which it leaves
//! to Chrome. The command panel's labels come from here, so a shortcut it shows always works.
//!
//! Tsubasa's keys are taken before the page or Chrome's menus see them (the view layer asks
//! `Tsubasa::key` first). Chrome's stay Chrome's: its menu items act on the active tab, which is
//! always Tsubasa's focused page.

use crate::panel::Cmd;
use crate::state::{Key, Mods};

/// Who acts on a shortcut.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Owner {
    Tsubasa,
    Chrome,
    /// Only while the command panel is open: acts on the page the selection's preview shows.
    Panel,
}

/// What a shortcut does.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    Cmd(Cmd),
    /// ⌘L: the panel opened on the focused page.
    Address,
    PreviousPage,
    NextPage,
    /// ⌃1–9.
    Space(usize),
    /// ⌘F: find in the focused page (its grip opens into a find bar); ⌘G / ⇧⌘G: the next or
    /// previous match (0, 1, -1).
    Find(i32),
    /// ⌘⇧⌥←/→: the focused page a place left or right.
    MovePage(i32),
    /// ⌘⇧⌥↑/↓: the focused page to the space above or below (and Tsubasa goes with it).
    MoveToSpace(i32),
    /// ⌃⇥ (1) and ⌃⇧⇥ (-1): the recent-pages switcher.
    Switcher(i32),
    /// The panel's preview, on its page: pin or unpin, sleep, close.
    PreviewPin,
    PreviewSleep,
    PreviewClose,
    /// The preview's "Open in Peek" (a link or a page from history).
    PreviewPeek,
    /// The preview's "Move to…" on a page: a menu of spaces.
    PreviewMove,
}

/// A key and its modifiers, as the view layer reports them (letters lower case).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum K {
    Text(&'static str),
    Left,
    Right,
    Up,
    Down,
    Tab,
    Backspace,
    Enter,
}

#[derive(Clone, Copy, Debug)]
pub struct Binding {
    pub key: K,
    pub cmd: bool,
    pub alt: bool,
    pub ctrl: bool,
    pub shift: bool,
    pub action: Action,
    pub owner: Owner,
    /// Shown in the panel (the first binding of an action is its label).
    pub shown: bool,
}

const fn b(key: K, cmd: bool, alt: bool, action: Action, owner: Owner) -> Binding {
    Binding { key, cmd, alt, ctrl: false, shift: false, action, owner, shown: true }
}
const fn hidden(mut x: Binding) -> Binding {
    x.shown = false;
    x
}
const fn cmd_shift_alt(key: K, action: Action) -> Binding { Binding { key, cmd: true, alt: true, ctrl: false, shift: true, action, owner: Owner::Tsubasa, shown: true } }
const fn ctrl(key: K, action: Action) -> Binding { Binding { key, cmd: false, alt: false, ctrl: true, shift: false, action, owner: Owner::Tsubasa, shown: true } }

const fn panel(key: K, action: Action) -> Binding { Binding { key, cmd: true, alt: false, ctrl: false, shift: false, action, owner: Owner::Panel, shown: true } }

use Owner::{Chrome, Tsubasa as R};

pub const KEYMAP: &[Binding] = &[
    // Before ⌘T, which matches with ⇧ too.
    Binding { key: K::Text("t"), cmd: true, alt: false, ctrl: false, shift: true, action: Action::Cmd(Cmd::ReopenPage), owner: R, shown: true },
    b(K::Text("t"), true, false, Action::Cmd(Cmd::NewPage), R),
    b(K::Text("l"), true, false, Action::Address, R),
    b(K::Text("w"), true, false, Action::Cmd(Cmd::ClosePage), R),
    b(K::Text("s"), true, true, Action::Cmd(Cmd::SleepPage), R),
    b(K::Text("="), true, true, Action::Cmd(Cmd::Wider), R),
    hidden(b(K::Text("+"), true, true, Action::Cmd(Cmd::Wider), R)),
    b(K::Text("-"), true, true, Action::Cmd(Cmd::Narrower), R),
    b(K::Text("g"), true, true, Action::Cmd(Cmd::CollapseFolder), R),
    b(K::Left, true, true, Action::PreviousPage, R),
    b(K::Right, true, true, Action::NextPage, R),
    b(K::Up, true, true, Action::Cmd(Cmd::PreviousSpace), R),
    b(K::Down, true, true, Action::Cmd(Cmd::NextSpace), R),
    cmd_shift_alt(K::Left, Action::MovePage(-1)),
    cmd_shift_alt(K::Right, Action::MovePage(1)),
    cmd_shift_alt(K::Up, Action::MoveToSpace(-1)),
    cmd_shift_alt(K::Down, Action::MoveToSpace(1)),
    b(K::Text("p"), true, true, Action::Cmd(Cmd::PinPage), R),
    b(K::Text("o"), true, true, Action::Cmd(Cmd::Overview), R),
    b(K::Text("n"), true, true, Action::Cmd(Cmd::MiniWindow), R),
    b(K::Text("l"), true, true, Action::Cmd(Cmd::Downloads), R),
    b(K::Text(","), true, false, Action::Cmd(Cmd::Settings), R),
    // Chrome's find bar is replaced by the grip's (⇧⌘G before ⌘G: a text binding takes shift).
    b(K::Text("f"), true, false, Action::Find(0), R),
    Binding { key: K::Text("g"), cmd: true, alt: false, ctrl: false, shift: true, action: Action::Find(-1), owner: R, shown: true },
    b(K::Text("g"), true, false, Action::Find(1), R),
    // Chrome's Show History opens a page; Tsubasa's opens ⌘T on History.
    b(K::Text("y"), true, false, Action::Cmd(Cmd::History), R),
    Binding { key: K::Text("c"), cmd: true, alt: false, ctrl: false, shift: true, action: Action::Cmd(Cmd::CopyCleanLink), owner: R, shown: true },
    // Chrome's bookmark bubble would hang from its hidden toolbar.
    b(K::Text("d"), true, false, Action::Cmd(Cmd::Bookmark), R),
    b(K::Text("b"), true, true, Action::Cmd(Cmd::Bookmarks), R),
    b(K::Text("r"), true, true, Action::Cmd(Cmd::Reader), R),
    b(K::Text("x"), true, true, Action::Cmd(Cmd::CutOut), R),
    // Beside ⌘Y, history.
    b(K::Text("y"), true, true, Action::Cmd(Cmd::Rewind), R),
    ctrl(K::Tab, Action::Switcher(1)),
    Binding { key: K::Tab, cmd: false, alt: false, ctrl: true, shift: true, action: Action::Switcher(-1), owner: R, shown: false },
    ctrl(K::Text("1"), Action::Space(0)),
    ctrl(K::Text("2"), Action::Space(1)),
    ctrl(K::Text("3"), Action::Space(2)),
    ctrl(K::Text("4"), Action::Space(3)),
    ctrl(K::Text("5"), Action::Space(4)),
    ctrl(K::Text("6"), Action::Space(5)),
    ctrl(K::Text("7"), Action::Space(6)),
    ctrl(K::Text("8"), Action::Space(7)),
    ctrl(K::Text("9"), Action::Space(8)),
    // Chrome's own, on the active tab (Tsubasa's focused page).
    b(K::Text("["), true, false, Action::Cmd(Cmd::Back), Chrome),
    b(K::Text("]"), true, false, Action::Cmd(Cmd::Forward), Chrome),
    b(K::Text("r"), true, false, Action::Cmd(Cmd::Reload), Chrome),
    b(K::Text("p"), true, false, Action::Cmd(Cmd::Print), Chrome),
    Binding { key: K::Text("n"), cmd: true, alt: false, ctrl: false, shift: true, action: Action::Cmd(Cmd::PrivateWindow), owner: Chrome, shown: true },
    // One window: Chrome's New Window key opens a page too (after ⇧⌘N: a text
    // binding takes shift).
    Binding { key: K::Text("n"), cmd: true, alt: false, ctrl: false, shift: false, action: Action::Cmd(Cmd::NewPage), owner: R, shown: false },
    // The panel's, while it's open (its field keeps ⌘A, ⌘C, ⌘V, ⌘X, ⌘Z; ⌘1–9 are the pins).
    panel(K::Text("p"), Action::PreviewPin),
    panel(K::Text("s"), Action::PreviewSleep),
    panel(K::Backspace, Action::PreviewClose),
    panel(K::Text("m"), Action::PreviewMove),
    Binding { key: K::Enter, cmd: false, alt: false, ctrl: false, shift: true, action: Action::PreviewPeek, owner: Owner::Panel, shown: true },
];

impl Binding {
    fn matches(&self, key: &Key, m: Mods) -> bool {
        let k = match (self.key, key) {
            (K::Text(a), Key::Text(t)) => a == t.as_str(),
            (K::Left, Key::Left) | (K::Right, Key::Right) | (K::Up, Key::Up) | (K::Down, Key::Down) | (K::Tab, Key::Tab) | (K::Backspace, Key::Backspace) | (K::Enter, Key::Enter) => true,
            _ => false,
        };
        // Shift is part of a symbol on some layouts (+); only text bindings that ask for it check
        // it. For the other keys (⌃⇥ / ⌃⇧⇥, ⌘⌥← / ⌘⇧⌥←) it counts.
        let shift_ok = if matches!(self.key, K::Text(_)) { !self.shift || m.shift } else { self.shift == m.shift };
        k && self.cmd == m.cmd && self.alt == m.alt && self.ctrl == m.ctrl && shift_ok
    }

    /// The label: "⌘ ⌥ S".
    pub fn label(&self) -> String {
        let mut parts: Vec<&str> = Vec::new();
        if self.ctrl {
            parts.push("⌃");
        }
        if self.alt {
            parts.push("⌥");
        }
        if self.shift {
            parts.push("⇧");
        }
        if self.cmd {
            parts.push("⌘");
        }
        let key = match self.key {
            K::Text("-") => "−".to_string(),
            K::Text(t) => t.to_uppercase(),
            K::Left => "←".into(),
            K::Right => "→".into(),
            K::Up => "↑".into(),
            K::Down => "↓".into(),
            K::Tab => "⇥".into(),
            K::Backspace => "⌫".into(),
            K::Enter => "↵".into(),
        };
        let mut s = parts.join(" ");
        if !s.is_empty() {
            s.push(' ');
        }
        s + &key
    }
}

/// Tsubasa's binding for a key, if Tsubasa takes it.
pub fn tsubasa_binding(key: &Key, m: Mods) -> Option<&'static Binding> { KEYMAP.iter().find(|b| b.owner != Owner::Panel && b.matches(key, m)).filter(|b| b.owner == Owner::Tsubasa) }

/// The panel's binding for a key, while it's open.
pub fn panel_binding(key: &Key, m: Mods) -> Option<&'static Binding> { KEYMAP.iter().find(|b| b.owner == Owner::Panel && b.matches(key, m)) }

/// The label of a panel action ("⌘ P").
pub fn action_label(action: Action) -> String { KEYMAP.iter().find(|b| b.shown && b.action == action).map(Binding::label).unwrap_or_default() }

/// The label to show for a command ("" when it has none).
pub fn label(cmd: Cmd) -> String {
    if cmd == Cmd::RecentPages {
        return "⌃ ⇥".into();
    }
    KEYMAP.iter().find(|b| b.shown && b.action == Action::Cmd(cmd)).map(Binding::label).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn labels_come_from_the_keymap() {
        assert_eq!(label(Cmd::SleepPage), "⌥ ⌘ S");
        assert_eq!(label(Cmd::ReopenPage), "⇧ ⌘ T");
        assert_eq!(label(Cmd::Narrower), "⌥ ⌘ −");
        assert_eq!(label(Cmd::Reload), "⌘ R");
        assert_eq!(label(Cmd::Spaces), "");
        assert_eq!(label(Cmd::History), "⌘ Y");
        assert_eq!(action_label(Action::PreviewPeek), "⇧ ↵");
        assert_eq!(action_label(Action::MovePage(1)), "⌥ ⇧ ⌘ →");
        let cmd = Mods { cmd: true, ..Mods::default() };
        assert_eq!(tsubasa_binding(&Key::Text("g".into()), cmd).map(|b| b.action), Some(Action::Find(1)));
        assert_eq!(tsubasa_binding(&Key::Text("g".into()), Mods { shift: true, ..cmd }).map(|b| b.action), Some(Action::Find(-1)));
        assert_eq!(tsubasa_binding(&Key::Text("f".into()), cmd).map(|b| b.action), Some(Action::Find(0)));
        let csa = Mods { cmd: true, alt: true, shift: true, ..Mods::default() };
        assert_eq!(tsubasa_binding(&Key::Left, csa).map(|b| b.action), Some(Action::MovePage(-1)));
        assert_eq!(tsubasa_binding(&Key::Down, csa).map(|b| b.action), Some(Action::MoveToSpace(1)));
        assert_eq!(tsubasa_binding(&Key::Left, Mods { cmd: true, alt: true, ..Mods::default() }).map(|b| b.action), Some(Action::PreviousPage));
    }

    #[test]
    fn tsubasa_takes_its_keys_and_leaves_chromes() {
        let cmd_alt = Mods { cmd: true, alt: true, ..Mods::default() };
        assert!(tsubasa_binding(&Key::Text("s".into()), cmd_alt).is_some());
        assert!(tsubasa_binding(&Key::Text("r".into()), Mods { cmd: true, ..Mods::default() }).is_none());
        let cmd = Mods { cmd: true, ..Mods::default() };
        assert_eq!(tsubasa_binding(&Key::Text("n".into()), cmd).map(|b| b.action), Some(Action::Cmd(Cmd::NewPage)));
        assert_ne!(tsubasa_binding(&Key::Text("n".into()), Mods { shift: true, ..cmd }).map(|b| b.action), Some(Action::Cmd(Cmd::NewPage)));
        assert_eq!(tsubasa_binding(&Key::Text("3".into()), Mods { ctrl: true, ..Mods::default() }).map(|b| b.action), Some(Action::Space(2)));
    }

    #[test]
    fn panel_keys_are_the_panels_only() {
        let cmd = Mods { cmd: true, ..Mods::default() };
        assert!(tsubasa_binding(&Key::Text("p".into()), cmd).is_none());
        assert_eq!(panel_binding(&Key::Text("s".into()), cmd).map(|b| b.action), Some(Action::PreviewSleep));
        assert_eq!(panel_binding(&Key::Backspace, cmd).map(|b| b.action), Some(Action::PreviewClose));
        assert!(panel_binding(&Key::Backspace, Mods::default()).is_none());
        assert_eq!(action_label(Action::PreviewClose), "⌘ ⌫");
        // None of them clash with a key Tsubasa takes everywhere.
        for b in KEYMAP.iter().filter(|b| b.owner == Owner::Panel) {
            assert!(!KEYMAP.iter().any(|o| o.owner == Owner::Tsubasa && o.key == b.key && o.cmd == b.cmd && o.alt == b.alt && o.ctrl == b.ctrl));
        }
    }
}
