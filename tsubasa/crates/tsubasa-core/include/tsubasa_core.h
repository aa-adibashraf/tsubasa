// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The C ABI of libtsubasa_core (tsubasa/crates/tsubasa-core/src/ffi.rs). Keep the two in
// step. Every call is main-thread only, except tsubasa_wallpaper_render.
//
// The core holds Tsubasa's model (spaces, folders, pins, widths, focus,
// settings), moves the strip on its springs, and runs the command panel's
// search. The view layer (AppKit on macOS) tells it about the browser's tabs
// and the user's input, calls tsubasa_core_tick once per display frame, reads
// positions and lists out, and sends the browser what tsubasa_core_command
// returns.
//
// Strings handed out stay valid until the next call that returns strings of
// the same kind (pages, folders, spaces, panel rows).

#ifndef TSUBASA_CORE_H_
#define TSUBASA_CORE_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TsubasaCore TsubasaCore;
typedef uint64_t TsubasaId;  // a tab (the browser's tab handle) or a folder

typedef struct {
  float x, y, w, h;  // window points, top-left origin
} TsubasaRect;

typedef struct {
  float r, g, b;  // sRGB 0–1
} TsubasaRgb;

// The look: sizes, settings and the space's colours.
typedef struct {
  float gap, pad, band, radius, fold_pad, spine, deck;
  uint32_t spacing;   // 0 tight, 1 compact, 2 relaxed, 3 airy
  uint32_t continuous;  // squircle corners
  uint32_t ring;      // 0 glow, 1 hairline, 2 gradient, 3 lift only
  uint32_t folders;   // 0 spine, 1 outline
  uint32_t bar_top;   // the tab bar is at the top
  uint32_t dark;      // the chrome over this space is light-on-dark
  TsubasaRgb fg, accent, on_accent, swatch;
  float ui;  // chrome scale: 1 up to Compact, larger past it (the gap stops at Compact)
  float dim;  // the current space's wallpaper darkness, 0–1
  uint32_t window_buttons;  // the window's buttons show in the bar (Settings › General)
  uint32_t tab_titles;  // every tab in the bar shows its title, not only the focused one's
  uint32_t ai_tab_titles;  // long titles in the bar get short names from Apple Intelligence
  // Concentric window corners (Settings › Layout), in either shape: the window's own corners take
  // `window_corner` (the pages' radius plus `pad`), and the bar's groups nest inside them.
  uint32_t concentric;
  float window_radius;  // the window's corners (tsubasa_core_window_radius; else 16)
  float window_corner;  // the radius the window's corners should take (0: the system's)
} TsubasaLook;

enum {
  kTsubasaPageVisible = 1,   // show it (otherwise hide its view, like a background tab)
  kTsubasaPageFocused = 2,
  kTsubasaPageAsleep = 4,
  kTsubasaPagePinned = 8,
  kTsubasaPageClosing = 16,
  kTsubasaPageFolded = 32,   // inside a collapsed folder
  kTsubasaPagePeek = 64,     // above the strip in a Peek card (not a column)
  kTsubasaPageMini = 128,    // in the mini window (not a column)
  kTsubasaPageDeveloper = 256,  // developer tools open (its pane slides out beside it)
  kTsubasaPagePinAway = 512,    // pinned, and somewhere else than its pinned address
};

typedef struct {
  TsubasaId id;
  TsubasaId folder;      // 0: none
  uint32_t space;     // the space's index
  uint32_t flags;     // kTsubasaPage*
  TsubasaRect rect;      // where its column is this frame (current space only)
  float content_w;    // the page's own width (it keeps it while its column animates)
  float alpha;        // fades a little under the command panel
  uint32_t width;     // as it shows: 0 ⅓, 1 ½, 2 ⅔, 3 full, 1000 + thousandths: dragged to its own,
                      // 10000 + points: dragged narrow, 20000 + points: fitted to its site
  uint32_t audio;     // 0 silent, 1 playing, 2 muted
  float loading;      // 0–1, or < 0
  uint32_t mem_mb;
  float idle_s;       // seconds since last focused
  const char* title;
  const char* url;
  const char* domain;
  const char* fav_letter;  // until the real favicon arrives
  TsubasaRgb fav_rgb;
  float dev;          // the developer pane's room after the page this frame (0: none)
  float dev_w;        // the room it's opening to (0: closing or closed)
  float side_w;       // how much of dev_w is an extension's side panel (after the developer tools)
} TsubasaPageInfo;

typedef struct {
  TsubasaId id;
  TsubasaRect rect;
  uint32_t collapsed;
  uint32_t count;
  TsubasaRgb rgb;
  const char* name;
} TsubasaFoldInfo;

typedef struct {
  const char* name;
  uint32_t icon;  // the view layer's symbol index (0 code, 1 home, 2 book, 3 layers, …)
  TsubasaRgb swatch;
  uint32_t pages, asleep, awake_mb, current;
  uint32_t isolated;  // separate logins: its own cookies and logins
  // Not the current space, and one of its running pages' titles shows more unread items ("(3) …")
  // than when the space was last in front: a quiet dot on the spaces button and its row.
  uint32_t unread;
} TsubasaSpaceInfo;

