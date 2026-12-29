// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's window: native AppKit views over libtsubasa_core (the model, layout,
// springs and search, in Rust) with Chrome's own page views in one window, in
// the browser process. Built into libtsubasa_mac.dylib (tsubasa/host/build.sh),
// which Helium and the test host dlopen (--tsubasa-ui=<path>) and reach through
// NSClassFromString(@"TsubasaWindowController"), so UI changes never need a
// Chromium rebuild. Plain AppKit, no Chromium headers.
//
// The window's content, bottom to top: the wallpaper, folder boxes, page
// shadows, one column per tab holding that tab's own NSView (Chromium's
// WebContents view in Helium) clipped to the page's corners, the focus ring,
// the grips, the tab bar, and the command panel. A CADisplayLink ticks the
// core while something moves and places everything in one CATransaction.
//
// Tabs are known by id (Helium uses each tab's handle).

#ifndef TSUBASA_WINDOW_H_
#define TSUBASA_WINDOW_H_

#import <AppKit/AppKit.h>

#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef uint64_t TsubasaTab;

// What Tsubasa's UI asks of the browser.
@protocol TsubasaWindowDelegate <NSObject>
// Make the tab active (Chrome's active tab) and give its page keyboard focus.
- (void)tsubasaActivateTab:(TsubasaTab)tab;
- (void)tsubasaCloseTab:(TsubasaTab)tab;
// The same for one the person closed: the browser keeps its history for ⇧⌘T (tsubasaUndoCloseURL:).
- (void)tsubasaCloseTabForUndo:(TsubasaTab)tab;
// 0 back, 1 forward, 2 reload, 3 duplicate (a copy beside it, with its history).
- (void)tsubasaNavigateTab:(TsubasaTab)tab action:(uint32_t)action;
// Text from the command panel: an address or a search (the browser decides).
// `tab` 0: a new tab right of the focused page; otherwise load it there.
// Empty text: a new tab page.
- (void)tsubasaOpenText:(NSString*)text intoTab:(TsubasaTab)tab;
@optional
// As tsubasaActivateTab:, but with `wake` NO an asleep page stays asleep (Tsubasa shows its last
// picture; it gets the keyboard and wakes on a later call with YES). Pages that need a reload never
// load by being shown: Tsubasa wakes them (content::SetTsubasaHoldReload).
- (void)tsubasaActivateTab:(TsubasaTab)tab wake:(BOOL)wake;
// The command panel's query changed (trimmed; empty with `history` for the
// History scope's recent pages). Answer with -setPanelSuggestions:forQuery:,
// as often as better ones arrive.
- (void)tsubasaPanelQuery:(NSString*)query history:(BOOL)history;
// The command panel's History scope: pages from history matching `query`
// (empty: all), newest first, visited before `before` (seconds since 1970; 0:
// now), a page's worth. Answer with -setPanelHistory:forQuery:append:more:
// (append when `before` isn't 0). Without it the History scope falls back to
// -tsubasaPanelQuery:history:.
- (void)tsubasaHistoryQuery:(NSString*)query before:(double)before;
// Delete every visit to `url` from history.
- (void)tsubasaDeleteHistoryURL:(NSString*)url;
// Find in page (the grip's find bar): search the tab's page for `text` (a new
// search, or with `next` the next or previous match). Answer with
// -setFindResultForTab:ordinal:count: as results come in. Empty text clears.
- (void)tsubasaFindInTab:(TsubasaTab)tab text:(NSString*)text forward:(BOOL)forward next:(BOOL)next;
// The find bar closed: stop finding (the match stays selected).
- (void)tsubasaStopFindingInTab:(TsubasaTab)tab;
// Separate logins (a space with its own cookies and logins). `partition` 0 is
// the shared storage; otherwise the space's id: keep that space's cookies,
// logins and site data in their own storage (e.g. a partition named for it).
// With these, Tsubasa says which storage each new page needs; without them
// every page uses the shared one.
- (void)tsubasaOpenText:(NSString*)text intoTab:(TsubasaTab)tab partition:(uint64_t)partition;
- (void)tsubasaRestoreURL:(NSString*)url partition:(uint64_t)partition;
// A saved page coming back; `asleep`: as a tab that knows its address and title but has no page
// process and loads nothing until Tsubasa wakes it (Chrome's own restore does this), so hundreds of
// saved pages cost almost nothing at launch.
- (void)tsubasaRestoreURL:(NSString*)url title:(NSString*)title partition:(uint64_t)partition asleep:(BOOL)asleep;
// Load the tab's page again with `partition`'s storage: same tab, a fresh page
// at its address. Report the storage with -setTab:partition: when it has it.
- (void)tsubasaReopenTab:(TsubasaTab)tab partition:(uint64_t)partition;
// ⇧⌘T: the tab closed at `url` again, with its history (empty: the last one closed), added before
// this returns. `front`: active, or behind. NO: there's none.
- (BOOL)tsubasaUndoCloseURL:(NSString*)url partition:(uint64_t)partition front:(BOOL)front;
// Delete everything a space's own storage holds (cookies, logins, site data).
- (void)tsubasaClearPartition:(uint64_t)partition;
// A piece of a page as it is now (Cuttings): `url` loaded out of sight with a space's logins, as wide
// as `size`, until `find` (a script) answers where the piece is ({x, y, w, h}); its picture, at 2x.
// `error`: @"" (there's a picture), @"load" (the page couldn't be had), @"lost" (it isn't in it).
- (void)tsubasaPieceOf:(NSString*)url
             partition:(uint64_t)partition
                  size:(NSSize)size
                  find:(NSString*)find
                  done:(void (^)(NSString* error, NSImage* _Nullable image))done;
