// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's window without Chromium: coloured stand-in pages as tabs, to check
// libtsubasa_mac (Tsubasa's native UI). It dlopens the dylib the way Helium does.
// Runs on the invisible Tsubasa Bench display (spike/tools/bench-display.sh
// start) unless --main.
//
//   test_host libtsubasa_mac.dylib [--snap out.png] [--main] [--script] [--clicktest]
//
// --script plays: activate tab 3 (as Chrome would), add a tab, close tab 2,
// then snapshots at 3 s.

#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

#import "tsubasa_window.h"

#include <dlfcn.h>

#include <algorithm>
#include <cmath>

// The same as libtsubasa_mac's (Helium's page_host.mm has a copy too).
static NSScreen* BenchScreen() {
  for (NSScreen* screen in NSScreen.screens) {
    if ([screen.localizedName isEqualToString:@"Tsubasa Bench"]) return screen;
  }
  return nil;
}

// libtsubasa_mac's test hooks.
@interface TsubasaWindowController (TsubasaTest)
- (void)tsubasaTestSleep:(TsubasaTab)tab;
- (uint32_t)tsubasaTestPageCount;
- (TsubasaTab)tsubasaTestFocused;
- (NSWindow*)tsubasaTestMini:(TsubasaTab)tab;
- (void)tsubasaTestScroll:(CGFloat)dx;
- (NSView*)columnOf:(TsubasaTab)tab;
- (void)tsubasaTestNewSpace;
- (void)peekTab:(TsubasaTab)tab;
- (NSRect)tsubasaTestPeekCard;
- (TsubasaTab)tsubasaTestFolderOf:(TsubasaTab)tab;
- (NSRect)tsubasaTestFolderLabel:(TsubasaTab)folder;
- (void)tsubasaTestToggleFolder:(TsubasaTab)folder;
- (void)tsubasaTestFolder:(TsubasaTab)first with:(TsubasaTab)second name:(NSString*)name;
- (void)tsubasaTestPopover:(int)which;
- (void)showSettings:(int)tab;
- (void*)core;
- (NSString*)tsubasaTestOrder;
- (uint32_t)tsubasaTestSpace;
- (NSRect)tsubasaTestDockItem:(TsubasaTab)tab;
- (NSRect)tsubasaTestLens;
- (NSString*)tsubasaTestCorners;
- (void)tsubasaTestSiteCard:(TsubasaTab)tab;
- (NSRect)tsubasaTestSpaceButton;
- (NSRect)tsubasaTestPlayer;
- (NSRect)tsubasaTestPlayerCard;
- (NSRect)tsubasaTestExtensionPopup;
- (void)tsubasaTestDismissExtensionPopup;
- (void)setApplePasswords:(NSDictionary*)status;
- (void)setExtensions:(NSArray*)extensions;
- (void)showExtensionPopup:(NSView*)view size:(NSSize)size extension:(NSString*)extensionId;
- (void)setExtensionPopupSize:(NSSize)size;
- (void)closeExtensionPopup;
- (uint32_t)tsubasaTestLinkRule:(NSString*)site space:(uint32_t)space;
- (NSString*)tsubasaTestPageMenu:(TsubasaTab)tab;
- (void)tsubasaTestIsolate:(uint32_t)space on:(BOOL)on;
- (BOOL)tsubasaTestPanelShown;
- (BOOL)tsubasaTestPopoverShown;
- (NSString*)tsubasaTestSpaceNames;
- (void)tsubasaTestDeleteSpace:(uint32_t)space;
- (void)setFullscreenTab:(TsubasaTab)tab;
@end

API_AVAILABLE(macos(14.0))
// --minikeystest: a stand-in for Chrome's CommandDispatcher (only what Tsubasa asks of it), the
// browser window that owns one, and a view that counts the keys it gets.
@interface TestDispatcher : NSObject
@property BOOL redispatching;
- (BOOL)isEventBeingRedispatched:(NSEvent*)event;
@end
@implementation TestDispatcher
- (BOOL)isEventBeingRedispatched:(NSEvent*)event {
  return self.redispatching;
}
@end
@interface TestChromeWindow : NSWindow
@property(strong) TestDispatcher* dispatcher;
@property int keysBack;  // keys handed back to it
@end
@implementation TestChromeWindow
- (TestDispatcher*)commandDispatcher {
  return self.dispatcher;
}
- (void)sendEvent:(NSEvent*)event {
  if (event.type == NSEventTypeKeyDown && self.dispatcher.redispatching) {
    self.keysBack++;
    return;
  }
  [super sendEvent:event];
}
@end
@interface TestKeyCounter : NSView
@property int keys;
@end
@implementation TestKeyCounter
- (BOOL)acceptsFirstResponder {
  return YES;
}
- (void)keyDown:(NSEvent*)event {
  self.keys++;
}
@end

@interface TestDelegate : NSObject <TsubasaWindowDelegate>
@property(weak) TsubasaWindowController* tsubasa;
@property(strong) NSMutableDictionary<NSNumber*, NSView*>* views;
@property(strong) NSMutableSet<NSNumber*>* asleep;
@property(copy) void (^onRename)(uint32_t download, NSString* name);
// The player test: what each page "plays" (answered here as Chrome's media session would).
@property(strong) NSMutableDictionary<NSNumber*, NSDictionary*>* media;
@end

@implementation TestDelegate
- (void)tsubasaActivateTab:(TsubasaTab)tab {
  [self tsubasaActivateTab:tab wake:YES];
}
// As Chrome: an asleep page stays asleep unless told to wake (Asleep pages wake: When clicked).
- (void)tsubasaActivateTab:(TsubasaTab)tab wake:(BOOL)wake {
  fprintf(stderr, "test_host: activate %llu%s\n", tab, wake ? "" : " (stays asleep)");
  [self.tsubasa tabActivated:tab];
  if (wake && [self.asleep containsObject:@(tab)]) {
    // As Chrome: the discarded tab loads, its contents swapped back in.
    [self.asleep removeObject:@(tab)];
    fprintf(stderr, "test_host: wake %llu\n", tab);
    [self.tsubasa replaceTab:tab view:self.views[@(tab)]];
    [self.tsubasa setTab:tab asleep:NO];
  }
  [self.tsubasa.window makeFirstResponder:self.views[@(tab)]];
}
- (void)tsubasaCloseTab:(TsubasaTab)tab {
  fprintf(stderr, "test_host: close %llu\n", tab);
  [self.tsubasa removeTab:tab];
}
- (void)tsubasaNavigateTab:(TsubasaTab)tab action:(uint32_t)action {
  fprintf(stderr, "test_host: navigate %llu %u\n", tab, action);
}
- (void)tsubasaOpenText:(NSString*)text intoTab:(TsubasaTab)tab {
  fprintf(stderr, "test_host: open \"%s\" into %llu\n", text.UTF8String, tab);
  if (!tab) {
    static TsubasaTab next = 200;
    NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 800)];
    v.wantsLayer = YES;
    v.layer.backgroundColor = NSColor.whiteColor.CGColor;
    self.views[@(next)] = v;
    [self.tsubasa addTab:next view:v append:NO active:YES];
    [self.tsubasa updateTab:next title:text url:text loading:-1 audio:0];
    ++next;
  }
}
- (void)tsubasaRestoreURL:(NSString*)url {
  static TsubasaTab next = 400;
  fprintf(stderr, "test_host: restore %s\n", url.UTF8String);
  NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 800)];
  v.wantsLayer = YES;
  v.layer.backgroundColor = [NSColor colorWithHue:(next % 7) / 7.0 saturation:0.2 brightness:0.97 alpha:1].CGColor;
  self.views[@(next)] = v;
  [self.tsubasa addTab:next view:v append:YES active:NO];
  [self.tsubasa updateTab:next title:url url:url loading:-1 audio:0];
  ++next;
}
- (void)tsubasaSleepTab:(TsubasaTab)tab {
  fprintf(stderr, "test_host: sleep %llu\n", tab);
  // As Chrome: a discarded tab's contents are swapped for an unloaded (white) one.
  if (!self.views[@(tab)]) return;
  [self.asleep addObject:@(tab)];
  NSView* blank = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 800)];
  blank.wantsLayer = YES;
  blank.layer.backgroundColor = NSColor.whiteColor.CGColor;
  [self.tsubasa replaceTab:tab view:blank];
  [self.tsubasa setTab:tab asleep:YES];
}
- (void)tsubasaDownload:(uint32_t)download action:(uint32_t)action {
  fprintf(stderr, "test_host: download %u action %u\n", download, action);
}
- (void)tsubasaExtension:(NSString*)extensionId action:(uint32_t)action {
  fprintf(stderr, "test_host: extension %s action %u\n", extensionId.UTF8String, action);
}
- (void)tsubasaExtensionPopupClosed {
  fprintf(stderr, "test_host: extension popup closed by Tsubasa\n");
}
- (void)tsubasaApplePasswords:(uint32_t)action {
  fprintf(stderr, "test_host: apple passwords action %u\n", action);
}
- (void)tsubasaMedia:(TsubasaTab)tab volume:(double)volume {
  fprintf(stderr, "test_host: media %llu volume %.2f\n", tab, volume);
}
- (void)tsubasaMedia:(TsubasaTab)tab action:(uint32_t)action {
  fprintf(stderr, "test_host: media %llu action %u\n", tab, action);
  NSMutableDictionary* m = [self.media[@(tab)] mutableCopy];
  if (!m) return;
  if (action == 1 || action == 2) m[@"playing"] = @(action == 1);
  if (action == 5) m[@"muted"] = @(![m[@"muted"] boolValue]);
  self.media[@(tab)] = m;
  [self.tsubasa setTab:tab media:m];
}

// A stand-in site card.
- (NSDictionary*)tsubasaSiteInfoForTab:(TsubasaTab)tab {
  static int zoom = 100;
  (void)tab;
  return @{
    @"secure" : @1,
    @"zoom" : @(zoom),
    @"permissions" : @[
      @{@"key" : @"geolocation", @"name" : @"Location", @"setting" : @0},
      @{@"key" : @"camera", @"name" : @"Camera", @"setting" : @2},
      @{@"key" : @"mic", @"name" : @"Microphone", @"setting" : @0},
      @{@"key" : @"notifications", @"name" : @"Notifications", @"setting" : @1},
    ],
  };
}
- (void)tsubasaSite:(TsubasaTab)tab zoom:(int)step {
  fprintf(stderr, "test_host: zoom %llu %d\n", tab, step);
}
- (void)tsubasaSite:(TsubasaTab)tab permission:(NSString*)key setting:(int)setting {
  fprintf(stderr, "test_host: permission %llu %s %d\n", tab, key.UTF8String, setting);
}

// Stand-in suggestions, as Chrome's autocomplete would give them.
- (void)tsubasaPanelQuery:(NSString*)query history:(BOOL)history {
  fprintf(stderr, "test_host: suggest \"%s\" history=%d\n", query.UTF8String, history);
  if (getenv("TSUBASA_TEST_SEARCH")) {
    // Stand-in history, matched anywhere in the title or address (as the browser now does).
    NSArray* visited = @[
      @[ @"Midjourney", @"https://www.midjourney.com/explore" ], @[ @"Account", @"https://www.midjourney.com/account" ],
      @[ @"Explore", @"https://www.midjourney.com/imagine" ], @[ @"ChatGPT", @"https://chatgpt.com/" ],
      @[ @"tsubasa", @"https://github.com/aa-adibashraf/tsubasa" ],
      @[ @"Pull requests", @"https://github.com/pulls" ],
    ];
    NSMutableArray* items = [NSMutableArray array];
    for (NSArray* v in visited) {
      if ([[v[0] lowercaseString] containsString:query.lowercaseString] || [v[1] containsString:query.lowercaseString])
        [items addObject:@{@"title" : v[0], @"url" : v[1], @"search" : @NO}];
    }
    [items addObject:@{@"title" : [query stringByAppendingString:@" app"], @"url" : @"https://search.example/?q=app", @"search" : @YES}];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [self.tsubasa setPanelSuggestions:items forQuery:query];
    });
    return;
  }
  NSArray* items = @[
    @{@"title" : [NSString stringWithFormat:@"%@ — from history", query.length ? query : @"Recent"],
      @"url" : @"https://example.org/history",
      @"search" : @NO},
    @{@"title" : [query stringByAppendingString:@" tutorial"],
      @"url" : @"https://search.example/?q=tutorial",
      @"search" : @YES},
  ];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [self.tsubasa setPanelSuggestions:items forQuery:query];
  });
}

// Stand-in site icons (the browser's favicon service).
- (void)tsubasaIconForURL:(NSString*)url done:(void (^)(NSImage*))done {
  if (!getenv("TSUBASA_TEST_SEARCH")) return done(nil);
  NSString* host = [NSURL URLWithString:url].host ?: @"";
  NSString* symbol = [host containsString:@"midjourney"] ? @"sailboat.fill"
                     : [host containsString:@"chatgpt"]  ? @"circle.hexagongrid.fill"
                     : [host containsString:@"github"]   ? @"cat.fill"
                                                         : nil;
  if (!symbol) return done(nil);
  NSImage* img = [NSImage imageWithSize:NSMakeSize(32, 32) flipped:NO drawingHandler:^BOOL(NSRect r) {
    [[NSColor colorWithWhite:0.95 alpha:1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7] fill];
    NSImage* sym = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:18 weight:NSFontWeightBold]];
    NSImage* tinted = [NSImage imageWithSize:sym.size flipped:NO drawingHandler:^BOOL(NSRect rr) {
      [sym drawInRect:rr];
      [NSColor.blackColor set];
      NSRectFillUsingOperation(rr, NSCompositingOperationSourceAtop);
      return YES;
    }];
    [tinted drawInRect:NSMakeRect((32 - sym.size.width) / 2, (32 - sym.size.height) / 2, sym.size.width, sym.size.height)];
    return YES;
  }];
  dispatch_async(dispatch_get_main_queue(), ^{ done(img); });
}

// Stand-in history: a visit every 3 hours going back from `before`, 25 a page, ten days in all.
// Bookmarks: a few in two folders, and which pages have one.
- (NSMutableDictionary<NSString*, NSDictionary*>*)marks {
  static NSMutableDictionary* marks;
  if (!marks) {
    marks = [NSMutableDictionary dictionary];
    for (int i = 0; i < 90; ++i) {
      NSString* url = [NSString stringWithFormat:@"https://site%02d.example/", i];
      marks[url] = @{@"title" : [NSString stringWithFormat:@"Bookmark %d", i], @"url" : url, @"folder" : i < 5 ? @"Bookmarks Bar" : @"Bookmarks Bar › Reading"};
    }
  }
  return marks;
}
- (NSArray*)tsubasaBookmarksMatching:(NSString*)query {
  NSMutableArray* out = [NSMutableArray array];
  for (NSString* url in [self.marks.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    if (!query.length || [self.marks[url][@"title"] localizedCaseInsensitiveContainsString:query]) [out addObject:self.marks[url]];
  }
  return out;
}
- (void)tsubasaRemoveBookmarkURL:(NSString*)url {
  fprintf(stderr, "test_host: remove bookmark %s\n", url.UTF8String);
  [self.marks removeObjectForKey:url];
}
- (int)tsubasaBookmarkStateForTab:(TsubasaTab)tab {
  return self.marks[@(tab).stringValue] ? 1 : 0;
}
- (int)tsubasaToggleBookmarkForTab:(TsubasaTab)tab {
  NSString* key = @(tab).stringValue;
  self.marks[key] ? [self.marks removeObjectForKey:key] : (void)(self.marks[key] = @{@"title" : @"This page", @"url" : key, @"folder" : @"Bookmarks Bar"});
  const int now = [self tsubasaBookmarkStateForTab:tab];
  fprintf(stderr, "test_host: bookmark %llu now %d\n", tab, now);
  return now;
}
- (void)tsubasaNewPrivateWindow {
  fprintf(stderr, "test_host: private window\n");
}
- (void)tsubasaHistoryQuery:(NSString*)query before:(double)before {
  const double now = NSDate.date.timeIntervalSince1970;
  const double from = before > 0 ? before : now + 1;
  fprintf(stderr, "test_host: history \"%s\" before=%s\n", query.UTF8String, before > 0 ? "older" : "now");
  NSMutableArray* items = [NSMutableArray array];
  double t = std::floor((from - 1) / (3 * 3600)) * 3 * 3600;
  for (int i = 0; i < 25 && t > now - 10 * 86400; ++i, t -= 3 * 3600) {
    const int n = static_cast<int>(std::fmod(t / (3 * 3600), 97));
    if (query.length && ![[NSString stringWithFormat:@"page %d", n] containsString:query]) continue;
    [items addObject:@{@"title" : [NSString stringWithFormat:@"History page %d", n],
                       @"url" : [NSString stringWithFormat:@"https://history.example/%d", n],
                       @"time" : @(t), @"visits" : @(1 + n % 4)}];
  }
  const BOOL more = t > now - 10 * 86400;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [self.tsubasa setPanelHistory:items forQuery:query append:before > 0 more:more];
  });
}
// Stand-in find: "12 matches" for any text but "zz" (none); the active one steps with next.
- (void)tsubasaFindInTab:(TsubasaTab)tab text:(NSString*)text forward:(BOOL)forward next:(BOOL)next {
  static int ordinal = 1;
  const int count = !text.length || [text isEqualToString:@"zz"] ? 0 : 12;
  ordinal = !next ? 1 : (ordinal - 1 + (forward ? 1 : -1) + 12) % 12 + 1;
  fprintf(stderr, "test_host: find %llu \"%s\" %s%s\n", tab, text.UTF8String, next ? "next " : "", forward ? "forward" : "back");
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [self.tsubasa setFindResultForTab:tab ordinal:count ? ordinal : 0 count:count];
  });
}
// Stand-in storage: pages report it; a reopen comes back with the storage asked for.
- (void)tsubasaReopenTab:(TsubasaTab)tab partition:(uint64_t)partition {
  fprintf(stderr, "test_host: reopen %llu with storage %llu\n", tab, partition);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [self.tsubasa setTab:tab partition:partition];
  });
}
- (void)tsubasaOpenText:(NSString*)text intoTab:(TsubasaTab)tab partition:(uint64_t)partition {
  fprintf(stderr, "test_host: open with storage %llu\n", partition);
  [self tsubasaOpenText:text intoTab:tab];
}
- (void)tsubasaClearPartition:(uint64_t)partition {
  fprintf(stderr, "test_host: clear storage %llu\n", partition);
}
// Stand-in renaming: the browser renames the file and pushes the list again.
- (void)tsubasaRenameDownload:(uint32_t)download to:(NSString*)name {
  fprintf(stderr, "test_host: rename download %u to \"%s\"\n", download, name.UTF8String);
  if (self.onRename) self.onRename(download, name);
}
- (void)tsubasaStopFindingInTab:(TsubasaTab)tab {
  fprintf(stderr, "test_host: stop finding %llu\n", tab);
}
- (void)tsubasaDeleteHistoryURL:(NSString*)url {
  fprintf(stderr, "test_host: delete from history %s\n", url.UTF8String);
}
@end

