// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The parts of Tsubasa's window (internal to libtsubasa_mac): the strip (wallpaper,
// folders, shadows, page columns, the focus ring, grips), the tab bar with its
// popovers, and the command panel. The controller (tsubasa_window.mm) owns the
// core and calls these once lists change (rebuild) and once a frame while
// something moves (place).

#ifndef TSUBASA_VIEWS_H_
#define TSUBASA_VIEWS_H_

#import "tsubasa_style.h"

#import <IOSurface/IOSurface.h>

#include <vector>

NS_ASSUME_NONNULL_BEGIN

@protocol TsubasaWindowDelegate;

// What the parts need from the controller.
@protocol TsubasaViewsHost <NSObject>
// Gives the keyboard back to the focused page (after a popover or panel had it).
- (void)focusPageBeforeKey;
// The person names a page (its menu's Rename, a double-click in the tab bar): edited in place.
- (void)renameTab:(TsubasaTab)tab;
// A copy of a page beside it, its back and forward history too (its menu's Duplicate page).
- (void)duplicateTab:(TsubasaTab)tab;
// Opens text (an address) in an existing page.
- (void)openText:(NSString*)text inTab:(TsubasaTab)tab;
// Find in page (the grip's find bar): a search (`next`: the next or previous match of the same
// text), and closing it.
- (void)findInTab:(TsubasaTab)tab text:(NSString*)text forward:(BOOL)forward next:(BOOL)next;
// Separate logins: deletes a space's own cookies, logins and site data.
- (void)clearPartition:(uint64_t)partition;
- (void)stopFinding;
// Where the click that opened a link was, in the root view (a small rect around it), if one was
// on a page in the last few seconds; NSZeroRect otherwise. Peek grows out of it and shrinks back.
- (NSRect)peekOrigin;
@property(readonly) TsubasaCore* core;
@property(readonly) NSWindow* window;
// Something changed in the core: run the display link.
- (void)wake;
// Something outside the core changed what the chrome shows (a tab's short title): lists again.
- (void)relist;
- (nullable NSImage*)faviconForTab:(TsubasaTab)tab;
// A site's icon by its address (⌘T's pinned sites): cached, or nil now and `done` when the browser
// has it (never called if it has none).
- (nullable NSImage*)iconForSite:(NSString*)url done:(void (^)(NSImage* _Nullable image))done;
// ⌘L's site card (the browser's answers; nil when it has none).
- (nullable NSDictionary<NSString*, id>*)siteInfoForTab:(TsubasaTab)tab;
- (void)site:(TsubasaTab)tab zoom:(int)step;
- (void)site:(TsubasaTab)tab permission:(NSString*)key setting:(int)setting;
// Page pictures (cached; `refresh` asks for a new one). The block runs when
// one arrives (maybe at once).
- (nullable NSImage*)snapshotForTab:(TsubasaTab)tab;
- (void)refreshSnapshotOfTab:(TsubasaTab)tab done:(nullable void (^)(NSImage* _Nullable image))done;
// An asleep page's last picture (taken as it went to sleep; nil: none).
- (nullable NSImage*)sleepPictureForTab:(TsubasaTab)tab;
// The browser's downloads and extensions (see tsubasa_window.h for the keys).
@property(readonly) NSArray<NSDictionary<NSString*, id>*>* downloads;
@property(readonly) NSArray<NSDictionary<NSString*, id>*>* extensions;
- (void)download:(uint32_t)download action:(uint32_t)action;
// One of Tsubasa's own set out: it flies from the page into the bar's button.
- (void)downloadTookOff:(NSString*)name;
- (void)showDownloads:(long long)item;  // the Downloads view, with one picked (0: none)
- (void)addDownloads:(nullable NSString*)text;  // its card for new ones
- (void)showPageFiles:(TsubasaTab)tab;
- (void)extension:(NSString*)extensionId action:(uint32_t)action;
// The extension popup's popover closed (a click elsewhere): the browser lets the popup go.
- (void)extensionPopupClosed;
// The player: pages playing something, the newest first (setTab:media:'s keys and "tab"), and
// its buttons (TsubasaWindowDelegate's tsubasaMedia:action:).
@property(readonly) NSArray<NSDictionary<NSString*, id>*>* media;
- (void)media:(TsubasaTab)tab action:(uint32_t)action;
- (void)media:(TsubasaTab)tab volume:(double)volume;
// Apple Passwords: where it stands (setApplePasswords:; nil when the browser says nothing), and
// TsubasaWindowDelegate's tsubasaApplePasswords: (0 again, 1 set up, 2 fill on the focused page).
@property(readonly, nullable) NSDictionary<NSString*, id>* applePasswords;
- (void)applePasswords:(uint32_t)action;
// The browser's search engines (TsubasaWindowDelegate's tsubasaSearchEngines; nil: it can't say),
// and choosing one.
@property(readonly, nullable) NSDictionary<NSString*, id>* searchEngines;
// Importing from other browsers (TsubasaWindowDelegate's tsubasaImportSources: and
// tsubasaImportFrom:…): the sources found, and importing one. `spaces`: Arc's spaces and pinned
// tabs (Tsubasa makes those). `done` gets a sentence saying what came in.
- (void)importSources:(void (^)(NSArray<NSDictionary<NSString*, id>*>* sources))done;
- (void)showTour;
// The agent at work (tsubasa_agent.mm): nil when there's none; @"title" (its page), @"busy" (a
// command running), @"needs" (a handoff's words), @"tab" (its page). The bar shows it.
@property(readonly, nullable) NSDictionary<NSString*, id>* agentState;
- (void)setAgentState:(nullable NSDictionary<NSString*, id>*)state;
// The agent's page in front: its space, the page focused.
- (void)showAgentPage;
- (void)agentPointer:(NSPoint)point tab:(TsubasaTab)tab click:(BOOL)click;
// The person's pages agents may use (shared from a page's menu); a violet rim marks them.
- (BOOL)tabSharedWithAgents:(TsubasaTab)tab;
- (void)shareTab:(TsubasaTab)tab withAgents:(BOOL)share;
// "Watch this page…": the agent chat with the page in it and "Tell me when " typed.
- (void)watchTab:(TsubasaTab)tab;
@property(readonly) NSSet<NSNumber*>* agentSharedTabs;
// The person's pages the agent chat runs on (0: none now): rimmed meanwhile.
- (void)setAgentTaskTab:(TsubasaTab)tab;
// The page an agent is on now (its ring, inner glow and named pointer); 0: none.
- (TsubasaTab)agentInUseTab;
// Memory (tsubasa_memory.mm): how many things on a page are new since it was last read (its grip
// says so), and a picture of a page, fitted in `size` points (drawn at 2x).
- (void)setNews:(int)count forTab:(TsubasaTab)tab;
- (void)pictureOfTab:(TsubasaTab)tab size:(NSSize)size done:(void (^)(NSImage* _Nullable image))done;
// The agent chat changed what its capsule (in the bar) shows.
- (void)agentChatChanged;
// Page watches changed (the bar's dots on watched pages).
- (void)watchesChanged;
// Boosts changed (a page's wand in its grip, Settings › Boosts).
- (void)boostsChanged;
// A short word in a page's grip about a boost.
- (void)boostToast:(NSString*)text symbol:(NSString*)symbol tab:(TsubasaTab)tab;
// The agent chat about a page, with `text` in its field (`send`: asked at once).
- (void)boostWithAgent:(TsubasaTab)tab text:(NSString*)text send:(BOOL)send;
// Where the bar's agent capsule is (window coordinates); NSZeroRect when it has none.
- (NSRect)agentCapsuleWindowFrame;
// An agent asks for the page the person is looking at (Settings: ask each time): a card on it;
// `done` gets YES when they allow it.
- (void)agentAsksForTab:(TsubasaTab)tab why:(NSString*)why done:(void (^)(BOOL allowed))done;
// Asks the person to take over a page (a login, a code, a payment); `done` gets 1 (done) or 0 (stop).
- (void)agentHandoff:(NSString*)message tab:(TsubasaTab)tab done:(void (^)(uint32_t answer))done;
// Translates a page into the person's language (or shows its original); whether it's translated.
- (void)translateTab:(TsubasaTab)tab original:(BOOL)original;
- (BOOL)tabTranslated:(TsubasaTab)tab;
// Reader on or off for a page (its grip says when there's nothing to read), whether it's on, and
// how it looks there (TsubasaReaderLook's keys).
- (void)toggleReaderForTab:(TsubasaTab)tab;
- (void)readerOnForTab:(TsubasaTab)tab done:(void (^)(BOOL on))done;
- (void)setReaderLook:(NSDictionary<NSString*, id>*)look forTab:(TsubasaTab)tab;
// The page's bookmark: -1 it can't have one, 0 none, 1 bookmarked; and adding or removing it.
- (int)bookmarkStateForTab:(TsubasaTab)tab;
- (void)toggleBookmarkForTab:(TsubasaTab)tab;
- (void)printTab:(TsubasaTab)tab;
- (void)importFrom:(NSDictionary<NSString*, id>*)source
         bookmarks:(BOOL)bookmarks
           history:(BOOL)history
            spaces:(BOOL)spaces
              done:(void (^)(NSString* summary))done;
