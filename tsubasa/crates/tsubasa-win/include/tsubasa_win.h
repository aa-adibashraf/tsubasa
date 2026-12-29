// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The C ABI of tsubasa_win.dll (tsubasa/crates/tsubasa-win/src/abi.rs): Tsubasa's window on
// Windows. Keep the two in step. The browser (Chromium's chrome/browser/tsubasa/page_host_win.cc)
// loads the DLL at run time, as the macOS build loads libtsubasa_mac.dylib, so interface changes
// never need a Chromium rebuild. Every call is on the browser's UI thread, the one that made the
// window.
//
// The window holds, bottom to top: a DirectComposition layer with the wallpaper, folder boxes and
// shadows; a column window per tab with the browser's page window inside (clipped by it); and a
// layer over every child with Tsubasa's chrome (corners, focus ring, grips, tab bar, the Ctrl+T
// panel, popovers, the switcher). Tabs are known by id (Chromium: each tab's handle).

#ifndef TSUBASA_WIN_H_
#define TSUBASA_WIN_H_

#include <stdint.h>
#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TsubasaWin TsubasaWin;

// What Tsubasa asks of the browser. Any pointer may be NULL. `ctx` is passed back to each.
typedef struct {
  void* ctx;
  // Make the tab active and give its page the keyboard. `wake` 0: an asleep page stays asleep.
  void (*activate_tab)(void* ctx, uint64_t tab, uint32_t wake);
  void (*close_tab)(void* ctx, uint64_t tab);
  // 0 back, 1 forward, 2 reload.
  void (*navigate_tab)(void* ctx, uint64_t tab, uint32_t action);
  // Text from the command panel: an address or a search (the browser decides). `tab` 0: a new
  // tab right of the focused page; otherwise load it there. Empty: a new tab page. `partition`
  // 0: the shared storage; otherwise a space's own (a storage partition named for it).
  void (*open_text)(void* ctx, const char* text, uint64_t tab, uint64_t partition);
  // A saved page coming back at launch, at the end of the strip. `asleep`: a tab that knows its
  // address and title but loads nothing until it's woken.
  void (*restore_url)(void* ctx, const char* url, const char* title, uint64_t partition, uint32_t asleep);
  // Free a tab's memory (discard it; it reloads when activated).
  void (*sleep_tab)(void* ctx, uint64_t tab);
  // Load the tab's page again with `partition`'s storage (answer with tsubasa_win_set_tab_partition).
  void (*reopen_tab)(void* ctx, uint64_t tab, uint64_t partition);
  // The panel's query changed (empty with `history`: recent pages). Answer with
  // tsubasa_win_set_suggestions, as often as better ones arrive.
  void (*panel_query)(void* ctx, const char* query, uint32_t history);
  // The History scope: pages matching `query`, newest first, visited before `before` (seconds
  // since 1970; 0 now). Answer with tsubasa_win_set_history (append when `before` isn't 0).
  void (*history_query)(void* ctx, const char* query, double before);
  void (*delete_history_url)(void* ctx, const char* url);
  // Find in page: a new search, or with `next` the next (`forward`) or previous match. Empty text
  // clears. Answer with tsubasa_win_set_find_result.
  void (*find_in_tab)(void* ctx, uint64_t tab, const char* text, uint32_t forward, uint32_t next);
  void (*stop_finding)(void* ctx, uint64_t tab);
  // The browser's own pages: 0 settings, 1 downloads, 2 extensions, 3 history.
  void (*show_browser_page)(void* ctx, uint32_t which);
  // A page's size changed (device pixels), for hosts that size page windows themselves (a page
  // window handed to tsubasa_win_add_tab is sized by Tsubasa).
  void (*page_resized)(void* ctx, uint64_t tab, int32_t width, int32_t height);
  // A page went on (1) or off (0) screen: the browser should tell it (WasShown / WasHidden).
  void (*page_shown)(void* ctx, uint64_t tab, uint32_t shown);
  // The person closed the window (Tsubasa has saved): quit.
  void (*window_closed)(void* ctx);
  // The answer to a permission prompt (tsubasa_win_show_permission): 0 block, 1 allow, 2 allow this
  // time, 3 closed without an answer.
  void (*permission_answer)(void* ctx, uint64_t tab, uint32_t answer);
  // Separate logins: delete a space's own storage (`partition`, never 0): its cookies, logins and
  // site data.
  void (*clear_partition)(void* ctx, uint64_t partition);
} TsubasaWinDelegate;

