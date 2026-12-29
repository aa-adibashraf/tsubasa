//! The Windows test host (`win.rs`): Tsubasa's window with WebView2 pages. Nothing off Windows.

#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
mod win;

#[cfg(windows)]
fn main() { win::main() }

#[cfg(not(windows))]
fn main() { eprintln!("tsubasa-win-test runs on Windows."); }