enum {
  kTsubasaCmdActivate = 1,
  kTsubasaCmdClose = 2,
  kTsubasaCmdBack = 3,
  kTsubasaCmdForward = 4,
  kTsubasaCmdReload = 5,
  kTsubasaCmdOpen = 6,  // text: an address or a search (empty: a new tab page); id 0: a new tab
  // The panel's query changed (text, trimmed): answer with tsubasa_core_panel_suggest.
  // id 1: the History scope (an empty query wants recent history).
  kTsubasaCmdSuggest = 7,
  kTsubasaCmdRestore = 8,   // text: a saved page's address: a background tab at the end
  kTsubasaCmdSleep = 9,     // discard the tab (it reloads when focused)
  kTsubasaCmdShow = 10,     // id: 0 overview, 1 settings, 2 downloads, 3 extensions,
                         // 4 spaces, 5 memory, 6 switcher step, 7 switcher step back,
                         // 8 the panel preview's "Move to…" menu for its page,
                         // 9 find in the focused page (its grip's find bar), 10 the next
                         // match, 11 the previous, 12 confirm a move across logins
                         // (tsubasa_core_pending_move, tsubasa_core_confirm_move),
                         // 13 fill a password on the focused page (Apple Passwords),
                         // 14 open the Passwords app, 15 a new space was made (its
                         // theme popover: name, icon, colours), 16 ⌘L's "Move page to…",
                         // 17 copy the focused page's link without trackers (⌘⇧C),
                         // 18 read the clipboard's link and open it (tsubasa_core_open_text)
                         // 19 Ask an agent (the agent chat), 20 the same from ⌘L (the
                         // focused page already in its field), 21 the agent chats' list,
                         // 22 picture in picture on/off for the focused page,
                         // 23 bookmark the focused page (or take it away), 24 Reader
                         // on/off for it, 25 print it, 26 a new private window,
                         // 27 Rewind, 28 the next change on it, 29 cut a piece out of it, 30 no board here,
                         // 31 the files the focused page links to, to pick from, 32 the tour
  kTsubasaCmdOpenMini = 11, // text (may be empty): a new tab for the mini window
  // The History scope: pages from history matching text (empty: all), newest first, visited
  // before id (milliseconds since the Unix epoch; 0: now). Answer with tsubasa_core_panel_history
  // (append when id isn't 0).
  kTsubasaCmdHistory = 12,
  kTsubasaCmdDeleteHistory = 13,  // text: delete every visit to this address from history
  // Separate logins: load the tab's page again with `partition`'s cookies and logins (same tab,
  // a fresh page at its address); answer with tsubasa_core_tab_partition once it has them.
  kTsubasaCmdReopen = 14,
  // The Bookmarks scope: bookmarks matching text (empty: all). Answer with
  // tsubasa_core_panel_bookmarks.
  kTsubasaCmdBookmarks = 15,
  kTsubasaCmdRemoveBookmark = 16,  // text: the address
  // ⇧⌘T: the tab closed at text's address, with its history (empty: the last one closed); id 1: in
  // front, 0: behind; `partition` as for kTsubasaCmdOpen. Then tsubasa_core_undo_done.
  kTsubasaCmdUndoClose = 17,
};

typedef struct {
  uint32_t kind;
  TsubasaId id;
  const char* text;  // valid until the next tsubasa_core_command
  // Whose cookies and logins a page it opens gets (kTsubasaCmdOpen into a new tab,
  // kTsubasaCmdOpenMini, kTsubasaCmdRestore, kTsubasaCmdReopen): 0 the shared ones, or a space's
  // id (that space's own; the browser keeps them in a storage partition named for it).
  uint64_t partition;
  // kTsubasaCmdRestore: the page's saved title (or NULL); `id` is 1 when it comes back asleep (the
  // browser makes it a tab that knows its address but loads nothing until it's woken).
  const char* title;
} TsubasaCommand;

// The command panel.
typedef struct {
  uint32_t open;
  TsubasaId addr;     // ⌘L: the page it was opened on (0 for ⌘T)
  uint32_t scope;  // 0 all, 1 pages, 2 commands, 3 history
  uint32_t sel;
  uint32_t show_pins;  // the pinned sites row is showing
  const char* query;
  // The preview's Pin, Sleep, Close on a page ("⌘ P"; Close is also Delete on a page from
  // history), Open in Peek on a link or a page from history ("⇧ ↵") and Move to… on a page
  // ("⌘ M"); static.
  const char* preview_keys[5];
  // Opened from anywhere (tsubasa_core_panel_open_anywhere): links and searches open in the
  // mini window (1) or the browser (2) on ↵, the other on ⌘↵, a space on ⌃1–9. 0: ⌘T or ⌘L.
  uint32_t anywhere;
} TsubasaPanelInfo;

enum {
  kTsubasaRowPage = 1,
  kTsubasaRowPin = 2,
  kTsubasaRowCommand = 3,
  kTsubasaRowUrl = 4,
  kTsubasaRowSearch = 5,
  kTsubasaRowCalc = 6,
  kTsubasaRowHistory = 7,  // a page from history or bookmarks (value: last visit, s since 1970,
                           // 0 unknown; index: visits)
  kTsubasaRowSuggest = 8,  // a search the browser suggests
  kTsubasaRowArchived = 9, // a page in the Archive (space_name: the space it was in)
};

typedef struct {
  const char* group;  // set on the first row of a group: its label
  uint32_t kind;      // kTsubasaRow*
  TsubasaId page;        // kTsubasaRowPage
  uint32_t space;
  uint32_t index;     // pin or command index
  uint32_t focused, asleep, other_space;
  const char* title;
  const char* sub;
  const char* detail;  // a command's description, a page's address
  const char* keys;    // a shortcut, space-separated ("⌘ ⌥ S")
  const char* space_name;
  TsubasaRgb space_rgb;
  const char* fav_letter;
  TsubasaRgb fav_rgb;
  double value;  // kTsubasaRowCalc
} TsubasaPanelRow;

typedef struct {
  const char* name;
  const char* url;
  TsubasaRgb rgb;
} TsubasaPin;

// Keys: 1 ←, 2 →, 3 ↑, 4 ↓, 5 Esc, 6 Return, 7 Backspace, 8 text, 9 Tab.
// While the panel is open ⌘P, ⌘S and ⌘⌫ act on the selected page (⌘⌫ only on a page: send it,
// and if it isn't taken let the field have it).
// mods: bit 0 shift, 1 control, 2 option, 3 command.