// A suggestion for the panel, or a page from history.
typedef struct {
  const char* title;
  const char* url;   // where choosing it goes
  uint32_t search;   // a search suggestion (title: the suggested text)
  uint32_t visits;   // history: how many visits (0 unknown)
  double time;       // history: the last visit, seconds since 1970 (0 unknown)
} TsubasaWinSuggestion;

// A new Tsubasa window, hidden (tsubasa_win_show shows it). Device pixels; x may be CW_USEDEFAULT.
// The delegate is copied. NULL if Direct3D/Direct2D couldn't start.
TsubasaWin* tsubasa_win_new(const TsubasaWinDelegate* delegate, int32_t x, int32_t y, int32_t width, int32_t height);
void tsubasa_win_free(TsubasaWin*);
HWND tsubasa_win_hwnd(TsubasaWin*);
void tsubasa_win_show(TsubasaWin*, uint32_t maximized);
// Tsubasa's keys before the pages' (pages whose windows live in this process): a hook on this
// thread's messages. Without it, call tsubasa_win_key from the page's key handling.
void tsubasa_win_hook_keys(TsubasaWin*);

// Tsubasa's saved state (spaces, folders, settings, the Archive, the strip): an SQLite file. Open
// it before adding tabs; saved pages come back through restore_url. Saves itself as things change.
void tsubasa_win_open_store(TsubasaWin*, const char* path);
void tsubasa_win_save(TsubasaWin*);
// Quitting: 1 saves now and keeps that save (the tabs' removals aren't saved); 0 undoes it.
void tsubasa_win_freeze_store(TsubasaWin*, uint32_t frozen);

// Makes the window a private one, set up as `main` is and saved nowhere: instead of
// tsubasa_win_open_store, before its pages are added.
void tsubasa_win_start_private(TsubasaWin*, TsubasaWin* main);

// The browser's tabs. `page`: the tab's page window (made a child of the returned column window,
// sized and shown by Tsubasa), or NULL to put a page into the column yourself. `append`: at the
// end of the strip (restoring); otherwise right of the focused page.
HWND tsubasa_win_add_tab(TsubasaWin*, uint64_t tab, HWND page, uint32_t append, uint32_t active);
HWND tsubasa_win_column(TsubasaWin*, uint64_t tab);
// The browser swapped the tab's page window for another.
void tsubasa_win_replace_tab(TsubasaWin*, uint64_t tab, HWND page);
void tsubasa_win_remove_tab(TsubasaWin*, uint64_t tab);
// NULL title or url leaves it; loading 0-1, or < 0 when not loading; audio 0 silent, 1 playing,
// 2 muted.
void tsubasa_win_update_tab(TsubasaWin*, uint64_t tab, const char* title, const char* url, float loading, uint32_t audio);
// Premultiplied BGRA, w x h (NULL clears it).
void tsubasa_win_set_favicon(TsubasaWin*, uint64_t tab, const uint8_t* bgra, uint32_t w, uint32_t h);
// The browser activated a tab itself (its own shortcut, a new foreground tab).
void tsubasa_win_tab_activated(TsubasaWin*, uint64_t tab);
// A tab opened from a link in `opener` (0: none); call right after tsubasa_win_add_tab. Links from
// pinned pages may open in Peek.
void tsubasa_win_tab_opened(TsubasaWin*, uint64_t tab, uint64_t opener);
void tsubasa_win_peek_tab(TsubasaWin*, uint64_t tab);
// Whether a tab is asleep in the browser (discarded, not loaded yet).
void tsubasa_win_set_tab_asleep(TsubasaWin*, uint64_t tab, uint32_t asleep);
// Whose storage a tab has: 0 the shared one, or the space id it was opened for.
void tsubasa_win_set_tab_partition(TsubasaWin*, uint64_t tab, uint64_t partition);