// Developer tools (TsubasaWindowDelegate's tsubasaDeveloper:action:), and a page's settings as
// the browser last said (setTab:developer:; nil: none yet), and whether its DevTools is open.
- (void)developer:(TsubasaTab)tab action:(uint32_t)action;
- (nullable NSDictionary<NSString*, id>*)developerStateForTab:(TsubasaTab)tab;
// The shield on a page, as the browser last said (setTab:shield:): @"blocked", @"on"; nil: none.
- (nullable NSDictionary<NSString*, id>*)shieldStateForTab:(TsubasaTab)tab;
// Turns the shield off (or back on) for the site of a page, and reloads it.
- (void)toggleShieldForTab:(TsubasaTab)tab;
// Picture in picture for a page: 0 it plays no video, 1 on (its video floats when you leave the
// page), 2 turned off for this page. Toggling says so in its grip.
- (int)pipStateForTab:(TsubasaTab)tab;
- (void)togglePipForTab:(TsubasaTab)tab;
- (BOOL)devToolsOpenForTab:(TsubasaTab)tab;
// The drawer's width was dragged (points) or reset (-1): the next DevTools opens at it.
- (void)devToolsWidthChosen:(CGFloat)width;
// The same for an extension's side panel; and its ✕.
- (void)sideWidthChosen:(CGFloat)width;
- (void)closeSideOfTab:(TsubasaTab)tab;
// Dragging a page by its grip (window points): the strip zooms out, the others make room; it goes
// where it's dropped (NO: back where it was) and the strip zooms back in.
- (void)beginMovingTab:(TsubasaTab)tab from:(NSPoint)windowPoint;
- (void)moveTabTo:(NSPoint)windowPoint;
- (void)moveTab:(TsubasaTab)tab by:(int)step;  // one place left (-1) or right (1)
- (void)endMovingTab:(BOOL)drop;
// Fits a page to its site's width (a double-click on its edge, its menu's Width › Fit); `done`
// gets NO when the page couldn't be measured (asleep, a new tab page) and nothing changed.
- (void)fitTab:(TsubasaTab)tab done:(nullable void (^)(BOOL fitted))done;
- (void)setSearchEngine:(NSUInteger)index;
// Whether the browser preloads pages likely to be opened next (nil: a browser that can't say).
@property(readonly, nullable) NSNumber* preloadsPages;
- (void)setPreloadsPages:(BOOL)on;
// Views owned by the controller that parts open.
- (void)showSettings:(int)tab;  // 0 this space, 1 layout, 2 behaviour, 3 passwords, 4 boosts
- (void)showSpaceTheme;  // the space button's theme popover
// The theme popover is changing the space's look: `live` while a drag goes on (the wallpaper follows
// each change at once, without its cross-fade).
- (void)themeEditing:(BOOL)live;
// A permission card's answer (0 block, 1 allow, 2 allow this time, 3 closed).
- (void)permissionForTab:(TsubasaTab)tab answer:(uint32_t)answer;
- (void)closeOverlays;
// The page's own view moves into a float (Peek, the mini window) and back.
- (nullable NSView*)columnOf:(TsubasaTab)tab;
- (void)returnColumn:(TsubasaTab)tab;
// Activate a tab in the browser without moving the strip's focus (a float).
- (void)activateBrowserTab:(TsubasaTab)tab;
// The same without waking an asleep page (the keyboard only comes back to it).
- (void)activateBrowserTabKeepingAsleep:(TsubasaTab)tab;
// A key in the mini window (its page's shortcuts act on it). YES when Tsubasa took it.
- (BOOL)handleMiniKey:(NSEvent*)event;
@end

// Space icons: the catalogue's symbol for an index (tsubasa_theme.mm).
NSString* TsubasaSpaceSymbol(uint32_t icon);
// The space's theme popover contents (Arc-like), and the icon picker.
// `fresh`: a space just made (its name selected, a Done button calling onDone).
// `onPicking`: the system's open panel is up (YES) or gone (NO): the popover stays open meanwhile.
NSView* TsubasaThemePopoverView(id<TsubasaViewsHost> host, uint32_t space, const TsubasaLook& look, BOOL fresh,
                                void (^onIcon)(void), void (^_Nullable onDone)(void),
                                void (^_Nullable onPicking)(BOOL picking));
NSView* TsubasaIconPickerView(id<TsubasaViewsHost> host, uint32_t space, void (^done)(void));