TsubasaCore* tsubasa_core_new(float width, float height, float scale);
void tsubasa_core_free(TsubasaCore*);
void tsubasa_core_resize(TsubasaCore*, float width, float height, float scale);
// The window's corner radius in points (0 in full screen): concentric corners nest inside it.
void tsubasa_core_window_radius(TsubasaCore*, float radius);
// One display frame. Bit 0: something moved; bit 1: the lists changed (tabs,
// titles, spaces, the panel); bit 2: the panel is open.
uint32_t tsubasa_core_tick(TsubasaCore*, float dt);
void tsubasa_core_look(TsubasaCore*, TsubasaLook* out);
float tsubasa_core_scroll(TsubasaCore*);
// The current space's pages in strip order (all = 0), or every space's (all = 1).
// `all`: 1 every space's, 0 the current one's, 2 the same for placing them each frame (the texts of
// pages out of sight are empty).
uint32_t tsubasa_core_pages(TsubasaCore*, uint32_t all, TsubasaPageInfo* out, uint32_t capacity);
uint32_t tsubasa_core_folds(TsubasaCore*, TsubasaFoldInfo* out, uint32_t capacity);
// Folders: rename one, and put a page into one (of the page's space; after its last page).
void tsubasa_core_folder_rename(TsubasaCore*, TsubasaId folder, const char* name);
// The colours a folder can be given (its menu's Colour), as the current space's mode shows them;
// `current` marks the folder's own (none, for an older folder's hue of its own). Then set one.
typedef struct {
  const char* name;
  float hue;
  TsubasaRgb rgb;
  uint32_t current;
} TsubasaFolderColour;
uint32_t tsubasa_core_folder_colours(TsubasaCore*, TsubasaId folder, TsubasaFolderColour* out, uint32_t capacity);
void tsubasa_core_folder_set_hue(TsubasaCore*, TsubasaId folder, float hue);
// A page's address into `out` (NUL-terminated) without invalidating the strings of lists already
// read; its full length (0: no such page).
uint32_t tsubasa_core_page_url(TsubasaCore*, TsubasaId page, char* out, uint32_t capacity);
// A page's own name (the tab bar shows it instead of the page's title); NULL or "" clears it.
void tsubasa_core_page_rename(TsubasaCore*, TsubasaId page, const char* name);
// A page's own title, whatever the person named it, into `out` (NUL-terminated); 1 if it has a
// name of the person's.
uint32_t tsubasa_core_page_own_title(TsubasaCore*, TsubasaId page, char* out, uint32_t capacity);
void tsubasa_core_folder_add(TsubasaCore*, TsubasaId folder, TsubasaId page);
// The focus ring: the focused page's rect this frame (it doesn't travel
// between pages); 0 when there's none to show.
uint32_t tsubasa_core_ring(TsubasaCore*, TsubasaRect* out);
uint32_t tsubasa_core_spaces(TsubasaCore*, TsubasaSpaceInfo* out, uint32_t capacity);
uint32_t tsubasa_core_memory_mb(TsubasaCore*);
// The next request for the browser; 0 when there are none.
uint32_t tsubasa_core_command(TsubasaCore*, TsubasaCommand* out);

// Commands this browser can't do, by name ("Rewind,CutOut"; panel.rs, Cmd): not listed in ⌘T, and
// their keys go on to the page. Each call replaces the last.
void tsubasa_core_without(TsubasaCore*, const char* commands);
// ⇧⌘T: what the person closed last comes back, where it was.
void tsubasa_core_undo_close(TsubasaCore*);
// After the browser was asked for it (kTsubasaCmdUndoClose): 1 if no tab came of it.
uint32_t tsubasa_core_undo_done(TsubasaCore*);
// How many pages the person has closed since last asked; `pinned` (may be NULL): 1 if one was pinned.
uint32_t tsubasa_core_closed_note(TsubasaCore*, uint32_t* pinned);
// The browser's tabs.
void tsubasa_core_tab_add(TsubasaCore*, TsubasaId id, uint32_t append, uint32_t active);
void tsubasa_core_tab_remove(TsubasaCore*, TsubasaId id);
// NULL title or url leaves it; loading 0–1 or < 0; audio 0 silent, 1 playing, 2 muted.
void tsubasa_core_tab_update(TsubasaCore*, TsubasaId id, const char* title, const char* url, float loading, uint32_t audio);
void tsubasa_core_tab_activated(TsubasaCore*, TsubasaId id);
// Chrome discarded the tab (1) or is loading it again (0).
void tsubasa_core_tab_asleep(TsubasaCore*, TsubasaId id, uint32_t asleep);

