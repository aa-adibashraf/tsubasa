# Tsubasa's Chromium layer

Tsubasa is built on **ungoogled-chromium**, through its macOS layer (ungoogled-chromium-macos).
Tsubasa's own changes to Chromium are quilt patches, applied after ungoogled's patches and domain
substitution. They live in this repo: quilt in the build tree reads them from `chromium/patches/`
(the `series` file), so `quilt refresh` writes straight back into the repo.

The scripts here keep their work in `$TSUBASA_WORK` (see `env.sh`): the tree is
`$TSUBASA_WORK/chromium/ungoogled-macos`, with Chromium's source in `build/src`. `UG_ROOT` points
any script at another tree, such as a new Chromium version prepared beside the current one.

## The patches

| Patch | What |
|---|---|
| `surface-export` | Tsubasa in the browser: its own folder `chrome/browser/tsubasa/` (`page_host`: Tsubasa's window over the browser window and its pages; `media_watcher`, `apple_passwords`, `extension_popup`, `builtin_extensions`) and small hooks in Chromium's own files. |
| `branding` | The app's identity: `BRANDING` (Tsubasa, bundle ID `com.adibashraf.tsubasa`), the profile folder, the keychain item, the crash product name. |
| `webstore` | The Chrome Web Store back: reverses ungoogled's `disable-webstore-urls.patch` and the installer part of its inox `0005`. Extensions update from Google directly, as in Chrome. |
| `native-hosts` | Native messaging hosts also from Chrome's folders, where apps put theirs (Apple's iCloud Passwords helper is only installed for Chrome). |
| `widevine`, `shield`, `importer`, `memory`, `lazy-restore` | Widevine for protected video; malware and phishing warnings; importing from other browsers; real per-page memory numbers; restoring pages only when they're opened. |
| `agent`, `agent-frames`, `agent-cdp`, `page-script`, `real-opener` | What the `tsubasa` command needs to drive pages: frames, the DevTools protocol per page, scripts, a page's real opener. |
| `peek-pages`, `link-preview`, `link-menu`, `extension-windows`, `protocol-prompt`, `popup-keys`, `webview-focus` | Peek, the mini window and pop-ups: a link's menu (Open Link Beside, Open Link in Peek; no new windows), extension pop-up windows and "open this app?" prompts shown in Tsubasa's own window, and keyboard focus kept where it belongs. |
| `pip`, `pip-place`, `asleep-hold`, `no-hover-cards`, `no-download-bubble` | Picture in picture (its window keeps to a corner clear of the tab bar, snaps to the nearest one when let go, and tucks at the screen's edge), asleep pages, and Chrome UI that Tsubasa replaces kept hidden. |
| `downloads` | Downloads: what Chromium's own are up to, pausing and keeping them, their folder, and Download Link in a page's menu |
| `boosts`, `panel-history`, `duplicate-page` | Boosts (your own changes to sites), history for the ⌘T panel, and Duplicate Page (a copy beside the page, with its history). |
| `passkeys`, `apple-signin` | Passkeys from iCloud Keychain with Touch ID (the page's window found in Tsubasa's own windows), and Sign in with Apple with macOS's own sheet (`apple_signin`: Apple's sign-in runs in a WebKit view, which hands it to macOS; Apple's answer goes back to the page). Both need Apple's web browser passkey entitlement (below). |
| `one-login-list` | The passkeys a page waits for go in Tsubasa's list under the sign-in field, with the site's logins, instead of a menu of Chromium's over it (`passkeys_hook.h`). |
| `printing`, `bookmarks`, `private-windows` | macOS's own print panel; Chrome's bookmarks behind ⌘D and ⌘T › Bookmarks; and private windows: Tsubasa's window over an off-the-record profile, with nothing kept. |
| `one-window`, `side-panels`, `no-tips` | Only Tsubasa's windows: whatever would open a Chrome window (an extension's `windows.create`, a menu, a tab "moved to a new window") uses Tsubasa's, and Chrome-only menu items are gone. An extension's side panel is a drawer beside its page. No Chrome tips, tutorials or first-run page. |
| `cuttings` | Loads a page out of sight, with a space's logins, finds one piece of it, pictures that and lets the page go: for the pieces on a space's board. |
| `hidden-chrome` | Chrome's own tab strip, covered by Tsubasa's window, isn't laid out or painted, and the window's title waits until page switching settles: with many pages, both were done on every switch. |
| `extension-signin` | Extensions' sign-ins (`identity.launchWebAuthFlow`) with the real redirect address, which ungoogled's domain substitution rewrites. |
| `devtools-sideways` | DevTools beside a page don't scroll sideways: code wraps in Sources (Word wrap is on until it's turned off), and deep levels of the Elements tree step in less in a narrow drawer. |
| `test-offscreen` | With `TSUBASA_TEST_OFFSCREEN` set, no window can leave the bench display (below). |
| `windows-host` | Tsubasa on Windows (last in `series`): `page_host_win.{h,cc}` (Tsubasa's window, `tsubasa_win.dll`, over a never-shown browser whose tabs it shows; each page in a frameless widget whose window goes into Tsubasa's column), `tsubasa_win.h`, Tsubasa's `BUILD.gn` split into macOS and Windows source sets, and the two hooks (`chrome_browser_main.cc`, `ui/tabs/BUILD.gn`). What the interface asks of it beyond that: `extras_win` (`tsubasa/docs/windows-extras.md`), `media_win`, `importer_win`, `shield_win`. See `tsubasa/docs/handoff-windows.md`. |

