# Handoff: Tsubasa on Windows (2026-11-27)

The person asked for the Windows version: "like the Mac one, with fast UI; native or not, it needs
to be fast". Chosen here: **Rust all the way down** for the interface (Direct2D, DirectWrite and
DirectComposition through `windows-rs`), over the same `tsubasa-core` and its C ABI the AppKit host
uses. No WinUI/XAML or web UI: one GPU-composited window, nothing between the core and the pixels.

## What's here

- `crates/tsubasa-win/` (new workspace member):
  - `tsubasa_win.dll` (cdylib, C ABI in `include/tsubasa_win.h`, `src/abi.rs`): what Chromium
    loads at run time, as macOS loads `libtsubasa_mac.dylib`. Imports only system DLLs (UCRT,
    d2d1, dcomp, dwrite, d3d11, dwmapi, imm32), so an MSVC-built Chromium can load the GNU-built DLL.
  - `tsubasa-win-test.exe` (`src/bin/test_host/`): the same window with **WebView2** pages, so the
    interface can be used today without a Windows Chromium build. Real pages, titles, favicons,
    loading, audio, new windows as tabs, find in page (script), an in-memory history for the
    panel's suggestions, sleep (closes the WebView, wakes on activate), the store.
  - `src/core.rs` safe wrapper over `tsubasa_core::ffi` (the same contract as `tsubasa_core.h`);
    `src/win.rs` window, frame clock, page placement, input, the core's commands; `src/draw.rs`
    every surface (immediate mode: controls register their rect + `Hit` as they draw);
    `src/gfx.rs` D3D11 → D2D/DWrite → two DComp swap chains; `src/field.rs` the text field;
    `src/sys.rs` clipboard, WIC decoding; `src/host.rs` the `Host` trait (the Mac delegate).