// The user.
void tsubasa_core_focus(TsubasaCore*, TsubasaId id);
// 0 back, 1 forward, 2 reload, 3 close (animated).
void tsubasa_core_page(TsubasaCore*, TsubasaId id, uint32_t action);
void tsubasa_core_toggle_folder(TsubasaCore*, TsubasaId folder);
void tsubasa_core_switch_space(TsubasaCore*, uint32_t index);
void tsubasa_core_wheel(TsubasaCore*, float dx);
// The hand let go: the strip doesn't stay between a space's board and its first page.
void tsubasa_core_settle(TsubasaCore*);
// Boards: room before a space's first page, for its cuttings (tsubasa_cuttings.mm keeps those, and
// says which spaces, by id, have some). Going to it (0: this space has none), and where it is in the
// window now (0: none); `at`: the strip is at it rather than at the pages.
void tsubasa_core_set_board(TsubasaCore*, uint64_t space, uint32_t on);
uint32_t tsubasa_core_show_board(TsubasaCore*);
uint32_t tsubasa_core_board(TsubasaCore*, TsubasaRect* out, uint32_t* at);
void tsubasa_core_sleep(TsubasaCore*, TsubasaId id);
uint32_t tsubasa_core_sleep_space(TsubasaCore*, uint32_t space);  // all but the page in front; pages put to sleep
uint32_t tsubasa_core_sleep_idle(TsubasaCore*);  // pages put to sleep
// The pages that may go to sleep by themselves, if the browser agrees; how many written to `out`.
uint32_t tsubasa_core_may_sleep(TsubasaCore*, TsubasaId* out, uint32_t cap);
// 1 when Tsubasa took the key (⌘T, ⌘L, ⌘W, ⌘⌥ chords; everything but text while the panel is open).
uint32_t tsubasa_core_key(TsubasaCore*, uint32_t key, uint32_t mods, const char* text);
// which: 0 spacing, 1 corners (0 squircle, 1 round), 2 ring, 3 folders, 4 bar (0 bottom, 1 top),
// 5 launch (0 restore asleep, 1 keep pins, 2 sweep), 6 sweep hours, 7 peek pinned pages' links,
// 8 peek ⇧-clicks, 9 peek cross-site links, 10 the switcher spans every space, 11 the window's
// buttons in the bar, 12 name downloads with Apple Intelligence, 13 asleep pages wake when focused
// (0: when clicked), 14 the shield (ad and tracker blocking, dangerous-site warnings), 15 what an
// agent started from Tsubasa may do (0 the browser, 1 + reading files, 2 everything), 16 which of
// the person's pages agents may use (0 shared ones, 1 any after asking, 2 all), 17 every tab in
// the bar shows its title (0: only the focused one; the others are icons), 18 long titles in the
// bar get short names from Apple Intelligence, 19 how wide new tabs open (0 ⅓, 1 ½, 2 ⅔, 3 full,
// 4 fitted to the site), 20 concentric window corners (the window's corners follow the pages', in
// either shape), 21 hours out of sight before a page goes to sleep by itself (0: never).
void tsubasa_core_set(TsubasaCore*, uint32_t which, uint32_t value);
// The space agents work in ("Agents"; made the first time); its index.
uint32_t tsubasa_core_agent_space(TsubasaCore*);
// The next tab the browser adds goes to `space`, at its end, without touching the space in front.
void tsubasa_core_next_tab_in(TsubasaCore*, uint32_t space);
// 1 if the page is in the agents' space (touches no lists the caller may hold).
uint32_t tsubasa_core_page_in_agent_space(TsubasaCore*, TsubasaId id);
// A page a link in another space's page opened (an agent's, in the background): into that space
// right after its opener, a real page (not Peek); the space in front keeps its focus. 1 if moved.
uint32_t tsubasa_core_tab_follow_opener(TsubasaCore*, TsubasaId tab, TsubasaId opener);
// The browser measured its memory: `total` MB (every process, private footprint) and `count`
// pages' MB (`ids[i]` uses `mb[i]`; pages not named, asleep ones, take none).
void tsubasa_core_set_memory(TsubasaCore*, uint32_t total, const TsubasaId* ids, const uint32_t* mb, uint32_t count);
// Imports Arc's sidebar (the text of ~/Library/Application Support/Arc/StorableSidebar.json): its
// spaces with their pinned tabs and folders, asleep; its favorites as ⌘T's pinned sites. Returns
// the spaces made (0: not Arc's sidebar); `pages`, `pins` (or NULL) get how many of each.
uint32_t tsubasa_core_import_arc(TsubasaCore*, const char* json, uint32_t* pages, uint32_t* pins);
// The shield off (`on` 0) or back on for the site of `url`.
void tsubasa_core_shield_site(TsubasaCore*, const char* url, uint32_t on);
// Picture in picture off (on 0) or back on for the site of `url` (kept with the settings), and
// whether it's on for a page's address (1: it is unless turned off for its site).
void tsubasa_core_pip_site(TsubasaCore*, const char* url, uint32_t on);
// A pinned page away from its pinned address (kTsubasaPagePinAway) goes back to it.
void tsubasa_core_back_to_pin(TsubasaCore*, TsubasaId id);
uint32_t tsubasa_core_pip_on_for(TsubasaCore*, const char* url);
// The sites the shield is off for, one per line (valid until the next call).
const char* tsubasa_core_shield_off_sites(TsubasaCore*);

typedef struct {
  uint32_t launch, sweep_hours, peek_pinned, peek_shift, peek_cross_site, switcher_all_spaces, window_buttons;
  uint32_t ai_names;  // name downloads with Apple Intelligence
  uint32_t wake_on_focus;  // asleep pages wake when focused (0: when clicked)
  uint32_t shield;         // ad and tracker blocking, dangerous-site warnings
  uint32_t shield_off;     // how many sites it's off for
  uint32_t agent_reach;    // 0 browser only, 1 + reading files, 2 everything
  uint32_t agent_pages;    // 0 pages they share, 1 any after asking, 2 all
  uint32_t new_tab_width;  // how wide new tabs open: 0 ⅓, 1 ½, 2 ⅔, 3 full, 4 fitted to the site
  uint32_t sleep_hours;    // pages out of sight this long go to sleep by themselves (0: never)
} TsubasaSettings;

// The shield (Tsubasa's ad and tracker blocker, and dangerous-site warnings): a global, safe to
// call from any thread. The browser's network code asks it for each request.
typedef struct {
  const char* name;
  const char* url;
  const char* file;  // its name in the shield's folder
  uint32_t kind;     // 0 block, 1 block (hosts file), 2 malware, 3 phishing
} TsubasaShieldList;
// The lists to download into the shield's folder (strings live as long as the process): the
// dangerous-site lists, and the ad lists only with ad blocking on (setting 14, off by default:
// uBlock Origin is built in). Malware and phishing warnings are always on.
uint32_t tsubasa_shield_lists(TsubasaShieldList* out, uint32_t capacity);
// Loads the lists in `dir` (off the main thread: building takes a second or two; the engine is
// cached there). Returns the lists found; `dangerous` (or NULL) gets the dangerous hosts' count.
uint32_t tsubasa_shield_load(const char* dir, uint32_t rebuild, uint32_t* dangerous);
// 1: block the request for `url`, made by a frame at `source` on a page at `top`. `kind`: script,
// image, stylesheet, font, media, xmlhttprequest, sub_frame, websocket, ping, object, other.
uint32_t tsubasa_shield_check(const char* url, const char* source, const char* top, const char* kind);
// CSS hiding a page's ads, given its classes and ids (space-separated, or NULL); NULL when none.
// Free it with tsubasa_shield_free.
char* tsubasa_shield_cosmetic(const char* url, const char* classes, const char* ids);
void tsubasa_shield_free(char* s);
// 0 safe, 1 malware, 2 phishing (a site the person opened anyway this run: 0).
uint32_t tsubasa_shield_danger(const char* url);
// Opens a dangerous site anyway, until the browser quits.
void tsubasa_shield_pass(const char* url);
// 1 when the shield is on for a page at `url`.
uint32_t tsubasa_shield_on_for(const char* url);
// Requests blocked since launch.
uint64_t tsubasa_shield_blocked(void);
// 1 when ad and tracker blocking is on at all (the grip shows its shield only then).
uint32_t tsubasa_shield_ads(void);