// Print the tab's page (macOS's print panel).
- (void)tsubasaPrintTab:(TsubasaTab)tab;
// Bookmarks. The tab's page: -1 it can't have one, 0 none, 1 bookmarked; adding or removing it (the
// state after); those matching `query` (empty: all; a folder's next to each other), each @"title",
// @"url", @"folder"; and removing an address's.
- (int)tsubasaBookmarkStateForTab:(TsubasaTab)tab;
- (int)tsubasaToggleBookmarkForTab:(TsubasaTab)tab;
- (NSArray<NSDictionary<NSString*, NSString*>*>*)tsubasaBookmarksMatching:(NSString*)query;
- (void)tsubasaRemoveBookmarkURL:(NSString*)url;
// A new private window: nothing in it is kept once it's closed.
- (void)tsubasaNewPrivateWindow;
// Rename a finished download (the file's name only, extension included); the
// browser pushes the downloads again with the new name.
- (void)tsubasaRenameDownload:(uint32_t)download to:(NSString*)name;
// ⌘L's site card: what the browser knows about the tab's site. Keys:
// @"secure" (NSNumber: 0 not secure, 1 secure, 2 the browser's own page),
// @"zoom" (NSNumber, percent), @"permissions" (NSArray of NSDictionary:
// @"key", @"name", @"setting" NSNumber 0 ask, 1 allow, 2 block).
- (nullable NSDictionary<NSString*, id>*)tsubasaSiteInfoForTab:(TsubasaTab)tab;
// Zoom the tab's page: -1 out, 0 reset, +1 in.
- (void)tsubasaSite:(TsubasaTab)tab zoom:(int)step;
// Set a permission (a key from tsubasaSiteInfoForTab:) for the tab's site.
- (void)tsubasaSite:(TsubasaTab)tab permission:(NSString*)key setting:(int)setting;
// Bring a saved page back at launch: a background tab at the end of the tab
// strip (Tsubasa puts it back in its space when it reports this address).
- (void)tsubasaRestoreURL:(NSString*)url;
// Free a tab's memory (discard it; it reloads when activated).
- (void)tsubasaSleepTab:(TsubasaTab)tab;
// Which of `tabs` can go to sleep unasked: out of sight for `seconds`, and nothing would be lost by
// Chrome's own rules (no half-filled form, call, recent sound, capture, notifications, …).
- (NSArray<NSNumber*>*)tsubasaTabsToSleep:(NSArray<NSNumber*>*)tabs hiddenFor:(NSTimeInterval)seconds;
// A picture of the tab's page, about `size` points, for the switcher,
// Overview and hover previews. Call `done` on the main thread (nil if none).
- (void)tsubasaSnapshotTab:(TsubasaTab)tab size:(NSSize)size done:(void (^)(NSImage* _Nullable image))done;
// Downloads: 0 open, 1 show in Finder, 2 cancel, 3 remove from the list, 4 pause, 5 go on (one that's
// paused, or failed and says it `resumes`), 6 keep one that's `held`.
- (void)tsubasaDownload:(uint32_t)download action:(uint32_t)action;
// Extensions: 0 run on the focused page, 1 pin to the tab bar, 2 unpin,
// 3 open the extensions page, 4 open the Chrome Web Store.
- (void)tsubasaExtension:(NSString*)extensionId action:(uint32_t)action;
// The player: 1 play, 2 pause, 3 next, 4 previous, 5 mute or unmute, 6 back 10 s, 7 on 10 s, for
// what plays in `tab`; and its volume (0–1).
- (void)tsubasaMedia:(TsubasaTab)tab action:(uint32_t)action;
- (void)tsubasaMedia:(TsubasaTab)tab volume:(double)volume;
// Apple Passwords: 0 send its state again (setApplePasswords:), 1 set up iCloud Passwords (the
// browser's install prompt), 2 fill on the focused page (focus its login field, where the
// extension offers passwords; answered with applePasswordsFocusedField:).
- (void)tsubasaApplePasswords:(uint32_t)action;
// Tsubasa closed the extension popup (a click elsewhere, esc): the browser lets it go.
- (void)tsubasaExtensionPopupClosed;
// A site's icon for an address (⌘T's pinned sites), from the browser's favicons: `done` on the main
// thread, nil if it has none.
- (void)tsubasaIconForURL:(NSString*)url done:(void (^)(NSImage* _Nullable image))done;
// The answer to a permission prompt (showPermissionPrompt:forTab:): 0 block, 1 allow, 2 allow this
// time, 3 closed without an answer.
- (void)tsubasaPermissionForTab:(TsubasaTab)tab answer:(uint32_t)answer;
// Settings' search engine: @"names" (NSArray<NSString*>, the browser's engines) and @"current"
// (NSNumber, an index into names; -1 none); and choosing one by its index.
- (nullable NSDictionary<NSString*, id>*)tsubasaSearchEngines;
// Developer tools for a page (the grip's Developer menu): 0 DevTools on or off, 1 the console,
// 2 inspect an element, 3 close DevTools, 4 reload without the cache, 5 view source; 10 / 11 the
// cache off / on; 20–24 the network: as is, fast 4G, slow 4G, 3G, offline; 30–32 the colour
// scheme: the system's, light, dark; 40 / 41 motion as is / reduced. Answered with
// setTab:developer:.
- (void)tsubasaDeveloper:(TsubasaTab)tab action:(uint32_t)action;
// The ✕ on an extension's side panel (the view given to setTab:side:extension:name:).
- (void)tsubasaCloseSide:(NSView*)view;
- (void)tsubasaSetSearchEngine:(NSUInteger)index;
// Settings' Preload pages: whether links likely to be opened next are connected to, or loaded,
// ahead of the click (@YES, @NO), and turning it on or off.
- (NSNumber*)tsubasaPreloadsPages;
- (void)tsubasaSetPreloadsPages:(BOOL)on;
// Other browsers on this Mac to import from: each @"id", @"browser", @"profile", @"kind" (0 the
// Chrome family, 1 Firefox/Zen, 2 Safari), @"bookmarks" and @"history" (BOOL: there's some to
// import), @"arcSidebar" (Arc's StorableSidebar.json path, for its spaces; absent otherwise).
// Safari without Full Disk Access is listed with neither.
- (void)tsubasaImportSources:(void (^)(NSArray<NSDictionary<NSString*, id>*>* sources))done;
// Runs `script` in a tab's page (its main frame), in Tsubasa's isolated world (the page's own
// scripts can't see it, it sees the page's DOM); `done` gets what it returned (JSON values as
// Foundation objects; nil for undefined, or no page).
- (void)tsubasaRunScript:(NSString*)script inTab:(TsubasaTab)tab done:(void (^)(id _Nullable result))done;
// An agent's input into a tab's page, as real input (agent_input.h): @"kind" @"click" (@"x", @"y",
// @"button" 0–2, @"count"), @"move" (@"x", @"y"), @"wheel" (@"x", @"y", @"dx", @"dy"), @"key"
// (@"key": "Enter", "Meta+a"…) or @"text" (@"text"). Points in the page's DIPs. NO: no page, or not
// a key.
- (BOOL)tsubasaAgentInput:(NSDictionary<NSString*, id>*)event tab:(TsubasaTab)tab;
// An agent works in the tab: its page runs as if visible while off screen (or, NO, no longer).
- (void)tsubasaAgentTab:(TsubasaTab)tab working:(BOOL)working;
// A tab's embedded frames (iframes, at any depth), in document order: @"url" each. Indexes are
// what the two below take; they hold while the page's frames stay as they are.
- (NSArray<NSDictionary<NSString*, id>*>*)tsubasaFramesInTab:(TsubasaTab)tab;
// tsubasaRunScript:inTab:done: in one of those frames (-1: the page itself).
- (void)tsubasaRunScript:(NSString*)script inTab:(TsubasaTab)tab frame:(NSInteger)frame done:(void (^)(id _Nullable result))done;
// A point in a frame (its DIPs) in the page's own DIPs, where input to the page reaches it.
- (NSPoint)tsubasaPoint:(NSPoint)point inFrame:(NSInteger)frame tab:(TsubasaTab)tab;
// The DevTools protocol on a tab's page, for agents (file uploads, JavaScript dialogs, drags): one
// session per tab, made on first use (no infobar; it's the browser's own). `done` gets the
// command's result, or an error. Method @"_detach" ends the session. Its events go to the
// controller's -tsubasaTab:protocolEvent:params: once a domain is enabled.
- (void)tsubasaProtocol:(NSString*)method
                 params:(nullable NSDictionary<NSString*, id>*)params
                    tab:(TsubasaTab)tab
                   done:(void (^)(NSDictionary<NSString*, id>* _Nullable result, NSString* _Nullable error))done;