// A page's right-click menu (pin, sleep, width, move to space, folder, archive, close).
NSMenu* TsubasaPageMenu(id<TsubasaViewsHost> host, TsubasaTab tab);
// Several pages at once (picked in the tab bar): 0 into a new folder, 1 sleep, 2 archive, 3 close,
// 4 move to `space`, 5 pin or unpin. Tabs in strip order.
void TsubasaPagesDo(id<TsubasaViewsHost> host, NSArray<NSNumber*>* tabs, int what, uint32_t space);
// The other spaces, a click picking one.
NSMenu* TsubasaSpacesMenu(id<TsubasaViewsHost> host, void (^pick)(uint32_t space));
NSMenu* TsubasaPagesMenu(id<TsubasaViewsHost> host, NSArray<NSNumber*>* tabs, void (^_Nullable done)(void));
// A folder's menu (its label in the tab bar, its spine): rename, fold.
NSMenu* TsubasaFolderMenu(id<TsubasaViewsHost> host, TsubasaId folder, NSView* _Nullable anchor);
// Asks for a folder's name: a popover by `anchor`, else a sheet on the window.
void TsubasaRenameFolder(id<TsubasaViewsHost> host, TsubasaId folder, NSView* _Nullable anchor);
// The tour (tsubasa_tour.mm): the first minute in Tsubasa, over the whole screen. Tests: an act in one that has
// no window ("open 1512 982 2", "step 1", "key cmd+t", "snap /path.png"), and how it stands.
NSString* TsubasaTourTest(NSString* act);
// On `browser`'s screen, over everything; `done` once it has gone back into that window. `aside`: a test's, on a
// display of its own, without taking the keyboard. `sources` and `bring`: what other browsers have, brought over.
void TsubasaShowTour(NSWindow* browser, BOOL aside, void (^sources)(void (^found)(NSArray<NSDictionary*>* sources)),
                     void (^bring)(NSDictionary* source, void (^done)(NSString* summary)), BOOL (^isDefault)(void),
                     void (^makeDefault)(void (^done)(void)), void (^done)(void));
BOOL TsubasaTourShown(void);
void TsubasaTourAnywhere(void);              // ⌥⇧Space was pressed while it's shown
BOOL TsubasaTourPicture(NSString* path);     // tests: the one that's shown, as it is now
// The browser macOS opens links with (tsubasa_settings.mm).
BOOL TsubasaIsDefaultBrowser(void);
void TsubasaMakeDefaultBrowser(void (^done)(void));  // macOS asks the person

// Apple's Passwords app, opened (or brought forward).
void TsubasaOpenPasswordsApp(void);
// Apple Passwords in the page (tsubasa_passwords.mm), through the Passwords app's helper: the
// helper is on this Mac; on (Settings › Passwords); why it can't be used now (nil: it can). A
// login assistant per window lists a site's logins under its login fields, fills them, and offers
// to save new ones: made with the window, told of its tabs, and ⌘T › Fill Password.
// kTsubasaFocusPasswordField: a page script focusing its sign-in field.
BOOL TsubasaMacAutoFillAvailable(void);
BOOL TsubasaMacAutoFillOn(void);
BOOL TsubasaMacAutoFillOnThisLaunch(void);
void TsubasaSetMacAutoFillOn(BOOL on);
NSString* _Nullable TsubasaPasswordsUnavailable(void);
@class TsubasaWindowController;
id TsubasaMakeLoginAssist(TsubasaWindowController* controller);
void TsubasaLoginAssistTab(id assist, TsubasaTab tab, NSString* url, float loading);
void TsubasaLoginAssistTabClosed(id assist, TsubasaTab tab);
void TsubasaLoginAssistFill(id assist);
BOOL TsubasaLoginAssistPasskeys(id assist, NSArray<NSDictionary*>* passkeys, TsubasaTab tab, BOOL (^use)(NSInteger index));
BOOL TsubasaLoginAssistListShown(id assist);  // the list is up (it has the arrows, ↩ and esc)
NSString* TsubasaLoginAssistTest(id assist);
extern NSString* const kTsubasaFocusPasswordField;
// The tab bar's own (bar position, layout, settings).
NSMenu* TsubasaBandMenu(id<TsubasaViewsHost> host);
// Apple Intelligence can name downloads on this Mac (macOS 26+, on, the model there).
BOOL TsubasaCanNameDownloads(void);
// Deleting a space: a sheet asking where its pages go (another space, or closed) and, for a space
// with its own logins, whether they go too.
void TsubasaDeleteSpace(id<TsubasaViewsHost> host, uint32_t space);
// The spaces to move a page to (the current one ticked), and a new one.
NSMenu* TsubasaMoveMenu(id<TsubasaViewsHost> host, TsubasaTab tab, uint32_t space);
// A page's site card (tsubasa_sitecard.mm), from its grip's button under `anchor`: pop out, copy
// link, translate, watch, picture in picture, the shield; zoom; and what the site may use
// (notifications, location, camera, microphone). Again for the same page: it closes.
// Reader (tsubasa_reader.mm). Its look: @"theme" (auto, light, sepia, dark), @"size" (points), @"serif".
typedef NS_ENUM(int, TsubasaReaderResult) { TsubasaReaderNothing, TsubasaReaderOn, TsubasaReaderOff };
void TsubasaToggleReader(id<TsubasaWindowDelegate> d, TsubasaTab tab, void (^done)(TsubasaReaderResult result));
void TsubasaReaderIsOpen(id<TsubasaWindowDelegate> d, TsubasaTab tab, void (^done)(BOOL open));
NSDictionary<NSString*, id>* TsubasaReaderLook(void);
void TsubasaSetReaderLook(NSDictionary<NSString*, id>* look, id<TsubasaWindowDelegate> d, TsubasaTab tab);

void TsubasaShowSiteCard(id<TsubasaViewsHost> host, TsubasaTab tab, NSView* anchor);
BOOL TsubasaSiteCardShownFor(TsubasaTab tab);
NSString* TsubasaSiteCardTest(NSString* word);  // presses the card's control of that name; its size
void TsubasaCloseSiteCard(void);
// A page's Developer menu (the grip's </> button, the page menu's Developer submenu).
NSMenu* TsubasaDeveloperMenu(id<TsubasaViewsHost> host, TsubasaTab tab);
// A page's Boosts menu (the grip's wand, the page menu's Boosts submenu): tsubasa_boosts.mm.
NSMenu* TsubasaBoostsMenu(id<TsubasaViewsHost> host, TsubasaTab tab, NSString* _Nullable url);
// Developer mode's colour (the pane's seam, the grip's mark, the tab bar's ring).
NSColor* TsubasaDeveloperColor(void);

// A snapshot of the core's lists, read when they change.
struct TsubasaLists {
  TsubasaLook look{};
  // The current space, strip order. Its strings are valid only until the next
  // tsubasa_core_pages call (the next frame): copy what you keep.
  std::vector<TsubasaPageInfo> pages;
  std::vector<TsubasaFoldInfo> folds;
  std::vector<TsubasaSpaceInfo> spaces;
  uint32_t memoryMb = 0;
};