// The shield for WebKit (the iPhone). Network blocking and plain hiding go into WebKit
// content-blocker rule lists; scriptlets and procedural hiding come per page from a small engine
// of the lists' cosmetic rules. Any thread.
// Writes rule lists for the ad and tracker lists in `lists` into `out` (shield-N.json, at most
// `max` rules each, 0: 50,000; and shield.json); returns the parts (0 on failure), `rules` (or
// NULL) gets the rules in all. Takes seconds.
uint32_t tsubasa_shield_webkit_rules(const char* lists, const char* out, uint32_t max, uint32_t* rules);
// Loads the WebKit engine (cosmetic rules, scriptlets.json) and the dangerous sites from `dir`;
// returns the lists found, `dangerous` (or NULL) gets the dangerous hosts.
uint32_t tsubasa_shield_webkit_load(const char* dir, uint32_t rebuild, uint32_t* dangerous);
// JSON for a page at `url`: {"css": "...", "procedural": [...], "scriptlets": "..."}; NULL when
// there's nothing (or the shield is off there). Free it with tsubasa_shield_free.
char* tsubasa_shield_webkit_page(const char* url);
void tsubasa_core_settings(TsubasaCore*, TsubasaSettings* out);

// Pages, spaces and folders.
// 0 in the strip, 1 Peek, 2 the mini window. Back to 0 focuses it in the strip.
void tsubasa_core_tab_float(TsubasaCore*, TsubasaId id, uint32_t float_);
// Developer tools for a page: 0 closed, -1 open at the default width, otherwise the pane's
// visible width in points (dragging its edge).
void tsubasa_core_tab_devtools(TsubasaCore*, TsubasaId id, float width);
// Dragging the developer drawer's far edge: its width (points) follows at once, without a spring.
void tsubasa_core_tab_devtools_drag(TsubasaCore*, TsubasaId id, float width);
// An extension's side panel beside a page, after its developer tools: the same two calls.
void tsubasa_core_tab_side(TsubasaCore*, TsubasaId id, float width);
void tsubasa_core_tab_side_drag(TsubasaCore*, TsubasaId id, float width);
// Opens text (an address or a search) as a new page right of the focused one.
void tsubasa_core_open(TsubasaCore*, const char* text);
// A link from another app (Tsubasa as the default browser): opens in the mini window.
void tsubasa_core_open_mini(TsubasaCore*, const char* url);
// Goes to a page in any space (switching space).
// A float (Peek, the mini window) becomes a page of `space` (right of its focused page) and Tsubasa
// goes there.
void tsubasa_core_unfloat_into(TsubasaCore*, TsubasaId id, uint32_t space);
void tsubasa_core_go(TsubasaCore*, TsubasaId id);
// Pages most recently used first (this space, or every space by the setting).
uint32_t tsubasa_core_recent(TsubasaCore*, TsubasaId* out, uint32_t capacity);
// 0 pin/unpin, 1 into a new folder, 2 out of its folder, 3 to the Archive (and closed).
void tsubasa_core_page_do(TsubasaCore*, TsubasaId id, uint32_t what);
void tsubasa_core_page_move(TsubasaCore*, TsubasaId id, uint32_t space);  // right of its focus; stays here
// Moves a page `by` places along its strip (pins among pins; in and out of folders at their ends,
// past a whole folder otherwise); 0 if it couldn't move.
uint32_t tsubasa_core_page_shift(TsubasaCore*, TsubasaId id, int32_t by);
// Puts a page before `before` in its space (0: at the end), as a drop in the tab bar does.
uint32_t tsubasa_core_page_place(TsubasaCore*, TsubasaId id, TsubasaId before);
// Puts everything on the strip where it's going, at once: the view layer animates it there itself.
void tsubasa_core_arrive(TsubasaCore*);
// 0 ⅓ … 3 full; 1000 + thousandths of the strip: a width of its own (dragged); 10000 + points: dragged
// narrower than 600 pt, kept in points on every screen; 20000 + points: fitted to its site (20000:
// not measured yet, as wide as the strip).
void tsubasa_core_page_width(TsubasaCore*, TsubasaId id, uint32_t width);
// 1 if the view layer should measure the page for its site's width (fitted, awake, on a site it
// isn't fitted to yet); it answers with tsubasa_core_page_fit.
uint32_t tsubasa_core_page_fit_wanted(TsubasaCore*, TsubasaId id);
// The page's site is built `points` wide (more than the strip: it fills any width): the page fits
// it from now on, and the site is remembered.
void tsubasa_core_page_fit(TsubasaCore*, TsubasaId id, float points);
// Dragging a page's edge: it becomes `points` wide (at least 320, at most the strip), as a share of
// the strip (narrower than 600 pt: in points).
void tsubasa_core_page_drag_width(TsubasaCore*, TsubasaId id, float points);
// A new space (switched to); its index. NULL or empty name: "Space N".
uint32_t tsubasa_core_new_space(TsubasaCore*, const char* name);
// NULL name leaves it; icon 0xFFFFFFFF leaves it (an index into the view layer's symbols).
void tsubasa_core_space_edit(TsubasaCore*, uint32_t index, const char* name, uint32_t icon);
// Moves a space to another place in the list (the current one stays current).
void tsubasa_core_move_space(TsubasaCore*, uint32_t from, uint32_t to);
// Deletes a space (never the last): its pages and folders move to the end of `into`'s strip, or
// close into the Archive with into = 0xFFFFFFFF.
uint32_t tsubasa_core_delete_space(TsubasaCore*, uint32_t space, uint32_t into);  // 1 if deleted
// While a popover of the view layer's is up, an empty space doesn't open ⌘T (it does once it's
// off). ⌘T's New Space turns it on: its theme popover comes next.
void tsubasa_core_hold_panel(TsubasaCore*, uint32_t on);
// The clipboard holds a web link: ⌘T's first row offers to open it (url "" when it can only be read
// once chosen). Chosen: kTsubasaCmdShow 18, the view layer reads and opens it. has 0: none.
void tsubasa_core_panel_clipboard(TsubasaCore*, const char* url, uint32_t has);
// Opens text (an address or a search) in a new page of the current space.
void tsubasa_core_open_text(TsubasaCore*, const char* text);
// A link without its trackers (utm_…, fbclid, YouTube's si, …): *out until the next call; returns
// how many parameters went. NULL url: the focused page's (empty if there's none).
uint32_t tsubasa_core_clean_link(TsubasaCore*, const char* url, const char** out);

