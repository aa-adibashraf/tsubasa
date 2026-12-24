//! Tsubasa's core, shared by every platform: the model (spaces, folders, pins, widths, focus,
//! settings), the strip's layout, the springs that move it, the command panel's search, themes and
//! the wallpaper render. No UI toolkit here: each platform's view layer reads from it (macOS:
//! AppKit, through `ffi`).

pub mod anim;
pub mod applepw;
pub mod cleanlink;
pub mod downloads;
pub mod import;
pub mod keymap;
pub mod layout;
pub mod memory;
pub mod model;
pub mod panel;
pub mod sample;
pub mod shield;
pub mod state;
pub mod store;
pub mod sync;
pub mod syncops;
pub mod theme;
pub mod wallpaper;
pub mod webkit;
pub mod ffi;
