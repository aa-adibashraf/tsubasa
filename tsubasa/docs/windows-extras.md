# What a browser tells Tsubasa's Windows interface, and is asked

`tsubasa_win.h` has the calls every host makes (pages, titles, the store). Everything newer goes
through one call each way, so an interface newer than its browser still runs: the host hands over a
`TsubasaWinExtras` (`tsubasa_win_set_extras`) with `can`, a comma-separated list of the kinds it
answers, and `ask(ctx, kind, tab, json)`. It answers and pushes news with `tsubasa_win_answer(win,
kind, tab, json)`, and pictures (BGRA, premultiplied) with `tsubasa_win_image`. A kind that isn't in
`can` is hidden in the interface. Chromium's side is `extras_win.cc`; the WebView2 test host has
some of them (`src/bin/test_host`).

## Asked, by kind

| Kind | Asks | Answered or pushed |
|---|---|---|
| `script` | `{id, script}`: runs in the page, in Tsubasa's own world | `{id, result}` |
| `translator` | `{id, script}`: the same in the translator's page (`chromium/extensions/translate`), which opens out of sight with the first one and goes some minutes after the last | `{id, result}`; null when there's no translator |
| `page-script` | (no question: the host calls `tsubasa_win_page_script` as a page commits) | |
| `protocol` | `{id, method, params}`: DevTools protocol on the page | `{id, result}` or `{id, error}`; `protocol-event` `{method, params}` |
| `agent-tab` | `{working}`: runs as if seen while an agent is on it | |
| `site` | `{}` | `{secure 0-2, zoom, permissions: [{key, name, setting}]}` |
| `zoom` | `{step}`: -1, 0 (its own size), 1 | `site` again |
| `permission` | `{key, setting}` | `site` again |
| `shield`, `shield-off` | `shield-off {sites, on}`: where it's off, whether it's on at all | `shield` `{blocked, on}` as a page loads |
| `media`, `pip` | `media {action}` or `{volume}`; `pip {on}` | `media` `{title, artist, source, playing, muted, actions, volume, video, pip}`, null when it's over; image `media`/tab |
| `downloads`, `download` | `download {id, action}` | `downloads` `[{id, name, progress, state, detail, url, mime, page}]` |
| `extensions`, `extension` | `extension {id, action}`; run from the bar (action 0), also `at` `[x, y, w, h]` on the screen, what its popup hangs from, and `above` | `extensions` `[{id, name, pinned}]`; image `extensions`/id; `extension-added` `{id, name}` once one is installed |
| `engines`, `engine` | `engines {}`; `engine {index}` | `engines` `{names, current, version}` |
| `developer` | `{action}`: 0 DevTools, 1 console, 2 inspect, 3 close, 4 reload without cache, 5 source, 6/7 the docked tools are on screen or not, 10/11 cache off/on, 20-24 network speed, 30-32 colour scheme, 40/41 motion | `{errors, cacheOff, network, scheme, reduceMotion}`; pushed `devtools` `{window}`: the window of the DevTools docked to this page (0 when they close), which the interface puts in a drawer beside it |
| `import-sources`, `import` | `import-sources {}`; `import {id, bookmarks, history}` | `import-sources` `[{id, browser, profile, bookmarks, history, arc}]` (`arc`: Arc's sidebar file, read by the interface); `imported` `{bookmarks, pages, error}` |
| `icon` | `{url}` | image `icon`/url |
| `snapshot` | `{w, h}` | image `snapshot`/tab |
| `piece` | `{id, url, partition, w, h, find}`: loads the address out of sight in a page of that size, with the space's logins (0: everyone's), runs `find` until it says where the piece is, pictures that and lets the page go | image `piece`/id, then `{id, error, x, y, w, h}`; `error` is "", `load` or `lost` (not on the page) |
| `duplicate` | `{}`: the page beside itself, with its history | |
| `hover` | (pushed) | `{url}`: the link under the pointer, "" when none |
| `links` | `{peekShift}`: whether a Shift-click opens Peek | |
| `open-app` | `{answer}`: 0 no, 1 open, 2 always from this site | pushed `{site, app, url, always}`: a page wants another app |
| `undo-close` | `{url, partition, front}`: a closed page again, with where it had been (`url` empty: the last closed) | `{back}`: whether there was one |
| `close-quiet` | closes a page without keeping it for `undo-close` (an agent's own) | |
| `bookmark` | `{toggle}` | `{on, toggled}`; `on` null: this page can't have one |
| `bookmarks`, `remove-bookmark` | `bookmarks {query}`; `remove-bookmark {url}` | `bookmarks` `{query, items: [{title, url, folder}]}` |
| `pick` | `{ready: true}` once: pages' file questions may come here from now on. Then `{id, files: [path]}`, `{id, system: true}` (Windows' own dialog instead) or `{id}` (cancelled) | pushed `{id, extensions, all, multiple, title}` (`all`: any file will do too), or `{id, close: true}` when the page that asked is gone |
| `print` | `{}` | |
| `private-window` | `{}`: a new one (see below) | |
| `may-sleep` | `{tabs, hidden}`: which of these, out of sight for `hidden` seconds, would lose nothing by sleeping | `{tabs}` |
| `preload` | `{on}`, or `{}` to ask | `{on}` |
| `side` | `{action}`: 0 close, 6/7 the panel is on screen or not | pushed `{window, extension, name}`: the window of an extension's side panel beside this page (0 when it closes) |
| `new-page`, `reopen`, `bookmark-page` | | pushed: Chrome's own New Tab, Reopen Closed Tab and Bookmark This Tab |

`tab` is Tsubasa's page id, 0 for what isn't about one page.

## Private windows

A private window is a second `TsubasaWin` over an off-the-record browser. The host calls
`tsubasa_win_start_private(window, main window)` where it would have called `tsubasa_win_open_store`:
it takes the main window's settings and keeps nothing itself. `page_host_win.cc` has a `Host` for each
window; what Chromium asks (whose page is this, where does its dialog go) is answered by the one
that has the page (`HostOf`, `HostIn`).