// Imports a source's bookmarks and/or history; `done` gets @"bookmarks" and @"pages" (counts; -1:
// imported, not counted) and @"error" (NSString, when something couldn't be read).
- (void)tsubasaImportFrom:(NSString*)sourceId
                bookmarks:(BOOL)bookmarks
                  history:(BOOL)history
                     done:(void (^)(NSDictionary<NSString*, id>* result))done;
@end

// NSView display links need macOS 14.
API_AVAILABLE(macos(14.0))
@interface TsubasaWindowController : NSObject

// Tsubasa in its own window (the test host). `dylibPath` is unused (the UI is
// this library); kept so callers don't change.
- (nullable instancetype)initWithDylib:(NSString*)dylibPath
                           contentSize:(NSSize)size
                                 error:(NSString* _Nullable* _Nullable)error;

// Tsubasa inside another window (Chrome's browser window): its views cover that
// window's content; keys, scrolls and clicks come through an event monitor.
- (nullable instancetype)initWithDylib:(NSString*)dylibPath
                            hostWindow:(NSWindow*)host
                                 error:(NSString* _Nullable* _Nullable)error;

@property(readonly) NSWindow* window;
@property(weak, nullable) id<TsubasaWindowDelegate> delegate;

// Chrome's tabs. `append`: at the end of the strip (restoring); otherwise
// right of the focused page.
- (void)addTab:(TsubasaTab)tab view:(NSView*)view append:(BOOL)append active:(BOOL)active;
- (void)removeTab:(TsubasaTab)tab;
// Chrome swapped a tab's page for another (it discards a tab by replacing its
// contents with an unloaded one): the column shows the new view.
- (void)replaceTab:(TsubasaTab)tab view:(NSView*)view;
// Whether a tab is asleep in Chrome (discarded, not loaded yet). Tsubasa shows
// the page's last picture over it until it wakes.
- (void)setTab:(TsubasaTab)tab asleep:(BOOL)asleep;
// nil title or url leaves it; loading 0–1, or < 0 when not loading; audio 0
// silent, 1 playing, 2 muted.
- (void)updateTab:(TsubasaTab)tab
            title:(nullable NSString*)title
              url:(nullable NSString*)url
          loading:(float)loading
            audio:(uint32_t)audio;