## Windows

`chromium/ungoogled-build-win.ps1` clones ungoogled-chromium-windows (Chromium 159; for 158,
`patches/chromium-158` has the versions of the patches that differ), appends this `series` to its own,
puts in Tsubasa's name and icons (below), runs its `build.py`, puts `tsubasa_win.dll` and
`tsubasa.exe` beside `chrome.exe`, and makes the installer. Needs Visual
Studio 2022's C++ tools and about 120 GB, on a fast disk if there is one (linking `chrome.dll` reads
all of it). The interface itself is `tsubasa/crates/tsubasa-win` (`tsubasa/scripts/win.ps1`): a
change to it alone needs only its DLL copied again.

`chromium/installer-win.ps1` makes `TsubasaSetup.exe` from a built tree: Chromium's own installer, with
Tsubasa's files (`chrome.release`) and an identity of its own (`install_static/chromium_install_modes.h`:
`TsubasaHTM`, `%LOCALAPPDATA%\Tsubasa`), so it never shares a folder, a profile or a default-browser
entry with another Chromium. It installs for one person, without an administrator, and shows up in
Settings > Apps > Default apps; run a newer one to update: it asks for Tsubasa to be closed, and opens
it when it's done (`--do-not-launch-chrome` does neither, and shows nothing). It isn't signed.