// The strip: everything between the wallpaper and the tab bar.
@interface TsubasaStrip : NSObject
- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host;
// Views in the root, bottom to top; the controller adds the bar and panel above.
@property(readonly) NSView* wallpaperView;
@property(readonly) NSView* topView;  // the grips: the strip's top-most view
- (void)addTab:(TsubasaTab)tab view:(NSView*)view;
// The next change of pages is another space's: push it in (1 from the right, -1 from the left).
- (void)pushSpace:(int)direction;
// Overview: the space's whole strip zoomed out to fit (live pages, not pictures); hover lifts a
// page, a click goes there, Esc or a click outside closes it.
@property(readonly) BOOL overviewShown;
// It needs the next frame whatever the core says (waking the host from inside a frame isn't heard).
@property(readonly) BOOL springing;
- (void)setOverview:(BOOL)on look:(const TsubasaLook&)look;
// An extension's side panel beside a page (nil: closed).
- (void)setSide:(nullable NSView*)view name:(nullable NSString*)name icon:(nullable NSImage*)icon forTab:(TsubasaTab)tab;
// A page being dragged along the strip (root points); 0: none.
@property(readonly) TsubasaTab movingTab;
- (void)beginMove:(TsubasaTab)tab from:(NSPoint)point;
- (void)moveTo:(NSPoint)point;
- (void)endMove:(BOOL)drop;
- (void)removeTab:(TsubasaTab)tab;
- (nullable NSView*)columnOf:(TsubasaTab)tab;
// The link under the pointer in a page (empty: none): shown at the bottom left inside its frame.
- (void)showLink:(NSString*)url forTab:(TsubasaTab)tab;
// A column a float took, back in the strip.
- (void)returnColumn:(TsubasaTab)tab;
// A full-screen page: its column fills `container` and the strip leaves it alone; 0 puts it back.
- (void)setFullscreen:(TsubasaTab)tab in:(nullable NSView*)container;
// The tab whose column holds `view` (0: none).
- (TsubasaTab)tabOwning:(NSView*)view;
// Find in page in a page's grip: opens its find bar (focused, with `text`); NO if the page has no
// grip showing. The result ("3 of 12") as the browser reports it; the text while it's open.
- (BOOL)beginFindIn:(TsubasaTab)tab text:(NSString*)text;
// A site's permission request: a card growing out of the page's grip (answers go to the host's
// permissionForTab:answer:), and closing it.
- (void)showPrompt:(NSDictionary*)prompt forTab:(TsubasaTab)tab ui:(CGFloat)ui;
// An agent's pointer in a page (page DIPs): it glides there; `click`, a ripple where it pressed.
- (void)agentPointer:(NSPoint)point forTab:(TsubasaTab)tab click:(BOOL)click;
// An agent asks the person to take over a page: a card under its grip (Stop agent, Done).
- (void)showHandoff:(NSString*)message site:(NSString*)site forTab:(TsubasaTab)tab ui:(CGFloat)ui done:(void (^)(uint32_t answer))done;
// The same card with a prompt of its own (an agent asking for a page).
- (void)showHandoff:(nullable NSString*)message
               site:(nullable NSString*)site
             forTab:(TsubasaTab)tab
                 ui:(CGFloat)ui
             prompt:(nullable NSDictionary*)prompt
               done:(void (^)(uint32_t answer))done;
- (void)closePromptForTab:(TsubasaTab)tab;
// For tests: a page's card, and the page, in points: "x y w h of W", then what it says.
- (NSString*)promptSaid:(TsubasaTab)tab;
- (void)endFindIn:(TsubasaTab)tab;
// A short word in a page's grip (it widens into a toast and settles back); NO if it has none showing.
- (void)setNews:(int)count forTab:(TsubasaTab)tab;
- (nullable NSView*)gripOf:(TsubasaTab)tab;
- (BOOL)toastIn:(TsubasaTab)tab text:(NSString*)text symbol:(NSString*)symbol;
// The same for `seconds`, and a click on it does `action`.
- (BOOL)toastIn:(TsubasaTab)tab text:(NSString*)text symbol:(NSString*)symbol seconds:(double)seconds action:(nullable dispatch_block_t)action;
- (void)setFindResultIn:(TsubasaTab)tab ordinal:(int)ordinal count:(int)count;
- (nullable NSString*)findTextIn:(TsubasaTab)tab;
- (void)rebuild:(const TsubasaLists&)lists;
// A page's DevTools frontend: its pane slides out from behind the page as the strip makes room
// (nil: it slides back and goes).
- (void)setDevTools:(nullable NSView*)view forTab:(TsubasaTab)tab;
// A page moved to another space before its column had a size: the size of `other`'s (its opener).
- (void)sizeTab:(TsubasaTab)tab like:(TsubasaTab)other;
// The page's DevTools is picking an element: its Inspect button lit.
- (void)setInspecting:(BOOL)on forTab:(TsubasaTab)tab;
// Positions this frame (rects and alpha only; names come from rebuild).
- (void)place:(const TsubasaPageInfo*)pages
        count:(uint32_t)count
        folds:(const TsubasaFoldInfo*)folds
    foldCount:(uint32_t)foldCount
         ring:(const TsubasaRect* _Nullable)ring
         look:(const TsubasaLook&)look;
// A wallpaper as the controller prepared it.
struct TsubasaWallpaper {
  id contents = nil;  // an IOSurface (colour) or an alpha-only CGImage (mask)
  BOOL mask = NO;     // two-tone: ink through `contents` over paper
  NSColor* paper = nil;
  NSColor* ink = nil;
  BOOL nearest = NO;  // dither cells: scale up sharp
  CGRect crop = CGRectMake(0, 0, 1, 1);
  float grain = 0;    // drawn over it at full sharpness (0: none)
};
- (void)setWallpaper:(const TsubasaWallpaper&)wallpaper animated:(BOOL)animated;
// The window's size changed: the grain's tiles cover it again.
- (void)layoutGrain;
@end

// The bar's right group: what it shows, by the person's choice (Settings › General, or a right-click
// on the group). Items: "pins", "extensions", "downloads", "memory", "search", "searchWords",
// "layout"; TsubasaBarItems pairs each with its name.
BOOL TsubasaBarShows(NSString* item);
void TsubasaBarSetShows(NSString* item, BOOL shows);
NSArray<NSArray<NSString*>*>* TsubasaBarItems(void);
NSMenu* TsubasaBarItemsMenu(void);

