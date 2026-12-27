# Tsubasa

A fast browser for macOS. Pages sit side by side on a horizontal strip, spaces stack vertically,
and everything is reachable from the keyboard through a ⌘T command panel. Peek opens a link over
the page you're on, a mini window keeps a page floating, and agents (Claude Code, Codex and others)
can use the browser through the `tsubasa` command.

[![Tsubasa: start anywhere, every page in every space, a space for each part of the day, Peek, agents](tsubasa/docs/media/preview.webp)](https://tsubasa.download)

More of it, and the download, on **[tsubasa.download](https://tsubasa.download)**.

Tsubasa is built on [ungoogled-chromium](https://github.com/ungoogled-software/ungoogled-chromium)
and [Chromium](https://www.chromium.org). It keeps Chromium's own page views and the Chrome Web
Store, and replaces the browser's interface with native AppKit views over a Rust core.

> Early development, by Adib Ashraf. macOS 14 or later, Apple silicon.

**Download:** the latest `Tsubasa.dmg` is on the [Releases](https://github.com/aa-adibashraf/tsubasa/releases) page.

## Building

You need:

- A Mac with Apple silicon and **about 150 GB free**, ideally on a fast disk. A first build takes
  roughly 3 hours on an M4 Pro.
- The Command Line Tools' **macOS 26.5 SDK**. Xcode's newer SDK has `.tbd` targets that
  ungoogled-chromium's LLVM doesn't read yet.
- From Homebrew: `python@3.13`, `go`, `quilt`, `sccache`, `ninja`, `node` (22). Also Rust through
  `rustup`; `tsubasa/rust-toolchain.toml` picks the version.

All the build work goes into one folder, `$TSUBASA_WORK`, which defaults to `~/tsubasa-work`.
[`chromium/env.sh`](chromium/env.sh) explains how to point it elsewhere: set the variable, or put
the path in `~/.config/tsubasa/work`.

```sh
# 1. The macOS layer of ungoogled-chromium, in the work folder
mkdir -p ~/tsubasa-work/chromium && cd ~/tsubasa-work/chromium
git clone --recurse-submodules https://github.com/ungoogled-software/ungoogled-chromium-macos ungoogled-macos
# (Tsubasa currently builds on Chromium 158: ungoogled-chromium 158.0.8127.107-1,
#  with ungoogled-chromium-macos at dece8b4)

# 2. Chromium's source, pruned and patched by ungoogled-chromium (~10 min, nothing compiled)
cd /path/to/this/repo
caffeinate -ims zsh chromium/ungoogled-prep.sh

# 3. Tsubasa's patches, names and icons
source tsubasa/scripts/dev.sh
ug quilt push -a
ug brand

# 4. Build (the first time builds the tools too, so no --skip-tools; ~3 h)
caffeinate -ims zsh chromium/ungoogled-build.sh --release

# 5. Package into an app: signs with your Apple Development identity, or ad hoc with -
chromium/package.sh --identity - --no-install       # → $TSUBASA_WORK/chromium/dist/<time>/Tsubasa.app
```

After that, `ug build` makes a quick dev build, `ug run` opens it, and `ug release` rebuilds the
release incrementally. A change to the interface alone (`tsubasa/host`, the core) only needs
`chromium/package.sh` again. [`chromium/README.md`](chromium/README.md) covers editing the
patches, built-in extensions, signing and updates.
[`tsubasa/docs/chromium-updates.md`](tsubasa/docs/chromium-updates.md) covers moving to a new
Chromium version.

**If you publish your own build,** change the bundle ID in `chromium/patches/tsubasa/branding.patch`
(`com.adibashraf.tsubasa`), the update feed and its key (`chromium/package.sh`,
`chromium/sparkle-public-key.txt`), and the name and icons, so it isn't mistaken for Tsubasa.

## Windows

There's a Windows version too: the same Rust core under an interface of its own (Rust, Direct2D and
DirectComposition, in [`tsubasa/crates/tsubasa-win`](tsubasa/crates/tsubasa-win)). It's new and
less tried than the Mac's. It doesn't have what depends on macOS (Apple Passwords, Touch ID, Sign in
with Apple, titles by Apple Intelligence) nor the Mac's downloads view, and it doesn't update itself.

**Download:** `TsubasaSetup.exe`, for 64-bit Windows, is with the
[releases](https://github.com/aa-adibashraf/tsubasa/releases) named "Tsubasa for Windows". Run a newer
one to update.

```powershell
# The interface alone, over WebView2 (minutes; needs Rust and MinGW-w64)
powershell -ExecutionPolicy Bypass -File tsubasa\scripts\win.ps1 run

# The browser, with Chromium (most of a day the first time; needs Visual Studio and 120 GB)
powershell -ExecutionPolicy Bypass -File chromium\ungoogled-build-win.ps1 -Root D:\tsubasa-chromium
```

[`tsubasa/docs/handoff-windows.md`](tsubasa/docs/handoff-windows.md) covers how it's put together,
what's been checked and what's left.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Contributions are accepted under the same terms as the rest
of Tsubasa.

## License

Tsubasa is free software under the [GNU General Public License v3.0](LICENSE), with an
[additional permission](APP-STORE-EXCEPTION.md) for distribution through app stores. It builds on
ungoogled-chromium (BSD-3-Clause) and Chromium (BSD-3-Clause and third-party licenses); see
[NOTICE](NOTICE). Tsubasa is not affiliated with the ungoogled-chromium project, Helium or Google.