// A space's colours and wallpaper (the colour pad).
typedef struct {
  uint32_t source;  // 0 gradient, 1 cumulus, 2 aurora, 3 dusk, 4 image
  uint32_t dots;    // 1–3 colours used
  float hue[3], sat[3];
  float light;
  uint32_t mode;  // 0 light, 1 dark, 2 auto
  float grain;
  uint32_t dither;  // 0 off, 1 halftone, 2 bayer, 3 noise
  uint32_t two_tone;
  float cell, contrast, exposure;
  const char* image;  // source 4: a file path (valid until the next tsubasa_core_spaces)
  float darkness;     // 0–1: the wallpaper darkened towards black
} TsubasaTheme;
void tsubasa_core_space_theme(TsubasaCore*, uint32_t index, TsubasaTheme* out);
void tsubasa_core_set_space_theme(TsubasaCore*, uint32_t index, const TsubasaTheme* theme);

// Makes a core a private window's, set up as `from` is (null: as new): one dark space, nothing
// saved. Call before adding tabs; it opens no store.
void tsubasa_core_private(TsubasaCore*, TsubasaCore* from);

// Saving: an SQLite file. Open it before adding tabs (it restores spaces,
// folders, settings and the Archive, and asks for saved pages back with
// kTsubasaCmdRestore by the launch setting). 1 when there was something.
uint32_t tsubasa_core_open_store(TsubasaCore*, const char* path);
uint32_t tsubasa_core_needs_save(TsubasaCore*);
uint32_t tsubasa_core_save(TsubasaCore*);

// The command panel.
void tsubasa_core_panel_open(TsubasaCore*, uint32_t addr);
// ⌘L in the mini window: the panel opened on that page (typed text goes there; its own controls).
void tsubasa_core_panel_open_on(TsubasaCore*, TsubasaId id);
void tsubasa_core_panel_close(TsubasaCore*);
// ⌘T from anywhere (Tsubasa's shortcut, over another app): its links and searches open in the
// mini window (browser 0) or the browser's space in front (1); pages, commands and the rest are
// the browser's. tsubasa_core_panel_went says where the choice went once it's closed: 0 nowhere
// (closed without one), 1 the mini window, 2 the browser (asked once).
void tsubasa_core_panel_open_anywhere(TsubasaCore*, uint32_t browser);
uint32_t tsubasa_core_panel_went(TsubasaCore*);
void tsubasa_core_panel_info(TsubasaCore*, TsubasaPanelInfo* out);
uint32_t tsubasa_core_panel_rows(TsubasaCore*, TsubasaPanelRow* out, uint32_t capacity);
// Searching one site (Tab on its name in ⌘T): its name (null: not), and leaving it (1 if it was).
const char* tsubasa_core_panel_site(TsubasaCore*);
// The rest of the selected result's address after what was typed (the field shows it after the
// text), or null; and taking it (→ at the end of the field), 1 if there was one. Tab takes it too.
const char* tsubasa_core_panel_completion(TsubasaCore*);
uint32_t tsubasa_core_panel_complete(TsubasaCore*);
uint32_t tsubasa_core_panel_leave_site(TsubasaCore*);
void tsubasa_core_panel_set_query(TsubasaCore*, const char* text);
void tsubasa_core_panel_select(TsubasaCore*, uint32_t row);
void tsubasa_core_panel_scope(TsubasaCore*, uint32_t scope);
void tsubasa_core_panel_choose(TsubasaCore*, uint32_t row, uint32_t new_page);
// ⌘T's pinned sites (⌘1–9), set up by the person. Strings last until the next call.
uint32_t tsubasa_core_pins(TsubasaCore*, TsubasaPin* out, uint32_t capacity);
// Sets pin `index` (index = their count adds one, up to nine; an empty name comes from the address),
// removes one, moves one.
void tsubasa_core_pin_set(TsubasaCore*, uint32_t index, const char* name, const char* url);
void tsubasa_core_pin_remove(TsubasaCore*, uint32_t index);
void tsubasa_core_pin_move(TsubasaCore*, uint32_t from, uint32_t to);

// The browser's suggestions for `query` (as kTsubasaCmdSuggest gave it); ignored
// if the query has changed since. Pages from history and bookmarks first, then
// searches, best first.
typedef struct {
  const char* title;
  const char* url;  // where choosing it goes
  uint32_t search;  // a search suggestion (title: the suggested text)
  uint32_t visits;  // history: how many visits (0 unknown)
  double time;      // history: the last visit, seconds since 1970 (0 unknown)
  const char* day;  // history: the day it falls on as shown ("Today", "Monday"); may be null
} TsubasaSuggestion;
void tsubasa_core_panel_suggest(TsubasaCore*, const char* query, const TsubasaSuggestion* items, uint32_t count);
// The History scope's pages (kTsubasaCmdHistory's answer): the first for `query`, or (append)
// older ones after them; `more`: there are older ones still.
void tsubasa_core_panel_history(TsubasaCore*, const char* query, const TsubasaSuggestion* items, uint32_t count,
                             uint32_t append, uint32_t more);