// The tab bar: a band at the bottom (or top) with three glass groups.
@interface TsubasaBar : NSObject
// 2 downloads, 3 extensions, 4 spaces, 5 memory (kTsubasaCmdShow's ids).
- (void)showPopover:(int)which;
// Hover previews: the dock item under the pointer, and where it is (root coordinates).
@property(copy, nullable) void (^onItemHover)(TsubasaTab tab, NSRect rootRect, BOOL hovered);
// Where a page's dock item and the space button are, in window coordinates (tests).
- (NSRect)windowFrameOfFolderLabel:(TsubasaId)folder;
- (NSRect)windowFrameOfDockItem:(TsubasaTab)tab;
// The lens under the page in front's tab (NSZeroRect when it isn't showing).
- (NSRect)windowFrameOfLens;
- (NSRect)windowFrameOfSpaceButton;
// The player's pill (NSZeroRect when nothing plays).
- (NSRect)windowFrameOfPlayer;
- (NSRect)windowFrameOfPlayerCard;  // NSZeroRect when it isn't out
// The agent's capsule, left of the right group (NSZeroRect when there's none).
- (NSRect)windowFrameOfAgentCapsule;
// An extension's own popup (the browser's page) in a popover under its button.
- (void)showExtensionPopup:(NSView*)view size:(NSSize)size extension:(NSString*)extensionId;
- (void)setExtensionPopupSize:(NSSize)size;
- (void)closeExtensionPopup;  // the browser closed it
- (NSRect)windowFrameOfExtensionPopup;  // its window's screen frame (tests); NSZeroRect when none
- (void)dismissExtensionPopupForTest;  // as a click elsewhere does
// A new download: the file's icon flies from `from` (root coordinates) along an arc into the
// downloads button, which bumps as it lands.
- (void)flyDownload:(NSString*)name from:(NSPoint)from;
- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host;
@property(readonly) NSView* view;
- (void)rebuild:(const TsubasaLists&)lists;
- (void)layoutIn:(NSRect)bounds look:(const TsubasaLook&)look;
- (void)closePopover;
@property(readonly) BOOL popoverShown;
// A popover meant to show didn't: an empty space's ⌘T needn't wait for it.
- (void)releasePanelHold;
// Hides the window's own buttons (again, after AppKit or Chrome laid out its title bar).
- (void)hideWindowButtons;
// Renames a page in place in the tab bar (focusing it first).
- (void)beginRenameTab:(TsubasaTab)tab;
@property(readonly) BOOL renaming;
// Lets go of pages picked with ⌘/⇧-click (esc); NO if none were.
- (BOOL)clearPicked;
@end

// The command panel (⌘T, ⌘L): scrim, blur, and a glass panel with a real
// text field.
@interface TsubasaPanel : NSObject <NSTextFieldDelegate>
- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host;
@property(readonly) BOOL shown;
@property(readonly) NSTextField* field;
// → at the end of the field: takes the completion shown after the text (the selected result's
// address). NO if there was none, and → moves the caret as usual.
- (BOOL)takeCompletion;
// Where it shows: Tsubasa's window, or (anywhere) a window of its own over another app, without
// the window's blur and dimming. While hidden.
@property(readonly, weak) NSView* root;
- (void)moveToRoot:(NSView*)root anywhere:(BOOL)anywhere;
- (void)show:(const TsubasaLook&)look;
- (void)hide;
// The query, scope, selection and rows changed (or the favicons).
- (void)reload:(const TsubasaLook&)look;
- (void)layoutIn:(NSRect)bounds;
// The field is composing (marked text from an input method).
- (BOOL)composing;
// ⌘M: the preview's "Move to…" menu, under its button.
- (void)showMoveMenu;
- (BOOL)containsView:(NSView*)view;
@end

// Tsubasa's file picker (a page asked for a file): ⌘T-style, likely files and Spotlight search,
// a Quick Look preview; ⌘↵ hands over to the system's open panel.
@interface TsubasaFilePicker : NSObject <NSTextFieldDelegate>
- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host;
@property(readonly) BOOL shown;
// `extensions`: what the page accepts (empty: anything). `done` runs once: the files, nil
// (cancelled), or useSystem (the system's panel instead).
- (void)pickWithExtensions:(NSArray<NSString*>*)extensions
                  multiple:(BOOL)multiple
                     title:(nullable NSString*)title
                      done:(void (^)(NSArray<NSURL*>* _Nullable files, BOOL useSystem))done;
- (void)cancel;
- (void)useSystem;  // ⌘↵
- (void)layoutIn:(NSRect)bounds;
- (BOOL)containsView:(NSView*)view;
@end

// Everything above the strip that isn't the panel: the Peek card, the mini
// window, the ⌃⇥ switcher and the dock's hover previews.
@interface TsubasaOverlays : NSObject
- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host;
// Floating pages this frame (kTsubasaPagePeek / kTsubasaPageMini).
- (void)placeFloats:(const TsubasaPageInfo*)pages count:(uint32_t)count look:(const TsubasaLook&)look;
@property(readonly) BOOL peekShown;
- (NSRect)peekCardNow;
@property(readonly) BOOL switcherShown;
- (BOOL)ownsWindow:(NSWindow*)window;  // the mini window
@property(readonly) TsubasaTab peekTab;  // the page in Peek (0: none)
@property(readonly) TsubasaTab miniTab;  // the mini window's page (0: none)
@property(readonly, nullable) NSWindow* miniWindow;
- (void)focusMini;           // the mini window takes the keyboard again (⌘L's panel closed)
- (void)openMiniEarly;        // a link from another app: the window now, its page when it comes
- (void)miniCopiedLink;      // its copy button shows a tick for a moment (⌘⇧C)
// Find in the mini window's page: its header's title becomes a find bar (a field, "3 of 12", ↑ ↓, ×).
@property(readonly) BOOL miniFinding;
- (void)beginMiniFind:(NSString*)text;  // opens it (or focuses its field, its text selected)
- (void)endMiniFind;                    // closes it; the keyboard goes back to the page
- (void)setMiniFindOrdinal:(int)ordinal count:(int)count;
- (void)switcherStep:(int)step look:(const TsubasaLook&)look;
- (void)switcherCommit;  // ⌃ released
- (void)switcherCancel;
- (void)closePeek;  // closes the peeked page
- (void)keepPeek;   // ⌘↵: the peeked page into the space shown
- (void)miniPeek;   // ⌥↵: the peeked page into the mini window
- (void)previewTab:(TsubasaTab)tab at:(NSRect)rootRect shown:(BOOL)shown look:(const TsubasaLook&)look;
- (void)layoutIn:(NSRect)bounds;
@end

// The Settings window (⌘,).
@interface TsubasaSettingsWindow : NSObject
- (instancetype)initWithHost:(id<TsubasaViewsHost>)host;
- (void)show:(int)tab;
// The core's lists changed: show the current space and settings.
- (void)reload;
@end

// Starts the shield (tsubasa_shield.mm): loads its lists from `dir` (the profile's Shield folder)
// and fetches them when they're missing or a day old.
void TsubasaStartShield(NSString* dir);

// Starts Sparkle's updater when the app carries it (tsubasa_updates.mm); nothing in a dev build.
void TsubasaStartUpdates(void);
// Whether updates run (a packaged app with Sparkle); whether they download and install by
// themselves (Settings › About); a check now (Sparkle's window), or the restart when one waits.
BOOL TsubasaUpdatesAvailable(void);
BOOL TsubasaUpdatesAutomatic(void);
void TsubasaSetUpdatesAutomatic(BOOL on);
void TsubasaCheckForUpdates(void);
// The version downloaded and waiting to install when Tsubasa quits (nil: none; empty: unknown), and
// installing it now: Tsubasa quits, updates and opens again with its pages.
NSString* TsubasaUpdateReady(void);
void TsubasaRestartToUpdate(void);
// The changelog on the site. Whether Tsubasa was updated lately (a week, until What's New is
// clicked: the bar shows it where Update goes), and that click.
NSString* TsubasaChangelogURL(void);
BOOL TsubasaWhatsNew(void);
void TsubasaDismissWhatsNew(void);
// A crash since the last time it was asked about ({when, text, path}, or nil), the sheet that shows
// the report and offers to open it as a GitHub issue, and forgetting it (tsubasa_crashes.mm).
void TsubasaStartCrashReports(void);
NSDictionary* _Nullable TsubasaCrash(void);
void TsubasaShowCrashReport(NSWindow* _Nullable window, void (^open)(NSString* url));
void TsubasaForgetCrash(void);

