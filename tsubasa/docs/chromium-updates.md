# Keeping Tsubasa on current Chromium

ungoogled-chromium follows Chrome within a day or two; ungoogled-chromium-macos lags (5–7 days,
sometimes weeks, and skips releases). Tsubasa builds from source, so it takes ungoogled's release
directly and does the macOS layer itself.

## A new major version (done for 158, 2026-12-06)

A new tree beside the current one, so the installed build and its tree stay usable:

1. **macOS layer.** Clone ungoogled-chromium-macos into `$TSUBASA_WORK/chromium/ungoogled-macos-<N>`.
   If upstream hasn't merged the update, use its open pull request (iXORTech usually opens one
   within days: `git fetch origin pull/<n>/head:pr-<n>`); else bump the submodule and the
   toolchain yourself (`downloads-arm64*.ini`: Rust nightly = first nightly with Chromium's
   `RUST_REVISION`, Crubit = `CRUBIT_REVISION` in `tools/rust/update_rust.py`) and refresh its
   patches. Then check out ungoogled's newest tag in the `ungoogled-chromium` submodule.
2. **Source.** `UG_ROOT=<tree> caffeinate -ims zsh chromium/ungoogled-prep.sh`
   (~10 min: download, prune, ungoogled + macOS patches, domain substitution, toolchain, the
   mac-arm PGO profile, which the source archive doesn't carry).
3. **Tsubasa's patches**, on a git branch (`chromium-<N>`): `export UG_ROOT=<tree>`, then
   `ug quilt push` one at a time; on a failure `ug quilt push -f`, fix the `.rej`, `ug quilt
   refresh`. Then pop all and push + refresh each, so none applies with offsets or fuzz.
4. **Names and icons:** `UG_ROOT=<tree> ug brand` (two icons are skipped: not in the tree since 157).
5. **Check without building:** `./tools/gn/bootstrap/bootstrap.py -o out/Default/gn
   --skip-generate-buildfiles` in `build/src`, then
   `UG_ROOT=<tree> zsh chromium/ungoogled-build.sh --skip-tools --release --gen-only`.
6. **Build** (on the person's word; tools first, so no `--skip-tools`; ~3 h):
   `UG_ROOT=<tree> caffeinate -ims zsh chromium/ungoogled-build.sh --release`.
   Then `UG_ROOT=<tree> chromium/package.sh --no-install`, the off-screen checks, and install on
   the person's word.
7. **Switch.** Point the link at the new tree: `ln -sfn ungoogled-macos-<N> ungoogled-macos` in
   `$TSUBASA_WORK/chromium` (`ungoogled-macos`, every script's default, is a link), then merge the
   branch into main. **Never rename or move a tree that has been built:** ninja records full
   paths (clang's own headers, inside the tree) and the old cache's keys hold them too, so a
   renamed tree rebuilds everything from nothing (2026-12-08: renaming 158 into place turned a
   5-minute build into a 3-hour one). Trees keep their version's name for good.

Builds strip the tree's folder from the compile cache's keys (`SCCACHE_BASEDIRS`, in
ungoogled-build.sh), so a new version's tree reuses what the last one compiled for files that
didn't change. The 158 tree predates that: its marker `build/.sccache-no-basedirs` keeps the old
keys (else its cached entries would all miss). Delete the marker only when a full rebuild is due anyway.

158 needed two hand fixes: `permission_prompt_factory.cc` (upstream reordered
`CreatePermissionPrompt`; the hook goes after `ShouldIgnorePermissionRequest`) and
`extension_urls.cc` (the Web Store constants moved). One fuzzed hunk (`UpdateTargetURL`) was right.
The build then found one more: `WindowOpenDisposition` values were renamed (`NEW_FOREGROUND_TAB` →
`kNewForegroundTab`, `NEW_POPUP` → `kNewPopup`, `NEW_WINDOW` → `kNewWindow`), in lines that
surface-export.patch and extension-windows.patch add. gn gen can't catch these: only compiling does.

159 (2026-12-10), with no macOS pull request yet, so the macOS layer was bumped by hand: the
`ungoogled-chromium` submodule to 159.0.8154.58-1, Rust nightly 2026-10-30 (the first with
`RUST_REVISION` 96a18bf5), Crubit 6cdbd6b4 (its tarball's sha512 recomputed), the macOS patches
applying as they were. Two build changes: gn's `gen.py` now fetches a pinned clang with `cipd`
unless `CXX` is set (ungoogled-build.sh sets `CXX=clang++` for the bootstrap), and the prebuilt
LLVM 23.1.0 doesn't know `-falloc-token-mode=typefunchashpointersplit`, so `flags.macos.gn` gets
`use_alloc_token=false` until a newer LLVM is out. It also turns `enterprise_cdp_attribution` on for macOS,
whose sources build only with content analysis or safe browsing (both off in ungoogled), so the link
missed `CdpActorSessionTracker`: `enterprise_cdp_attribution=false` in `flags.macos.gn`. Two API changes
in Tsubasa's own code (surface-export): history's `QueryResults::reached_beginning()` became
`has_more_results()`, and `RequestType::kTopLevelStorageAccess` is gone. Tsubasa's patches needed three hand fixes:
`HoverCardUpdateType` moved out of `TabSlotController` (no-hover-cards), the navigator's tab
insertion is a level deeper (real-opener), and `windows_api.cc`'s includes changed
(extension-windows). On a slow or flaky connection, GitHub clones of big repos can break
mid-way: the submodule and bindgen were cloned from the 158 tree instead (same bindgen revision).

Checking an unsigned build on a locked screen: every network load hangs (the request never
reaches the network service), because macOS asks whether the new binary may read "Tsubasa Safe
Storage" from the keychain and nobody can answer. Use `--use-mock-keychain` for such checks; a
build signed with the Developer ID reads it without asking. Notarizing (`notarytool`) needs the
screen unlocked too: its credentials are in the data-protection keychain.

Run long builds in a terminal window of their own (`rex run --focus=false -- ...`), not as an agent's
background job, which can be stopped when memory runs short. ungoogled-build.sh caps Blink's binding
generators (`PYTHON_CPU_COUNT=2`; uncapped, ~150 Python workers crashed WindowServer) and runs ninja
at `nice -n 10` with 10 jobs (`NINJA_JOBS`). 158 from cold: ~2½ h of compiling.

## Point releases (weekly security fixes)

`chromium/point-release.sh`: the new tag's source is prepared from scratch beside the live tree
(`ungoogled-macos-next`: ungoogled-prep.sh, Tsubasa's patches, names and icons), then copied over the
live tree by content (`rsync -c`, no `-t`): only files whose bytes changed get a new mtime, so ninja
rebuilds just what the release touched. Toolchain, `out/` and the built tools are left alone; a
release that moves the clang or Rust revision, a patch that fails or needs fuzz, or a new major
version stops it with a notification. It ends with `dist/<time>/Tsubasa.app` and a notification:
installing is the person's call (they quit Tsubasa first).

- `--check` says whether there's a newer tag; `--dry-run` prepares the fresh tree and lists what would
  change (checked 2026-12-08 against the same tag: only 16 stale quilt backups differed, 0 sources);
  `--prepare-only` stops before building; `--tag T` picks a tag.
- Daily at 03:30 (or the next wake), on AC power only: LaunchAgent
  `chromium/launchd/com.adibashraf.tsubasa.point-release.plist` (a template: its comment says how to install it in ~/Library/LaunchAgents).
  It starts the script in a Rex session (`chromium-update`), because launchd's own processes may not
  touch an external disk. Log: `$TSUBASA_WORK/chromium/logs/point-release.log`; steps in
  `point-release.status`. Off: `launchctl bootout gui/$(id -u)/com.adibashraf.tsubasa.point-release`.