// The Bookmarks scope's (kTsubasaCmdBookmarks' answer): each one's `day` is its folder, those of a
// folder next to each other.
void tsubasa_core_panel_bookmarks(TsubasaCore*, const char* query, const TsubasaSuggestion* items, uint32_t count);
// The History scope's list nears its end: asks for older pages if there are any (1 if asked).
uint32_t tsubasa_core_panel_more(TsubasaCore*);
// Opens the row's link or page from history in Peek (and closes the panel); 0 if it can't.
uint32_t tsubasa_core_panel_peek(TsubasaCore*, uint32_t row);
// Deletes the row's page from history (it leaves the list at once).
void tsubasa_core_panel_delete(TsubasaCore*, uint32_t row);

// The wallpaper: take a job on the main thread, render it on any thread.
typedef struct TsubasaWallpaperJob TsubasaWallpaperJob;
// The current space's wallpaper at w × h device pixels. Its key changes when
// the result would.
TsubasaWallpaperJob* tsubasa_wallpaper_job(TsubasaCore*, uint32_t w, uint32_t h, uint64_t* key);
// Fills `rgba` (w × h × 4, straight-alpha sRGB). Any thread.
void tsubasa_wallpaper_render(TsubasaWallpaperJob*, uint8_t* rgba);
// The screen a job's wallpaper is for, in device pixels a point (without this, a
// Mac's two): its dither is as fine there. Call it on a new job, before its plan.
void tsubasa_wallpaper_scale(TsubasaWallpaperJob*, float scale);
// How to keep a wallpaper, cheapest first that looks the same. Ask on a job at
// the window's full device size to learn `divide`; make the job at that size
// divided and ask again: the second call adjusts the job to match.
typedef struct {
  uint32_t kind;     // 0 full colour; 1 smooth (scale up, linear); 2 two-tone mask
                     // (one byte a pixel, 255 ink, 0 paper); 3 colour cells
  uint32_t divide;   // render at the device size divided by this
  uint32_t nearest;  // scale up with nearest-neighbour filtering (dither cells)
  float grain;       // grain to draw over it at full sharpness (0: none, or baked in)
  uint8_t ink[3], paper[3];  // two-tone colours exactly as rendered
} TsubasaWallpaperPlan;
void tsubasa_wallpaper_plan(TsubasaWallpaperJob*, TsubasaWallpaperPlan* out);
// The image a job's wallpaper is made from (a path), or NULL for a built-in.
// For an image, decode it scaled to fill (any size, the window's aspect) and
// call tsubasa_wallpaper_render_image instead. Any thread.
const char* tsubasa_wallpaper_image(const TsubasaWallpaperJob*);
void tsubasa_wallpaper_render_image(TsubasaWallpaperJob*, const uint8_t* src, uint32_t sw, uint32_t sh, uint8_t* rgba);
void tsubasa_wallpaper_free(TsubasaWallpaperJob*);

// Link rules (Settings › Spaces): a site whose new pages open in a space. Patterns are
// "figma.com" (it and www.) or "*.figma.com" (it and every subdomain); the first match wins, and
// Tsubasa goes to that space when the new page was in front.
typedef struct {
  const char* pattern;  // valid until the next tsubasa_core_link_rules
  uint32_t space;       // the space's index; UINT32_MAX when its space is gone
} TsubasaLinkRule;
uint32_t tsubasa_core_link_rules(TsubasaCore*, TsubasaLinkRule* out, uint32_t capacity);
// Adds a rule for `text` (an address, a domain or *.domain), or moves the site's rule to `space`;
// its index, or UINT32_MAX if `text` isn't a site.
uint32_t tsubasa_core_link_rule_add(TsubasaCore*, const char* text, uint32_t space);
void tsubasa_core_link_rule_remove(TsubasaCore*, uint32_t index);
void tsubasa_core_link_rule_space(TsubasaCore*, uint32_t index, uint32_t space);
// The pattern for a page's site ("figma.com"; "" for none), valid until the next call.
const char* tsubasa_core_link_rule_site(TsubasaCore*, const char* url);

// Separate logins (a space with its own cookies and logins).
// The browser reports each tab's storage: 0 the shared one, or the space id it was opened for.
void tsubasa_core_tab_partition(TsubasaCore*, TsubasaId id, uint64_t partition);
// Turns a space's own logins on or off; its pages reopen with the other storage (ask first).
void tsubasa_core_space_isolate(TsubasaCore*, uint32_t space, uint32_t on);
// The id a space's own storage has (whether or not it's on), e.g. to clear its data.
uint64_t tsubasa_core_space_partition(TsubasaCore*, uint32_t space);
typedef struct {
  TsubasaId page;
  uint32_t space;
  const char* title;       // valid until the next call
  const char* space_name;
  uint32_t into_own;       // 1 into a space with its own logins, 0 out of one
} TsubasaPendingMove;
// The move waiting for a yes (kTsubasaCmdShow 12): the page would reload; 0 if none.
uint32_t tsubasa_core_pending_move(TsubasaCore*, TsubasaPendingMove* out);
void tsubasa_core_confirm_move(TsubasaCore*, uint32_t yes);