// Memory: what was read, kept on this Mac (tsubasa_memory.mm). Off until the person turns it on.
void TsubasaStartMemory(NSString* folder, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> _Nullable browser);
BOOL TsubasaMemoryOn(void);       // the setting
BOOL TsubasaMemoryRunning(void);  // and whether it is (its key could be had)
BOOL TsubasaSetMemoryOn(BOOL on);  // NO: it couldn't
BOOL TsubasaMemoryChangesOn(void);
void TsubasaSetMemoryChanges(BOOL on);
BOOL TsubasaMemoryFeedsOn(void);
void TsubasaSetMemoryFeeds(BOOL on);
int TsubasaMemoryDays(void);  // how long it's kept
void TsubasaSetMemoryDays(int days);
// A request to the store (tsubasa_memory_call's), a visit's picture, the next new thing on a page.
void TsubasaMemoryAsk(NSString* op, NSDictionary* _Nullable args, void (^done)(id _Nullable answer));
void TsubasaMemoryPicture(long long visit, void (^done)(NSImage* _Nullable image));
void TsubasaMemoryNext(TsubasaTab tab);
void TsubasaMemoryForget(NSDictionary* what, void (^_Nullable done)(void));
NSArray<NSString*>* TsubasaMemoryNeverSites(void);
void TsubasaMemoryNever(NSString* site, BOOL add, void (^_Nullable done)(void));
int TsubasaMemorySite(NSString* url);  // 1 remembered, 0 never (the person's word), -1 Tsubasa won't
NSString* TsubasaMemoryWhen(double at);  // "yesterday, 21:04"
// Cuttings: pieces of pages on their space's board (tsubasa_cuttings.mm). On until it's turned off, and
// nothing shows until there's a cutting.
BOOL TsubasaCuttingsOn(void);
void TsubasaSetCuttingsOn(BOOL on);
void TsubasaStartCuttings(NSString* folder, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> _Nullable browser, NSView* root, NSView* wallpaper);
void TsubasaCuttingsPlace(id<TsubasaViewsHost> host, BOOL hidden);  // each frame
void TsubasaCuttingsRebuild(id<TsubasaViewsHost> host);             // the lists changed
BOOL TsubasaCanCut(id<TsubasaViewsHost> host, NSString* url);
void TsubasaCutOut(TsubasaTab tab, NSString* _Nullable css);  // `css`: tests pick with it
void TsubasaCuttingsSpaceGone(uint64_t space);
// `tsubasa cut | cuttings | uncut` (the agent socket). `element`: a page script's expression for the
// piece (from a ref), or nil to look for `what`. `all`: agents may use all the person's pages.
void TsubasaAgentCut(NSString* agent, TsubasaTab tab, NSString* _Nullable element, NSString* _Nullable what, NSString* _Nullable title, NSString* _Nullable space, void (^ok)(NSString* out), void (^fail)(NSString* error));
void TsubasaAgentUncut(NSString* name, void (^ok)(NSString* out), void (^fail)(NSString* error));
NSString* TsubasaAgentCuttings(BOOL all);
void TsubasaCuttingsSave(void);
NSString* TsubasaCuttingsTest(NSString* act);
NSMenuItem* TsubasaMenuItem(NSString* title, NSString* _Nullable symbol, void (^block)(void));
// Downloads (tsubasa_downloads.mm, tsubasa_downloads_view.mm; the engine: tsubasa_flights.mm). Not in a
// private window, whose downloads are the browser's own: TsubasaDownloadsOn is NO there.
void TsubasaStartDownloads(NSString* folder, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> _Nullable browser);
BOOL TsubasaDownloadsOn(id<TsubasaViewsHost> host);
void TsubasaSaveDownloads(void);  // at quit: waits for the disk
void TsubasaBrowserRenames(uint32_t download, NSString* name);  // it's being asked to call one that
NSString* _Nullable TsubasaFolderForDownload(NSDictionary<NSString*, NSString*>* file);
BOOL TsubasaDownloadLink(id<TsubasaViewsHost> host, NSString* url, TsubasaTab tab, BOOL start);
// The browser's own downloads changed: shown with Tsubasa's, and large ones taken over.
void TsubasaBrowserDownloads(id<TsubasaViewsHost> host, NSArray<NSDictionary<NSString*, id>*>* downloads);
NSUInteger TsubasaDownloadsInTheAir(double* _Nullable progress);
void TsubasaDownloadNotified(long long item);  // its notification was clicked
void TsubasaNotifyDownload(long long item, NSString* title, NSString* body);  // tsubasa_watches.mm
// The settings (tsubasa_flights.h), and whether one that's on unless it's turned off is off.
id _Nullable TsubasaDownloadsSetting(NSString* key);
void TsubasaSetDownloadsSetting(NSString* key, id _Nullable value);
BOOL TsubasaIsOff(NSString* setting);
// Over the window, as Rewind is. `item`: the one to have picked (0: none).
void TsubasaShowDownloads(id<TsubasaViewsHost> host, NSView* root, long long item);
void TsubasaHideDownloads(void);
BOOL TsubasaDownloadsShown(void);
int TsubasaDownloadsKey(NSEvent* event);  // as TsubasaRewindKey
BOOL TsubasaDownloadsContains(NSView* _Nullable view);
// The card for new ones, with what `text` has in it; and the one with a page's files.
void TsubasaAddDownloads(id<TsubasaViewsHost> host, NSView* root, NSString* _Nullable text);
void TsubasaPageFiles(id<TsubasaViewsHost> host, NSView* root, TsubasaTab tab);
// The bar's popover: the ones there now, filled into `root` (its width is set); its height.
CGFloat TsubasaFillDownloadsGlance(id<TsubasaViewsHost> host, NSView* root, void (^close)(void), void (^again)(void));
// Links on a pasteboard (dropped on the bar's button), or nil.
NSString* _Nullable TsubasaDroppedLinks(NSPasteboard* board);
NSString* TsubasaDownloadsTest(NSString* act);
// Agents (`tsubasa downloads …`): the list, waiting, pausing, resuming and cancelling; and new ones, from
// `tab`'s page (0: none), `how` with any of @"name", @"sum", @"at" (as TsubasaFlights' add:).
void TsubasaAgentDownloads(NSArray<NSString*>* args, NSString* agent, void (^ok)(NSString* out), void (^fail)(NSString* error));
void TsubasaAgentAddDownloads(NSArray<NSString*>* urls, NSDictionary<NSString*, id>* how, TsubasaTab tab, NSString* agent, void (^ok)(NSString* out), void (^fail)(NSString* error));
// Rewind: the strip as it was, over the window (tsubasa_rewind.mm).
void TsubasaRewindToggle(id<TsubasaViewsHost> host, NSView* root);
BOOL TsubasaRewindShown(void);
int TsubasaRewindKey(NSEvent* event);  // 0: not showing, 1: taken, -1: its field's
void TsubasaRewindScroll(NSEvent* event);
BOOL TsubasaRewindContains(NSView* view);
NSString* TsubasaRewindTest(void);
NSString* TsubasaCrashIssueURL(NSString* text);