- (void)setFavicon:(nullable NSImage*)image forTab:(TsubasaTab)tab;
// Chrome activated a tab (its own shortcut, a new foreground tab).
- (void)tabActivated:(TsubasaTab)tab;
// A tab opened from a link in `opener` (0: none). Tsubasa may show it in a Peek
// card above the strip (links in pinned pages, and cross-site links if the
// setting is on) instead of as a column. Call right after addTab.
- (void)tabOpened:(TsubasaTab)tab fromTab:(TsubasaTab)opener;
// Show a tab in Peek (a ⇧-clicked link, when peekShiftClicks).
- (void)peekTab:(TsubasaTab)tab;
// Bookmark a tab's page or take its bookmark away, and say so in its grip (the browser's menu).
- (void)toggleBookmarkForTab:(TsubasaTab)tab;
// Whether ⇧-clicked links should open in Peek (Settings › Behaviour).
@property(readonly) BOOL peekShiftClicks;
// A private window (over an off-the-record browser): set up as `main` is, with nothing of it kept.
// Instead of openStore:.
- (void)startPrivateFrom:(nullable TsubasaWindowController*)main;
// The private window closed: lets go of everything it showed.
- (void)endPrivate;
// Tsubasa's saved state (spaces, folders, settings, the Archive, the strip): an
// SQLite file. Call before adding tabs; saved pages come back through
// tsubasaRestoreURL:. Saves itself as things change, and on -saveNow.
- (void)openStore:(NSString*)path;
- (void)saveNow;
// Downloads, newest first. Each: @"id" (NSNumber), @"name", @"progress"
// (NSNumber 0–1, or -1 when unknown), @"state" (NSNumber 0 in progress,
// 1 done, 2 failed or cancelled), @"detail" (e.g. "3.1 MB of 12 MB"), and
// optionally @"url" (where it came from), @"mime" and @"page" (the title of
// the page it was downloaded from): Tsubasa may name it from them. And what the browser knows of it:
// @"got", @"size" (bytes; -1 unknown), @"speed" (bytes a second), @"left" (seconds; -1 unknown),
// @"paused", @"resumes" (failed, but can go on), @"path" (the file, or where it's to be), @"half" (what's
// there of it so far), @"asked" (the person chose where), @"began" and @"ended" (since 1970; 0 not yet),
// @"from" (the page's address), @"partition" (whose logins), @"why" (a failure, in words; empty when it
// was cancelled) and @"held" (NSNumber: it's all here, or will be, but isn't let through until the person
// says so: 1 it could be dangerous, 2 its connection wasn't secure).
- (void)setDownloads:(NSArray<NSDictionary<NSString*, id>*>*)downloads;
// Where a file the browser is about to save goes, by the folder and the rules set in Tsubasa (made if it
// isn't there); nil for the browser's own. `file`: @"url", @"from" (the page's address), @"mime", @"name".
- (nullable NSString*)folderForDownload:(NSDictionary<NSString*, NSString*>*)file;
// The page menu's Download Link, Video and Audio: NO when it's to be the browser's (a private window, a
// link that isn't as secure as its page). With `start`, it's begun.
- (BOOL)downloadURL:(NSString*)url fromTab:(TsubasaTab)tab start:(BOOL)start;
// Extensions with actions. Each: @"id", @"name", @"icon" (NSImage, optional),
// @"pinned" (NSNumber BOOL).
- (void)setExtensions:(NSArray<NSDictionary<NSString*, id>*>*)extensions;
// Suggestions for the panel's `query` (pages from history and bookmarks, then
// searches, best first). Each: @"title", @"url" (where choosing it goes) and
// @"search" (an NSNumber BOOL). Stale queries are ignored.
- (void)setPanelSuggestions:(NSArray<NSDictionary<NSString*, id>*>*)items forQuery:(NSString*)query;
// Pages from history for the History scope (the answer to
// -tsubasaHistoryQuery:before:), newest first. Each: @"title", @"url",
// @"time" (NSNumber, seconds since 1970) and @"visits" (NSNumber). `append`:
// older pages after those already shown; `more`: there are older ones still.
- (void)setPanelHistory:(NSArray<NSDictionary<NSString*, id>*>*)items
               forQuery:(NSString*)query
                 append:(BOOL)append
                   more:(BOOL)more;