- `scripts/win.ps1`: `build [-Release]`, `run [url…]`, `selftest [-Out dir]`, `test`.
- `chromium/patches/tsubasa/windows-host.patch` (last in `series`): `page_host_win.{h,cc}`
  (Windows' page host), `tsubasa_win.h`, Tsubasa's `BUILD.gn` split into mac/win source sets, and
  two hooks: `chrome_browser_main.cc` (`PageHostWin::MaybeStart` in `PostProfileInit`) and
  `ui/tabs/BUILD.gn` (`is_mac || is_win`).
- `chromium/ungoogled-build-win.ps1`: ungoogled-chromium-windows at 157.0.8103.78 with Tsubasa's
  series appended to its own, then the DLL beside `chrome.exe`.

## How the window works

Bottom to top in one top-level window (no caption: `WM_NCCALCSIZE` gives the client area the top
edge; side/bottom frames stay for resizing, Windows 11 rounded corners and snap layouts via
`HTMAXBUTTON` on the bar's maximize button):

1. DComp swap chain **under** the children: wallpaper (core render, on a thread, at the plan's
   divided size, nearest/linear), grain tile, folder boxes, page shadows.
2. One **column** child window per tab, holding the browser's page window (Chromium: a frameless
   widget's HWND; WebView2: its controller), clipped by it; content width kept while the column
   animates, as on macOS.
3. **Hit windows**: layered children at alpha 1 (invisible, still hit-testable) wherever the chrome
   takes the pointer over a page (grips, sleeping covers, Peek's scrim), or one over everything
   while a modal surface is up (panel, popover, switcher). They route mouse messages to the same
   handler as the main window.
4. DComp swap chain **over** every child (`CreateTargetForHwnd(topmost = TRUE)`): page corners
   (the wallpaper drawn into each page's corner geometry), focus ring, grips, tab bar, Peek/mini
   headers, toasts, popovers, the switcher, the Ctrl+T panel. Glass over the wallpaper is the
   wallpaper blurred once (D2D Gaussian blur at quarter size) under a tint; over pages, a tint.

A frame-clock thread waits on `DwmFlush` and posts one frame per refresh while something moves
(core springs, grips opening, loading lines, toasts); idle, nothing runs.

Keys: Ctrl is the Mac's ⌘ for Tsubasa's keys, Alt is ⌥; Ctrl+Tab stays ⌃⇥ (the switcher, commits on
Ctrl up), Alt+1–9 is ⌃1–9 (spaces). Labels from the core are translated (`draw::win_keys`). Pages
in this process get Tsubasa's keys first through a `WH_GETMESSAGE` hook (`tsubasa_win_hook_keys`,
the event monitor's counterpart); WebView2 pages through `AcceleratorKeyPressed`.

## Checked (2026-11-27, this machine: Ryzen 5 3600, RTX 3070, Windows 11, 1360×840 test window)

`scripts/win.ps1 selftest` (on screen for ~20 s; writes PNGs and `selftest.txt`):
strip with three pages, corners, ring, grips; Ctrl+Alt+← moves focus; hover opens a grip with its
controls; Ctrl+T panel with pinned sites, results, preview, keycaps in Windows names; typing filters
("second" → the page and a search); Settings popover; bar to the top and back; Spaces popover; a new
space (empty: the panel opens, as on macOS); Alt+1 back; Ctrl+Tab switcher and commit on Ctrl up.
Real input too: a click delivered to the window under the point (the main window for the dock), a
real Ctrl+T through WebView2's accelerator path and real typed text into the field, a real pointer
over a grip (its hit window takes it, it opens). Unit tests: core 55, the field's editing.

Numbers (release): idle CPU **0 ms over 5 s** (it only wakes for changes); UI thread per frame while
animating p50 **2.4 ms**, p95 4.7, p99 8.3, max 15 (first frames). Test host process 66 MB private
(WebView2's own processes apart). DLL 43 MB with line tables (`debug = "line-tables-only"`).

## Added (2026-11-27, second pass)

- **Overview** (Ctrl+Alt+O): every page of a space as cards, the spaces along the top; a card
  goes to its page.
- **Dragging**: a dock tile to another place (`tsubasa_core_page_place`, a caret shows where);
  a page's right edge, in the gap after it, to resize it (`tsubasa_core_page_drag_width`).
- **A space's name, icon and colours** (the colour pad): the Spaces popover's pencil, a right-click
  on the space button, or a new space. Name field, the Mac catalogue's first 48 icons (Fluent
  glyphs, index for index), wallpaper source (gradient, cumulus, aurora, dusk, an image from a file
  dialog), colour, vividness, lightness, 1–3 colours, light/dark/auto chrome, dither, grain,
  darkness; delete (its pages move to the space before). Edits go straight to the core and the
  wallpaper re-renders.
- **Folder names**: a label on each folder box; right-click a folder (or a page in one) to rename.
- **Permission prompts**: a card under the page's grip (Block, Allow this time, Allow). ABI
  `tsubasa_win_show_permission` / `_close_permission`, delegate `permission_answer` (appended to
  the struct). Test host: WebView2's `PermissionRequested` (deferred until answered). Chromium:
  `PermissionCard` through `permission_hook.h`, as macOS does.
- **Fullscreen pages**: `tsubasa_win_set_tab_fullscreen` makes the window a borderless popup on its
  monitor with that page alone, and puts it back. Test host: `ContainsFullScreenElementChanged`;
  Chromium: `DidToggleFullscreenModeForTab` (Chrome's own controller still targets the hidden
  browser window: check it doesn't show it).

All in `selftest` (steps 13–20): overview card → focus; dock drag [1,2,3] → [3,1,2]; edge drag
+140 pt; theme source/hue/dither changed and the space renamed; a folder made and renamed;
a prompt answered; fullscreen in and out (3440×1440 here).

## The Windows Chromium build (2026-11-28): built

Installed here: Visual Studio Build Tools 2026 (`H:\VS\BuildTools`, C++ with ATL/MFC), Windows
SDK 10.0.28000 with its Debugging Tools, 7-Zip, Python 3.12 (with httplib2 0.22.0, clang 21.1.7).
`H:\tsubasa-chromium\ungoogled-chromium-windows` (tag 157.0.8103.78-1.1) has the source unpacked,
pruned, patched (ungoogled's, Windows', then **all 16 of Tsubasa's, `windows-host.patch`
included**) and domain-substituted, and is built: `out\Default\chrome.exe` with `tsubasa_win.dll`
beside it starts with Tsubasa's window (first capture: `chromium-win-first-run.png`). 16 GB of RAM:
`-Jobs 6` ran out of memory on Chromium's views tab-strip files near the end, `-Jobs 3` finished.
To build again or resume (logs in `H:\tsubasa-chromium\logs`):

    powershell -ExecutionPolicy Bypass -File chromium\ungoogled-build-win.ps1 -Resume -Jobs 3

What it took, all in `chromium/ungoogled-build-win.{ps1,py}`:
- The tarball, not a git clone (`--tarball`, as on macOS; `-Clone` for the other way).
- 7-Zip can't make the archive's symbolic links without Developer Mode or an administrator and ends
  with status 2; the wrapper takes that as a warning (the links are ChromeOS/Android/test/node
  tooling) and reuses a tree already unpacked.
- GitHub's connections here drop before any data now and then: every download retries
  (`CURL_HOME` with a `.curlrc`).
- Tsubasa's patches are made after ungoogled's domain substitution (macOS order); `build.py`
  substitutes after its whole series, so the wrapper applies Tsubasa's series right after the
  substitution instead (`TSUBASA_PATCHES`). `branding.patch`'s bundle-id context line is Windows'
  (`org.chromium.Chromium`) in the copy.
- `-PrepareOnly` stops before the first compiling step; `-Resume` (`build.py --ci`) continues, with
  `--ci`'s 3.5-hour ninja limit lifted.
- Visual Studio 2026 reports itself as "18": the script maps it to the year Chromium wants and sets
  `vs2026_install`, `GYP_MSVS_VERSION`, `DEPOT_TOOLS_WIN_TOOLCHAIN=0`.

## In the real browser (2026-11-28): what was broken, and fixed

Found by running Chromium with the DLL (and `cdb` for the crashes):
- **Pages drew in an 800×600 box** in each column's corner: the page windows were moved in the
  same `DeferWindowPos` batch as the columns, but a batch's windows must share a parent (a page's
  is its column), so Windows dropped it. Pages are sized on their own now, and put at the column's
  corner when adopted (`adopt_page`), a restored tab's too.
- **Crash on start with saved pages** (`TabStripModel::AddTab`'s re-entrancy CHECK): the DLL
  called the host back from inside the host's own call (opening the next restored tab while
  Chrome was adding one). Calls to the host now go out from a posted `WM_FLUSH`, never nested.
- **Clicking a page gave the keyboard to the hidden browser window** (it became the foreground
  window, invisible): Chrome's `ActivateContents` and the hidden browser's `WebView` focusing
  activate their own window. `windows-host.patch` now has `tsubasa::g_activate_contents_hook`
  (Tsubasa's window and tab instead) and `WebView::OnWebContentsFocused` leaving Tsubasa's pages
  alone. The window hands the keyboard on to the focused page when activated, and back to the
  page when the panel closes.
- **Crash on closing the window** (`ui::Layer::ConvertPointToLayer` from
  `ContentsWebView::CloneWebContentsLayer`): the hidden browser cloned the page's layers for its
  closing animation, but they're in Tsubasa's tree. Skipped for Tsubasa's pages.
- **The browser stayed running after the window closed**: the host's keep-alives held it; they let
  go on close now, and the window hides at once.
- Text typed straight after Ctrl+T waits for the panel (the new page comes from the browser a
  moment later); the panel's body is opaque over pages; the overview covers the pages with the
  blurred wallpaper; Peek and the mini window have a shadow and an outline.

**Iterating** without rebuilding Chromium: `scripts\win.ps1 build -Release`, copy
`target\release\tsubasa_win.dll` beside `chrome.exe`, start it again. `TSUBASA_SELFTEST=<dir>`
makes the DLL drive the real browser once its store opens (`src/probe.rs`: a page from the panel,
a click and keys into it, resizing, maximizing, the switcher, overview, settings, Ctrl+W), check
that every page window fills its column, and write `selftest.txt` and a capture per step;
`TSUBASA_SELFTEST_CLOSE=1` then closes the window. Clicks and keys are posted to Tsubasa's own
windows and captures use `PrintWindow`, so it can run while someone uses the PC;
`TSUBASA_SELFTEST_REAL=1` uses real input and screen captures instead. Chromium-side changes go
into the build tree first, then `python chromium/sync-windows-patch.py <src>` rewrites
`windows-host.patch` from it (`--save-base <file>` before editing a Chromium file the patch doesn't
touch yet). A `chrome` relink takes about 25 minutes here.

## A native pass (2026-11-30)

From using the release build:
- **No blank page at start**: the host no longer opens a new-tab page when there are no saved
  pages; the space is empty and the core opens Ctrl+T itself, as on macOS.
- **Searches typed in Ctrl+T went to `http://search%20this/`**: ungoogled-chromium's default
  engine is "No Search". `page_host_win.cc` now has macOS's `EnsureSearchEngine` (DuckDuckGo as
  the default unless one was chosen, Google offered, the engines loaded at start).
- **A seam round pages**: page frames are drawn on whole device pixels (`State::snap`), the same
  rectangle `place` gives the column, and a page is never narrower than its column (the column's
  white background showed down an edge).
- **Corners**: Windows draws circular arcs, so the Squircle setting is gone here (set to Round
  when the store opens): the core's round radius.
- **Pointer**: a hand over controls (as on macOS), the arrow over the dimmed space round the panel
  and popovers (it closes them but isn't a control).
- **The Mac's look, by its numbers** (a Windows-native restyle was tried and dropped: it should
  look and feel like the Mac). From `tsubasa_bar.mm`: glass groups 32 pt tall with 11 pt corners
  and the groups' dark tint (white 0.05 at 30% over 0.02 at 50%), 28 pt controls 2 pt inside
  with 9 pt corners, the space button's swatch, name and chevron, the dock centred between the
  groups with 16 pt favicons and the focused title up to 150 pt (`Gfx::fit`: sized to the title
  as drawn), a rule after the pinned pages, the layout button. From `tsubasa_panel.mm`: the
  radial scrim, a 34 pt panel darker at the top, a 22 pt field, the selection (white 11% with a
  hairline), the 300 pt preview. Windows' own window buttons stay at the far right.

Checked in the rebuilt Chromium with a fresh profile: 0 pages and Ctrl+T open at start; a search
typed there (`TSUBASA_SELFTEST_TYPE="what is a squircle"`) opened DuckDuckGo's results.

## Separate logins (2026-12-01)

A space can have its own cookies and logins, as on macOS: the space's card has **Logins: Shared /
Its own**, and **Clear…** when it has its own; each asks first when it would reload pages or delete
data (the Mac's words). `page_host_win.cc` has the Mac's partitions: a space's storage is
`tsubasa/space-<id>` (`SpacePartition`), pages Tsubasa opens or restores go into the storage the
core names (`g_next_partition` and `g_new_tab_site_instance_hook`), links keep their page's,
`Reopen` swaps in a fresh page with the other storage (`DiscardWebContents`), `ClearPartition`
deletes a space's data, and every tab reports its storage (`set_tab_partition`) before its
address. Restored pages of a space with its own logins come back as background tabs in their
storage and then sleep (Chrome's `AddRestoredTab` would put them in the shared storage). The
delegate has `clear_partition` at its end: the DLL copies the whole struct, so a Chromium build
and the DLL it loads must come from the same header.

Checked in the real browser (`TSUBASA_SELFTEST_LOGINS=1`): a page opened in the shared storage,
the space switched to its own logins, the page reopened into storage 1, Chromium reported it
there, and `Storage\ext	subasa` appeared in the profile. Not yet checked by hand: signing in to a
site in two spaces at once, Clear…, and restoring a space's own pages after a restart.

## Chrome's bubbles (2026-12-02)

Chrome's bubbles (passwords, translate, a bookmark, site info, the extensions menu and extensions'
popups) anchor to its toolbar, in the browser window nobody sees. On macOS that window is
Tsubasa's own; on Windows `AlignBrowserWindow` keeps it where its toolbar row lies along the
focused page's top, under the grip, as wide as the page (on a tab change and every 250 ms), so a
bubble points into the page it's for. A window that's never shown never paints, and views lay out
as they paint: `LayOut` lays the toolbar out by hand after a move. Tsubasa's extensions button
opens Chrome's own extensions menu (with no extension pinned Chrome hides its extensions area at
the toolbar's corner, so it's shown first); the menu links to the extensions page.

Checked in the real browser: the menu opened right-aligned under Chrome's extensions button, by the
profile and menu buttons, at the focused page's top right. The probe's screen capture of it is only
taken with `TSUBASA_SELFTEST_REAL=1` (it captures whatever is in front); otherwise it logs the
windows' places.

## Main's December work, on Windows (2026-12-09)

main (to e590836) merged into `windows-port`: the core's permanent ids and sync fields, drawings
gone from the theme, page names, pinned addresses, unread spaces, and seven new Chromium patches
(PiP, hover cards, agent CDP, real openers, the download bubble, asleep-hold, extension windows),
put before `windows-host.patch` in `series`. They apply to the 157 tree as they are; their Mac
code is behind `IS_MAC`.

On Windows now, as on the Mac:
- **The dock**: folders lead their pages with a label in a capsule of their colour (closed: the
  label alone, quiet, dimmed when all its pages are asleep; click opens/closes, right-click for the
  folder menu); a **+** at the end (the dock shows with no pages); a pinned page away from its
  address shows "icon /", a button back to it; when there are too many tabs, the run shown keeps
  the page in front.
- **Rename a page**: double-click its tab or Rename page... in its menu (empty: its own title).
- **Pick several pages**: Ctrl-click (the page in front comes too) and Shift-click; a bar over the
  dock with Folder, Sleep, Archive, Move, Close; Esc lets go; right-click one for the same menu.
- **Unread**: a dot on the space button and on the Spaces popover's rows.
- **Asleep cover**: the Mac's (dark, title, address, "Asleep · click or press Enter to wake");
  Enter wakes the page in front.
- A Logins / Clear... question returns to the space's card.
- Chromium: `asleep-hold.patch` runs on Windows too (a switched-to page stays asleep until Tsubasa
  wakes it); `page_host_win.cc` sets the extension-window hook, so `windows.create` pop-ups
  (Bitwarden's unlock...) open in Peek and `windows.remove` closes only the sender's page.

Checked: `selftest` steps 21-26 (rename, folder label, +, asleep cover and Enter, picking and
sleeping two pages); the 157 Chromium rebuilt with all 23 patches and run with
`TSUBASA_SELFTEST` (page opened, columns filled, overview, settings, Ctrl+W). Not checked by hand:
an extension's pop-up in Peek.

## Chromium 158 (2026-12-09)

`ungoogled-build-win.ps1 -Root H:\tsubasa-chromium-158 -Tag 158.0.8127.107-1.1` (the latest
ungoogled-chromium-windows tag) builds a second tree beside the 157 one. GitHub stalled the
submodule clone once: it's cloned with `--shallow-submodules` now.

Two of Tsubasa's patches needed rebasing to apply and one more to compile; the 158 versions are in
`chromium/patches/chromium-158/tsubasa/` and the script uses them in place of the same-named ones
when it builds 158 (157, the Mac's Chromium, keeps the originals):
- `surface-export.patch`: the permission hook's context moved in `permission_prompt_factory.cc`.
- `webstore.patch`: 158 dropped `kModernWebGuidanceURL`.
- `extension-windows.patch` (and `page_host.mm` in surface-export): 158 renamed
  `WindowOpenDisposition`'s values to k-names (`NEW_FOREGROUND_TAB` is `kNewForegroundTab`).

Built 2026-12-10 (`out\Default\chrome.exe`, with the DLL beside it). The `TSUBASA_SELFTEST` run
matches 157's: a page opens and fills its column, the dock, overview, settings and Ctrl+W work; the
real-input steps fail as they do on 157 (SendInput is refused on this PC).

## Chromium 159 (2026-12-24)

`ungoogled-build-win.ps1` (its defaults are 159 now: `H:\tsubasa-chromium-159`, tag 159.0.8154.112-1.1). The
shared patches applied as they are, since the Mac's were made for 159; 158's `windows-host.patch` went to
`patches/chromium-158/tsubasa/`. What `windows-host.patch` needed:
- `webview.cc`: the Mac has a block of its own where Tsubasa's went, so ours stands above it.
- history's `QueryResults::reached_beginning()` is `has_more_results()` (the other way round).
- `ExtensionActionRunner::GrantTabPermissions` takes what to do afterwards (nothing).
- Windows' own dialogs (`base_shell_dialog_win.cc`): 159 checks that a dialog's owner is a top window and
  will crash on it from 163. A page's window is inside Tsubasa's, so the owner is now the top one there.

How it went, for next time:
- When a patch doesn't fit, `build.py` stops before the name and icons go in, and `-Resume` skips both.
  Fit the piece by hand, then run what `_brand` in `ungoogled-build-win.py` does (minutes to an hour
  on this disk: it reads the whole tree).
- `TSUBASA_STOP_BEFORE_NINJA=1` makes the wrapper stop once gn, bindgen and Crubit are built, for a
  ninja of one's own: Tsubasa's files first (`-k 40`), then `chrome chromedriver mini_installer`.
- Blink is slow with `-j 6` (the processor half idle, 6 GB free): `-j 9` at lower priority went
  twice as fast. `chrome.dll`'s link takes 9 GB, so nothing else then.

## Not done / not checked

- Keyboard focus inside pages was checked with posted input, and once with real keys; typing into
  a web page's fields by hand hasn't been watched end to end.
- Chrome's bubbles were only checked with the extensions menu; passwords, translate, a bookmark
  and site info haven't been watched. Downloads open as a page. DevTools are forced to their own
  window.
- Windows branding beyond `BRANDING`: the user-data folder and installer names come from
  `chrome/install_static` (still "Chromium" there).
- Mac features not on Windows: see "Catching up with the Mac" below.

## Toolchain on this machine

rustup (pinned 1.99.1, `default-host x86_64-pc-windows-gnu`) and WinLibs MinGW-w64 (for the
bundled SQLite's C) from winget; `scripts/win.ps1` finds both. Build output: `tsubasa/target`
(`.cargo/config.toml`'s target dir is the Mac's SSD; the script sets `CARGO_TARGET_DIR`).
PowerShell's execution policy blocks scripts here: `powershell -ExecutionPolicy Bypass -File …`.

## Catching up with the Mac (from 2026-12-22)

The public repository (`aa-adibashraf/tsubasa`, remote `tsubasa` here) is the source now. The branch
`windows` starts at its `main` (0ffad8d, 2026-12-21) with the Windows work on top; the archived
repository's `windows-port` stays as it was. Nothing is pushed. Both are on
Chromium 159 (Windows since 2026-12-24, `H:/tsubasa-chromium-159`).

New browser-facing features go through **one optional call each way**, so the DLL still runs with a
Chromium built before them: `tsubasa_win_set_extras` (the host's `ask(tab, kind, json)`, with the
struct's size) and `tsubasa_win_info` / `tsubasa_win_image` (its answers). A feature whose host
doesn't answer is hidden. The WebView2 test host implements the same calls, so the interface can be
worked on without Chromium.

Done: the panel (completion, commands by name), folder colours, Sky, tab titles, the gliding lens, the
settings window, fitted widths, the site card, Duplicate Page, What's New and About in the settings, search from
anywhere (`search.rs`: the panel in a window of its own on the pointer's screen, Alt+Shift+Space
unless changed in the settings), the mini window (`mini.rs`), the
player, pages' pictures (switcher, overview, dock, sleeping pages), downloads and extensions in the
bar, the developer menu and DevTools beside their page, import, page watches, boosts, the agent chat,
and agents with `tsubasa-cli` over a named pipe.

From the Mac's 17 commits up to 670d3d7 (2026-12-23), done here too: closed pages reopened with their
history, bookmarks, private windows, Reader (`reader.rs`, the Mac's scripts), printing, preloading and
unused pages going to sleep (`everyday.rs`), extensions' side panels (the drawer in `devtools.rs`),
pages dragged by their grip (`moving.rs`), app icon colours (`appicon.rs`), crash
reports (`crashes.rs`: Windows keeps none with the code in them, so Tsubasa writes its own, `Crash.txt`
in the profile, and shows it the next time), extensions' sign-ins in Peek, and one window without
Chrome's tips.

Screen readers (`access.rs`, UI Automation): each frame's hit rectangles with the words drawn in them,
gathered only once something has asked. A control that shows only a picture gets its words in
`hit_words`, a switch its row's title. Sliders aren't there yet.

Memory (`memory.rs`) with Rewind (`rewind.rs`), What changed and the end of a feed: the Mac's page
scripts and the core's store. The store's key is a file in the profile (`Tsubasa Memory.key`) that only
the person's Windows account can open (DPAPI); a profile copied to another account has a Memory that
can't be read, and Tsubasa says so. Pictures are JPEG. Ctrl+Alt and the wheel opens Rewind.

Cuttings (`cuttings.rs`): the board, the Mac's `cuttings.js` and its `cuttings.json`. Chromium's part is
`cuttings_win.cc`: Windows draws a page only in a window, so each piece's page gets one of its own past
the screen's edge, never focused and in neither the taskbar nor Alt+Tab. Agents have `cut`, `cuttings`
and `uncut`.

Page translation (`translate.rs`, `translate_win.cc`, `chromium/extensions/translate`): the Mac's scripts
gather the page's text and put the translation in; what's on the screen goes first, because a long
page takes a while (the Mac's is Apple's translator; here it's Firefox's engine on the processor). It
runs in a built-in extension's page out of sight, gone four minutes after its last use. Models come from
Mozilla's public store, about 25 MB a language (50 for Japanese and Chinese), and are kept: only which
language is fetched can be seen there. (The list Firefox itself uses refuses Chromium's user agent.)
Languages without a model of their own for the two go through English. A sentence with links in it is
translated in pieces, like the Mac's, so it can read a little oddly. `TSUBASA_TEST_LANGUAGE=de-DE`
translates into another language than Windows's; `translate` and `note` in a test script drive it.

Files for a page (`files.rs`, `file_picker_win.cc`): the Mac's picker in place of Windows' dialog, which
Ctrl+Enter still opens (and which saves, folders and windows that aren't Tsubasa's keep). It reads the disk
on threads of its own. There's no Spotlight: searching walks the person's folders (Downloads, Desktop and
Documents first) for up to eight seconds; "Recently used" is Windows' own list. What the page asks for
is a button that shows every file instead. Tests: `pick` and `files` in a script, with
`TSUBASA_FILES_DIR` standing in for the person's folders.

Nothing of the Mac's is waiting now, apart from what's left out:
Apple Passwords, Touch ID passkeys, Sign in with Apple, Apple Intelligence titles, Sparkle.
Still different: there's no update check.

### Installing it

`chromium\installer-win.ps1` makes `TsubasaSetup.exe` from a built tree (`chromium/README.md`). Installed,
`chrome.exe` is in `%LOCALAPPDATA%\Tsubasa\Application` and everything else in the version's folder under it,
`tsubasa_win.dll` too: it's looked for beside `chrome.dll`. Pages, logins and the store are in
`%LOCALAPPDATA%\Tsubasa\User Data`; a build run from its own folder uses that too, unless it's given
`--user-data-dir`. Tests must give it.

**What the installer shows.** Chromium's `setup.exe` says nothing, works or fails, and opens the browser only the
first time. `setup_window_win.cc` (in `setup.exe`, called from `setup_main.cc`) gives it a window: it asks for
Tsubasa to be closed and goes on by itself once nothing runs from `Application` (`tsubasa.exe` counts too: an agent
may keep it open), shows that it's working, opens Tsubasa, and says what went wrong, with the log's path under
Details. `--do-not-launch-chrome` keeps it silent. What fails before `setup.exe` is running is said by
`mini_installer_exe_main.cc`.

- Over the same version, Chromium compared files by size only and left them when they matched. Tsubasa is built many
  times on one Chromium version, so `duplicate_tree_detector.cc` compares what's in them.
- To try it without touching the installed Tsubasa: change the product's names inside a copy of `setup.exe` (UTF-16
  `Tsubasa` to another word as long) and put that and a small `chrome.7z` with a stand-in `chrome.exe` into a copy
  of `mini_installer.exe` as `BN` resources. It then installs to a folder and registry keys of its own. Give it
  `--installerdata` with `do_not_create_any_shortcuts`. An update makes its shortcuts all the same: remove them
  (desktop, Start menu, Quick Launch).

The panel's own window (`search.rs`) and the mini window (`mini.rs`) are each a `Pane`: a topmost
window with a layer and hits of its own. `State::through` puts its size and hits in the browser
window's place while the same drawing and clicking code runs. The mini window's page keeps its column,
which moves into that window (`mini_sync`) and back.

### Checking it in the real browser

`TSUBASA_SELFTEST=<dir>` with `TSUBASA_SELFTEST_SCRIPT=<file>` runs a script in the built browser, a
line a step (its words are above `run_script` in `probe.rs`). Give it a fresh `--user-data-dir`, and
for downloads set `download.prompt_for_download` to false in its `Default/Preferences`: ungoogled
Chromium asks where to save every file, and that dialog also holds up quitting. The log says `BAD`
where a page's window, or what Chromium draws in it, isn't where its column is.

### What that found

- **A dark band on top of pages, and pages going blank when another came to the front.** Chrome's
  hidden window took a page's view back before the host had registered it. The page host now answers
  "Tsubasa owns this view" for any tab of a Tsubasa browser, found through `tabs::TabInterface`.
- **An agent's clicks missed in background pages.** A page never shown was 1 by 1 pixel; `place` now
  gives such pages a column's size, hidden.
- **The shield's lists were never fetched.** The extras arrive before the profile's folder is known;
  both the lists and agents now wait for the two (`folder_ready`).
- **A link opened from an agent's background page landed in the person's space.** The opener is looked
  up as the tab that asked, not the one in front (`RealOpenerOf`).

- **Docked DevTools were blank.** They loaded at the right size, but Chromium thought them hidden and
  never drew them. The interface now says when a drawer is on screen (`developer` 6 and 7), as it does
  for pages.
- **Hovered links had no address.** The shared patch calls `g_target_url_hook` on the Mac only; it's
  called on Windows too now (in `windows-host.patch`). The other Mac-only uses in the shared patches are
  Mac features, and the picture-in-picture window's button shapes, which stay Chrome's on Windows.
- **Closing the last page ended the browser.** Chrome closes a window with no tabs. The Mac's page host
  keeps a blank tab Tsubasa doesn't show (`KeepWindowForLastClose`); Windows has it now too.
- **Chrome's own window came up with a new-tab link.** Chrome shows a browser's window with each tab a
  click opens. `g_hidden_window_hook` (in `BrowserView::Show`, `ShowInactive` and `Activate`) keeps it
  hidden.
- **A page's dialogs were invisible, and the page waited on them for good** (`alert`, `confirm`, a
  site's sign-in, print). They opened in Chrome's hidden window. `PageWindow` is the host of its own
  page's dialogs now, through `g_dialog_host_hook`.
- **Quitting could leave the window up** when Chrome's hidden window was the one closed: its shutdown
  had started before the tab strip went, and the page host kept its keep-alives.

(`taskkill` without `/F` closes only the front window, which may be the mini window.)

### The look, against the Mac's (2026-12-27)

The view layer had approximations where the Mac has numbers. What was wrong, and where it's right now:

- **Scrolling a page moved the strip.** Chromium's window for a page passes every wheel on to the window
  it's in, even one that scrolled the page (seen in the built browser: the script's `pagewheel`, then
  `strip`). `State::wheel` leaves any wheel over a page (or its tools) alone; Alt and the wheel moves
  the strip there too, as Option does on the Mac.
- **Downloads and Extensions opened in the middle.** Every popover with a button opens over it
  (`open_pop`).
- **Dither.** The theme counts a cell in a Mac's pixels, two a point. `tsubasa_wallpaper_scale` tells the
  core the screen's, so a cell is as fine on any. The render is rounded up and drawn pixel for pixel
  (it was stretched, so cells were uneven). Grain is the Mac's tile at its strength, and the
  space's darkness is drawn (it wasn't at all). `compose_wall` makes the three into one bitmap for the
  window, its corners and the glass.
- **Shadows** are real ones: `Gfx::shadow` (blurred corners made once, stretched along the sides). Pages
  have the Mac's four, cards `draw::lift`.
- **Cards over pages are opaque.** A page is a window of Chromium's under Tsubasa's layer, so Tsubasa
  can't blur it; at 97% its words showed through. The Mac's glass there needs the pages composed into
  the same visual tree.
- **The theme popover** is laid out as the Mac's: the pad with up to three colours, presets, two-tone,
  the dither's size, contrast and exposure.
- **Pinned sites** share the panel's width, with Add at the end; right-click one to edit, move or remove it.
- **Window buttons** are a group like the others; each still takes the bar's height, and Close the corner.

Then every other screen, each against its Mac file:

- **Coming and going** (`motion.rs`: the Mac's springs, scales and times, each named after what it moves). The
  panel, popovers, cards, prompts, the chat, Settings, import and questions come and go through `come`, their
  dimming apart from their card. What goes is drawn a last time from a recording and takes no clicks.
- **Peek** (`peek.rs`) has its card, header and buttons; the page is placed once the card is there. The strip
  under it is clipped out of its page, so no ring or grip shows through.
- **A page an agent is on** (`aurora.rs`): the violet rim, the light moving at 15 frames a second, and the
  agent's pointer with its name. It ends with the chat's task (`let_go`), not 20 s after.
- **Pages that close** shrink and fade: the wallpaper is drawn over them, as Tsubasa can't fade Chromium's
  window itself.
- **Icons** are the Mac's names mapped to Segoe Fluent's (`icons.rs`), with its picker, by kind and with search.
- **A tooltip** goes when its button is pressed (`State::tipped`).

**Scrollbars** are only a thumb, over the page: 6 points, 9 under the pointer, there while it scrolls and
0.75 s after. On pages it's Chromium's own overlay scrollbar, turned on for Windows and drawn without its track
and arrows (`native_theme_features.cc`, `native_theme_fluent.cc`, `overlay_scrollbar_constants.*`,
`fluent_ui_color_mixer.cc`). Chromium takes its colour from the page's background, so a dark page that doesn't
say it's dark has a light one. Tsubasa's own lists have the same (`ui::bar`). The Mac shows them whatever macOS says; here
Windows' "Always show scrollbars" (Accessibility) is followed, and brings back Chromium's classic ones.

**Installing an extension froze the window.** Chromium's "Add extension?" was a window of its own that
disabled Tsubasa's, and the extension's popup opened against Chrome's hidden window, off Tsubasa's. The question
now opens in the middle of Tsubasa's window, and a popup at its button (`extension_popup.cc`,
`extension_install_ui_desktop.cc`, by way of `chrome/browser/tsubasa/extension_hook_win.h`).

**Typing went to the page before.** A click on a page moved Tsubasa's focus, and the caret, but not the keyboard:
Windows gives that to the outermost window, and a page's is inside Tsubasa's. `Win::page_pressed` (from the
message hook) gives it to the window that was clicked, a page's or its DevTools', and Tsubasa's own fields
take it back when they're clicked (`take_keyboard`). Nor did Chromium hear that a page's window had gained or lost the
keyboard, so every page thought it had it: `DesktopWindowTreeHostWin::HandleNativeFocus` and `HandleNativeBlur` now
move a page's focus with its window's, and `InputMethodWinTSF::OnFocus` takes Windows' text service along.
The script's `pageclick`, `keys` and `keyboard` (whose it is) check it; run it with nothing else coming to the
front, as a thread Windows has deactivated has no keyboard at all.

**Blank pages after a restart.** The first page saved becomes Chrome's active tab, and the core took a tab the
browser goes to for awake, though nothing had loaded: no cover, only an empty page. `browser_activated`
(tsubasa-core, so the Mac too) leaves a page asleep; it's awake once it starts loading (`TabWatch::DidStartLoading`).
`IsAsleep` (`page_host_win.cc`) counts a page not loaded yet as asleep from the start.

**Sites' icons are kept** (`favs.rs`), as on the Mac: a small PNG each in the profile's `Tsubasa Favicons`, written
once a run (never from a private window), for pages asleep since the last one. `State::fav` is what to draw.

Still not as on the Mac: no blur behind the panel and the switcher (they only dim); Peek comes from its
card's middle, not from the link; the mini window appears without its fade; a dragged tab can't be dropped on
a folder's label or a space; the DevTools drawer's Inspect isn't lit while it inspects.

`tsubasa-win-test.exe` runs a script of the browser's (`TSUBASA_SELFTEST_SCRIPT`) too, which is the quick
way to look at one surface. `shot` waits for what moves to come to rest, `now` doesn't; `pagewheel <n> <ms>`
and `pagepoint <x> <y>` are for what a page shows only while it's scrolled or pointed at.

### The patch

`python chromium/sync-windows-patch.py <src>` rewrites `windows-host.patch` from the build tree and
picks up new `chrome/browser/tsubasa/*_win.*` files by itself. Before editing another of Chromium's
own files run it with `--save-base <file>`. The patches shared with the Mac come from
`chromium/patches/series` and must not end up in this one.
