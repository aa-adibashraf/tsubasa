//! Tsubasa's Windows interface: the strip, grips, tab bar, ⌘T panel (Ctrl+T here), popovers and
//! switcher, drawn with Direct2D into DirectComposition layers above and below the browser's own
//! page windows, over tsubasa-core (the model, layout, springs and search every platform shares).
//!
//! Built as `tsubasa_win.dll` (the C ABI in `include/tsubasa_win.h`, for Chromium: UI changes never
//! need a Chromium rebuild, as on macOS) and as an rlib for the test host (`tsubasa-win-test`,
//! WebView2 pages).

#![cfg(windows)]

pub mod abi;
pub mod aboutyou;
pub mod access;
pub mod agents;
pub mod appicon;
pub mod aurora;
pub mod boosts;
pub mod cards;
pub mod chat;
pub mod core;
pub mod draw;
pub mod everyday;
pub mod extras;
pub mod favs;
pub mod field;
pub mod gfx;
pub mod host;
pub mod import;
pub mod md;
pub mod memory;
pub mod menus;
pub mod motion;
pub mod moving;
pub mod mini;
pub mod notify;
pub mod crashes;
pub mod cuttings;
pub mod devtools;
pub mod icons;
pub mod overview;
pub mod panel;
pub mod peek;
pub mod pictures;
pub mod pops;
pub mod prompts;
pub mod search;
pub mod pipe;
pub mod prefs;
pub mod probe;
pub mod reader;
pub mod files;
pub mod rewind;
pub mod settings;
pub mod setup;
pub mod shield;
pub mod sys;
pub mod titles;
pub mod translate;
pub mod ui;
pub mod watches;
pub mod win;

pub use host::Host;
pub use win::Win;