// Opens the command panel on its History scope (⌘Y does; so should the
// browser's own way to show history, e.g. a chrome://history navigation).
- (void)showHistory;
// A new page: ⌘T, as from the keyboard (Chrome's New Tab and New Window menu items).
- (void)showNewPage;
// The page closed last, back where it was: ⇧⌘T, as from the keyboard (Chrome's Reopen Closed Tab).
- (void)reopenClosed;
// Whose storage a tab has (when it's added and after a reopen): 0 the shared
// one, or the space id it was opened for.
- (void)setTab:(TsubasaTab)tab partition:(uint64_t)partition;
// The player: what a page plays (its Media Session). Keys: "title", "artist" (may be empty),
// "source" (the site), "playing", "muted" (NSNumber BOOL), "actions" (NSNumber: 1 play, 2 pause,
// 4 next, 8 previous, 16 seek back, 32 seek forward), "volume" (NSNumber, 0–1), "artwork" (NSImage,
// when the page has one). nil: nothing to play any more.
- (void)setTab:(TsubasaTab)tab media:(nullable NSDictionary<NSString*, id>*)media;
// Goes to a page in whichever space it is, and brings Tsubasa's window forward (picture in
// picture's "back to tab").
- (void)goToTab:(TsubasaTab)tab;
// Apple Passwords' state: "installed", "enabled" (BOOL), "host" ("apple": the Passwords app's
// helper is there; "missing"; "other": another app's helper is found first and hides Apple's),
// "manifest" and "program" (paths, when found).
- (void)setApplePasswords:(NSDictionary<NSString*, id>*)status;
// Fill: whether the page had a login field to focus.
- (void)applePasswordsFocusedField:(BOOL)found;
// A page waits for a passkey in its sign-in field, where the browser would show a menu of them over
// Tsubasa's own list: they go in that list instead, with the site's logins. Each: @"title" (whose),
// @"detail" (where it's kept: "Passkey • Apple Passwords") and @"kind" (NSNumber: 0 a passkey, 1 one
// on another device). `use` takes the index of the one picked; -1 only asks whether the page still
// waits for one (NO: not any more). NO: Tsubasa has no list there, and the browser's menu shows.
- (BOOL)showPasskeys:(NSArray<NSDictionary<NSString*, id>*>*)passkeys
              forTab:(TsubasaTab)tab
                 use:(BOOL (^)(NSInteger index))use;