// Any of this process's windows to a PNG (the Settings window, the mini window).
static BOOL SnapWindow(NSWindow* w, NSString* path) {
  using Fn = CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t);
  auto create = reinterpret_cast<Fn>(dlsym(RTLD_DEFAULT, "CGWindowListCreateImage"));
  if (!create || !w) return NO;
  CGImageRef image = create(CGRectNull, 1 << 3, static_cast<uint32_t>(w.windowNumber), 1 | (1 << 3));
  if (!image) return NO;
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
  CGImageRelease(image);
  return [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

static NSView* FakePage(NSUInteger i, NSString* title) {
  NSView* page = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 820, 812)];
  page.wantsLayer = YES;
  const CGFloat hue = static_cast<CGFloat>((i * 67) % 360) / 360.0;
  page.layer.backgroundColor = [NSColor colorWithHue:hue saturation:0.18 brightness:0.98 alpha:1].CGColor;
  NSTextField* label = [NSTextField labelWithString:title];
  label.font = [NSFont systemFontOfSize:22 weight:NSFontWeightSemibold];
  label.frame = NSMakeRect(28, 40, 700, 30);
  [page addSubview:label];
  NSTextField* field = [NSTextField textFieldWithString:@""];
  field.placeholderString = @"A native text field inside the page";
  field.frame = NSMakeRect(28, 90, 360, 28);
  [page addSubview:field];
  return page;
}

// Archives a window's restorable state as Chrome does (NativeWidgetMacNSWindow
// reallySaveRestorableState): secure coding, the window itself and views dropped, anything else
// (another window) kept, so it throws where Chrome would.
@interface ChromeLikeArchiving : NSObject <NSKeyedArchiverDelegate>
@property(nonatomic, weak) NSWindow* window;
@end
@implementation ChromeLikeArchiving
- (id)archiver:(NSKeyedArchiver*)archiver willEncodeObject:(id)object {
  if (object == self.window || [object isKindOfClass:NSView.class]) return nil;
  return object;
}
@end