After editing the Chromium tree, `python chromium/sync-windows-patch.py <src>` writes the edits back
to `patches/tsubasa/windows-host.patch` (`--save-base <file>` before a Chromium file's first edit).

## Outside the patches

After all the patches are applied (none of them touches a string file, so they pop and push with
these in place):

1. **UI text.** `tsubasa/branding/name_substitution.py sub build/src --backup build/namesubs.tar.gz`
   changes Chromium/Chrome to Tsubasa in the `.grd`/`.grdp`/`.xtb` strings (`chrome://` stays),
   with the translations' ids remapped. `restore` puts the originals back.
2. **Icons.** `tsubasa/branding/apply.sh build/src` (per `tsubasa/branding/resources.txt`).

`ug brand` does both, and `ug unbrand` undoes the first (`tsubasa/scripts/dev.sh`).

3. **Built-in extensions.** These aren't compiled in. `chrome/browser/tsubasa/builtin_extensions.mm`
   loads them as component extensions from the app's `Contents/Resources/tsubasa-extensions/`, or,
   for a dev build, from `$TSUBASA_EXTENSIONS_DIR` (`ug run` sets it to
   `$TSUBASA_WORK/chromium/tsubasa-extensions`). On Windows, `builtin_extensions_win.cc` loads
   `webstore`, `pip` and `translate` from `tsubasa-extensions` beside `chrome.dll` (no uBlock: the
   shield does that):
   - `webstore/` and `pip/`: this repo's `chromium/extensions/`. Link them into the folder.
   - `translate/` (Windows only; the Mac has Apple's translator): the same, page translation on
     this computer. Its engine is Firefox's (`bergamot-translator.js` from
     `toolkit/components/translations` in Firefox's source, the `.wasm` from Mozilla's
     `translations-wasm-v2` list or its predecessor; take both of the same release when updating).
     An extension built in needs its id in `component_extensions_allowlist/allowlist.cc`.
   - `ublock/`: uBlock Origin (GPL-3.0), a release of imputnet's fork, with the filter lists'
     update addresses pointing at uBlock's own sources. Keep the manifest's `key` when updating it,
     so the id stays the same. It's optional: without it, the app ships without an ad blocker.

   `package.sh` copies them into the app.

## Edit, build, run

```sh
source tsubasa/scripts/dev.sh
ug quilt top                                 # the last patch: all are applied
ug quilt pop tsubasa/surface-export.patch    # to change Tsubasa's browser code
ug quilt add chrome/browser/tsubasa/NEW.mm   # before creating a file the patch doesn't have yet
# edit, then:
ug quilt refresh
ug quilt push -a
ug build                                     # dev build (out/Default: component build, sccache)
ug run                                       # tsubasa/scripts/look.sh: the dev build with the UI
```

Add a new file to the patch *before* it exists (quilt keeps an empty backup for it). Added after
it exists, the patch records it as an edit and won't apply to a fresh tree.

`chromium/ungoogled-build.sh` builds `out/Default`, or with `--release` `out/Release`
(ungoogled's official args: ThinLTO, PGO; ~3 h the first time, minutes after that). Use
`--skip-tools` after the first build. `--gen-only` only checks the args and the tree. Long builds
are best run in a terminal window of their own.

## Package and install

`chromium/package.sh` makes `Tsubasa.app` from the release build:

1. It builds the UI for release and puts `libtsubasa_mac.dylib` and the `tsubasa` command in the
   app.
2. It adds the built-in extensions and Sparkle (from `$TSUBASA_WORK/chromium/vendor/Sparkle-2.10.1`,
   if it's there).
3. It signs inside out the way ungoogled-chromium-macos does (hardened runtime, Chromium's helper
   entitlements), using your Apple Development identity. Pass `--identity "Developer ID
   Application: …"` for a build to hand out, or `--identity -` for ad hoc. With a Developer ID it
   also embeds the provisioning profile that carries Apple's web browser passkey entitlement
   (`com.apple.developer.web-browser.public-key-credential`, granted to the App ID by Apple on
   request): `$TSUBASA_PROFILE`, by default `$TSUBASA_WORK/chromium/signing/Tsubasa_Developer_ID.provisionprofile`.
   Passkeys with Touch ID, the iCloud Passwords helper and Sign in with Apple's sheet need it;
   without the profile the app is signed without them.
4. It verifies the app, then installs it in `/Applications`. The previous copy goes to the Trash,
   and it won't replace a running Tsubasa. `--no-install` stops at
   `$TSUBASA_WORK/chromium/dist/<time>/`.

## Releases and updates

- **A release.** `release.sh prepare` packages the release build with your Developer ID, has
  Apple notarize it, and makes `$TSUBASA_WORK/chromium/releases/<tag>/`: `Tsubasa.dmg` for
  downloads, plus Sparkle's zip and `appcast.xml`, signed with the EdDSA key "tsubasa" in the
  login keychain. `release.sh publish <tag>` uploads them as a GitHub release, marked latest.
- **Small updates.** `prepare` also makes a `.delta` from each of the last three releases
  (`TSUBASA_DELTAS`), about a tenth of the zip's size, from the zips kept in `releases/`. A copy
  that's further behind, or doesn't match, downloads the zip. This adds a few minutes to a release.
- **The changelog.** Add the release's notes to the website's `changelog.html` (the
  tsubasa-site repo) and deploy it: after updating, Tsubasa's bar shows **What's New** for a
  week, and it opens that page.
- **Updates.** Installed copies read
  `https://github.com/aa-adibashraf/tsubasa/releases/latest/download/appcast.xml` (package.sh puts
  the address in the app; `TSUBASA_FEED` changes it), so the newest release is always the update.
  The website's Download button follows the same release. Anything else released in this repo must
  not be marked latest.
- **Automatic.** Sparkle checks once a day and, with `SUAutomaticallyUpdate` (package.sh sets it;
  Settings › About › Update automatically turns it off), downloads the update in the background and
  installs it when Tsubasa quits. While one waits, the bar shows Update and the app menu "Restart to
  Update" (`tsubasa/host/tsubasa_updates.mm`). Copies from before 2026-12-10 don't have this: Sparkle
  asks them once, and the copy it installs updates by itself.
- **Trying an update.** Package a copy with `TSUBASA_FEED=http://127.0.0.1:<port>/appcast.xml`, make
  a feed for a newer zip with `generate_appcast --account tsubasa --download-url-prefix
  http://127.0.0.1:<port>/`, serve it, and run the copy (from a folder of its own, off-screen:
  `TSUBASA_BACKGROUND=1`, its own `--user-data-dir`) with `TSUBASA_DEBUG_UPDATES=1
  TSUBASA_CHECK_UPDATES_NOW=1`, plus `TSUBASA_RESTART_WHEN_READY=1` to try the restart. Only try
  the restart while no other Tsubasa runs: Sparkle relaunches the copy without its arguments, so it
  opens with the usual profile and hands off to a running Tsubasa (a stray window there). Afterwards,
  `chromium/lsclean.sh`.
- **Crashes.** After a crash the bar shows **Crash Report** (`tsubasa/host/tsubasa_crashes.mm`): a
  short text made from macOS's own report, with no pages, addresses or names in it. It's sent only if
  the person opens it as a GitHub issue and submits it there. Its offsets are into the framework
  whose UUID it ends with (`atos -o "Tsubasa Framework" -arch arm64 -offset 0x…`).
- **Chromium point releases.** `point-release.sh` prepares a new ungoogled-chromium tag, builds and
  packages it, and never installs or publishes it. `launchd/` holds a template for running it
  daily. The procedure is in `tsubasa/docs/chromium-updates.md`.
- **The old local feed.** `publish-update.sh` and `updates-server.sh` (127.0.0.1:8790) served
  copies made before releases moved to GitHub.

## Memory

Off until the person turns it on (Settings › Memory). `tsubasa/host/tsubasa_memory.mm` decides what's
kept and when, `tsubasa/host/memory/memory.js` is its side in the page, `tsubasa/host/tsubasa_rewind.mm`
is Rewind, and the store is the core's `memory.rs`: a file in the profile, everything in it that says
something about the person encrypted with a key in the keychain. `node tsubasa/host/memory/test.mjs`
checks the page's side. For a run of the browser, `TSUBASA_MEMORY=1 TSUBASA_MEMORY_KEY=<any text>` turns
it on without touching the person's setting or keychain.

## Cuttings

Pieces cut out of pages, on a board before the space's first page. A space has a board only once it has
a cutting, and Settings › Layout › Cuttings turns the whole of it off. `tsubasa/host/tsubasa_cuttings.mm`
is the board and what's kept (`Tsubasa Cuttings/` in the profile), `tsubasa/host/cuttings/cuttings.js`
picks a piece and finds it again, and `chrome/browser/tsubasa/cuttings.mm` (`cuttings.patch`) pictures
it. Pages are loaded for it only while the board is looked at, two at a time. `node
tsubasa/host/cuttings/test.mjs` checks the page's side; `node tsubasa/host/cuttings/browser-test.mjs APP LIB`
checks it in a browser (off-screen, with the bench display up).

Agents put pieces there too: `tsubasa cut <ref | selector | words>` from a page they may use, kept only if
it's found again on a fresh load; `cuttings` lists theirs and `uncut` takes one off (never the person's).
`node tsubasa/host/cuttings/agent-test.mjs APP LIB CLI` checks it.

## Downloads

⌥⌘L, or the bar's button. Tsubasa has its own download engine: `tsubasa/host/tsubasa_flights.mm` brings a
file down in parts over several connections, each written straight to its place in `<name>.tsubasa` beside
where the file will be, and can pause, go on after a restart, wait its turn or its hour, keep to a speed, use
mirrors and check a checksum. The names, kinds, link patterns, folder rules and the list itself
(`Tsubasa Downloads.sqlite` in the profile) are the core's (`tsubasa-core/src/downloads.rs`). A file gets its own
name only once it's whole, already marked as from the web, so Gatekeeper asks about it as about any other.

`tsubasa_downloads.mm` ties it to the browser. A download started on a page is still Chromium's; one of 16 MB
or more is taken over a moment later, if its server sends it in parts when asked with the page's own cookies
and its beginning is the same as what Chromium has so far; only then does Chromium's stop. Anything else
(made for a form, sent only whole, somewhere the person chose) stays Chromium's, in the same list, where it can
be paused, renamed and unpacked like the others. Cookies are asked for when they're needed, for that
address, from a page with the same logins, and aren't kept; nor is a password, which goes only to the server
it was given for. A private window's downloads are Chromium's alone.

Chromium's side is `downloads.patch`: what it knows of its downloads (`setDownloads:`), what can be done with
them (`tsubasaDownload:action:`), the folder and the rules set in Tsubasa for its own too
(`tsubasa/download_hook.h`), and Download Link, Video and Audio in a page's menu. A file Chromium holds back,
as one other than a picture or the like from a plain http site, waits on the wire until the person keeps it
or throws it away; it's never taken over.

Each file has a mark (the extended attribute `tsubasa.download.mark`), as another can have its name or its
place since: only the marked one is gone on with, renamed or moved to the Trash.

`tsubasa_downloads_view.mm` is the view, its cards and the bar's popover; `tsubasa_sky.mm` is the sky, where
each file is a bird whose feathers are the parts of the file, filling as they come. `downloads/page-files.js`
finds a page's files for "Get files from this page".

Agents use the engine too: `tsubasa downloads` lists, and `add` (a link's ref, or an address), `wait`, `pause`,
`resume` and `cancel` do what they say. What an agent asked for says so in the list and keeps its name, as the
agent was told the path. It can't cancel the person's, keep one that's held back, or get a file over plain http
without its checksum. (`tsubasa download <ref>` still clicks and waits: that one is Chromium's, and isn't taken
over.)

    CARGO_TARGET_DIR=… node tsubasa/host/downloads/test.mjs        the engine, against a server that misbehaves
    node tsubasa/host/downloads/view-test.mjs TEST_HOST LIB OUT    the view, with real downloads and pictures of it
    node tsubasa/host/downloads/browser-test.mjs APP LIB [OUT]     in a browser: taking over, pausing, keeping, a page's files and menu
    node tsubasa/host/downloads/agent-test.mjs APP LIB CLI         agents: what they can do with downloads, and can't

The first also runs under the sanitizers (`FLIGHTS_FLAGS="-fsanitize=thread"`, or `address,undefined`); the
others need the bench display up.

## Reopening closed pages

⇧⌘T (or the menu bar's Reopen Closed Tab) brings back what the person closed last, where it was: its place,
width, name, folder and pin come from the core (`Gone` in `state.rs`, for this run), its history from
Chromium's list of closed tabs (`undo-close.patch`), its logins from its space. Pages closed together come
back together, and one still closing just opens again. Agents' pages aren't in either list. The page that
comes in front says so in its grip the first few times. `node tsubasa/host/reopen-test.mjs APP LIB` checks it.

## What agents ask for

`node tsubasa/host/handoff-test.mjs APP LIB CLI [PICTURE]` checks the card `tsubasa handoff` puts on a page: in the middle of it, though
its space hasn't been shown yet, with all of its words.

## Sign-in fields

`node tsubasa/host/passwords/browser-test.mjs APP LIB [OUT]` checks the list under a sign-in field in a browser: its place in
every kind of frame, and the page's passkeys in it (Chromium's virtual authenticator). `TSUBASA_TEST_LOGINS="a@b.c d@e.f"`
answers for the Passwords app, so no code is asked for and nothing is remembered in your preferences.

## The tour

The first time Tsubasa opens on a Mac it shows itself: a day told by the sky, over the whole screen, each hour with
one thing to do and the keys that really do it. ⌘T, "tour", or Settings › About, for it again.
`tsubasa/host/tsubasa_tour.mm` is the day, its keys, pages, stars and bird, and the window it's in;
`tsubasa_tour_sky.mm` draws the sky and clouds with `tour/sky.metal` (compiled as a tour begins; without Metal it's
a gradient); `tsubasa_tour_art.mm` draws the pages. Everything moves by springs on one clock, so a test can go to
any moment of it and take its picture without a window (`TsubasaTourTest`).

It comes by itself only when there's nothing in the store and no version has run before (`TsubasaLastBuild`,
`TsubasaTourSeen`), and never in a test unless `TSUBASA_TEST_TOUR=1`. An empty space's ⌘T waits till it's over.
With Reduce Motion the hours fade into each other and nothing flies.

    tsubasa/scripts/checks.sh OUT tourtest                 every hour, by its keys and by clicks
    node tsubasa/host/tour/browser-test.mjs APP LIB [OUT]  in a new profile; TSUBASA_TOUR_GPU=1 VERBOSE=1 for its frames

## Checks off-screen

`tsubasa/scripts/checks.sh OUT_DIR sidetest griptest axtest …` runs the test host's checks five at a
time on an invisible display and fails if one fails or if any of their windows showed on a real one.
Run a browser under test with `TSUBASA_TEST_OFFSCREEN=1`, for the same guard.