// Sign in with Apple (the browser shows macOS's sheet over the window): the page under it goes
// quiet under a veil from where the person clicked, until it ends. `signedIn`: Apple's answer went
// to the page.
- (void)appleSignInBeganForTab:(TsubasaTab)tab;
- (void)appleSignInEndedForTab:(TsubasaTab)tab signedIn:(BOOL)signedIn;
// An extension's popup (the browser's own popup page, not a tab): shown in a popover under the
// extension's button in the bar (or the extensions button), at `size`, which it may change; closed
// by the browser (window.close(), esc, another popup) or by Tsubasa (tsubasaExtensionPopupClosed).
- (void)showExtensionPopup:(NSView*)view size:(NSSize)size extension:(NSString*)extensionId;
- (void)setExtensionPopupSize:(NSSize)size;
- (void)closeExtensionPopup;
// A site asks for permissions (Chrome's permission prompt; one at a time per tab): a card grows out
// of the page's grip. Keys: @"site" (what to call the site), @"items" (NSArray of NSDictionary:
// @"text" e.g. "Show notifications", @"symbol" an SF Symbol), @"once" (BOOL: "Allow this time" is
// offered), @"quiet" (BOOL: Chrome would only have shown a quiet chip). Answered with
// tsubasaPermissionForTab:answer:; the browser closes it (closePermissionPromptForTab:) when the
// request goes, answered or not.
- (void)showPermissionPrompt:(NSDictionary<NSString*, id>*)prompt forTab:(TsubasaTab)tab;
- (void)closePermissionPromptForTab:(TsubasaTab)tab;
// Find in page's result for the tab: the active match (1-based; 0 none) of `count`.
- (void)setFindResultForTab:(TsubasaTab)tab ordinal:(int)ordinal count:(int)count;
// The browser's own find was asked for (its menu): Tsubasa's find bar instead.
// step 0 opens it, 1 / -1 the next / previous match.
- (void)showFindForTab:(TsubasaTab)tab step:(int)step;
// A page asks for files to open: Tsubasa's picker (likely files, Spotlight, a
// preview). `extensions` without dots (empty: any file). `done` runs once with
// the files, nil when cancelled, or useSystem YES to show the system's open
// panel instead (the browser does that). Saves stay the system's.
- (void)pickFilesWithExtensions:(NSArray<NSString*>*)extensions
                       multiple:(BOOL)multiple
                          title:(nullable NSString*)title
                           done:(void (^)(NSArray<NSURL*>* _Nullable files, BOOL useSystem))done;