// --tourtest: the tour from end to end, by its keys and clicks, with no window and a clock of its own (it needs
// no display either). Pictures of every hour beside `snap`.
static int TourCheck(void* lib, NSString* snap) {
  auto act = reinterpret_cast<NSString* (*)(NSString*)>(dlsym(lib, "_Z15TsubasaTourTestP8NSString"));
  if (!act) return 1;
  __block int failed = 0;
  auto see = ^(NSArray<NSString*>* acts, NSString* want) {
    NSString* said = @"";
    for (NSString* a in acts) said = act(a);
    const BOOL ok = [said rangeOfString:want options:NSRegularExpressionSearch].location != NSNotFound;
    if (!ok) ++failed;
    fprintf(stderr, "test_host: %s %s: %s\n", ok ? "ok" : "FAIL", [acts componentsJoinedByString:@", "].UTF8String, ok ? want.UTF8String : [NSString stringWithFormat:@"wanted %@, got %@", want, said].UTF8String);
  };
  auto shot = ^(NSString* name) {
    if (snap) see(@[ [NSString stringWithFormat:@"snap %@-%@.png", snap, name] ], @"^1$");
  };
  // Hour by hour, with the keys each asks for.
  see(@[ @"open 1512 945 1", @"step 6" ], @"^dark.0 hour 5.0 .*Take off.* bird sleeps");
  shot(@"0-dark");
  see(@[ @"key return", @"step 5" ], @"^start.0 hour 8.2 .*Start anywhere.* bird sits");
  shot(@"1-start");
  see(@[ @"key cmd+t", @"step 1" ], @"^start.1 .*asking \"\"");
  see(@[ @"type wi" ], @"asking \"wi\"\\+\"kipedia.org\"");
  see(@[ @"key x" ], @"^not taken$");  // the field's
  see(@[ @"key cmd+w" ], @"^start.1 ");  // not the browser's
  see(@[ @"key cmd+q" ], @"^not taken$");  // the app's
  shot(@"2-asking");
  see(@[ @"key return", @"step 2" ], @"^start.2 .* page 0 of 6 .*There it is");
  see(@[ @"step 5" ], @"^strip.0 hour 12.7 .* page 0 of 6");
  shot(@"3-strip");
  see(@[ @"key opt+cmd+left" ], @" page 0 of 6");
  see(@[ @"key opt+cmd+right", @"step 1", @"key opt+cmd+right" ], @" page 2 of 6");
  see(@[ @"scroll 300", @"step 0.05", @"scroll 200", @"step 0.05" ], @" page 3 of 6");
  see(@[ @"step 3" ], @"^strip.1 .*Give one more room");
  see(@[ @"key opt+cmd+=" ], @" wide 1 ");
  see(@[ @"key opt+cmd+=", @"key opt+cmd+=" ], @" wide 2 ");
  see(@[ @"key opt+cmd+-" ], @" wide 1 ");
  see(@[ @"key opt+cmd+o", @"step 1" ], @" overview ");
  shot(@"4-overview");
  see(@[ @"key return", @"step 3" ], @"^spaces.0 hour 16.4 space 0 ");
  see(@[ @"key ctrl+2", @"step 3" ], @"hour 18.5 space 1 .*you’re home");
  shot(@"5-home");
  see(@[ @"key opt+cmd+down", @"step 3" ], @"hour 22.8 space 2 .*Look up.* bird sleeps");
  shot(@"6-reading");
  see(@[ @"key return", @"step 5" ], @"^stars.0 .* lit 0 ");
  see(@[ @"key cmd+l", @"key ctrl+tab", @"key opt+cmd+o", @"key shift+cmd+t", @"anywhere", @"key cmd+f", @"key cmd+y", @"key opt+cmd+r", @"key opt+cmd+l" ], @" lit 9 ");
  see(@[ @"key shift+cmd+n", @"step 4" ], @" lit 10 .*That’s the wing");
  shot(@"7-stars");
  see(@[ @"key return", @"step 5" ], @"^dawn.0 hour 30.2 .*Safari \\| .*Google Chrome \\| .*Arc \\| Make Tsubasa the default browser \\| Start browsing");
  see(@[ @"press Bring bookmarks and history from Safari", @"step 1", @"brought 214 bookmarks", @"press Make Tsubasa the default browser", @"step 1" ], @"^dawn");
  shot(@"8-dawn");
  see(@[ @"key return", @"step 2" ], @"^gone");
  // ↩ all the way through at once, without waiting for anything.
  see(@[ @"open 1280 800 1 bare", @"key return", @"key return", @"key return", @"key return", @"key return", @"step 0.1" ], @"^dawn");
  see(@[ @"step 6" ], @"^dawn.0 hour 30.2 .*know your way around.*\\[Make Tsubasa the default browser \\| Start browsing\\]");
  // esc: the end, from anywhere; and by the pointer alone.
  see(@[ @"open 1024 640 2", @"step 1", @"key esc", @"step 5" ], @"^dawn");
  see(@[ @"key esc", @"step 2" ], @"^gone");
  see(@[ @"open 1512 945 1", @"step 6", @"press Take off", @"step 4", @"press Command T: where to?", @"step 1", @"press github.com", @"step 8", @"press Option Command Right: the next page" ], @"^strip.0 .* page 1 of 6");
  // By the keyboard alone: tab to what's there, space.
  see(@[ @"open 1512 945 1", @"step 6", @"key tab", @"key space", @"step 1" ], @"^start.0");
  // Another screen, halfway; and with Reduce Motion.
  see(@[ @"open 1512 945 1", @"step 6", @"key return", @"step 0.5", @"size 2560 1440", @"step 4" ], @"^start.0 hour 8.2");
  see(@[ @"open 1512 945 1 calm", @"step 6", @"key return", @"step 2", @"key return", @"step 2", @"key opt+cmd+right", @"step 0.1" ], @"^strip.0 hour .* page 1 of 6");
  fprintf(stderr, "test_host: tour %s\n", failed ? "FAILED" : "ok");
  return failed ? 1 : 0;
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    if (@available(macOS 14, *)) {
      if (argc < 2) {
        fprintf(stderr, "usage: test_host libtsubasa_mac.dylib [--snap out.png] [--main] [--script]\n");
        return 2;
      }
      NSString* dylib = @(argv[1]);
      NSString* snap = nil;
      BOOL folderTest = NO, peekTest = NO, spacesPopTest = NO, unreadTest = NO, pinAwayTest = NO;
      BOOL anywhereTest = NO, settingsTest = NO, manyTabsTest = NO, tabWidthTest = NO, fullscreenTest = NO, cornerTest = NO;
      BOOL completeTest = NO, bookmarkTest = NO, privateTest = NO, tourTest = NO;
      BOOL onMain = NO, script = NO, clicks = NO, typing = NO, m5 = NO, sleeps = NO, spaces = NO, themes = NO, panelKeys = NO, segments = NO, overviewSpaces = NO, historyTest = NO, moveTest = NO, findTest = NO, downloadTest = NO, mediaTest = NO, passwordsTest = NO, popupTest = NO, linkTest = NO, pickerTest = NO, renameTest = NO, loginsTest = NO, devTest = NO, closeTest = NO, edgeTest = NO, themeType = NO, deleteSpace = NO, pickFolders = NO, copyLink = NO, appIcons = NO, miniKeys = NO, sideTest = NO, gripTest = NO, axTest = NO, crashTest = NO, rewindTest = NO;
      for (int i = 2; i < argc; ++i) {
        if (!strcmp(argv[i], "--snap") && i + 1 < argc) snap = @(argv[++i]);
        else if (!strcmp(argv[i], "--main")) onMain = YES;
        else if (!strcmp(argv[i], "--script")) script = YES;
        else if (!strcmp(argv[i], "--clicktest")) clicks = YES;
        else if (!strcmp(argv[i], "--typetest")) typing = YES;
        else if (!strcmp(argv[i], "--m5test")) m5 = YES;
        else if (!strcmp(argv[i], "--sleeptest")) sleeps = YES;
        else if (!strcmp(argv[i], "--spacetest")) spaces = YES;
        else if (!strcmp(argv[i], "--foldertest")) folderTest = YES;
        else if (!strcmp(argv[i], "--peektest")) peekTest = YES;
        else if (!strcmp(argv[i], "--spacespopovertest")) spacesPopTest = YES;
        else if (!strcmp(argv[i], "--unreadtest")) unreadTest = YES;
        else if (!strcmp(argv[i], "--pinawaytest")) pinAwayTest = YES;
        else if (!strcmp(argv[i], "--themetest")) themes = YES;
        else if (!strcmp(argv[i], "--themetypetest")) themeType = YES;
        else if (!strcmp(argv[i], "--deletespacetest")) deleteSpace = YES;
        else if (!strcmp(argv[i], "--pickfolderstest")) pickFolders = YES;
        else if (!strcmp(argv[i], "--copylinktest")) copyLink = YES;
        else if (!strcmp(argv[i], "--minikeystest")) miniKeys = YES;
        else if (!strcmp(argv[i], "--paneltest")) panelKeys = YES;
        else if (!strcmp(argv[i], "--completetest")) completeTest = YES;
        else if (!strcmp(argv[i], "--anywheretest")) anywhereTest = YES;
        else if (!strcmp(argv[i], "--segtest")) segments = YES;
        else if (!strcmp(argv[i], "--appicontest")) appIcons = YES;
        else if (!strcmp(argv[i], "--settingstest")) settingsTest = YES;
        else if (!strcmp(argv[i], "--manytabstest")) manyTabsTest = YES;
        else if (!strcmp(argv[i], "--tabwidthtest")) tabWidthTest = YES;
        else if (!strcmp(argv[i], "--fullscreentest")) fullscreenTest = YES;
        else if (!strcmp(argv[i], "--cornertest")) cornerTest = YES;
        else if (!strcmp(argv[i], "--bookmarktest")) bookmarkTest = YES;
        else if (!strcmp(argv[i], "--privatetest")) privateTest = YES;
        else if (!strcmp(argv[i], "--overviewspacetest")) overviewSpaces = YES;
        else if (!strcmp(argv[i], "--historytest")) historyTest = YES;
        else if (!strcmp(argv[i], "--movetest")) moveTest = YES;
        else if (!strcmp(argv[i], "--devtest")) devTest = YES;
        else if (!strcmp(argv[i], "--sidetest")) sideTest = YES;
        else if (!strcmp(argv[i], "--griptest")) gripTest = YES;
        else if (!strcmp(argv[i], "--axtest")) axTest = YES;
        else if (!strcmp(argv[i], "--rewindtest")) rewindTest = YES;
        else if (!strcmp(argv[i], "--crashtest")) crashTest = YES;
        else if (!strcmp(argv[i], "--closetest")) closeTest = YES;
        else if (!strcmp(argv[i], "--edgetest")) edgeTest = YES;
        else if (!strcmp(argv[i], "--findtest")) findTest = YES;
        else if (!strcmp(argv[i], "--downloadtest")) downloadTest = YES;
        else if (!strcmp(argv[i], "--mediatest")) mediaTest = YES;
        else if (!strcmp(argv[i], "--passwordstest")) passwordsTest = YES;
        else if (!strcmp(argv[i], "--popuptest")) popupTest = YES;
        else if (!strcmp(argv[i], "--linktest")) linkTest = YES;
        else if (!strcmp(argv[i], "--pickertest")) pickerTest = YES;
        else if (!strcmp(argv[i], "--renametest")) renameTest = YES;
        else if (!strcmp(argv[i], "--loginstest")) loginsTest = YES;
        else if (!strcmp(argv[i], "--tourtest")) tourTest = YES;
      }
      NSApplication* app = NSApplication.sharedApplication;
      app.activationPolicy = onMain ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory;
      NSScreen* screen = onMain ? NSScreen.mainScreen : BenchScreen();
      if (!screen) {
        fprintf(stderr, "test_host: no Tsubasa Bench display (spike/tools/bench-display.sh start), and no --main\n");
        return 1;
      }
      NSString* error = nil;
      // TSUBASA_TEST_WIDTH=points: a narrower window.
      const NSSize size = NSMakeSize(std::min<CGFloat>(getenv("TSUBASA_TEST_WIDTH") ? atof(getenv("TSUBASA_TEST_WIDTH")) : 1440, screen.visibleFrame.size.width),
                                     std::min<CGFloat>(900, screen.visibleFrame.size.height));
      if (!dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL)) {
        fprintf(stderr, "test_host: dlopen: %s\n", dlerror());
        return 1;
      }
      if (tourTest) return TourCheck(dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD), snap);
      TsubasaWindowController* tsubasa = [[NSClassFromString(@"TsubasaWindowController") alloc] initWithDylib:dylib
                                                                                    contentSize:size
                                                                                          error:&error];
      if (!tsubasa) {
        fprintf(stderr, "test_host: %s\n", error.UTF8String);
        return 1;
      }
      // TSUBASA_WHATS_NEW=1: the bar as after an update (What's New where Update goes).
      if (getenv("TSUBASA_WHATS_NEW")) {
        auto start = reinterpret_cast<void (*)()>(dlsym(dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD), "_Z19TsubasaStartUpdatesv"));
        if (start) start();
      }
      if (getenv("TSUBASA_CRASH_REPORTS")) {
        auto start = reinterpret_cast<void (*)()>(dlsym(dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD), "_Z24TsubasaStartCrashReportsv"));
        if (start) start();
      }
      TestDelegate* delegate = [[TestDelegate alloc] init];
      delegate.tsubasa = tsubasa;
      delegate.views = [NSMutableDictionary dictionary];
      delegate.asleep = [NSMutableSet set];
      tsubasa.delegate = delegate;
      // TSUBASA_STORE=path: Tsubasa's saved state (restored now, saved as it changes).
      if (const char* store = getenv("TSUBASA_STORE")) [tsubasa openStore:@(store)];
      NSArray<NSArray<NSString*>*>* tabs = @[
        @[ @"Pages as a Chrome browser’s tabs · Pull request #42", @"https://github.com/tsubasa/tsubasa/pull/42" ],
        @[ @"render_widget_host_view_mac.mm", @"https://source.chromium.org/chromium/src/+/main:content" ],
        @[ @"LayerHost · rune::embed", @"https://github.com/anomalyco/rune" ],
        @[ @"Hacker News", @"https://news.ycombinator.com/" ],
      ];
      for (NSUInteger i = 0; i < tabs.count; ++i) {
        const TsubasaTab id = 101 + i;
        NSView* v = FakePage(i, tabs[i][0]);
        delegate.views[@(id)] = v;
        [tsubasa addTab:id view:v append:YES active:i == 0];
        [tsubasa setTab:id partition:0];  // the shared logins, as the browser would report
        [tsubasa updateTab:id title:tabs[i][0] url:tabs[i][1] loading:-1 audio:i == 3 ? 1 : 0];
      }
      [tsubasa setFavicon:[NSImage imageWithSystemSymbolName:@"globe" accessibilityDescription:nil] forTab:101];
      [tsubasa showOnScreen:screen];
      if (script) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: Chrome activates 103\n");
          [tsubasa tabActivated:103];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: new foreground tab 105, close 102\n");
          NSView* v = FakePage(5, @"A new tab");
          delegate.views[@(105)] = v;
          [tsubasa addTab:105 view:v append:NO active:YES];
          [tsubasa updateTab:105 title:@"A new tab" url:@"https://example.com/" loading:0.4 audio:0];
          [tsubasa removeTab:102];
        });
      }
      if (manyTabsTest && snap) {
        // Tab titles on, 24 tabs: the ones near the page in front keep their titles. Snapped with
        // the first page in front, then one in the middle.
        void* lib = dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
        auto set = reinterpret_cast<void (*)(void*, uint32_t, uint32_t)>(dlsym(lib, "tsubasa_core_set"));
        if (set) set([tsubasa core], 17, 1);
        NSArray* names = @[ @"GitHub", @"Midjourney", @"ChatGPT", @"YouTube", @"Hacker News", @"Figma", @"Linear", @"Notion",
                            @"Gmail", @"Calendar", @"Maps", @"Wikipedia", @"Reddit", @"Stack Overflow", @"MDN", @"crates.io",
                            @"npm", @"Spotify", @"Amazon", @"Docs", @"Sheets", @"Drive", @"Slack", @"X" ];
        const NSUInteger count = getenv("TSUBASA_TEST_TABS") ? strtoul(getenv("TSUBASA_TEST_TABS"), nullptr, 10) : names.count;
        for (NSUInteger i = 0; i < std::min<NSUInteger>(count, names.count); ++i) {
          const TsubasaTab id = 400 + i;
          NSView* v = FakePage(i, names[i]);
          delegate.views[@(id)] = v;
          [tsubasa addTab:id view:v append:YES active:NO];
          [tsubasa setTab:id partition:0];
          [tsubasa updateTab:id title:[names[i] stringByAppendingString:@" — a page with a longer title"]
                         url:[NSString stringWithFormat:@"https://site%lu.example/", (unsigned long)i] loading:-1 audio:0];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: many tabs snap=%d\n", SnapWindow(tsubasa.window, [snap stringByAppendingString:@"-first.png"]));
          [tsubasa tabActivated:400 + std::min<NSUInteger>(count, names.count) / 2];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3000 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: many tabs middle snap=%d\n", SnapWindow(tsubasa.window, [snap stringByAppendingString:@"-middle.png"]));
          [NSApp terminate:nil];
        });
      }
      if (fullscreenTest && snap) {
        // A page goes full screen (Chrome says which): it alone fills the window, over the bar and
        // the strip; back, it's in its column again and the bar shows.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        NSWindow* w = tsubasa.window;
        auto report = ^(const char* when) {
          NSView* page = delegate.views[@(102)];
          NSView* root = w.contentView;
          const NSRect r = [page convertRect:page.bounds toView:nil];
          NSView* top = root.subviews.lastObject;
          fprintf(stderr, "test_host: fullscreen %s: page %s window %s fills %d on top %d\n", when, NSStringFromRect(r).UTF8String,
                  NSStringFromRect(root.bounds).UTF8String, NSEqualRects(NSIntegralRect(r), NSIntegralRect([root convertRect:root.bounds toView:nil])),
                  [page isDescendantOf:top]);
        };
        at(1.2, ^{ [tsubasa setFullscreenTab:102]; });
        at(1.8, ^{ report("on"); SnapWindow(w, [snap stringByAppendingString:@"-on.png"]); [tsubasa setFullscreenTab:0]; });
        at(2.6, ^{ report("off"); SnapWindow(w, [snap stringByAppendingString:@"-off.png"]); [NSApp terminate:nil]; });
      }
      if (cornerTest && snap) {
        // Concentric corners: the pages' and the bar's radii nest inside the window's. Then the lens
        // under the page in front glides from the first tab to the last: mid-way it's stretched
        // between them, then it settles on the last one's tab. Then concentric off: squircles of their own radius.
        void* lib = dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
        auto set = reinterpret_cast<void (*)(void*, uint32_t, uint32_t)>(dlsym(lib, "tsubasa_core_set"));
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        NSWindow* w = tsubasa.window;
        auto report = ^(const char* when, TsubasaTab front) {
          const NSRect lens = [tsubasa tsubasaTestLens], item = [tsubasa tsubasaTestDockItem:front];
          NSView* column = [tsubasa columnOf:101];
          fprintf(stderr, "test_host: corners %s: %s column %.1f lens %s tab %s on-tab %d\n", when, [tsubasa tsubasaTestCorners].UTF8String,
                  column.layer.cornerRadius, NSStringFromRect(lens).UTF8String, NSStringFromRect(item).UTF8String,
                  std::abs(NSMinX(lens) - NSMinX(item)) < 0.6 && std::abs(NSMaxX(lens) - NSMaxX(item)) < 0.6);
        };
        at(0.8, ^{
          set([tsubasa core], 1, 2);
          [tsubasa tsubasaTestScroll:0];  // as Settings does: the window shows the change
        });
        at(1.5, ^{
          report("concentric", 101);
          SnapWindow(w, [snap stringByAppendingString:@"-concentric.png"]);
          [tsubasa tabActivated:104];
        });
        at(1.62, ^{
          report("gliding", 104);
          SnapWindow(w, [snap stringByAppendingString:@"-glide.png"]);
        });
        at(2.6, ^{
          report("settled", 104);
          SnapWindow(w, [snap stringByAppendingString:@"-settled.png"]);
          [tsubasa tabActivated:102];
        });
        at(3.6, ^{
          report("back", 102);
          set([tsubasa core], 20, 0);
          [tsubasa tsubasaTestScroll:0];
        });
        at(4.3, ^{
          report("squircle", 102);
          SnapWindow(w, [snap stringByAppendingString:@"-squircle.png"]);
          [tsubasa tsubasaTestSiteCard:102];
        });
        at(5.0, ^{
          // The site card's popover: its own window, over the page.
          for (NSWindow* x in NSApp.windows) {
            if (x != w && x.visible && [NSStringFromClass(x.class) containsString:@"Popover"]) {
              fprintf(stderr, "test_host: site card %s snap %d\n", NSStringFromSize(x.frame.size).UTF8String,
                      SnapWindow(x, [snap stringByAppendingString:@"-sitecard.png"]));
            }
          }
          [NSApp terminate:nil];
        });
      }
      if (tabWidthTest && snap) {
        // Tab titles on, four pages, the third in front: each tab's width is its title's. The page
        // in front changes title (a site's own page to page, as YouTube's does without loading):
        // its tab follows, and the others keep their titles where there's room.
        void* lib = dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
        auto set = reinterpret_cast<void (*)(void*, uint32_t, uint32_t)>(dlsym(lib, "tsubasa_core_set"));
        if (set) set([tsubasa core], 17, 1);
        // TSUBASA_TEST_AI=1: Apple Intelligence's short titles too (the person's setting).
        if (set && getenv("TSUBASA_TEST_AI")) set([tsubasa core], 18, 1);
        for (TsubasaTab t = 101; t <= 104; ++t) [tsubasa removeTab:t];
        NSArray<NSArray<NSString*>*>* four = @[
          @[ @"Evening radio mix", @"https://music.youtube.com/playlist" ], @[ @"(1) Facebook", @"https://www.facebook.com/" ],
          @[ @"A rather long video title that goes on and on - YouTube", @"https://www.youtube.com/" ],
          @[ @"Home / X", @"https://x.com/home" ]
        ];
        for (NSUInteger i = 0; i < four.count; ++i) {
          const TsubasaTab id = 600 + i;
          NSView* v = FakePage(i, four[i][0]);
          delegate.views[@(id)] = v;
          [tsubasa addTab:id view:v append:YES active:i == (getenv("TSUBASA_TEST_FRONT") ? 3u : 2u)];
          [tsubasa setTab:id partition:0];
          [tsubasa updateTab:id title:four[i][0] url:four[i][1] loading:-1 audio:0];
        }
        // Pinned, as the person's are (TSUBASA_TEST_UNPINNED=1: not).
        auto pageDo = reinterpret_cast<void (*)(void*, uint64_t, uint32_t)>(dlsym(lib, "tsubasa_core_page_do"));
        if (pageDo && !getenv("TSUBASA_TEST_UNPINNED")) {
          for (TsubasaTab t = 600; t < 604; ++t) pageDo([tsubasa core], t, 0);
        }
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto widths = ^(const char* when) {
          fprintf(stderr, "test_host: tab widths %s:", when);
          for (TsubasaTab t = 600; t < 605; ++t) {
            const NSRect r = [tsubasa tsubasaTestDockItem:t];
            fprintf(stderr, " %.0f@%.0f", r.size.width, r.origin.x);
          }
          fprintf(stderr, "\n");
        };
        // Something plays (the player takes room left of the tabs).
        at(0.5, ^{
          [tsubasa setTab:600 media:@{@"title" : @"Evening radio mix — a long song title by an artist", @"artist" : @"Various artists",
                                     @"source" : @"music.youtube.com", @"playing" : @YES, @"muted" : @NO, @"actions" : @7}];
        });
        at(1.5, ^{
          widths("long title");
          SnapWindow(tsubasa.window, [snap stringByAppendingString:@"-long.png"]);
          if (getenv("TSUBASA_TEST_STUCK_DRAG")) {
            // A tab dragged whose mouse-up never arrives (it went to something else).
            NSWindow* w = tsubasa.window;
            const NSRect r = [tsubasa tsubasaTestDockItem:601];
            const NSPoint a = NSMakePoint(NSMidX(r), NSMidY(r)), b = NSMakePoint(NSMidX(r) + 40, NSMidY(r));
            for (auto [type, p] : {std::pair{NSEventTypeLeftMouseDown, a}, std::pair{NSEventTypeLeftMouseDragged, b}}) {
              [w sendEvent:[NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                          windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
            }
          }
          [tsubasa updateTab:602 title:@"(27) YouTube" url:@"https://www.youtube.com/" loading:-1 audio:0];
          // A new page, as a link opens one.
          NSView* v = FakePage(4, @"Project");
          delegate.views[@(604)] = v;
          [tsubasa addTab:604 view:v append:YES active:NO];
          [tsubasa setTab:604 partition:0];
          [tsubasa updateTab:604 title:@"example/project" url:@"https://github.com/example/project" loading:-1 audio:0];
        });
        at(3.0, ^{
          widths("short title");
          SnapWindow(tsubasa.window, [snap stringByAppendingString:@"-short.png"]);
          [tsubasa tabActivated:603];
        });
        at(4.5, ^{
          widths("X in front");
          SnapWindow(tsubasa.window, [snap stringByAppendingString:@"-x.png"]);
          [NSApp terminate:nil];
        });
      }
      if (settingsTest && snap) {
        // Settings: General, This space, Boosts, About and Layout, snapped.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto snapSettings = ^(NSString* name) {
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa Settings"]) {
              fprintf(stderr, "test_host: settings %s snap=%d\n", name.UTF8String,
                      SnapWindow(x, [NSString stringWithFormat:@"%@-%@.png", snap, name]));
            }
          }
        };
        at(1.0, ^{ [tsubasa showSettings:2]; });
        at(2.0, ^{ snapSettings(@"general"); [tsubasa showSettings:0]; });
        at(3.0, ^{ snapSettings(@"space"); [tsubasa showSettings:4]; });
        at(4.0, ^{ snapSettings(@"boosts"); [tsubasa showSettings:5]; });
        at(5.0, ^{ snapSettings(@"about"); [tsubasa showSettings:1]; });
        at(6.0, ^{ snapSettings(@"layout"); [NSApp terminate:nil]; });
      }
      if (appIcons && snap) {
        // Settings › General › Look › App icon: snap the row, click Jade (by its button), check the
        // Dock's icon and snap it, snap the row again, then click Sky (the bundle's icon: none set).
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        NSWindow* (^settings)(void) = ^NSWindow* {
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa Settings"]) return x;
          }
          return nil;
        };
        NSButton* (^find)(NSView*, NSString*) = nil;
        __block __weak NSButton* (^findRef)(NSView*, NSString*);
        find = ^NSButton*(NSView* v, NSString* label) {
          if ([v isKindOfClass:NSButton.class] && [v.accessibilityLabel isEqualToString:label]) return (NSButton*)v;
          for (NSView* sub in v.subviews) {
            if (NSButton* b = findRef(sub, label)) return b;
          }
          return nil;
        };
        findRef = find;
        void (^bottom)(void) = ^{
          NSButton* b = find(settings().contentView, @"Sky app icon");
          [b scrollRectToVisible:NSInsetRect(b.bounds, 0, -40)];
        };
        at(1.0, ^{ [tsubasa showSettings:2]; });  // General
        at(1.8, ^{
          bottom();
          fprintf(stderr, "test_host: icons before: dock %s, snap=%d\n", NSApp.applicationIconImage ? "set" : "bundle",
                  SnapWindow(settings(), [snap stringByAppendingString:@"-appicon-sky.png"]));
          [find(settings().contentView, @"Jade app icon") performClick:nil];
        });
        at(2.6, ^{
          bottom();
          NSImage* dock = NSApp.applicationIconImage;
          fprintf(stderr, "test_host: icons jade: dock %s %.0fx%.0f, snap=%d\n", dock ? "set" : "bundle", dock.size.width, dock.size.height,
                  SnapWindow(settings(), [snap stringByAppendingString:@"-appicon-jade.png"]));
          if (dock) {
            NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:[dock CGImageForProposedRect:nil context:nil hints:nil]];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[snap stringByAppendingString:@"-dock.png"] atomically:YES];
          }
          [find(settings().contentView, @"Sky app icon") performClick:nil];
        });
        at(3.2, ^{
          fprintf(stderr, "test_host: icons back: dock %s\n", NSApp.applicationIconImage ? "set" : "bundle");
          [NSApp terminate:nil];
        });
      } else if (segments && snap) {
        // The glass segmented choices: the Layout popover, then Settings › Layout.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        at(1.0, ^{ [tsubasa tsubasaTestPopover:10]; });
        at(1.8, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) {
              fprintf(stderr, "test_host: popover layout snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-layout.png"]));
            }
          }
          [tsubasa tsubasaTestPopover:10];
          [tsubasa showSettings:1];
        });
        at(2.8, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa Settings"]) fprintf(stderr, "test_host: settings snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-settings.png"]));
          }
          [NSApp terminate:nil];
        });
      } else if (overviewSpaces && snap) {
        // A second space with two pages; back to the first; Overview; ⌃2 (snap mid-move and after:
        // only Second's pages, its label); ⌃1 back; Esc.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.5, ^{
          key(@"\x1b", 53, 0);
          for (TsubasaTab t : {201, 202}) {
            NSView* v = FakePage(t - 196, [NSString stringWithFormat:@"Second space page %llu", t]);
            delegate.views[@(t)] = v;
            [tsubasa addTab:t view:v append:YES active:t == 201];
            [tsubasa updateTab:t title:[NSString stringWithFormat:@"Second %llu", t] url:@"https://second.example/" loading:-1 audio:0];
          }
        });
        at(2.0, ^{ key(@"1", 18, NSEventModifierFlagControl); });
        at(2.6, ^{ key(@"o", 31, NSEventModifierFlagCommand | NSEventModifierFlagOption); });
        at(3.3, ^{ shot(@"1-overview"); key(@"2", 19, NSEventModifierFlagControl); });
        for (int i = 0; i < 6; ++i) at(3.36 + i * 0.04, ^{ shot([NSString stringWithFormat:@"2-mid%d", i]); });
        at(4.1, ^{ shot(@"3-second"); key(@"1", 18, NSEventModifierFlagControl); });
        at(4.9, ^{ shot(@"4-first"); key(@"\x1b", 53, 0); });
        at(5.6, ^{ shot(@"5-closed"); [NSApp terminate:nil]; });
      } else if (loginsTest && snap) {
        // Separate logins: a second space with its own logins. ⌘⇧⌥↓ asks first (a sheet): Cancel
        // keeps the page; Open moves it and it reopens with the space's storage. A new page there
        // opens with it. Turning it off reopens its pages with the shared storage.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        auto state = ^(NSString* when) {
          fprintf(stderr, "test_host: %s: space %u, order %s, focused %llu\n", when.UTF8String, [tsubasa tsubasaTestSpace],
                  [tsubasa tsubasaTestOrder].UTF8String, [tsubasa tsubasaTestFocused]);
        };
        auto answer = ^(NSModalResponse r, NSString* what) {
          NSWindow* sheet = w.attachedSheet;
          fprintf(stderr, "test_host: sheet %s: %s\n", sheet ? "shown" : "MISSING", what.UTF8String);
          if (sheet) [w endSheet:sheet returnCode:r];
        };
        const NSEventModifierFlags CSA = NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption;
        at(0.8, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.0, ^{ key(@"\x1b", 53, 0); key(@"1", 18, NSEventModifierFlagControl); [tsubasa tsubasaTestIsolate:1 on:YES]; });
        at(1.3, ^{ state(@"start"); key(@"\uf701", 125, CSA); });
        at(1.9, ^{ shot(@"1-ask"); answer(NSAlertSecondButtonReturn, @"cancel"); });
        at(2.2, ^{ state(@"after cancel"); key(@"\uf701", 125, CSA); });
        at(2.7, ^{ answer(NSAlertFirstButtonReturn, @"open"); });
        at(3.2, ^{ state(@"after open"); [delegate tsubasaOpenText:@"https://example.com/" intoTab:0 partition:0]; key(@"t", 17, NSEventModifierFlagCommand); });
        at(3.6, ^{ key(@"\x1b", 53, 0); [tsubasa tsubasaTestIsolate:1 on:NO]; });
        at(4.2, ^{ state(@"turned off"); [NSApp terminate:nil]; });
      } else if (renameTest && snap) {
        // Apple Intelligence names a download that finishes (the real on-device model): a camera
        // name from a travel page. The stand-in browser renames it; the downloads popover says
        // what it was. A download already done at start is left alone.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        __block NSMutableArray* list = [NSMutableArray arrayWithObject:@{
          @"id" : @2, @"name" : @"download (3).pdf", @"progress" : @1, @"state" : @1, @"detail" : @"1.2 MB",
          @"page" : @"Q3 2026 Earnings Report | Acme Corp Investors", @"url" : @"https://acme.example/q3.pdf"}];
        NSDictionary* photo = @{@"id" : @5, @"name" : @"IMG_20261124_0931.jpg", @"progress" : @0.5, @"state" : @0, @"detail" : @"",
                                @"page" : @"Kyoto autumn leaves – travel notes", @"url" : @"https://photos.example/kyoto/IMG_20261124_0931.jpg",
                                @"mime" : @"image/jpeg"};
        __weak TestDelegate* weakDelegate = delegate;
        delegate.onRename = ^(uint32_t download, NSString* name) {
          for (NSUInteger i = 0; i < list.count; ++i) {
            if ([list[i][@"id"] unsignedIntValue] == download) {
              NSMutableDictionary* m = [list[i] mutableCopy];
              m[@"name"] = name;
              list[i] = m;
            }
          }
          [weakDelegate.tsubasa setDownloads:list];
        };
        at(0.8, ^{ [tsubasa setDownloads:list]; });
        at(1.2, ^{
          [list insertObject:photo atIndex:0];
          [tsubasa setDownloads:list];
        });
        at(1.6, ^{
          NSMutableDictionary* done = [photo mutableCopy];
          done[@"state"] = @1;
          done[@"progress"] = @1;
          done[@"detail"] = @"2.4 MB";
          list[0] = done;
          [tsubasa setDownloads:list];
        });
        at(6.0, ^{
          [tsubasa tsubasaTestPopover:2];
        });
        at(7.0, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) {
              fprintf(stderr, "test_host: popover snap %d\n", SnapWindow(x, [snap stringByAppendingString:@"-downloads.png"]));
            }
          }
          for (NSDictionary* d in list) fprintf(stderr, "test_host: download %s\n", [d[@"name"] UTF8String]);
          [NSApp terminate:nil];
        });
      } else if (themeType && snap) {
        // ⌘T › New space, as the person does: the new space's theme popover comes up and ⌘T
        // waits. A whole name is typed into it, a slider is dragged and a colour preset clicked
        // (each once pulled the popover's contents out from under the next). Esc closes the
        // popover: then the empty space's ⌘T opens.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto keyTo = ^(NSWindow* x, NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [x sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:x.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto popoverWindow = ^NSWindow* {
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) return x;
          }
          return nil;
        };
        auto find = ^NSView*(NSWindow* x, NSString* cls, int nth) {
          NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:x.contentView];
          int seen = 0;
          while (stack.count) {
            NSView* v = stack.firstObject;
            [stack removeObjectAtIndex:0];
            if ([NSStringFromClass(v.class) isEqualToString:cls] && seen++ == nth) return v;
            [stack addObjectsFromArray:v.subviews];
          }
          return nil;
        };
        auto state = ^(NSString* when) {
          fprintf(stderr, "test_host: %s: spaces [%s] popover %d panel %d\n", when.UTF8String, tsubasa.tsubasaTestSpaceNames.UTF8String,
                  tsubasa.tsubasaTestPopoverShown, tsubasa.tsubasaTestPanelShown);
        };
        at(1.0, ^{ keyTo(w, @"t", 17, NSEventModifierFlagCommand); });
        at(1.4, ^{
          for (NSString* c in @[ @">", @"n", @"e", @"w", @" ", @"s", @"p", @"a", @"c", @"e" ]) keyTo(w, c, 0, 0);
        });
        at(1.8, ^{ keyTo(w, @"\r", 36, 0); });
        at(2.8, ^{
          state(@"after New space");
          NSWindow* x = popoverWindow();
          if (!x) return;
          // The name field drawn once (it once showed its text twice, offset: "Sp7ace 7").
          SnapWindow(x, [snap stringByAppendingString:@"-0-new.png"]);
          // The name is selected: typing replaces it, one letter at a time.
          int n = 0;
          for (NSString* c in @[ @"D", @"e", @"v", @"i", @"s", @"e" ]) {
            keyTo(x, c, 0, 0);
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            if (n++ == 0) SnapWindow(x, [snap stringByAppendingString:@"-1-letter.png"]);
          }
          SnapWindow(x, [snap stringByAppendingString:@"-2-typed.png"]);
          {
            // Each editable field in the popover, and the field editor: one name field only.
            NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:x.contentView];
            int fields = 0;
            while (stack.count) {
              NSView* v = stack.firstObject;
              [stack removeObjectAtIndex:0];
              if ([v isKindOfClass:NSTextField.class] && ((NSTextField*)v).editable) {
                ++fields;
                fprintf(stderr, "test_host: name field \"%s\" %s\n", ((NSTextField*)v).stringValue.UTF8String, NSStringFromRect([v convertRect:v.bounds toView:nil]).UTF8String);
              }
              if ([v isKindOfClass:NSTextView.class]) fprintf(stderr, "test_host: text view \"%s\" in %s\n", ((NSTextView*)v).string.UTF8String, NSStringFromClass(v.superview.superview.class).UTF8String);
              [stack addObjectsFromArray:v.subviews];
            }
            fprintf(stderr, "test_host: name fields %d\n", fields);
          }
        });
        at(3.4, ^{
          state(@"typed");
          NSWindow* x = popoverWindow();
          NSSlider* s = (NSSlider*)find(x, @"NSSlider", 0);
          fprintf(stderr, "test_host: field still there %d\n", find(x, @"NSTextField", 0) != nil && x.firstResponder != nil);
          // Two moves of the same slider, as a drag does: both must land.
          [s setDoubleValue:s.minValue];
          [NSApp sendAction:s.action to:s.target from:s];
          NSSlider* again = (NSSlider*)find(x, @"NSSlider", 0);
          [again setDoubleValue:again.maxValue];
          [NSApp sendAction:again.action to:again.target from:again];
          fprintf(stderr, "test_host: slider kept %d\n", again == s);
        });
        at(3.8, ^{
          NSWindow* x = popoverWindow();
          if (x) keyTo(x, @"\x1b", 53, 0);
        });
        at(4.4, ^{ state(@"after esc in the field"); [tsubasa tsubasaTestPopover:11]; });
        at(4.8, ^{ state(@"toggled off"); });
        at(5.6, ^{ state(@"settled"); [NSApp terminate:nil]; });
      } else if (deleteSpace && snap) {
        // Three spaces; the second gets the first's page and is deleted with its pages moved to
        // the third; then the third is deleted closing its pages.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto state = ^(NSString* when) {
          fprintf(stderr, "test_host: %s: spaces [%s]\n", when.UTF8String, tsubasa.tsubasaTestSpaceNames.UTF8String);
        };
        at(0.8, ^{ [tsubasa tsubasaTestNewSpace]; [tsubasa tsubasaTestNewSpace]; });
        at(1.2, ^{ state(@"start"); setenv("TSUBASA_TEST_DELETE_SPACE", "0", 1); [tsubasa tsubasaTestDeleteSpace:1]; });
        at(1.6, ^{ state(@"deleted 1, pages to 0"); [tsubasa tsubasaTestPopover:4]; });
        at(2.2, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) {
              fprintf(stderr, "test_host: spaces popover snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-spaces.png"]));
            }
          }
          setenv("TSUBASA_TEST_DELETE_SPACE", "close", 1);
          [tsubasa tsubasaTestDeleteSpace:0];
        });
        at(2.8, ^{ state(@"deleted 0, pages closed"); [tsubasa tsubasaTestDeleteSpace:0]; });
        at(3.2, ^{ state(@"the last can't go"); [NSApp terminate:nil]; });
      } else if (miniKeys) {
        // Keys in the mini window act on its page, not the strip's: ⌘⇧C copies its link, ⌘R / ⌘[
        // reload it and go back, the strip's ⌘⌥S does nothing, ⌘L opens the panel on its address
        // (in its own window), Esc closes that, ⌘W closes the page. The window stays hidden.
        setenv("TSUBASA_TEST_COPY", "1", 1);
        setenv("TSUBASA_TEST_MINI_HIDDEN", "1", 1);
        setenv("TSUBASA_ANYWHERE_TEST", "1", 1);
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        __block TsubasaTab mini = 0;
        __block NSWindow* miniWindow = nil;
        auto key = ^(NSWindow* w, NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          fprintf(stderr, "test_host: key %s%s%s%s in %s\n", (mods & NSEventModifierFlagCommand) ? "cmd-" : "", (mods & NSEventModifierFlagShift) ? "shift-" : "",
                  (mods & NSEventModifierFlagOption) ? "opt-" : "", code == 53 ? "esc" : chars.UTF8String, w.title.UTF8String);
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto clip = ^{
          return [[NSPasteboard pasteboardWithName:@"dev.tsubasa.test"] stringForType:NSPasteboardTypeString] ?: @"(none)";
        };
        const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
        at(1.0, ^{
          mini = tsubasa.tsubasaTestFocused;
          [tsubasa updateTab:mini title:@"A video" url:@"https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=AbCdEf&utm_source=share" loading:-1 audio:0];
          miniWindow = [tsubasa tsubasaTestMini:mini];
        });
        at(1.5, ^{
          miniWindow = [tsubasa tsubasaTestMini:0];
          const TsubasaTab strip = tsubasa.tsubasaTestFocused;
          fprintf(stderr, "test_host: mini page %llu, window %s, strip focus %llu\n", mini, miniWindow ? "yes" : "NO", strip);
          [tsubasa updateTab:strip title:@"Strip" url:@"https://strip.example/" loading:-1 audio:0];
        });
        at(1.8, ^{ key(miniWindow, @"c", 8, cmd | NSEventModifierFlagShift); });
        at(1.9, ^{ fprintf(stderr, "test_host: clipboard %s\n", clip().UTF8String); });
        at(2.0, ^{ key(miniWindow, @"r", 15, cmd); });
        at(2.1, ^{ key(miniWindow, @"[", 33, cmd); });
        at(2.2, ^{ key(miniWindow, @"s", 1, cmd | NSEventModifierFlagOption); });
        // A letter the page didn't take: Chrome hands it back to AppKit as the browser window's, and
        // AppKit gives it to the mini window again. Its page must get it once (it was typed twice).
        at(2.3, ^{
          TestKeyCounter* page = [[TestKeyCounter alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)];
          [miniWindow.contentView addSubview:page];
          [miniWindow makeFirstResponder:page];
          TestChromeWindow* chrome = [[TestChromeWindow alloc] initWithContentRect:NSMakeRect(-9000, -9000, 10, 10)
                                                                         styleMask:NSWindowStyleMaskBorderless
                                                                           backing:NSBackingStoreBuffered
                                                                             defer:NO];
          chrome.releasedWhenClosed = NO;
          chrome.dispatcher = [TestDispatcher new];
          key(miniWindow, @"a", 0, 0);
          chrome.dispatcher.redispatching = YES;
          NSEvent* back = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                          timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:chrome.windowNumber context:nil
                                         characters:@"a" charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0];
          [miniWindow sendEvent:back];
          [miniWindow performKeyEquivalent:back];
          chrome.dispatcher.redispatching = NO;
          fprintf(stderr, "test_host: typed a, page got %d, handed back to the browser window %d\n", page.keys, chrome.keysBack);
          [page removeFromSuperview];
          [chrome close];
        });
        at(2.4, ^{ fprintf(stderr, "test_host: strip focus %llu, pages %u\n", tsubasa.tsubasaTestFocused, tsubasa.tsubasaTestPageCount); });
        // ⌘F: the header's find bar; typing finds in the mini page; ⌘G / ⇧⌘G step; Esc closes.
        auto field = ^NSTextField*(void) {
          NSResponder* r = miniWindow.firstResponder;
          if ([r isKindOfClass:NSTextView.class]) r = (NSResponder*)static_cast<NSTextView*>(r).delegate;
          return [r isKindOfClass:NSTextField.class] ? static_cast<NSTextField*>(r) : nil;
        };
        auto picture = ^(NSString* name) {
          if (!snap) return;
          NSView* v = miniWindow.contentView;
          NSBitmapImageRep* rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
          [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
          [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithFormat:@"%@-%@.png", snap, name] atomically:YES];
        };
        at(2.45, ^{ key(miniWindow, @"f", 3, cmd); });
        at(2.6, ^{
          NSTextField* f = field();
          fprintf(stderr, "test_host: find field has the keyboard %d\n", f != nil);
          f.stringValue = @"ab";
          [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:f];
        });
        at(2.75, ^{ key(miniWindow, @"g", 5, cmd); });
        at(2.85, ^{ key(miniWindow, @"g", 5, cmd | NSEventModifierFlagShift); });
        at(3.0, ^{ picture(@"find"); });
        at(3.05, ^{ key(miniWindow, @"\x1b", 53, 0); });
        at(3.2, ^{ fprintf(stderr, "test_host: after esc, find field has the keyboard %d\n", field() != nil); });
        // Reopened: the last search again.
        at(3.3, ^{ key(miniWindow, @"f", 3, cmd); });
        at(3.45, ^{ fprintf(stderr, "test_host: reopened with \"%s\"\n", field().stringValue.UTF8String); key(miniWindow, @"\x1b", 53, 0); });
        at(3.6, ^{ key(miniWindow, @"l", 37, cmd); });
        at(4.0, ^{
          NSWindow* panelWindow = nil;
          for (NSWindow* w in NSApp.windows) {
            if ([w.title isEqualToString:@"Tsubasa search"] && w.visible) panelWindow = w;
          }
          fprintf(stderr, "test_host: panel shown %d, in its own window %d\n", tsubasa.tsubasaTestPanelShown, panelWindow != nil);
          if (panelWindow) key(panelWindow, @"\x1b", 53, 0);
        });
        at(4.5, ^{ fprintf(stderr, "test_host: after esc, panel shown %d\n", tsubasa.tsubasaTestPanelShown); });
        at(4.6, ^{ key(miniWindow, @"w", 13, cmd); });
        at(5.6, ^{
          fprintf(stderr, "test_host: mini window after close %s\n", [tsubasa tsubasaTestMini:0] ? "still there" : "gone");
          [NSApp terminate:nil];
        });
      } else if (copyLink && snap) {
        // ⌘⇧C on a page whose link has trackers: the clean link on the (test) pasteboard, and the
        // grip as a toast; then a link with none.
        setenv("TSUBASA_TEST_COPY", "1", 1);
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        const NSEventModifierFlags cs = NSEventModifierFlagCommand | NSEventModifierFlagShift;
        auto clip = ^{
          return [[NSPasteboard pasteboardWithName:@"dev.tsubasa.test"] stringForType:NSPasteboardTypeString] ?: @"(none)";
        };
        at(1.0, ^{
          [tsubasa updateTab:tsubasa.tsubasaTestFocused title:@"A video"
                         url:@"https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=AbCdEf&utm_source=share&t=42" loading:-1 audio:0];
        });
        at(1.4, ^{ key(@"C", 8, cs); });
        at(1.75, ^{ shot(@"1-toast"); fprintf(stderr, "test_host: clipboard %s\n", clip().UTF8String); });
        at(3.6, ^{
          shot(@"2-settled");
          [tsubasa updateTab:tsubasa.tsubasaTestFocused title:@"Plain" url:@"https://example.com/a?id=7" loading:-1 audio:0];
        });
        at(3.9, ^{ key(@"C", 8, cs); });
        at(4.25, ^{ shot(@"3-plain"); fprintf(stderr, "test_host: clipboard %s\n", clip().UTF8String); });
        // ⌘T with a link "copied" (TSUBASA_TEST_CLIPBOARD): its first row; ↵ opens it.
        at(4.4, ^{
          setenv("TSUBASA_TEST_CLIPBOARD", "https://news.example.org/story/42", 1);
          fprintf(stderr, "test_host: pages before %u\n", [tsubasa tsubasaTestPageCount]);
          key(@"t", 17, NSEventModifierFlagCommand);
        });
        at(5.0, ^{ shot(@"4-panel"); key(@"\r", 36, 0); });
        at(5.6, ^{ fprintf(stderr, "test_host: pages after %u\n", [tsubasa tsubasaTestPageCount]); [NSApp terminate:nil]; });
      } else if (pickFolders && snap) {
        // Folders in the file picker (TSUBASA_FILES_DIR has a folder "Photos" and files): the
        // folder's path typed lists it (folders first); ↵ goes into Photos; ← comes back out with
        // Photos selected; ↓ ↵ picks the first file.
        NSWindow* w = tsubasa.window;
        NSString* dir = @(getenv("TSUBASA_FILES_DIR") ?: "/tmp");
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{
          [tsubasa pickFilesWithExtensions:@[] multiple:NO title:nil done:^(NSArray<NSURL*>* files, BOOL system) {
            fprintf(stderr, "test_host: picked [%s] system=%d\n", files.firstObject.path.UTF8String, system);
          }];
        });
        at(1.5, ^{
          shot(@"1-places");
          NSString* typed = [dir stringByAppendingString:@"/"];
          for (NSUInteger i = 0; i < typed.length; ++i) key([typed substringWithRange:NSMakeRange(i, 1)], 0, 0);
        });
        at(2.0, ^{ shot(@"2-typed-path"); key(@"\r", 36, 0); });
        at(2.5, ^{ shot(@"3-in-photos"); key(@"\uf702", 123, 0); });
        at(3.0, ^{ shot(@"4-back-out"); key(@"\uf701", 125, 0); key(@"\r", 36, 0); });
        at(3.6, ^{ [NSApp terminate:nil]; });
      } else if (pickerTest && snap) {
        // A page asks for images (several): only .png and .jpg are listed, newest first; ⇥ checks
        // two, ↵ opens them. Then any file: typing filters, ⌘↵ asks for the system's panel. Then
        // esc cancels. Files: TSUBASA_FILES_DIR (set by the caller).
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        auto report = ^(NSString* which) {
          return ^(NSArray<NSURL*>* files, BOOL system) {
            NSMutableArray* names = [NSMutableArray array];
            for (NSURL* u in files) [names addObject:u.lastPathComponent];
            fprintf(stderr, "test_host: %s picked [%s] system=%d%s\n", which.UTF8String, [names componentsJoinedByString:@", "].UTF8String,
                    system, files ? "" : " (none)");
          };
        };
        at(1.0, ^{
          [tsubasa pickFilesWithExtensions:@[ @"png", @"jpg", @".JPEG" ] multiple:YES title:@"Choose images for example.com" done:report(@"images")];
        });
        at(1.6, ^{ shot(@"1-images"); key(@"\t", 48, 0); key(@"\uf701", 125, 0); key(@"\t", 48, 0); });
        at(2.0, ^{ shot(@"2-checked"); key(@"\r", 36, 0); });
        at(2.6, ^{ [tsubasa pickFilesWithExtensions:@[] multiple:NO title:nil done:report(@"any")]; });
        at(3.1, ^{ key(@"r", 15, 0); key(@"e", 14, 0); key(@"p", 35, 0); });
        at(3.5, ^{ shot(@"3-typed"); key(@"\r", 36, NSEventModifierFlagCommand); });
        at(4.0, ^{ [tsubasa pickFilesWithExtensions:@[ @"pdf" ] multiple:NO title:nil done:report(@"cancelled")]; });
        at(4.5, ^{ key(@"\x1b", 53, 0); });
        at(5.0, ^{ shot(@"4-closed"); [NSApp terminate:nil]; });
      } else if (linkTest && snap) {
        // A rule (*.figma.com → Second): a Figma link opened in front goes to Second and Tsubasa
        // follows; another site stays. The page menu offers "Always open ‹site› in"; Settings ›
        // Spaces lists the rule.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto state = ^(NSString* when) {
          fprintf(stderr, "test_host: %s: space %u, order %s, focused %llu\n", when.UTF8String, [tsubasa tsubasaTestSpace],
                  [tsubasa tsubasaTestOrder].UTF8String, [tsubasa tsubasaTestFocused]);
        };
        at(0.8, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.0, ^{ key(@"\x1b", 53, 0); key(@"1", 18, NSEventModifierFlagControl); });
        at(1.3, ^{
          fprintf(stderr, "test_host: rule %u, bad %u\n", [tsubasa tsubasaTestLinkRule:@"*.figma.com" space:1],
                  [tsubasa tsubasaTestLinkRule:@"not a site" space:1]);
          state(@"start");
          [delegate tsubasaOpenText:@"https://www.figma.com/file/abc" intoTab:0];
        });
        at(1.8, ^{ state(@"after a figma link"); key(@"1", 18, NSEventModifierFlagControl); });
        at(2.2, ^{ [delegate tsubasaOpenText:@"https://example.com/" intoTab:0]; });
        at(2.6, ^{
          state(@"after another site");
          fprintf(stderr, "test_host: menu of 201: %s\n", [tsubasa tsubasaTestPageMenu:201].UTF8String);
          [tsubasa showSettings:0];
        });
        at(3.4, ^{
          for (NSWindow* x in NSApp.windows) {
            if (x == w || !x.visible) continue;
            NSMutableArray<NSView*>* views = [NSMutableArray arrayWithObject:x.contentView];
            for (NSUInteger k = 0; k < views.count; ++k) {
              if ([views[k] isKindOfClass:NSSearchField.class]) {
                NSSearchField* f = static_cast<NSSearchField*>(views[k]);
                f.stringValue = @"link";
                [f.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:f]];
              }
              [views addObjectsFromArray:views[k].subviews];
            }
          }
        });
        at(4.2, ^{
          for (NSWindow* x in NSApp.windows) {
            if (x != w && x.visible && x.contentView.frame.size.width > 400) {
              [x displayIfNeeded];
              fprintf(stderr, "test_host: settings snap %d\n", SnapWindow(x, [snap stringByAppendingString:@"-settings.png"]));
            }
          }
          [NSApp terminate:nil];
        });
      } else if (popupTest && snap) {
        // An extension's popup (a stand-in page view): under its pinned button, away from the bar;
        // it grows when it asks to; esc closes it and tells the browser; the browser closing one
        // doesn't come back as Tsubasa's.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto frame = ^(NSString* when) {
          const NSRect f = [tsubasa tsubasaTestExtensionPopup];
          fprintf(stderr, "test_host: popup %s: %.0f,%.0f %.0fx%.0f (window %.0f,%.0f %.0fx%.0f)\n", when.UTF8String, f.origin.x,
                  f.origin.y, f.size.width, f.size.height, w.frame.origin.x, w.frame.origin.y, w.frame.size.width, w.frame.size.height);
        };
        NSView* (^page)(void) = ^NSView* {
          NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 200)];
          v.wantsLayer = YES;
          v.layer.backgroundColor = [NSColor systemTealColor].CGColor;
          return v;
        };
        at(0.6, ^{
          [tsubasa setExtensions:@[ @{@"id" : @"pejdijmoenmkgeppbflobdenhhabjlaj", @"name" : @"iCloud Passwords", @"pinned" : @YES} ]];
        });
        at(1.2, ^{ [tsubasa showExtensionPopup:page() size:NSMakeSize(300, 200) extension:@"pejdijmoenmkgeppbflobdenhhabjlaj"]; });
        at(1.8, ^{ frame(@"shown"); [tsubasa setExtensionPopupSize:NSMakeSize(340, 380)]; });
        at(2.5, ^{
          frame(@"grown");
          for (NSWindow* x in NSApp.windows) {
            if (x != w && x.visible && [NSStringFromClass(x.class) containsString:@"Popover"]) {
              fprintf(stderr, "test_host: popup snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-popup.png"]));
            }
          }
          fprintf(stderr, "test_host: bar snap=%d\n", [tsubasa snapshotTo:[snap stringByAppendingString:@"-bar.png"]]);
        });
        // A click elsewhere: Tsubasa closes it and tells the browser.
        at(2.8, ^{ [tsubasa tsubasaTestDismissExtensionPopup]; });
        at(3.4, ^{ frame(@"after a click elsewhere"); });
        // The browser closes one (window.close()): no word back.
        at(3.6, ^{ [tsubasa showExtensionPopup:page() size:NSMakeSize(260, 160) extension:@"unpinned.extension"]; });
        at(4.2, ^{ frame(@"from the extensions button"); [tsubasa closeExtensionPopup]; });
        at(4.8, ^{ frame(@"after the browser closed it"); [NSApp terminate:nil]; });
      } else if (passwordsTest && snap) {
        // Settings › Passwords as the browser's word changes: not set up (Set Up…), another app's
        // helper in the way (Show in Finder), ready (Open Passwords); then ⌘T › Fill Password
        // asks the browser to fill (action 2) once it's ready.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto snapSettings = ^(NSString* name) {
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa Settings"]) {
              fprintf(stderr, "test_host: settings %s snap=%d\n", name.UTF8String,
                      SnapWindow(x, [NSString stringWithFormat:@"%@-%@.png", snap, name]));
            }
          }
        };
        NSString* chrome = [NSHomeDirectory() stringByAppendingPathComponent:
                                                  @"Library/Application Support/Google/Chrome/NativeMessagingHosts/"
                                                  @"com.apple.passwordmanager.json"];
        at(0.8, ^{
          [tsubasa setApplePasswords:@{@"installed" : @NO, @"enabled" : @NO, @"host" : @"apple"}];
          [tsubasa showSettings:3];
        });
        at(1.6, ^{ snapSettings(@"1-setup"); });
        at(1.8, ^{
          [tsubasa setApplePasswords:@{
            @"installed" : @YES, @"enabled" : @YES, @"host" : @"other", @"manifest" : chrome,
            @"program" : @"/Users/someone/Library/Application Support/DiaPatches/bin/diapatch"
          }];
        });
        at(2.4, ^{ snapSettings(@"2-blocked"); });
        at(2.6, ^{
          [tsubasa setApplePasswords:@{@"installed" : @YES, @"enabled" : @YES, @"host" : @"apple"}];
        });
        at(3.2, ^{
          snapSettings(@"3-ready");
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa Settings"]) [x close];
          }
          [w makeKeyAndOrderFront:nil];
          key(@"t", 17, NSEventModifierFlagCommand);
        });
        at(3.6, ^{
          for (NSString* c in @[ @">", @"f", @"i", @"l", @"l", @" ", @"p", @"a", @"s", @"s" ]) key(c, 0, 0);
        });
        at(4.0, ^{ key(@"\r", 36, 0); });
        at(4.6, ^{ [NSApp terminate:nil]; });
      } else if (mediaTest && snap) {
        // The player: a page plays (artwork, title, artist, next); a second starts and goes on top
        // ("+1"); its pause button pauses it; right-click mutes it; the pointer over the pill fans
        // the other out under it; leaving folds it back; both stop: the pill goes.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto mouse = ^(NSEventType t, NSPoint p) {
          [w sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1
                                          pressure:t == NSEventTypeLeftMouseUp || t == NSEventTypeMouseMoved ? 0 : 1]];
        };
        auto shot = ^(NSString* name) {
          const NSRect p = [tsubasa tsubasaTestPlayer];
          fprintf(stderr, "test_host: snap %s %d (player %.0f,%.0f %.0fx%.0f)\n", name.UTF8String,
                  [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]], p.origin.x, p.origin.y,
                  p.size.width, p.size.height);
        };
        NSImage* art = [NSImage imageWithSize:NSMakeSize(96, 96) flipped:NO drawingHandler:^BOOL(NSRect r) {
          [[[NSGradient alloc] initWithStartingColor:[NSColor systemPinkColor] endingColor:[NSColor systemIndigoColor]]
              drawInRect:r angle:45];
          return YES;
        }];
        delegate.media = [NSMutableDictionary dictionary];
        auto play = ^(TsubasaTab tab, NSDictionary* m) {
          delegate.media[@(tab)] = m;
          [tsubasa setTab:tab media:m];
        };
        at(0.8, ^{
          play(102, @{@"title" : @"Halftone (Live at the Print Shop)", @"artist" : @"Dot Matrix", @"source" : @"music.example",
                      @"playing" : @YES, @"muted" : @NO, @"actions" : @7, @"artwork" : art});
        });
        at(1.3, ^{ shot(@"1-one"); });
        at(1.5, ^{
          play(103, @{@"title" : @"Lecture 4: Ordered dithering", @"artist" : @"", @"source" : @"youtube.com",
                      @"playing" : @YES, @"muted" : @NO, @"actions" : @51, @"volume" : @0.6});
        });
        at(2.0, ^{ shot(@"2-two"); });
        // Pause: the newest's play/pause button, at the pill's right end (it has no next).
        at(2.2, ^{
          const NSRect p = [tsubasa tsubasaTestPlayer];
          const NSPoint b = NSMakePoint(NSMaxX(p) - 18, NSMidY(p));
          mouse(NSEventTypeLeftMouseDown, b);
          mouse(NSEventTypeLeftMouseUp, b);
        });
        at(2.6, ^{ shot(@"3-paused"); });
        at(2.8, ^{
          const NSRect p = [tsubasa tsubasaTestPlayer];
          const NSPoint b = NSMakePoint(NSMinX(p) + 30, NSMidY(p));
          mouse(NSEventTypeRightMouseDown, b);
          mouse(NSEventTypeRightMouseUp, b);
        });
        at(3.2, ^{ shot(@"4-muted"); });
        at(3.4, ^{
          const NSRect p = [tsubasa tsubasaTestPlayer];
          mouse(NSEventTypeMouseMoved, NSMakePoint(NSMinX(p) + 60, NSMidY(p)));
        });
        at(3.9, ^{
          const NSRect c = [tsubasa tsubasaTestPlayerCard];
          fprintf(stderr, "test_host: card %.0f,%.0f %.0fx%.0f\n", c.origin.x, c.origin.y, c.size.width, c.size.height);
          shot(@"5-card");
        });
        // The card's back button (this page has no previous track: back 10 s). The card grows up
        // from the pill (the bar is at the bottom here), so its controls are along its top.
        at(4.0, ^{
          const NSRect c = [tsubasa tsubasaTestPlayerCard];
          const NSPoint b = NSMakePoint(NSMinX(c) + 8 + 16, NSMaxY(c) - 8 - 18);
          mouse(NSEventTypeMouseMoved, b);
          mouse(NSEventTypeLeftMouseDown, b);
          mouse(NSEventTypeLeftMouseUp, b);
        });
        at(4.1, ^{ mouse(NSEventTypeMouseMoved, NSMakePoint(NSMidX(w.contentView.bounds), NSMidY(w.contentView.bounds))); });
        at(4.8, ^{ shot(@"6-folded"); });
        at(5.0, ^{
          [tsubasa setTab:102 media:nil];
          [tsubasa setTab:103 media:nil];
        });
        at(5.4, ^{ shot(@"7-gone"); [NSApp terminate:nil]; });
      } else if (downloadTest && snap) {
        // Downloads there at start don't fly; a new one does: its icon from the focused page into
        // the downloads button (snapped on the way and as the button bumps).
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        NSDictionary* old = @{@"id" : @2, @"name" : @"Tsubasa design v2.pdf", @"progress" : @1, @"state" : @1, @"detail" : @""};
        at(0.8, ^{ [tsubasa setDownloads:@[ old ]]; });
        at(1.2, ^{ shot(@"0-before"); });
        at(1.5, ^{
          [tsubasa setDownloads:@[ @{@"id" : @3, @"name" : @"Sunset over Kyoto.jpg", @"progress" : @0.1, @"state" : @0, @"detail" : @""}, old ]];
        });
        at(1.62, ^{ shot(@"1-start"); });
        at(1.85, ^{ shot(@"2-arc"); });
        at(2.12, ^{ shot(@"3-landing"); });
        at(2.32, ^{ shot(@"4-bump"); });
        at(3.0, ^{ shot(@"5-after"); [NSApp terminate:nil]; });
      } else if (findTest && snap) {
        // ⌘F opens the focused page's grip into a find bar; typing searches ("1 of 12"); ↵ and
        // ⌘G step on, ⇧⌘G back; "zz" finds nothing; esc closes it; ⌘F again comes back with the
        // last search.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        auto responder = ^(NSString* when) {
          NSResponder* r = w.firstResponder;
          fprintf(stderr, "test_host: %s: first responder %s\n", when.UTF8String, NSStringFromClass(r.class).UTF8String);
        };
        at(1.0, ^{ key(@"f", 3, NSEventModifierFlagCommand); });
        at(1.5, ^{ responder(@"after ⌘F"); key(@"t", 17, 0); key(@"a", 0, 0); key(@"b", 11, 0); });
        at(1.9, ^{ shot(@"1-found"); key(@"\r", 36, 0); });
        at(2.1, ^{ key(@"g", 5, NSEventModifierFlagCommand); });
        at(2.3, ^{ key(@"g", 5, NSEventModifierFlagCommand | NSEventModifierFlagShift); });
        at(2.6, ^{ shot(@"2-stepped"); key(@"\x7f", 51, 0); key(@"\x7f", 51, 0); key(@"\x7f", 51, 0); key(@"z", 6, 0); key(@"z", 6, 0); });
        at(3.0, ^{ shot(@"3-none"); key(@"\x1b", 53, 0); });
        at(3.6, ^{ responder(@"after esc"); shot(@"4-closed"); key(@"f", 3, NSEventModifierFlagCommand); });
        at(4.2, ^{ shot(@"5-again"); [NSApp terminate:nil]; });
      } else if (edgeTest && snap) {
        // Dragging a page's right edge: its width follows the pointer as it moves (not only at the end).
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto mouse = ^(NSEventType t, NSPoint p) {
          [w sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1
                                          pressure:t == NSEventTypeLeftMouseUp ? 0 : 1]];
        };
        __block TsubasaTab tab = 0;
        __block NSPoint grab;
        __block CGFloat w0 = 0;
        __block int failures = 0;
        at(1.0, ^{
          tab = [tsubasa tsubasaTestFocused];
          const NSRect page = [tsubasa windowFrameOfTab:tab];
          w0 = page.size.width;
          grab = NSMakePoint(NSMaxX(page), NSMidY(page));
          mouse(NSEventTypeLeftMouseDown, grab);
        });
        for (int i = 1; i <= 10; ++i) {
          at(1.0 + i * 0.1, ^{
            mouse(NSEventTypeLeftMouseDragged, NSMakePoint(grab.x - 20 * i, grab.y));
          });
          // Just before the next move (the off-screen window redraws about every 100 ms): the page has
          // followed this one.
          at(1.095 + i * 0.1, ^{
            const CGFloat now = [tsubasa windowFrameOfTab:tab].size.width;
            const CGFloat want = w0 - 20 * i;
            fprintf(stderr, "test_host: edgetest step %d width %.0f (pointer wants %.0f)\n", i, now, want);
            // It may be drawn a frame behind the pointer (one step), never more, and ends up with it.
            if (std::abs(now - want) > (i == 10 ? 2 : 22) && want >= 320) ++failures;
          });
        }
        at(2.2, ^{ mouse(NSEventTypeLeftMouseUp, NSMakePoint(grab.x - 200, grab.y)); });
        at(2.6, ^{
          fprintf(stderr, "test_host: edgetest %s\n", failures ? "FAILED" : "passed");
          [NSApp terminate:nil];
        });
      } else if (closeTest && snap) {
        // Closing a page (⌘W): pictures along the way (it narrows, shrinks and fades).
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        __block TsubasaTab tab = 0;
        at(1.0, ^{
          tab = [tsubasa tsubasaTestFocused];
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:@"w" charactersIgnoringModifiers:@"w" isARepeat:NO keyCode:13]];
        });
        for (int i = 1; i <= 5; ++i) {
          at(1.0 + i * 0.05, ^{
            NSView* col = [tsubasa columnOf:tab];
            fprintf(stderr, "test_host: closetest %d frame %s opacity %.2f\n", i, NSStringFromRect([tsubasa windowFrameOfTab:tab]).UTF8String,
                    col ? col.layer.opacity : -1.0f);
            [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%d.png", snap, i]];
          });
        }
        at(2.2, ^{
          fprintf(stderr, "test_host: closetest pages left %u\n", [tsubasa tsubasaTestPageCount]);
          [NSApp terminate:nil];
        });
      } else if (devTest && snap) {
        // Developer tools: a stand-in frontend for the focused page. The strip makes room, the pane
        // slides out from behind the page (its frontend starts at the page's right edge), shorter
        // than the page; closing slides it back and it goes.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        __block TsubasaTab tab = 0, next = 0;
        __block NSRect nextBefore = NSZeroRect;
        NSView* frontend = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
        frontend.wantsLayer = YES;
        frontend.layer.backgroundColor = [NSColor colorWithSRGBRed:0.16 green:0.17 blue:0.2 alpha:1].CGColor;
        __block int failures = 0;
        auto check = ^(BOOL ok, const char* what) {
          if (!ok) ++failures;
          fprintf(stderr, "test_host: devtest %s %s\n", ok ? "ok" : "FAIL", what);
        };
        at(1.0, ^{
          tab = [tsubasa tsubasaTestFocused];
          NSArray<NSString*>* order = [[tsubasa tsubasaTestOrder] componentsSeparatedByString:@" "];
          const NSUInteger i = [order indexOfObject:[NSString stringWithFormat:@"%llu", tab]];
          if (i != NSNotFound && i + 1 < order.count) next = order[i + 1].longLongValue;
          nextBefore = next ? [tsubasa windowFrameOfTab:next] : NSZeroRect;
          [tsubasa setTab:tab devtools:frontend];
          [tsubasa setTab:tab developer:@{@"errors" : @3, @"network" : @2, @"scheme" : @2, @"cacheOff" : @NO, @"reduceMotion" : @NO}];
        });
        at(1.12, ^{
          const NSRect page = [tsubasa windowFrameOfTab:tab];
          const NSRect f = frontend.window ? [frontend convertRect:frontend.bounds toView:nil] : NSZeroRect;
          fprintf(stderr, "test_host: devtest mid-slide page %s frontend %s\n", NSStringFromRect(page).UTF8String, NSStringFromRect(f).UTF8String);
          check(frontend.window && NSMinX(f) < NSMaxX(page) - 1, "the pane starts behind the page");
        });
        at(2.2, ^{
          const NSRect page = [tsubasa windowFrameOfTab:tab];
          const NSRect f = [frontend convertRect:frontend.bounds toView:nil];
          fprintf(stderr, "test_host: devtest open page %s frontend %s\n", NSStringFromRect(page).UTF8String, NSStringFromRect(f).UTF8String);
          check(std::abs(NSMinX(f) - NSMaxX(page) - 6) < 1.5, "the frontend starts at the page's right edge (after the seam)");
          check(f.size.width >= 300, "the frontend has its width");
          check(f.size.height < page.size.height - 20 && NSMaxY(f) < NSMaxY(page) && NSMinY(f) > NSMinY(page),
                "the pane (header and DevTools) is a little shorter than the page, within its height");
          if (next) {
            const NSRect n = [tsubasa windowFrameOfTab:next];
            check(NSMinX(n) >= NSMaxX(f) - 0.5, "the next page moved clear of the pane");
          }
          shot(@"1-open");
        });
        // Drag the drawer's far edge 120 pt right: it widens with the pointer.
        __block CGFloat widthBefore = 0;
        __block NSPoint grab;
        NSWindow* w = tsubasa.window;
        auto mouse = ^(NSEventType t, NSPoint at) {
          [w sendEvent:[NSEvent mouseEventWithType:t location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1
                                          pressure:t == NSEventTypeLeftMouseUp ? 0 : 1]];
        };
        // Scrolled a little first (as when the drawer's edge is reached by scrolling): the drag
        // mustn't move the strip back to the page.
        __block CGFloat pageXBefore = 0;
        at(2.22, ^{ [tsubasa tsubasaTestScroll:120]; });
        at(2.4, ^{
          const NSRect f = [frontend convertRect:frontend.bounds toView:nil];
          pageXBefore = NSMinX([tsubasa windowFrameOfTab:tab]);
          widthBefore = f.size.width;
          grab = NSMakePoint(NSMaxX(f) + 1, NSMidY(f));
          mouse(NSEventTypeLeftMouseDown, grab);
        });
        for (int i = 1; i <= 8; ++i) {
          at(2.4 + i * 0.03, ^{ mouse(NSEventTypeLeftMouseDragged, NSMakePoint(grab.x + 15 * i, grab.y)); });
        }
        at(2.72, ^{ mouse(NSEventTypeLeftMouseUp, NSMakePoint(grab.x + 120, grab.y)); });
        at(2.85, ^{
          const NSRect f = [frontend convertRect:frontend.bounds toView:nil];
          fprintf(stderr, "test_host: devtest dragged %.0f → %.0f\n", widthBefore, f.size.width);
          check(std::abs(f.size.width - widthBefore - 120) < 3, "dragging the far edge widens the drawer with the pointer");
          fprintf(stderr, "test_host: devtest page x before drag %.0f, after %.0f\n", pageXBefore, NSMinX([tsubasa windowFrameOfTab:tab]));
          check(std::abs(NSMinX([tsubasa windowFrameOfTab:tab]) - pageXBefore) < 1, "the drag doesn't scroll the strip back to the page");
          if (next) {
            const NSRect n = [tsubasa windowFrameOfTab:next];
            check(NSMinX(n) >= NSMaxX(f) - 0.5, "the next page moved clear of the wider drawer");
          }
          shot(@"2-wider");
        });
        // Scrolled along until the page is off the left edge: its drawer still shows.
        at(2.9, ^{
          const NSRect page = [tsubasa windowFrameOfTab:tab];
          [tsubasa tsubasaTestScroll:NSMaxX(page) + 300 - 120];
        });
        at(3.3, ^{
          const NSRect page = [tsubasa windowFrameOfTab:tab];
          const NSRect f = [frontend convertRect:frontend.bounds toView:nil];
          BOOL shown = frontend.window != nil;
          for (NSView* v = frontend; v && shown; v = v.superview) shown = !v.hidden;
          fprintf(stderr, "test_host: devtest scrolled page %s frontend %s\n", NSStringFromRect(page).UTF8String, NSStringFromRect(f).UTF8String);
          check(NSMaxX(page) < 1 && shown && NSMaxX(f) > 100, "scrolled past its page: the drawer still shows");
          shot(@"3-scrolled");
          [tsubasa tsubasaTestScroll:-(NSMaxX(page) + 400)];
          [tsubasa setTab:tab devtools:nil];
        });
        // Opened again: at the width it was dragged to.
        at(4.6, ^{ [tsubasa setTab:tab devtools:frontend]; });
        at(5.8, ^{
          const NSRect f = [frontend convertRect:frontend.bounds toView:nil];
          fprintf(stderr, "test_host: devtest reopened %.0f\n", f.size.width);
          check(std::abs(f.size.width - widthBefore - 120) < 3, "DevTools opens again at the dragged width");
          [tsubasa setTab:tab devtools:nil];
        });
        at(7.2, ^{
          check(frontend.superview == nil, "closed: the frontend is out of the strip");
          if (next) {
            const NSRect n = [tsubasa windowFrameOfTab:next];
            check(std::abs(NSMinX(n) - NSMinX(nextBefore)) < 1, "closed: the next page is back where it was");
          }
          shot(@"4-closed");
          fprintf(stderr, "test_host: devtest %s\n", failures ? "FAILED" : "passed");
          [NSApp terminate:nil];
        });
      } else if (sideTest && snap) {
        // An extension's side panel beside a page: slides out like DevTools, after them when both
        // are open, and closes by its ✕ (which asks the browser).
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        __block int failures = 0;
        auto check = ^(BOOL ok, const char* what) {
          if (!ok) ++failures;
          fprintf(stderr, "test_host: sidetest %s %s\n", ok ? "ok" : "FAIL", what);
        };
        auto shot = ^(NSString* name) { [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]; };
        auto stand = ^NSView*(CGFloat r, CGFloat g, CGFloat b) {
          NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
          v.wantsLayer = YES;
          v.layer.backgroundColor = [NSColor colorWithSRGBRed:r green:g blue:b alpha:1].CGColor;
          return v;
        };
        NSView* side = stand(0.98, 0.97, 0.94);
        NSView* dev = stand(0.16, 0.17, 0.2);
        NSView* other = stand(0.2, 0.4, 0.9);
        auto in = ^NSRect(NSView* v) { return v.window ? [v convertRect:v.bounds toView:nil] : NSZeroRect; };
        __block TsubasaTab tab = 0;
        at(1.0, ^{
          tab = [tsubasa tsubasaTestFocused];
          [tsubasa setTab:tab side:side extension:@"none" name:@"Side panel"];
        });
        at(1.12, ^{ check(side.window && NSMinX(in(side)) < NSMaxX([tsubasa windowFrameOfTab:tab]) - 1, "it starts behind the page"); });
        at(2.0, ^{
          const NSRect p = [tsubasa windowFrameOfTab:tab], f = in(side);
          check(std::abs(NSMinX(f) - NSMaxX(p) - 6) < 1.5 && f.size.width > 380, "open beside the page at its width");
          shot(@"1-open");
          [tsubasa setTab:tab devtools:dev];
        });
        at(3.0, ^{
          const NSRect p = [tsubasa windowFrameOfTab:tab], d = in(dev), f = in(side);
          fprintf(stderr, "test_host: sidetest page %s dev %s side %s\n", NSStringFromRect(p).UTF8String, NSStringFromRect(d).UTF8String, NSStringFromRect(f).UTF8String);
          check(std::abs(NSMinX(d) - NSMaxX(p) - 6) < 1.5 && NSMinX(f) >= NSMaxX(d), "DevTools between the page and the panel");
          shot(@"2-both");
          [tsubasa setTab:tab devtools:nil];
        });
        at(4.0, ^{
          const NSRect p = [tsubasa windowFrameOfTab:tab];
          check(std::abs(NSMinX(in(side)) - NSMaxX(p) - 6) < 1.5, "DevTools closed: the panel is back at the page");
          // Another extension's takes its place; the first one's end then changes nothing.
          [tsubasa setTab:tab side:other extension:@"none" name:@"Another"];
          [tsubasa closeSide:side];
        });
        at(4.4, ^{
          check(!side.superview && other.window && std::abs(NSMinX(in(other)) - NSMaxX([tsubasa windowFrameOfTab:tab]) - 6) < 1.5, "another panel takes its place");
          [tsubasa closeSide:other];
        });
        at(5.4, ^{
          check(!other.superview, "closed: out of the strip");
          fprintf(stderr, "test_host: sidetest %s\n", failures ? "FAILED" : "passed");
          exit(failures ? 1 : 0);
        });
      } else if (axTest) {
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };        // What VoiceOver meets: every button in the window has a name, and pressing one works.
        __block int failures = 0;
        auto check = ^(BOOL ok, const char* what) {
          if (!ok) ++failures;
          fprintf(stderr, "test_host: axtest %s %s\n", ok ? "ok" : "FAIL", what);
        };
        auto collect = ^NSArray*(NSString* where) {
          NSMutableArray* found = [NSMutableArray array];
          __block __weak void (^weakWalk)(id, int);
          void (^walk)(id, int) = ^(id e, int depth) {
            if (depth > 40) return;
            for (id child in [e accessibilityChildren]) {
              NSAccessibilityRole role = [child accessibilityRole];
              if ([child isAccessibilityElement] && role) {
                NSString* label = [child accessibilityLabel];
                if (!label.length && [child respondsToSelector:@selector(accessibilityTitle)]) label = [child accessibilityTitle];
                [found addObject:@{@"e" : child, @"role" : role, @"label" : label ?: @""}];
                fprintf(stderr, "  %s %*s%s \"%s\"%s\n", where.UTF8String, depth * 2, "", role.UTF8String, label.UTF8String ?: "",
                        [child accessibilityValue] ? [NSString stringWithFormat:@" = %@", [[child accessibilityValue] description]].UTF8String : "");
              }
              weakWalk(child, depth + 1);
            }
          };
          weakWalk = walk;
          walk(tsubasa.window.contentView, 0);
          NSMutableArray* unnamed = [NSMutableArray array];
          for (NSDictionary* f in found) {
            if ([f[@"label"] length] || [[f[@"e"] className] isEqualToString:@"NSAccessibilityScrollerPart"]) continue;  // the system's own
            if ([@[ NSAccessibilityButtonRole, NSAccessibilityRadioButtonRole, NSAccessibilityTextFieldRole ] containsObject:f[@"role"]] &&
                ![f[@"e"] accessibilityPlaceholderValue]) {
              [unnamed addObject:[f[@"e"] className]];
            }
          }
          check(unnamed.count == 0, [NSString stringWithFormat:@"%@: %lu elements, every control named %@", where, (unsigned long)found.count,
                                                               [unnamed componentsJoinedByString:@" "]].UTF8String);
          return found;
        };
        auto find = ^id(NSArray* in, NSString* label) {
          for (NSDictionary* f in in) {
            if ([f[@"label"] hasPrefix:label]) return f[@"e"];
          }
          return nil;
        };
        auto order = ^{ return [tsubasa tsubasaTestOrder]; };
        __block NSString* before = nil;
        at(1.0, ^{
          NSArray* all = collect(@"window");
          id grip = find(all, @"Page controls");
          check(grip != nil, "the page's grip is there");
          before = order();
          for (NSAccessibilityCustomAction* a in [grip accessibilityCustomActions]) {
            if ([a.name isEqualToString:@"Move right"]) a.handler();
          }
          [grip accessibilityPerformPress];
        });
        at(1.8, ^{
          check(![order() isEqualToString:before], "Move right moves the page");
          NSArray* all = collect(@"grip open");
          check(find(all, @"Reload") != nil && find(all, @"Close") != nil, "its controls are there once it's open");
          [find(all, @"Search") accessibilityPerformPress];
        });
        at(2.8, ^{
          NSArray* all = collect(@"panel");
          check(find(all, @"Commands") != nil, "Search opened the panel");
          NSUInteger pages = [order() componentsSeparatedByString:@" "].count;
          before = [NSString stringWithFormat:@"%lu", (unsigned long)pages];
          for (NSDictionary* f in all) {
            if (![f[@"role"] isEqual:NSAccessibilityRadioButtonRole] || ![f[@"e"] respondsToSelector:NSSelectorFromString(@"onClose")]) continue;
            [[[f[@"e"] accessibilityCustomActions] firstObject] handler]();
            break;
          }
        });
        at(3.8, ^{
          check([order() componentsSeparatedByString:@" "].count + 1 == (NSUInteger)before.integerValue, "a tab's Close page closes it");
          fprintf(stderr, "test_host: axtest %s\n", failures ? "FAILED" : "passed");
          exit(failures ? 1 : 0);
        });
      } else if (rewindTest) {
        // Rewind opened and closed every way there is, again and again. checks.sh runs this with
        // NSZombieEnabled: anything used after it has gone stops the check.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        void* lib = dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
        auto shown = reinterpret_cast<BOOL (*)()>(dlsym(lib, "_Z18TsubasaRewindShownv"));
        __block int failures = 0, opened = 0;
        auto key = ^(unsigned short code, NSString* c, NSEventModifierFlags m) {
          [tsubasa.window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:m
                                                    timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:tsubasa.window.windowNumber context:nil
                                                   characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:code]];
        };
        const NSEventModifierFlags both = NSEventModifierFlagCommand | NSEventModifierFlagOption;
        __block __weak BOOL (^weakPress)(NSView*, NSString*);
        BOOL (^press)(NSView*, NSString*) = ^BOOL(NSView* v, NSString* word) {
          for (NSView* sub in v.subviews) {
            if ([sub.accessibilityLabel isEqualToString:word] && [sub accessibilityPerformPress]) return YES;
            if (weakPress(sub, word)) return YES;
          }
          return NO;
        };
        weakPress = press;
        for (int i = 0; i < 6; ++i) {
          at(1.0 + i * 0.9, ^{ key(16, @"y", both); });
          at(1.4 + i * 0.9, ^{
            if (shown()) ++opened;
            // Esc, the shortcut again, its own button, a click on the empty part.
            if (i % 4 == 0) key(53, @"\x1b", 0);
            else if (i % 4 == 1) key(16, @"y", both);
            else if (i % 4 == 2) press(tsubasa.window.contentView, @"Not Now");
            else {
              const NSPoint p = NSMakePoint(30, 60);
              for (NSEventType t : {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp}) {
                [tsubasa.window sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                                         windowNumber:tsubasa.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
              }
            }
            if (shown()) ++failures;
          });
        }
        at(6.8, ^{
          const BOOL ok = opened == 6 && !failures;
          fprintf(stderr, "test_host: rewindtest opened %d of 6, %d not closed\ntest_host: rewindtest %s\n", opened, failures, ok ? "passed" : "FAILED");
          exit(ok ? 0 : 1);
        });
      } else if (crashTest && snap) {
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };        // Run with TSUBASA_CRASH_REPORTS=a folder with a report: the bar says so, and the report holds
        // nothing private.
        auto shot = ^(NSString* name) { [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]; };
        at(3.5, ^{
          void* lib = dlopen(dylib.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
          auto crash = reinterpret_cast<NSDictionary* (*)()>(dlsym(lib, "_Z12TsubasaCrashv"));
          auto url = reinterpret_cast<NSString* (*)(NSString*)>(dlsym(lib, "_Z20TsubasaCrashIssueURLP8NSString"));
          NSString* text = crash ? crash()[@"text"] : nil;
          fprintf(stderr, "%s\n%lu characters of address\n", text.UTF8String ?: "no report", (unsigned long)(url && text ? url(text).length : 0));
          __block BOOL said = NO;
          __block __weak void (^weakLook)(NSView*);
          void (^look)(NSView*) = ^(NSView* v) {
            for (NSView* sub in v.subviews) {
              if (sub.hidden) continue;
              said |= [sub.accessibilityLabel isEqualToString:@"Crash Report"];
              weakLook(sub);
            }
          };
          weakLook = look;
          look(tsubasa.window.contentView);
          if (!said) fprintf(stderr, "test_host: the bar doesn't say so\n");
          const BOOL ok = said && text.length && ![text containsString:@"/"] && ![text containsString:NSUserName()] && [text containsString:@"EXC_"];
          shot(@"bar");
          fprintf(stderr, "test_host: crashtest %s\n", ok ? "passed" : "FAILED");
          exit(ok ? 0 : 1);
        });
      } else if (gripTest && snap) {
        // A page dragged by its grip's handle: the strip zooms out, a gap opens where it would go,
        // it lands there and the strip zooms back in; esc puts it back.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        __block int failures = 0;
        auto check = ^(BOOL ok, const char* what) {
          if (!ok) ++failures;
          fprintf(stderr, "test_host: griptest %s %s\n", ok ? "ok" : "FAIL", what);
        };
        auto shot = ^(NSString* name) { [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]; };
        NSWindow* w = tsubasa.window;
        auto mouse = ^(NSEventType t, NSPoint p) {
          [w sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1
                                          pressure:t == NSEventTypeLeftMouseUp ? 0 : 1]];
        };
        auto order = ^NSArray<NSString*>*() { return [[tsubasa tsubasaTestOrder] componentsSeparatedByString:@" "]; };
        __block TsubasaTab tab = 0;
        __block NSArray<NSString*>* before = nil;
        __block NSPoint grab;
        __block NSRect home;
        auto place = ^NSUInteger() { return [order() indexOfObject:[NSString stringWithFormat:@"%llu", tab]]; };
        __block NSUInteger from = 0;
        // Its grip: 7 pt under the page's top, in the middle.
        auto press = ^{
          home = [tsubasa windowFrameOfTab:tab];
          grab = NSMakePoint(NSMidX(home), NSMaxY(home) - 7 - 8);
          mouse(NSEventTypeLeftMouseDown, grab);
        };
        auto drag = ^(double start, CGFloat dx, int steps) {
          for (int i = 1; i <= steps; ++i) at(start + i * 0.02, ^{ mouse(NSEventTypeLeftMouseDragged, NSMakePoint(grab.x + dx * i / steps, grab.y - 10)); });
        };
        at(1.0, ^{
          tab = [tsubasa tsubasaTestFocused];
          before = order();
          from = place();
          press();
        });
        // Two fifths of the way to the next place is enough.
        drag(1.0, 170, 20);
        at(1.2, ^{ shot(@"0-lifting"); });
        at(1.9, ^{ shot(@"1-dragging"); });
        at(2.0, ^{ mouse(NSEventTypeLeftMouseUp, NSMakePoint(grab.x + 170, grab.y - 10)); });
        at(2.12, ^{ shot(@"1b-landing"); });
        at(3.2, ^{
          fprintf(stderr, "test_host: griptest %s → %s\n", [before componentsJoinedByString:@" "].UTF8String, [order() componentsJoinedByString:@" "].UTF8String);
          check(place() > from, "dropped further right, the page is there");
          check(order().count == before.count, "every page is still there");
          const NSRect f = [tsubasa windowFrameOfTab:tab];
          NSView* col = nil;
          for (NSView* v = [w.contentView hitTest:[w.contentView.superview convertPoint:NSMakePoint(NSMidX(f), NSMidY(f)) fromView:nil]]; v; v = v.superview) {
            if ([NSStringFromClass(v.class) isEqual:@"TsubasaColumnView"]) col = v;
          }
          check(std::abs(f.size.width - home.size.width) < 1 && NSMinX(f) >= 0 && col && CATransform3DIsIdentity(col.layer.transform), "zoomed back in, the page on screen at its size");
          shot(@"2-dropped");
          before = order();
          press();
        });
        drag(3.2, -500, 20);
        at(4.0, ^{
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:w.windowNumber context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53]];
        });
        at(4.1, ^{ mouse(NSEventTypeLeftMouseDragged, NSMakePoint(grab.x - 520, grab.y)); });
        at(4.2, ^{ mouse(NSEventTypeLeftMouseUp, NSMakePoint(grab.x - 520, grab.y)); });
        at(5.2, ^{
          check([order() isEqual:before], "esc: back where it was");
          // A click without a drag still only opens the grip.
          press();
          mouse(NSEventTypeLeftMouseUp, grab);
        });
        at(5.5, ^{ shot(@"4-grip"); });
        at(5.8, ^{
          check([order() isEqual:before], "a click moves nothing");
          shot(@"3-open");
          fprintf(stderr, "test_host: griptest %s\n", failures ? "FAILED" : "passed");
          exit(failures ? 1 : 0);
        });
      } else if (moveTest && snap) {
        // Rearranging: ⌘⇧⌥→ moves the focused page right; a drag in the dock puts the first page
        // last; a drag onto the space button shows the spaces and a drop on one moves the page
        // there; ⌘⇧⌥↓ takes the focused page to the space below and Tsubasa follows; ⌘T's page
        // preview shows Move to….
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto mouse = ^(NSEventType t, NSPoint p) {
          [w sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1
                                          pressure:t == NSEventTypeLeftMouseUp ? 0 : 1]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        auto order = ^(NSString* when) {
          fprintf(stderr, "test_host: %s: space %u, order %s, focused %llu\n", when.UTF8String, [tsubasa tsubasaTestSpace],
                  [tsubasa tsubasaTestOrder].UTF8String, [tsubasa tsubasaTestFocused]);
        };
        const NSEventModifierFlags CSA = NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption;
        __block NSArray<NSString*>* ids = nil;
        at(0.8, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.0, ^{ key(@"\x1b", 53, 0); key(@"1", 18, NSEventModifierFlagControl); });
        at(1.3, ^{ order(@"start"); ids = [[tsubasa tsubasaTestOrder] componentsSeparatedByString:@" "]; });
        at(1.5, ^{ key(@"\uf703", 124, CSA); });
        at(1.9, ^{ order(@"after ⌘⇧⌥→"); });
        // Drag the first item past the last, in steps.
        __block NSPoint from, to;
        at(2.0, ^{
          NSArray<NSString*>* now = [[tsubasa tsubasaTestOrder] componentsSeparatedByString:@" "];
          const NSRect a = [tsubasa tsubasaTestDockItem:now.firstObject.longLongValue];
          const NSRect b = [tsubasa tsubasaTestDockItem:now.lastObject.longLongValue];
          from = NSMakePoint(NSMidX(a), NSMidY(a));
          to = NSMakePoint(NSMaxX(b) + 10, NSMidY(a));
          mouse(NSEventTypeLeftMouseDown, from);
        });
        for (int i = 1; i <= 10; ++i) {
          at(2.0 + i * 0.03, ^{ mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 10, from.y)); });
        }
        at(2.4, ^{ shot(@"1-dragging"); mouse(NSEventTypeLeftMouseUp, to); });
        at(2.9, ^{ order(@"after the drag"); shot(@"2-dropped"); });
        // Drag the last page onto the space button, then onto the second space's chip.
        __block NSRect chipAt;
        at(3.0, ^{
          NSArray<NSString*>* now = [[tsubasa tsubasaTestOrder] componentsSeparatedByString:@" "];
          const NSRect a = [tsubasa tsubasaTestDockItem:now.lastObject.longLongValue];
          from = NSMakePoint(NSMidX(a), NSMidY(a));
          const NSRect sb = [tsubasa tsubasaTestSpaceButton];
          to = NSMakePoint(NSMidX(sb), NSMidY(sb));
          chipAt = sb;
          mouse(NSEventTypeLeftMouseDown, from);
        });
        for (int i = 1; i <= 10; ++i) {
          at(3.0 + i * 0.03, ^{ mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 10, from.y)); });
        }
        // The chips stack upwards from the button (window coordinates grow upwards): the second
        // space is the second chip above it (30 pt chips, 6 pt apart, 10 pt over the button).
        at(3.5, ^{
          const NSPoint chip = NSMakePoint(NSMinX(chipAt) + 40, NSMaxY(chipAt) + 10 + 30 + 6 + 15);
          mouse(NSEventTypeLeftMouseDragged, chip);
          to = chip;
        });
        at(3.7, ^{ shot(@"3-chips"); mouse(NSEventTypeLeftMouseUp, to); });
        at(4.2, ^{ order(@"after the drop on a space"); });
        at(4.3, ^{ key(@"\uf701", 125, CSA); });
        at(5.0, ^{ order(@"after ⌘⇧⌥↓"); shot(@"4-followed"); });
        at(5.1, ^{ key(@"t", 17, NSEventModifierFlagCommand); });
        at(5.8, ^{ shot(@"5-preview"); [NSApp terminate:nil]; });
      } else if ((bookmarkTest || privateTest) && snap) {
        // Bookmarks: ⌥⌘B lists them by folder (more than a screenful), typing searches, ⌘⌫ removes
        // one; esc, then ⌘D bookmarks the page (its grip says so) and its site card shows it.
        // Private: the window dark and named Private, nothing asked to be saved.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, SnapWindow(w, [NSString stringWithFormat:@"%@-%@.png", snap, name]));
        };
        if (privateTest) {
          [tsubasa startPrivateFrom:nil];
          at(1.2, ^{ shot(@"1-private"); [tsubasa showSettings:0]; });
          at(1.6, ^{ [tsubasa endPrivate]; });
          at(2.0, ^{ fprintf(stderr, "test_host: ended\n"); [NSApp terminate:nil]; });
        } else {
          at(1.0, ^{ key(@"b", 11, NSEventModifierFlagCommand | NSEventModifierFlagOption); });
          at(1.6, ^{ shot(@"1-bookmarks"); });
          for (int i = 0; i < 80; ++i) at(1.7 + i * 0.01, ^{ key(@"\uf701", 125, 0); });
          at(2.8, ^{ shot(@"2-down"); key(@"\x7f", 51, NSEventModifierFlagCommand); });
          at(3.1, ^{ key(@"\x1b", 53, 0); });
          at(3.5, ^{ key(@"d", 2, NSEventModifierFlagCommand); });
          at(3.9, ^{ shot(@"3-toast"); [tsubasa tsubasaTestSiteCard:[tsubasa tsubasaTestFocused]]; });
          at(4.6, ^{
            for (NSWindow* x in NSApp.windows) {
              if (x != w && x.visible && [NSStringFromClass(x.class) containsString:@"Popover"]) SnapWindow(x, [snap stringByAppendingString:@"-4-card.png"]);
            }
            [NSApp terminate:nil];
          });
        }
      } else if (historyTest && snap) {
        // ⌘Y: ⌘T on History, by day; ↓ down the list loads older pages; ⌘⌫ deletes one from
        // history; ⇧↵ opens one in Peek (a new page that floats).
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ key(@"y", 16, NSEventModifierFlagCommand); });
        at(1.6, ^{ shot(@"1-history"); });
        for (int i = 0; i < 22; ++i) at(1.7 + i * 0.03, ^{ key(@"\uf701", 125, 0); });
        at(2.6, ^{ shot(@"2-scrolled"); key(@"\x7f", 51, NSEventModifierFlagCommand); });
        at(3.1, ^{ shot(@"3-deleted"); fprintf(stderr, "test_host: pages before peek %u\n", [tsubasa tsubasaTestPageCount]);
                   key(@"\r", 36, NSEventModifierFlagShift); });
        at(3.9, ^{ shot(@"4-peek"); fprintf(stderr, "test_host: pages after peek %u\n", [tsubasa tsubasaTestPageCount]); [NSApp terminate:nil]; });
      } else if (anywhereTest && snap) {
        // ⌘T from anywhere (TSUBASA_ANYWHERE_TEST=1: on the bench display): it shows in a window of
        // its own; a search on ↵ opens in the mini window; ⌘↵ opens in the browser; Esc closes it.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        NSWindow* (^titled)(NSString*) = ^NSWindow*(NSString* title) {
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:title]) return x;
          }
          return nil;
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          NSWindow* w = titled(@"Tsubasa search");
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto type = ^(NSString* text) {
          for (NSUInteger i = 0; i < text.length; ++i) key([text substringWithRange:NSMakeRange(i, 1)], 0, 0);
        };
        auto state = ^(NSString* when) {
          NSWindow* w = titled(@"Tsubasa search");
          NSWindow* mini = titled(@"Tsubasa mini window");
          NSResponder* r = w.firstResponder;
          fprintf(stderr, "test_host: anywhere %s: window %s key %d on bench %d, responder %s, mini %s, pages %u\n", when.UTF8String,
                  w.visible ? "shown" : "hidden", w.isKeyWindow, w.screen == BenchScreen(), r ? NSStringFromClass(r.class).UTF8String : "-",
                  mini.visible ? "shown" : "hidden", [tsubasa tsubasaTestPageCount]);
        };
        SEL open = NSSelectorFromString(@"searchFromAnywhere");
        at(1.0, ^{ ((void (*)(id, SEL))objc_msgSend)(tsubasa, open); });
        at(1.6, ^{
          state(@"opened");
          type(@"example.org");
        });
        at(2.0, ^{
          fprintf(stderr, "test_host: snap %d\n", SnapWindow(titled(@"Tsubasa search"), [NSString stringWithFormat:@"%@-1-anywhere.png", snap]));
          key(@"\r", 36, 0);
        });
        at(2.8, ^{
          state(@"after ↵");
          ((void (*)(id, SEL))objc_msgSend)(tsubasa, open);
        });
        at(3.4, ^{
          state(@"opened again");
          type(@"example.net");
          key(@"\r", 36, NSEventModifierFlagCommand);
        });
        at(4.2, ^{
          state(@"after ⌘↵");
          fprintf(stderr, "test_host: main window key %d\n", tsubasa.window.isKeyWindow);
          ((void (*)(id, SEL))objc_msgSend)(tsubasa, open);
        });
        at(4.8, ^{ key(@"\x1b", 53, 0); });
        at(5.4, ^{
          state(@"after esc");
          [NSApp terminate:nil];
        });
      } else if (getenv("TSUBASA_TEST_SEARCH") && snap) {
        // ⌘T: "github", "midjou", "gpt"; then ⌘L: "midjou". Each snapped.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto type = ^(NSString* text) {
          NSResponder* r = w.firstResponder;
          if ([r isKindOfClass:NSTextView.class]) [(NSTextView*)r insertText:text replacementRange:((NSTextView*)r).selectedRange];
          else fprintf(stderr, "test_host: no field to type in (%s)\n", NSStringFromClass(r.class).UTF8String);
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        NSArray* steps = @[ @[ @"t", @"github" ], @[ @"t", @"midjou" ], @[ @"t", @"gpt" ], @[ @"l", @"midjou" ] ];
        for (NSUInteger i = 0; i < steps.count; ++i) {
          NSString* k = steps[i][0];
          NSString* q = steps[i][1];
          const double t0 = 1.0 + i * 2.0;
          at(t0, ^{ key(k, [k isEqualToString:@"t"] ? 17 : 37, NSEventModifierFlagCommand); });
          at(t0 + 0.4, ^{ type(q); });
          at(t0 + 1.4, ^{ shot([NSString stringWithFormat:@"%lu-%@%@", (unsigned long)i + 1, [k isEqualToString:@"t"] ? @"cmdT-" : @"cmdL-", q]); key(@"\x1b", 53, 0); });
        }
        at(1.0 + steps.count * 2.0 + 0.5, ^{ [NSApp terminate:nil]; });
      } else if (completeTest && snap) {
        // ⌘T, type "gi": the selected result's address shows dim after the text; → takes it. Then a
        // command by its name ("settin") comes up first.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto type = ^(NSString* text) {
          NSText* editor = [w.firstResponder isKindOfClass:NSText.class] ? (NSText*)w.firstResponder : nil;
          [editor insertText:text];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ key(@"t", 17, NSEventModifierFlagCommand); });
        at(1.5, ^{ type(@"gi"); });
        at(2.0, ^{ shot(@"1-ghost"); key(@"\uf703", 124, 0); });
        at(2.5, ^{ shot(@"2-completed"); [(NSText*)w.firstResponder selectAll:nil]; type(@"settin"); });
        at(3.0, ^{ shot(@"3-command"); [(NSText*)w.firstResponder selectAll:nil]; type(@"close tab"); });
        at(3.5, ^{ shot(@"4-close-tab"); [NSApp terminate:nil]; });
      } else if (panelKeys && snap) {
        // ⌘T, ↓ to the next page (not the focused one): snap its preview; ⌘P pins it, ⌘S sleeps
        // it, ⌘⌫ closes it (one page fewer). ⌫ alone still edits the field.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ key(@"t", 17, NSEventModifierFlagCommand); });
        at(1.4, ^{ key(@"\uf701", 125, 0); });
        at(2.0, ^{ shot(@"1-preview"); key(@"p", 35, NSEventModifierFlagCommand); });
        at(2.5, ^{ shot(@"2-pinned"); key(@"s", 1, NSEventModifierFlagCommand); });
        at(3.0, ^{ shot(@"3-asleep"); fprintf(stderr, "test_host: pages %u\n", [tsubasa tsubasaTestPageCount]); key(@"\x7f", 51, NSEventModifierFlagCommand); });
        at(3.8, ^{ shot(@"4-closed"); fprintf(stderr, "test_host: pages after ⌘⌫ %u\n", [tsubasa tsubasaTestPageCount]); [NSApp terminate:nil]; });
      } else if (themes && snap) {
        // The space's theme popover, then its icon picker; each popover window snapped.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto popover = ^(NSString* name) {
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) {
              fprintf(stderr, "test_host: popover %s snap=%d\n", name.UTF8String,
                      SnapWindow(x, [NSString stringWithFormat:@"%@-%@.png", snap, name]));
            }
          }
        };
        at(1.0, ^{ [tsubasa tsubasaTestPopover:8]; });
        // AppKit saves a window's restorable state with secure coding: anything Tsubasa shows in it
        // must survive that (it once threw in Helium with the theme popover open).
        auto restorable = ^(NSString* when) {
          for (NSWindow* x in NSApp.windows) {
            NSKeyedArchiver* a = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
            ChromeLikeArchiving* d = [[ChromeLikeArchiving alloc] init];
            d.window = x;
            a.delegate = d;
            @try {
              [x encodeRestorableStateWithCoder:a];
              fprintf(stderr, "test_host: restorable %s %s ok\n", when.UTF8String, NSStringFromClass(x.class).UTF8String);
            } @catch (NSException* e) {
              fprintf(stderr, "test_host: restorable %s %s FAILED: %s\n", when.UTF8String, NSStringFromClass(x.class).UTF8String, e.reason.UTF8String);
            }
            [a finishEncoding];
          }
        };
        at(1.7, ^{ restorable(@"theme"); });
        at(1.8, ^{ popover(@"theme"); [tsubasa tsubasaTestPopover:9]; });
        at(2.5, ^{
          restorable(@"icons");
          for (NSWindow* x in NSApp.windows) {
            NSResponder* r = x.firstResponder;
            NSWindow* rw = [r isKindOfClass:NSView.class] ? ((NSView*)r).window : nil;
            fprintf(stderr, "test_host: responder %s: %s%s\n", NSStringFromClass(x.class).UTF8String, NSStringFromClass(r.class).UTF8String,
                    rw && rw != x ? " (IN ANOTHER WINDOW)" : "");
          }
        });
        // Click an icon in the picker, as the person did (it once crashed): the picker swaps back
        // to the theme while the icon's control is still handling its click.
        at(2.6, ^{
          popover(@"icons");
          for (NSWindow* x in NSApp.windows) {
            if (![NSStringFromClass(x.class) containsString:@"Popover"] || !x.visible) continue;
            NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:x.contentView];
            NSView* icon = nil;
            int seen = 0;
            while (stack.count && !icon) {
              NSView* v = stack.lastObject;
              [stack removeLastObject];
              if ([NSStringFromClass(v.class) isEqualToString:@"TsubasaControl"] && v.frame.size.width == 36 && ++seen == 5) icon = v;
              [stack addObjectsFromArray:v.subviews];
            }
            if (!icon) continue;
            const NSPoint p = [icon convertPoint:NSMakePoint(18, 18) toView:nil];
            for (NSEventType t : {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp}) {
              [x sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                          windowNumber:x.windowNumber context:nil eventNumber:0 clickCount:1 pressure:t == NSEventTypeLeftMouseDown]];
            }
            fprintf(stderr, "test_host: clicked an icon\n");
          }
        });
        at(3.3, ^{
          restorable(@"after-icon");
          // What AppKit does in Helium when the popover's first responder goes: its window becomes
          // the parent's first responder. Closing the popover must clear that.
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) [tsubasa.window makeFirstResponder:x];
          }
          fprintf(stderr, "test_host: forced responder %s\n", NSStringFromClass(tsubasa.window.firstResponder.class).UTF8String);
          [tsubasa tsubasaTestPopover:9];  // toggles it shut
        });
        at(3.9, ^{
          fprintf(stderr, "test_host: responder after close %s\n", NSStringFromClass(tsubasa.window.firstResponder.class).UTF8String);
          restorable(@"closed");
        });
        at(4.2, ^{ fprintf(stderr, "test_host: still running\n"); [NSApp terminate:nil]; });
      } else if (pinAwayTest && snap) {
        // Pin the focused page (⌥⌘P), then it goes elsewhere: "icon /" leads its tab, a button back.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ key(@"p", 35, NSEventModifierFlagCommand | NSEventModifierFlagOption); });
        at(1.6, ^{
          const TsubasaTab t = tsubasa.tsubasaTestFocused;
          [tsubasa updateTab:t title:@"Somewhere else" url:@"https://elsewhere.example/page" loading:-1 audio:0];
        });
        at(2.4, ^{
          shot(@"1-away");
          fprintf(stderr, "test_host: dock item %s\n", NSStringFromRect([tsubasa tsubasaTestDockItem:tsubasa.tsubasaTestFocused]).UTF8String);
          [NSApp terminate:nil];
        });
      } else if (unreadTest && snap) {
        // A page in another space whose title's count goes up: a dot on the spaces button and on
        // that space's row; going there clears it.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.5, ^{
          key(@"\x1b", 53, 0);
          NSView* v = FakePage(5, @"Chats");
          delegate.views[@(201)] = v;
          [tsubasa addTab:201 view:v append:YES active:YES];
          [tsubasa updateTab:201 title:@"(1) Chats" url:@"https://chats.example/" loading:-1 audio:0];
        });
        at(2.0, ^{ key(@"1", 18, NSEventModifierFlagControl); });
        at(2.6, ^{ [tsubasa updateTab:201 title:@"(3) Chats" url:nil loading:-1 audio:0]; });
        at(3.2, ^{ shot(@"1-dot"); [tsubasa tsubasaTestPopover:4]; });
        at(4.0, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) {
              fprintf(stderr, "test_host: spaces popover snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-2-popover.png"]));
            }
          }
          [tsubasa tsubasaTestPopover:4];  // toggles it closed
        });
        at(4.4, ^{ key(@"2", 19, NSEventModifierFlagControl); });
        at(5.0, ^{ key(@"1", 18, NSEventModifierFlagControl); });
        at(5.8, ^{ shot(@"3-cleared"); [NSApp terminate:nil]; });
      } else if (spacesPopTest && snap) {
        // The spaces popover (a second space, so both rows show their sleep buttons).
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        at(0.8, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.0, ^{ [tsubasa tsubasaTestPopover:4]; });
        at(1.8, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([NSStringFromClass(x.class) containsString:@"Popover"] && x.visible) {
              fprintf(stderr, "test_host: spaces popover snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-spaces.png"]));
            }
          }
          [NSApp terminate:nil];
        });
      } else if (peekTest && snap) {
        // A click near the top left of the first page, then a link from it in Peek: it should grow
        // out of the click, and on Esc shrink back into it.
        NSWindow* w = tsubasa.window;
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{
          const NSPoint p = NSMakePoint(240, w.contentView.bounds.size.height - 160);
          [w sendEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p modifierFlags:0
                                         timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                                           context:nil eventNumber:0 clickCount:1 pressure:1]];
          [w sendEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:p modifierFlags:0
                                         timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                                           context:nil eventNumber:0 clickCount:1 pressure:1]];
        });
        at(1.3, ^{
          NSView* v = FakePage(6, @"Opened from a link");
          delegate.views[@(300)] = v;
          [tsubasa addTab:300 view:v append:NO active:YES];
          [tsubasa updateTab:300 title:@"A linked page" url:@"https://linked.example/" loading:-1 audio:0];
          [tsubasa peekTab:300];
        });
        auto card = ^(const char* when) {
          const NSRect r = [tsubasa tsubasaTestPeekCard];
          fprintf(stderr, "test_host: peek %s centre (%.0f, %.0f) size %.0f x %.0f\n", when, NSMidX(r), NSMidY(r), r.size.width, r.size.height);
        };
        for (double t : {1.34, 1.38, 1.45, 1.6, 2.0}) at(t, ^{ card([NSString stringWithFormat:@"+%.2f", t - 1.3].UTF8String); });
        at(2.2, ^{ shot(@"2-open"); key(@"\x1b", 53, 0); });
        for (double t : {2.25, 2.32, 2.4, 2.5}) at(t, ^{ card([NSString stringWithFormat:@"esc+%.2f", t - 2.2].UTF8String); });
        at(3.0, ^{ shot(@"4-gone"); [NSApp terminate:nil]; });
      } else if (folderTest && snap) {
        // A folder of 102 and 103 on the strip (and in the tab bar), then folded.
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(0.6, ^{ [tsubasa updateTab:101 title:nil url:nil loading:0.45 audio:0]; });
        at(0.8, ^{ [tsubasa tsubasaTestFolder:102 with:103 name:@"Research"]; });
        at(1.0, ^{ [tsubasa tabActivated:102]; });
        at(2.0, ^{ shot(@"1-open"); });
        at(2.1, ^{ [tsubasa tsubasaTestFolder:104 with:0 name:@"News"]; });
        at(3.0, ^{ shot(@"2-two"); });
        // Drag the first page (101) from the dock onto Research's label, then let go.
        NSWindow* w = tsubasa.window;
        auto mouse = ^(NSEventType t, NSPoint p) {
          [w sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1
                                          pressure:t == NSEventTypeLeftMouseUp ? 0 : 1]];
        };
        __block NSPoint from, to;
        __block TsubasaTab research = 0;
        at(3.2, ^{
          research = [tsubasa tsubasaTestFolderOf:102];
          const NSRect a = [tsubasa tsubasaTestDockItem:101];
          const NSRect b = [tsubasa tsubasaTestFolderLabel:research];
          fprintf(stderr, "test_host: folderdrag: 101 in %llu, label %s\n", [tsubasa tsubasaTestFolderOf:101], NSStringFromRect(b).UTF8String);
          from = NSMakePoint(NSMidX(a), NSMidY(a));
          to = NSMakePoint(NSMidX(b), NSMidY(b));
          mouse(NSEventTypeLeftMouseDown, from);
        });
        for (int i = 1; i <= 10; ++i) {
          at(3.2 + i * 0.03, ^{ mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 10, from.y)); });
        }
        at(3.8, ^{ shot(@"3-hover"); });
        at(3.9, ^{ mouse(NSEventTypeLeftMouseUp, to); });
        at(4.8, ^{
          shot(@"4-dropped");
          const TsubasaTab now = [tsubasa tsubasaTestFolderOf:101];
          fprintf(stderr, "test_host: folderdrag %s: 101 in %llu (Research %llu)\n", now == research && research ? "passed" : "FAILED", now, research);
          // Fold it: one filled column, its pages' icons under its name; focus moves past it.
          [tsubasa tabActivated:102];
          [tsubasa tsubasaTestToggleFolder:research];
        });
        at(5.8, ^{
          shot(@"5-folded");
          fprintf(stderr, "test_host: folded: focused %llu\n", [tsubasa tsubasaTestFocused]);
          // Every page in the folded folder asleep: its label dims like asleep tabs.
          for (TsubasaTab t : {101, 102, 103}) [tsubasa tsubasaTestSleep:t];
        });
        at(6.6, ^{
          shot(@"6-folded-asleep");
          [NSApp terminate:nil];
        });
      } else if (spaces && snap) {
        // A second space (empty: ⌘T opens; Esc), then ⌥⌘↑ back to the first: snaps mid-slide and after.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        at(1.0, ^{ [tsubasa tsubasaTestNewSpace]; });
        at(1.6, ^{ shot(@"1-second"); key(@"\x1b", 53, 0); });
        at(2.2, ^{ key(@"\uf700", 126, NSEventModifierFlagCommand | NSEventModifierFlagOption); });
        at(2.36, ^{ shot(@"2-mid"); });
        at(3.0, ^{ shot(@"3-back"); [NSApp terminate:nil]; });
      } else if (sleeps && snap) {
        // ⌥⌘S on the focused page (a cover with its picture), ⌥⌘S on 102 out of focus, click the
        // asleep focused page (it wakes), ⌥⌘→ to the asleep 102 (wakes), ⌥⌘S on it and ↵ (wakes), then sleep and close every
        // page: an empty space (no stray dot, ⌘T open).
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto click = ^(TsubasaTab tab) {
          const NSRect f = [tsubasa windowFrameOfTab:tab];
          const NSPoint p = NSMakePoint(NSMidX(f), NSMidY(f));
          for (NSEventType t : {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp}) {
            [w sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                        windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:t == NSEventTypeLeftMouseDown]];
          }
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        const NSEventModifierFlags cmdAlt = NSEventModifierFlagCommand | NSEventModifierFlagOption;
        at(1.0, ^{ key(@"s", 1, cmdAlt); });                      // sleep 101 (focused)
        at(1.8, ^{ shot(@"1-asleep"); click(101); });               // click it: wakes
        at(2.6, ^{ shot(@"2-woken"); key(@"\uf703", 124, cmdAlt); });  // → 102
        at(3.2, ^{ key(@"s", 1, cmdAlt); });                      // sleep 102 (focused)
        at(3.8, ^{ key(@"\uf702", 123, cmdAlt); });                // ← 101
        at(4.4, ^{ shot(@"3-102-asleep"); key(@"\uf703", 124, cmdAlt); });  // → 102: wakes
        at(5.2, ^{ shot(@"4-102-woken"); key(@"s", 1, cmdAlt); });  // sleep 102 again (focused)
        at(5.8, ^{ shot(@"5-102-asleep-again"); key(@"\r", 36, 0); });  // ↵ wakes it
        at(6.6, ^{
          shot(@"6-102-woken-by-return");
          // Sleep each page and close it, as the person did with the last tab.
          for (TsubasaTab t : {101, 102, 103, 104}) {
            [tsubasa tsubasaTestSleep:t];
          }
        });
        __block double t = 7.4;
        for (int i = 0; i < 4; ++i) {
          at(t, ^{ key(@"w", 13, NSEventModifierFlagCommand); });
          t += 0.6;
        }
        at(t + 0.4, ^{
          fprintf(stderr, "test_host: pages left %u\n", [tsubasa tsubasaTestPageCount]);
          key(@"\uf703", 124, cmdAlt);
          key(@"\uf702", 123, cmdAlt);
        });
        at(t + 1.2, ^{
          fprintf(stderr, "test_host: pages left %u, focused %llu\n", [tsubasa tsubasaTestPageCount], [tsubasa tsubasaTestFocused]);
          shot(@"7-empty");
          [NSApp terminate:nil];
        });
      } else if (m5 && snap) {
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        auto flags = ^(NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:59]];
        };
        auto shot = ^(NSString* name) {
          fprintf(stderr, "test_host: snap %s %d\n", name.UTF8String, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%@.png", snap, name]]);
        };
        const NSEventModifierFlags cmdAlt = NSEventModifierFlagCommand | NSEventModifierFlagOption;
        [tsubasa setDownloads:@[
          @{@"id" : @1, @"name" : @"chromium-src.tar.xz", @"progress" : @0.42, @"state" : @0, @"detail" : @""},
          @{@"id" : @2, @"name" : @"Tsubasa design v2.pdf", @"progress" : @1, @"state" : @1, @"detail" : @"2.4 MB · yesterday"},
        ]];
        [tsubasa setExtensions:@[
          @{@"id" : @"op", @"name" : @"1Password", @"pinned" : @YES},
          @{@"id" : @"ub", @"name" : @"uBlock Origin", @"pinned" : @NO},
        ]];
        at(1.0, ^{ key(@"o", 31, cmdAlt); });                    // Overview
        at(1.7, ^{ shot(@"overview"); key(@"\x1b", 53, 0); });
        at(2.2, ^{ key(@"\t", 48, NSEventModifierFlagControl); }); // ⌃⇥
        at(2.4, ^{ key(@"\t", 48, NSEventModifierFlagControl); }); // ⌃⇥ again
        at(2.9, ^{ shot(@"switcher"); flags(0); });              // let go of ⌃
        at(3.3, ^{ key(@"p", 35, cmdAlt); });                    // pin the focused page
        at(3.6, ^{
          // A link opened from the pinned page: Peek.
          NSView* v = FakePage(6, @"Opened from a pinned page");
          delegate.views[@(300)] = v;
          [tsubasa addTab:300 view:v append:NO active:YES];
          [tsubasa updateTab:300 title:@"A linked page" url:@"https://linked.example/" loading:-1 audio:0];
          [tsubasa tabOpened:300 fromTab:102];
        });
        at(4.4, ^{ shot(@"peek"); key(@"\x1b", 53, 0); });       // Esc closes the peek
        at(4.9, ^{ key(@"n", 45, cmdAlt); });                    // the mini window (a new page, 200)
        at(5.3, ^{
          // Its page gets a title and a secure address, still loading: the header follows.
          [tsubasa updateTab:200 title:@"How the strip lays out pages — Tsubasa notes"
                         url:@"https://www.example.com/notes/strip" loading:0.4 audio:0];
        });
        at(5.6, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa mini window"]) {
              fprintf(stderr, "test_host: mini window visible=%d snap=%d\n", x.visible,
                      SnapWindow(x, [snap stringByAppendingString:@"-mini.png"]));
            }
          }
          shot(@"strip-after");
          // Open as page, from the mini window's header (its first button).
          for (NSWindow* x in NSApp.windows) {
            if (![x.title isEqualToString:@"Tsubasa mini window"] || !x.visible) continue;
            NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:x.contentView];
            NSView* button = nil;
            while (stack.count) {
              NSView* v = stack.firstObject;
              [stack removeObjectAtIndex:0];
              if ([NSStringFromClass(v.class) isEqualToString:@"TsubasaControl"] && !button) {
                for (NSView* sub in v.subviews) {
                  if ([sub isKindOfClass:NSTextField.class] && [((NSTextField*)sub).stringValue hasPrefix:@"Open in"]) button = v;
                }
              }
              [stack addObjectsFromArray:v.subviews];
            }
            if (!button) break;
            const NSPoint p = [button convertPoint:NSMakePoint(NSMidX(button.bounds), NSMidY(button.bounds)) toView:nil];

            // Real mouse events into the panel (it hands header clicks to its controls itself, so
            // this works off-screen too, where the panel never becomes key).
            for (NSEventType t : {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp}) {
              [x sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                          windowNumber:x.windowNumber context:nil eventNumber:0 clickCount:1 pressure:t == NSEventTypeLeftMouseDown]];
            }
            NSView* frameView = x.contentView.superview;
            NSView* hit = [frameView hitTest:[frameView.superview ?: frameView convertPoint:p fromView:nil]];
            fprintf(stderr, "test_host: clicked open as page; hit %s (button %s)\n", NSStringFromClass(hit.class).UTF8String,
                    hit == button || [hit isDescendantOf:button] ? "yes" : "no");
          }
        });
        at(6.1, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa mini window"]) fprintf(stderr, "test_host: mini window visible after open as page=%d\n", x.visible);
          }
          fprintf(stderr, "test_host: focused after open as page %llu, pages %u\n", [tsubasa tsubasaTestFocused], [tsubasa tsubasaTestPageCount]);
          shot(@"opened-as-page");
          key(@",", 43, NSEventModifierFlagCommand);             // Settings
        });
        at(7.1, ^{
          for (NSWindow* x in NSApp.windows) {
            if ([x.title isEqualToString:@"Tsubasa Settings"]) {
              fprintf(stderr, "test_host: settings snap=%d\n", SnapWindow(x, [snap stringByAppendingString:@"-settings.png"]));
              [x close];
            }
          }
          key(@"l", 37, cmdAlt);                                 // Downloads popover
        });
        at(7.8, ^{ shot(@"downloads"); });
        at(8.1, ^{
          [tsubasa saveNow];
          [NSApp terminate:nil];
        });
      } else if (typing && snap) {
        // ⌘T, type "rust" (real key events into the panel's field), snap; ⇥⇥⇥ to History, snap.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto key = ^(NSString* chars, unsigned short code, NSEventModifierFlags mods) {
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code]];
        };
        at(1.0, ^{ key(@"t", 17, NSEventModifierFlagCommand); });
        at(1.5, ^{ for (NSString* c in @[ @"r", @"u", @"s", @"t" ]) key(c, 0, 0); });
        at(2.3, ^{ fprintf(stderr, "test_host: snap 1 %d\n", [tsubasa snapshotTo:[snap stringByAppendingString:@"-1.png"]]); });
        at(2.5, ^{ for (int i = 0; i < 4; ++i) key(@"\x7f", 51, 0); });
        at(2.7, ^{ for (int i = 0; i < 3; ++i) key(@"\t", 48, 0); });
        at(3.3, ^{
          fprintf(stderr, "test_host: snap 2 %d\n", [tsubasa snapshotTo:[snap stringByAppendingString:@"-2.png"]]);
          [NSApp terminate:nil];
        });
      } else if (getenv("TSUBASA_TEST_HOVER") && snap) {
        // Point at a dock item (x from TSUBASA_TEST_HOVER, in window points, on the band's middle).
        NSWindow* w = tsubasa.window;
        const CGFloat x = atof(getenv("TSUBASA_TEST_HOVER"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          [w sendEvent:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:NSMakePoint(x, 20) modifierFlags:0
                                         timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                                           context:nil eventNumber:0 clickCount:0 pressure:0]];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: snap %d\n", [tsubasa snapshotTo:snap]);
          [NSApp terminate:nil];
        });
      } else if (getenv("TSUBASA_TEST_ADDR") && snap) {
        // ⌘L on the focused page: the site card.
        NSWindow* w = tsubasa.window;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:@"l" charactersIgnoringModifiers:@"l" isARepeat:NO keyCode:37]];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: snap %d\n", [tsubasa snapshotTo:snap]);
          [NSApp terminate:nil];
        });
      } else if (clicks && snap) {
        // Real events into this window (the cursor doesn't move): hover the
        // focused page's grip, tap it, ⌘T, click the third pinned site.
        NSWindow* w = tsubasa.window;
        auto at = ^(double secs, dispatch_block_t b) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
        };
        auto mouse = ^(NSEventType type, NSPoint p) {
          [w sendEvent:[NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:type == NSEventTypeLeftMouseDown]];
        };
        auto shot = ^(int i) {
          fprintf(stderr, "test_host: snap %d %d\n", i, [tsubasa snapshotTo:[NSString stringWithFormat:@"%@-%d.png", snap, i]]);
        };
        // Window coordinates: origin bottom-left. The grip's pill is 7–27 pt below the page's top.
        NSPoint grip = ^{ NSRect f = [tsubasa windowFrameOfTab:101]; return NSMakePoint(NSMidX(f), NSMaxY(f) - 17); }();
        at(1.0, ^{ mouse(NSEventTypeMouseMoved, grip); });
        at(1.6, ^{ shot(1); });
        at(1.8, ^{ mouse(NSEventTypeLeftMouseDown, grip); mouse(NSEventTypeLeftMouseUp, grip); });
        at(2.2, ^{
          [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                      characters:@"t" charactersIgnoringModifiers:@"t" isARepeat:NO keyCode:17]];
        });
        at(2.9, ^{ shot(2); });
        at(3.2, ^{
          // The third pinned site: the panel is centred, 900 pt wide (or the window less 24), its
          // top at 11% of the height (at most 96 pt); the pins row starts 53 pt into it.
          const NSSize size = w.contentView.bounds.size;
          const CGFloat pw = std::min<CGFloat>(900, size.width - 24), x0 = (size.width - pw) / 2;
          const CGFloat top = std::min<CGFloat>(size.height * 0.11, 96);
          const NSPoint pin = NSMakePoint(x0 + 10 + 2.5 * (pw - 20) / 9, size.height - (top + 53 + 30));
          mouse(NSEventTypeMouseMoved, pin);
          mouse(NSEventTypeLeftMouseDown, pin);
          mouse(NSEventTypeLeftMouseUp, pin);
        });
        at(4.0, ^{ shot(3); [NSApp terminate:nil]; });
      } else if (snap && !settingsTest && !tabWidthTest && !fullscreenTest && !cornerTest) {  // these end themselves, later than 3 s
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "test_host: snap %d\n", [tsubasa snapshotTo:snap]);
          [NSApp terminate:nil];
        });
      }
      [app run];
    }
  }
  return 0;
}