// Sync between devices (crate::syncops; iPhone plan M7). A pairing code (52 letters and digits in
// groups of four) is the only secret: the server gets a room id, a write token and sealed blobs.
// Strings returned here are the caller's: free them with tsubasa_shield_free.
char* tsubasa_sync_new_code(void);
// {"room", "token", "code"} for a code (NULL: not a code).
char* tsubasa_sync_keys(const char* code);
// This device's changes since `since` ("" the first time), sealed: {"blob", "latest"}, or NULL when
// there's nothing to send. Save first. `extra`: JSON records to add (a send), or NULL.
char* tsubasa_core_sync_message(TsubasaCore*, const char* code, const char* since, const char* name, const char* extra);
// Opens and merges a message: {"ok", "changed", "from": {"device", "name"}, "sends": [...]}.
char* tsubasa_core_sync_receive(TsubasaCore*, const char* code, const char* blob);
// This device's id in sync.
char* tsubasa_core_sync_device(TsubasaCore*);

// Apple Passwords, through the Passwords app's browser helper (applepw.rs): the view layer runs the
// helper and carries its messages (native messaging). Each call answers with JSON, valid until the
// next call on it: {"send": [messages for the helper], "events": [{"kind": "ready" | "need-pin" |
// "paired" | "pin-rejected" (why) | "codes" | "current-code" | "failed" (cmd, status) | "logins" (host, never, auth: fills ask for Touch ID, logins: [{user, site, title}]) | "password"
// (host, user, password) | "saved" (host, user) | "unavailable" (why)}]}. Requests made before
// pairing wait for it (pairing asks for the code macOS shows: need-pin, then _pin).
typedef struct TsubasaApplePasswords TsubasaApplePasswords;
TsubasaApplePasswords* tsubasa_applepw_new(void);
void tsubasa_applepw_free(TsubasaApplePasswords*);
const char* tsubasa_applepw_start(TsubasaApplePasswords*);
const char* tsubasa_applepw_receive(TsubasaApplePasswords*, const char* message);
const char* tsubasa_applepw_pin(TsubasaApplePasswords*, const char* pin);
// Starts pairing now (macOS shows its code), unless paired or pairing already.
const char* tsubasa_applepw_pair(TsubasaApplePasswords*);
const char* tsubasa_applepw_cancel_pin(TsubasaApplePasswords*);
// One-time codes for a page (Passwords' verification codes, Messages, Mail): event "codes" (codes:
// [{code, source, domain, user}], auth). One of Passwords' (source "totp") may have no code yet: once
// it's picked, _current_code gets it as it is now (macOS may ask for Touch ID): event "current-code".
const char* tsubasa_applepw_codes(TsubasaApplePasswords*, const char* url);
const char* tsubasa_applepw_current_code(TsubasaApplePasswords*, const char* url, const char* user);
// Opens the Passwords app at a site's logins (new: at a new password for the site); no pairing.
const char* tsubasa_applepw_open(TsubasaApplePasswords*, const char* host, uint32_t new_password);
const char* tsubasa_applepw_logins(TsubasaApplePasswords*, const char* host);
const char* tsubasa_applepw_password(TsubasaApplePasswords*, const char* site, const char* user);
const char* tsubasa_applepw_save(TsubasaApplePasswords*, const char* host, const char* user, const char* password);
uint32_t tsubasa_applepw_paired(TsubasaApplePasswords*);

// What was read (memory.rs): the pages visited, the strip through the day, what was seen of feeds. A
// file of its own, encrypted with `key` (32 bytes; another key than it was made with: it starts
// empty). NULL if it can't be opened. Any thread, one call at a time.
typedef struct TsubasaMemory TsubasaMemory;
TsubasaMemory* tsubasa_memory_open(const char* path, const uint8_t* key);
void tsubasa_memory_close(TsubasaMemory*);
// A request with JSON arguments, answered in JSON (NULL: it failed), freed with tsubasa_shield_free.
// Times are seconds since 1970.
//   visit    {id?, url, title, text, marks, space, at} + picture → {id}: a new visit, or more of one
//   before   {url, at} → {last, marks} | null: how the page was the last time, before `at`
//   feed     {feed, items} → {last, seen: [when, 0: never]}
//   seen     {feed, items, at}
//   moment   {at, space, pages: [{url, title, w, focus} | {hidden, w}]}: the strip changed
//   timeline → [at]: when it changed, oldest first
//   at       {at} → {at, space, pages: [{…, visit}]} | null: the strip then
//   search   {q, at, limit} → [{id, at, url, title, snippet}]
//   forget   {visit} | {site} | {since} | {}: everything
//   never    {add?, remove?} → [site]: never remembered
//   prune    {before}
//   stats    → {visits, first, bytes}
char* tsubasa_memory_call(TsubasaMemory*, const char* op, const char* args, const uint8_t* picture, size_t length);
uint8_t* tsubasa_memory_picture(TsubasaMemory*, int64_t visit, size_t* length);
void tsubasa_memory_free(uint8_t* bytes, size_t length);

// Downloads (downloads.rs): their list, a file of its own, and what they need thinking about apart
// from the network. NULL if it can't be opened. Any thread, one call at a time.
typedef struct TsubasaDownloads TsubasaDownloads;
TsubasaDownloads* tsubasa_downloads_open(const char* path);
void tsubasa_downloads_close(TsubasaDownloads*);
// A request with JSON arguments, answered in JSON (NULL: it failed), freed with tsubasa_shield_free.
// The list:
//   all      → [{id, …}]
//   put      {items: [{id, …}]}: added, or replaced
//   remove   {ids}
//   meta     {key, value?} → the value kept under a key (null: none)
// And, with or without one (NULL):
//   links    {text} → [url]: the web links in it, patterns ([01-20], {a,b}) spelled out
//   name     {url, disposition, mime} → what the file is called
//   clean    {name} → a name that can't leave its folder or hide
//   numbered {name, n} → "name (2).ext"
//   kind     {name, mime} → picture, film, music, paper, archive, app, other
//   folder   {rules: [{match, folder}], name, mime, url, page, space} → a folder | null
//   split    {total, parts: [[from, to, got]], want} → the parts for that many connections
//   checksum {text, name} → [algorithm, hex] | null
char* tsubasa_downloads_call(TsubasaDownloads*, const char* op, const char* args);

#ifdef __cplusplus
}
#endif

#endif  // TSUBASA_CORE_H_