void tsubasa_win_set_suggestions(TsubasaWin*, const char* query, const TsubasaWinSuggestion* items, uint32_t count);
void tsubasa_win_set_history(TsubasaWin*, const char* query, const TsubasaWinSuggestion* items, uint32_t count,
                             uint32_t append, uint32_t more);
// Find in page's result: the active match (1-based; 0 none) of `count`.
void tsubasa_win_set_find_result(TsubasaWin*, uint64_t tab, int32_t ordinal, int32_t count);
// Memory, measured every few seconds: `total` MB for every process, and `count` tabs' MB.
void tsubasa_win_set_memory(TsubasaWin*, uint32_t total, const uint64_t* ids, const uint32_t* mb, uint32_t count);
// Opens the command panel on its History scope (the browser's own Show History).
void tsubasa_win_show_history(TsubasaWin*);

// A site asks for permissions (one prompt at a time per tab): a card under the page's grip. `items`:
// `count` lines ("Show notifications"); `once`: "Allow this time" is offered; `quiet`: Chrome would
// only have shown a quiet chip. Close it when the request goes (answered or not).
void tsubasa_win_show_permission(TsubasaWin*, uint64_t tab, const char* site, const char* const* items, uint32_t count,
                                 uint32_t once, uint32_t quiet);
void tsubasa_win_close_permission(TsubasaWin*, uint64_t tab);
// A page entered (1) or left (0) fullscreen: the window fills its screen with that page alone.
void tsubasa_win_set_tab_fullscreen(TsubasaWin*, uint64_t tab, uint32_t on);

// A key the page has (virtual-key code): 1 when Tsubasa took it (the page mustn't see it). Ctrl is
// macOS's Command for Tsubasa's keys, Alt its Option; Ctrl+Tab is the switcher, Alt+1-9 spaces.
uint32_t tsubasa_win_key(TsubasaWin*, uint32_t vk);
uint32_t tsubasa_win_key_up(TsubasaWin*, uint32_t vk);
// What a page couldn't scroll itself of a horizontal swipe (DIPs; positive towards later pages).
void tsubasa_win_page_overscrolled(TsubasaWin*, float dx);
// A web link from another app (Tsubasa as the default browser): opens in the mini window.
void tsubasa_win_open_external(TsubasaWin*, const char* url);

// What the browser can do beyond the delegate, by name (src/extras.rs lists them): `can` is a
// comma-separated list ("script,site,zoom"), `ask` takes a question (what, which tab or 0, JSON).
// Answers and news go back through tsubasa_win_answer, pictures through tsubasa_win_image. What
// isn't in `can` isn't shown, so an older browser works with a newer DLL. `size`: sizeof this.
typedef struct TsubasaWinExtras {
  uint32_t size;
  void* ctx;
  const char* can;
  void (*ask)(void* ctx, const char* what, uint64_t tab, const char* json);
} TsubasaWinExtras;
void tsubasa_win_set_extras(TsubasaWin*, const TsubasaWinExtras*);
void tsubasa_win_answer(TsubasaWin*, const char* what, uint64_t tab, const char* json);
void tsubasa_win_image(TsubasaWin*, const char* what, const char* key, const uint8_t* bgra, uint32_t w, uint32_t h);
// The script a page at `url` gets as it commits (the person's boosts), for Tsubasa's own isolated
// world; NULL: none. Free it with tsubasa_win_free_text.
char* tsubasa_win_page_script(TsubasaWin*, const char* url);
void tsubasa_win_free_text(char*);

#ifdef __cplusplus
}
#endif

#endif  // TSUBASA_WIN_H_