// The page that asked went away: the picker closes (as cancelled).
- (void)cancelFilePicker;

// Quitting: the browser is about to close every tab. YES saves the pages now and keeps that save
// (the tabs' removals aren't saved); NO (the close was cancelled) saves as usual again.
- (void)freezeStore:(BOOL)frozen;
// A page's DevTools frontend (its view, shown in a pane sliding out from behind the page), or nil
// when it closed.
- (void)setTab:(TsubasaTab)tab devtools:(nullable NSView*)view;
// An extension's side panel beside a page (chrome.sidePanel): its page's view in a drawer like
// DevTools', with the extension's icon and `name`. A second one on the same page takes its place.
- (void)setTab:(TsubasaTab)tab side:(NSView*)view extension:(NSString*)extensionId name:(NSString*)name;
// That view's panel closed (nothing if another has taken its place).
- (void)closeSide:(NSView*)view;
// A page's developer settings as they stand: @"errors" (console errors since it loaded),
// @"cacheOff", @"reduceMotion" (BOOL), @"network" (0–4), @"scheme" (0–2), as in
// tsubasaDeveloper:action:.
- (void)setTab:(TsubasaTab)tab developer:(NSDictionary<NSString*, id>*)state;
// A page's shield (ad and tracker blocking): @"blocked" (requests blocked on the page it shows),
// @"on" (BOOL: off when the person turned it off for the site, or everywhere).
- (void)setTab:(TsubasaTab)tab shield:(NSDictionary<NSString*, id>*)state;
// Memory, measured every few seconds: @"total" (MB: every process of the browser's, private
// footprint) and @"tabs" (tab id → MB: its renderer's, split among the pages sharing it).
- (void)setMemory:(NSDictionary<NSString*, id>*)memory;
// The link under the pointer in a page (empty: none any more), for Tsubasa's preview of it at the
// bottom left of the page's frame.
- (void)setTab:(TsubasaTab)tab hoverURL:(NSString*)url;
// A web link from another app (Tsubasa as the default browser): opens in the mini window.
- (void)openExternalURL:(NSString*)url;
// The address Tsubasa has for a page (what it was restored from, or last showed); nil if none.
- (nullable NSString*)addressOfTab:(TsubasaTab)tab;

// Places the window on `screen` (top-left of its visible frame) without
// activating the app, then shows it.
- (void)showOnScreen:(NSScreen*)screen;
// What a page couldn't scroll itself of a horizontal swipe (points; positive
// towards later pages): moves the strip.
- (void)pageOverscrolled:(CGFloat)dx;
// Writes this window as it is on screen to a PNG (a process may capture its
// own windows without permission).
- (BOOL)snapshotTo:(NSString*)path;
// Where a tab's column is now, in window coordinates (for tests).
- (NSRect)windowFrameOfTab:(TsubasaTab)tab;
// An event from a tab's protocol session (-tsubasaProtocol:params:tab:done:).
- (void)tsubasaTab:(TsubasaTab)tab protocolEvent:(NSString*)method params:(NSDictionary<NSString*, id>*)params;
// A page went full screen (a video's full-screen button, the Fullscreen API), or 0: none is. Chrome
// makes the window full screen; Tsubasa shows that page alone, filling the window, until then.
- (void)setFullscreenTab:(TsubasaTab)tab;

@end

// The "Tsubasa Bench" virtual display (spike/tools/bench-display.sh), if present.
NSScreen* _Nullable TsubasaBenchScreen(void);

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_WINDOW_H_