// Search from anywhere (tsubasa_anywhere.mm): the person's shortcut opens ⌘T over any app.
// TsubasaStartAnywhere registers it (again when Settings changes it); `fired` runs on the main
// thread. The shortcut as shown ("⌥ ⇧ Space"; empty: off), Settings' field to change it, and where
// the panel's links open (the mini window unless set to the browser) are this Mac's defaults.
void TsubasaStartAnywhere(void (^fired)(void));
NSString* TsubasaAnywhereShortcut(void);
NSView* TsubasaAnywhereShortcutField(void);
BOOL TsubasaAnywhereOpensInBrowser(void);
void TsubasaSetAnywhereOpensInBrowser(BOOL browser);
// The screen with the pointer.
NSScreen* TsubasaPointerScreen(void);
// The window ⌘T shows in from anywhere: borderless and clear over the screen's visible frame,
// key without making Tsubasa the active app. Its keys go to `onKey` first (YES: taken); `onResign`
// when another window or app takes the keyboard.
@interface TsubasaAnywhereWindow : NSPanel
- (instancetype)initOnScreen:(nullable NSScreen*)screen;
- (void)moveToScreen:(nullable NSScreen*)screen;
@property(copy, nullable) BOOL (^onKey)(NSEvent* event);
@property(copy, nullable) void (^onResign)(void);
@end

// Tab titles (tsubasa_titles.mm): what a tab in the bar shows for its page's title. Tidied: the
// site's own name ("– Wikipedia", "GitHub -") and unread counts ("(3)") come off. With `ai`, one
// still longer than `longerThan` characters gets a short name from Apple Intelligence, made on this
// Mac once per title: the tidied title until it comes, then `changed` runs (on the main queue).
NSString* TsubasaTidyTitle(NSString* title, NSString* domain);
NSString* TsubasaTabTitle(NSString* title, NSString* domain, NSString* url, BOOL ai, NSUInteger longerThan,
                          dispatch_block_t changed);
// Apple Intelligence is on and its model is on this Mac.
BOOL TsubasaCanShortenTitles(void);
// The short names are kept in this file (in the profile) and read from it now.
void TsubasaKeepShortTitlesIn(NSString* path);

// App icons (tsubasa_appicon.mm): the colourways linked into this library ("sky" … "paper"),
// each one's name in Settings and its picture, and the person's choice (the app's defaults):
// TsubasaApplyAppIcon shows it in the Dock (at launch), TsubasaSetAppIcon saves and shows one.
NSArray<NSString*>* TsubasaAppIconNames(void);
NSString* TsubasaAppIconTitle(NSString* name);
NSImage* _Nullable TsubasaAppIconImage(NSString* name);
// A built-in wallpaper ("tsubasa:sky", a wallpaper image path that names one), or nil.
NSData* _Nullable TsubasaBuiltinWallpaper(NSString* path);
NSString* TsubasaAppIcon(void);
void TsubasaApplyAppIcon(void);
void TsubasaSetAppIcon(NSString* name);

// Translating pages on this Mac (tsubasa_translate.mm; macOS 26+): whether it can, and translating
// a tab's page in place into the person's language (or, `original`, back). `say` gets what to
// show (a short sentence and an SF Symbol), on the main thread, as it goes.
@protocol TsubasaWindowDelegate;

// Agents (tsubasa_agent.mm): the socket the `tsubasa` command talks to, `agent.sock` in `dir` (the
// browser's user data folder; TSUBASA_AGENT_SOCKET overrides it), owner-only.
void TsubasaStartAgents(NSString* dir,
                        id<TsubasaViewsHost> host,
                        id<TsubasaWindowDelegate> _Nullable (^delegate)(void),
                        NSWindow* _Nullable (^window)(void));

// Lets agents use one of the person's pages for a task (⌘T asked from it); its name (t5). Revoke
// takes it back. The socket's path, for an agent Tsubasa starts itself.
NSString* _Nullable TsubasaAgentGrant(TsubasaTab tab);
// A page's name for agents (t3), without letting them use it.
NSString* _Nullable TsubasaAgentName(TsubasaTab tab);
// A page opened by a link on a page an agent is driving (its own, or one of the person's it was
// given): the agent's too, a real page (never Peek). The page that really opened it (Chrome names
// the tab in front for links from background pages), or 0 if it isn't an agent's.
TsubasaTab TsubasaAgentAdopt(TsubasaTab tab, TsubasaTab opener);
// About you (tsubasa_aboutyou.mm): what the person told their agents, in the keychain. Entries:
// @"label", @"value", @"by" ("you" or an agent's name), @"time". Set adds or replaces by label
// (`was`: the label it had, when renamed); passwords, codes and card numbers are refused (`error`).
NSArray<NSDictionary*>* TsubasaAboutYou(void);
NSString* _Nullable TsubasaAboutYouProblem(NSString* label, NSString* value);
BOOL TsubasaAboutYouSet(NSString* label, NSString* value, NSString* _Nullable by, NSString* _Nullable was, NSString* _Nullable* _Nullable error);
BOOL TsubasaAboutYouRemove(NSString* label);
// Whether agents may read it (Settings › Agents; on unless the person turns it off).
BOOL TsubasaAboutYouForAgents(void);
void TsubasaSetAboutYouForAgents(BOOL on);
// Servers running on this Mac (tsubasa_localhost.mm): this user's processes listening on localhost
// TCP ports, newest scan (every 2 s at most, off the main thread): @"port", @"name" (the process),
// @"url", and @"title" (the page's, once fetched). `changed` runs when a scan or a title came in.
NSArray<NSDictionary*>* TsubasaLocalServers(void (^_Nullable changed)(void));
BOOL TsubasaQueryWantsLocal(NSString* query);
// The browser's history matching `query` (newest first: @"title", @"url", @"time", @"visits").
void TsubasaAgentHistory(NSString* query, void (^done)(NSArray<NSDictionary*>* items));
// An event from a page's DevTools protocol session (dialogs, file pickers) for agents.
void TsubasaAgentProtocolEvent(TsubasaTab tab, NSString* method, NSDictionary* params);
// A watch's check, out of sight (tsubasa_agent.mm): `mode` "fetch" or "page"; the rule's value or
// an error.
void TsubasaAgentWatchCheck(NSString* url, NSString* rule, NSString* mode,
                            void (^done)(NSString* _Nullable value, NSString* _Nullable error));

// Boosts (tsubasa_boosts.mm): the person's own changes to sites, kept in `dir` (Boosts.json).
@protocol TsubasaWindowDelegate;
void TsubasaBoostsStart(id<TsubasaViewsHost> host, NSString* dir, id<TsubasaWindowDelegate> _Nullable (^delegate)(void));
// A page's address and loading (as updateTab: gets them): checks run once it has loaded.
void TsubasaBoostsTab(TsubasaTab tab, NSString* _Nullable url, float loading);
void TsubasaBoostsTabClosed(TsubasaTab tab);
// The boosts on a page now (nil: none): @"count", @"broken" (BOOL), @"peek" (showing the original).
NSDictionary<NSString*, id>* _Nullable TsubasaBoostsTabState(TsubasaTab tab);
NSArray<NSDictionary*>* TsubasaBoostRows(void);
NSString* TsubasaBoostPermissions(NSDictionary* boost);
void TsubasaBoostSetOn(NSString* bid, BOOL on);
BOOL TsubasaBoostRemove(NSString* bid);
BOOL TsubasaBoostUndo(NSString* bid);
void TsubasaBoostsZap(TsubasaTab tab);   // Hide elements…: the person points at what to hide
void TsubasaBoostsPeek(TsubasaTab tab);  // the page as it is, without its boosts (again: back)
// The editor for writing a boost yourself (`bid` nil: a new one), a sheet on `parent`; `tab`: the
// page it's for (Try on Page, and its site as Where), 0 for none.
void TsubasaBoostEdit(NSWindow* _Nullable parent, TsubasaTab tab, NSString* _Nullable bid);
NSData* TsubasaBoostsExport(NSArray<NSString*>* _Nullable ids);
NSArray<NSDictionary*>* _Nullable TsubasaBoostsRead(NSData* data);
NSUInteger TsubasaBoostsImport(NSArray<NSDictionary*>* boosts);
// `tsubasa boost …` (the agent socket): `tab` and `url` the agent's page (0/nil: none).
void TsubasaBoostCommand(NSArray<NSString*>* args, TsubasaTab tab, NSString* _Nullable url, NSString* agent,
                         void (^ok)(NSString* out), void (^fail)(NSString* error));

// Page watches (tsubasa_watches.mm): kept in `dir`, checked while Tsubasa runs.
void TsubasaWatchesStart(id<TsubasaViewsHost> host, NSString* dir);
// What's wrong with a condition and interval, or nil.
NSString* _Nullable TsubasaWatchProblem(NSString* when, NSString* _Nullable every);
// Keeps a watch (@"url", @"title", @"what", @"rule", @"when", @"every", @"mode", @"value",
// @"agent"); its id, and in `answer` what to tell the agent.
NSString* _Nullable TsubasaWatchAdd(NSDictionary* watch, NSString* _Nullable* _Nullable answer);
NSString* TsubasaWatchesList(void);
BOOL TsubasaWatchRemove(NSString* _Nullable wid);
void TsubasaWatchAgain(NSString* wid);  // watch again from what it says now
void TsubasaWatchOpen(NSString* wid);   // its page, in front
// For the list: each watch with @"status" and @"site" added.
NSArray<NSDictionary*>* TsubasaWatchRows(void);
NSArray<NSDictionary*>* TsubasaWatchesOn(NSString* url);
void TsubasaAgentRevoke(TsubasaTab tab);
NSString* _Nullable TsubasaAgentSocketPath(void);
// Tsubasa's user data folder (where the agent chats are kept).
NSString* _Nullable TsubasaAgentDataDir(void);
// An agent in a terminal used the browser (its name, process and folder): the chat list finds its
// conversation by them (Claude Code's own transcripts).
void TsubasaAgentChatsNoteTerminal(NSString* agent, pid_t pid, NSString* cwd);

// The agent chat (tsubasa_agent_chat.mm): ⌘T's Ask an agent, in ⌘T's place. `page`: already in its
// field (⌘L's page; 0: none). Keys: 0 not the chat's, 1 taken, 2 its field's. The capsule (nil:
// none): @"name", @"text", @"busy", @"needs", @"done", @"hold" (the chat is morphing into it).
// Clicked: the chat back (NO when there's no chat). Needs: a handoff, answered in the chat too.
void TsubasaAgentChatOpen(id<TsubasaViewsHost> host, NSView* root, TsubasaTab page);
// The chat on its list of chats (⌘T's Agent chats).
void TsubasaAgentChatOpenList(id<TsubasaViewsHost> host, NSView* root);
BOOL TsubasaAgentChatShown(void);
BOOL TsubasaAgentChatRunning(void);
int TsubasaAgentChatKey(NSEvent* event);
BOOL TsubasaAgentChatContains(NSView* _Nullable view);
NSDictionary<NSString*, id>* _Nullable TsubasaAgentChatCapsule(void);
BOOL TsubasaAgentChatCapsuleClicked(void);
void TsubasaAgentChatNeeds(NSString* message, void (^answer)(uint32_t answer));
void TsubasaAgentChatAnswered(void);
void TsubasaAgentChatResized(void);
void TsubasaAgentChatAsk(NSString* question);  // tests
// Text put in the chat's field after its pages (when the person hasn't typed anything yet).
void TsubasaAgentChatPrefill(NSString* text);
// The page watches changed: the chats' list shows them.
void TsubasaAgentChatWatchesChanged(void);
void TsubasaAgentChatType(NSString* text);      // tests ("\n": Return)
// The agents' mark: a four-pointed star (a template image), and a view of it tinted.
NSImage* TsubasaAgentStarImage(CGFloat size);
NSImageView* TsubasaAgentStarView(CGFloat size, NSColor* tint);

// Settings › Agents (tsubasa_agent_setup.mm): agents installed on this Mac (@"name", @"connected",
// @"detail"), and connecting one (only Tsubasa's own entry added to its settings).
NSArray<NSDictionary<NSString*, id>*>* TsubasaAgentApps(void);
BOOL TsubasaConnectAgentApp(NSString* name, NSString* _Nullable* _Nullable error);
NSString* _Nullable TsubasaAgentCommandPath(void);

BOOL TsubasaCanTranslate(void);
// Fit (tsubasa_fit.mm): measures how wide a page's site is built for, in points (`backing`: the
// window's backing scale, to take the page's zoom out). `done` gets the width, kTsubasaFitFill
// for a site that fills any width, kTsubasaFitWider when the page should be measured again as wide
// as the strip (its content fills it, so it may be built wider; never when `final`: the page is as
// wide as the strip already), or < 0 when there's nothing to measure (yet).
static const CGFloat kTsubasaFitFill = 100000;
static const CGFloat kTsubasaFitWider = 99999;
void TsubasaMeasureSite(id<TsubasaWindowDelegate> delegate, TsubasaTab tab, CGFloat backing, BOOL final, void (^done)(CGFloat points));
void TsubasaTranslatePage(id<TsubasaWindowDelegate> delegate,
                          TsubasaTab tab,
                          BOOL original,
                          void (^say)(NSString* text, NSString* symbol));

// Sign in with Apple's veil over a page while macOS's sheet is up (tsubasa_applesignin.mm): a
// picture of the page through a shader, a shockwave from `point` (the view's own coordinates),
// the page turning to liquid in the space's colour.
@interface TsubasaAppleVeil : NSView
- (instancetype)initWithFrame:(NSRect)frame colour:(NSColor*)colour;
- (void)beginFrom:(NSPoint)point page:(NSImage*)page;
// Clears (a moment's brightening first when `signedIn`) and goes.
- (void)endSignedIn:(BOOL)signedIn;
@end

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_VIEWS_H_
