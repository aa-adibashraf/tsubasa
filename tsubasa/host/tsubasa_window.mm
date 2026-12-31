// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's window controller: native AppKit views over libtsubasa_core. A
// CADisplayLink calls tsubasa_core_tick once a frame while something moves;
// changed lists rebuild the strip, the bar and the panel; positions are placed
// in one CATransaction. The core's requests go to the delegate (the browser).

#import "tsubasa_window.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import <IOSurface/IOSurface.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdio.h>

#include <sys/sysctl.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <vector>

#import "tsubasa_views.h"

namespace {

// Seconds since this process started (for start-up timing).
double SinceLaunch() {
  struct kinfo_proc info;
  size_t size = sizeof(info);
  int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
  if (sysctl(mib, 4, &info, &size, nullptr, 0) != 0) return -1;
  const timeval start = info.kp_proc.p_starttime;
  timeval now;
  gettimeofday(&now, nullptr);
  return (now.tv_sec - start.tv_sec) + (now.tv_usec - start.tv_usec) / 1e6;
}

uint32_t Mods(NSEventModifierFlags flags) {
  uint32_t m = 0;
  if (flags & NSEventModifierFlagShift) m |= 1;
  if (flags & NSEventModifierFlagControl) m |= 2;
  if (flags & NSEventModifierFlagOption) m |= 4;
  if (flags & NSEventModifierFlagCommand) m |= 8;
  return m;
}

enum : uint32_t {
  kKeyLeft = 1,
  kKeyRight = 2,
  kKeyUp = 3,
  kKeyDown = 4,
  kKeyEscape = 5,
  kKeyEnter = 6,
  kKeyBackspace = 7,
  kKeyText = 8,
  kKeyTab = 9,
};

enum : uint32_t {
  kTickMoved = 1,
  kTickChanged = 2,
  kTickPanel = 4,
};

// CGWindowListCreateImage is gone from recent SDKs' headers for new code; it
// still works for a process's own windows.
using CreateWindowImageFn = CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t);

}  // namespace

@interface TsubasaWindowController () <TsubasaViewsHost>
- (void)wake;
- (BOOL)handleKey:(NSEvent*)event;
- (BOOL)handleMiniKey:(NSEvent*)event;
- (BOOL)routeScroll:(NSEvent*)event;
- (void)mouseDownAt:(NSPoint)windowPoint;
- (void)mouseMovedTo:(NSPoint)windowPoint;
- (void)clearHover;
- (void)focusPageBeforeKey;
- (void)keyboardToPageIfLost;
- (void)layoutChanged;
@end

// The flipped root; tells the controller when its size changes.
API_AVAILABLE(macos(14.0))
@interface TsubasaRootView : NSView
@property(weak) TsubasaWindowController* controller;
@end

@implementation TsubasaRootView
- (BOOL)isFlipped {
  return YES;
}
// Chrome's content view lets a subview that answers this take every click
// (components/remote_cocoa/app_shim/bridged_content_view.mm, Tsubasa's patch).
- (BOOL)isTsubasaRoot {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self.controller layoutChanged];
}
- (void)viewDidChangeBackingProperties {
  [super viewDidChangeBackingProperties];
  [self.controller layoutChanged];
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* area in self.trackingAreas) [self removeTrackingArea:area];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseExited:(NSEvent*)event {
  [self.controller clearHover];
}
@end

@interface TsubasaWindowController ()
- (void)modifiersChanged:(NSEvent*)event;
@end

// Reads the window's corner radius (macOS 27's corner configurations): a view filling the root,
// concentric with its container, whose effective radius is the window's own. It draws nothing and
// takes no clicks, and tells the controller when the radius changes (full screen, a new window).
API_AVAILABLE(macos(14.0))
@interface TsubasaCornerProbe : NSView
@property(weak) TsubasaWindowController* controller;
@end

@implementation TsubasaCornerProbe
- (NSView*)hitTest:(NSPoint)point {
  return nil;
}
- (NSViewCornerConfiguration*)cornerConfiguration API_AVAILABLE(macos(27.0)) {
  return [NSViewCornerConfiguration configurationWithRadius:NSViewCornerRadius.containerConcentricRadius];
}
- (void)viewDidChangeEffectiveCornerRadii API_AVAILABLE(macos(27.0)) {
  [super viewDidChangeEffectiveCornerRadii];
  [self.controller layoutChanged];
}
@end

// Tsubasa's own window (the test host): takes Tsubasa's keys before the page or the
// main menu sees them, and focuses a page clicked on.
API_AVAILABLE(macos(14.0))
@interface TsubasaWindow : NSWindow
@property(weak) TsubasaWindowController* controller;
@end

@implementation TsubasaWindow
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (BOOL)canBecomeMainWindow {
  return YES;
}
- (void)becomeKeyWindow {
  // The focused page becomes first responder before the window turns key, so
  // Chromium's "window became key" path marks that page active.
  [self.controller focusPageBeforeKey];
  [super becomeKeyWindow];
}
- (BOOL)performKeyEquivalent:(NSEvent*)event {
  if (event.type == NSEventTypeKeyDown && [self.controller handleKey:event]) return YES;
  return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent*)event {
  if (event.type == NSEventTypeKeyDown && [self.controller handleKey:event]) return;
  if (event.type == NSEventTypeScrollWheel && [self.controller routeScroll:event]) return;
  if (event.type == NSEventTypeLeftMouseDown) [self.controller mouseDownAt:event.locationInWindow];
  if (event.type == NSEventTypeMouseMoved || event.type == NSEventTypeLeftMouseDragged) {
    [self.controller mouseMovedTo:event.locationInWindow];
  }
  if (event.type == NSEventTypeFlagsChanged) [self.controller modifiersChanged:event];
  [super sendEvent:event];
}
@end

// tsubasa_namer.swift: Apple Intelligence names for downloads.
@interface TsubasaNamer : NSObject
@property(class, readonly) BOOL available;
+ (void)nameWithOriginal:(NSString*)original
               pageTitle:(NSString*)pageTitle
                 address:(NSString*)address
                    kind:(NSString*)kind
              completion:(void (^)(NSString* _Nullable name))completion;
@end

BOOL TsubasaCanNameDownloads(void) {
  return NSClassFromString(@"TsubasaNamer") && TsubasaNamer.available;
}

@implementation TsubasaWindowController {
  TsubasaCore* _core;
  // Find in page: the page whose grip shows the find bar, and each page's last search.
  TsubasaTab _findTab;
  TsubasaFilePicker* _files;
  NSAlert* _confirm;  // a move across logins waiting for the person
  // The clipboard's change count already dealt with (a link opened from ⌘T, ⌘⇧C's own copy):
  // ⌘T doesn't offer it again.
  NSInteger _clipboardSeen;
  NSMutableDictionary<NSNumber*, NSString*>* _findTexts;
  NSWindow* _window;
  // ⌘T from anywhere (the person's shortcut over another app): its window, and whether the panel
  // is showing there.
  TsubasaAnywhereWindow* _anywhereWindow;
  BOOL _anywhere;
  BOOL _anywhereFromMini;  // the panel's window is ⌘L's over the mini window
  id _eventMonitor;  // inside a host window: its events come through this
  TsubasaRootView* _root;
  TsubasaCornerProbe* _cornerProbe;
  // Concentric window corners: the radius Tsubasa gave the window (0: the system's), and the
  // system's own, to go back to.
  CGFloat _windowCorner;
  CGFloat _systemCorner;
  TsubasaStrip* _strip;
  TsubasaAppleVeil* _appleVeil;  // over a page while Sign in with Apple's sheet is up
  TsubasaBar* _bar;
  TsubasaOverlays* _overlays;
  TsubasaPanel* _panel;
  TsubasaSettingsWindow* _settings;
  NSMutableDictionary<NSNumber*, NSImage*>* _snapshots;
  NSMutableDictionary<NSNumber*, NSImage*>* _sleepPictures;  // asleep pages' last pictures
  NSMutableSet<NSNumber*>* _asleep;
  int _space;  // the space shown (-1 before the first frame)
  NSArray<NSDictionary<NSString*, id>*>* _downloads;
  // The player: what each page plays (setTab:media:), and the pages in the order they started.
  NSMutableDictionary<NSNumber*, NSDictionary<NSString*, id>*>* _media;
  NSMutableArray<NSNumber*>* _mediaOrder;  // oldest first
  NSMutableDictionary<NSNumber*, NSObject*>* _mediaLeaving;  // pages whose player goes after a moment
  NSMutableDictionary<NSNumber*, NSView*>* _devtools;           // DevTools frontends, by tab
  NSMutableDictionary<NSNumber*, NSView*>* _sides;              // extensions' side panels, by tab
  CGFloat _sideWidth;  // as _devWidth
  NSMutableDictionary<NSNumber*, NSDictionary*>* _developer;    // developer settings, by tab
  NSMutableDictionary<NSNumber*, NSDictionary*>* _shield;       // the shield on each page, by tab
  NSMutableSet<NSNumber*>* _pipAuto;     // pages Tsubasa floated (or tried to) when they left the screen
  NSMutableSet<NSNumber*>* _pipLeaving;  // pages just gone off screen, floating in a moment
  NSMutableSet<NSNumber*>* _pipWatched;  // pages seen on screen playing video (only those float)
  NSMutableSet<NSNumber*>* _translated;                         // pages shown translated
  NSMutableSet<NSNumber*>* _fitting;                            // pages waiting to be measured (Fit)
  id _logins;                                                   // Apple Passwords at login fields
  NSMutableDictionary<NSNumber*, NSString*>* _fitGaveUp;        // pages that couldn't be, at that address
  NSDictionary* _agentState;                                    // the agent at work (the bar shows it)
  NSMutableSet<NSNumber*>* _agentShared;                        // the person's pages agents may use
  NSMutableSet<NSNumber*>* _agentTaskTabs;                      // the person's pages the agent chat runs on
  CFTimeInterval _agentActiveUntil;
  BOOL _agentChatRan;                                           // the chat's agent was running (last we heard)                             // an agent acted lately (its page keeps its ring)
  CGFloat _devWidth;  // the drawer's width last dragged to (-1: the default)
  NSMutableSet<NSNumber*>* _inspecting;  // pages whose DevTools is picking an element (Inspect lit)
  BOOL _storeFrozen;  // quitting: the pages were saved before the browser closed their tabs
  // A page in full screen (setFullscreenTab:) and the view it fills, over everything else.
  TsubasaTab _fullscreenTab;
  NSView* _fullscreenView;
  NSDictionary<NSString*, id>* _applePasswords;  // the browser's word on iCloud Passwords
  NSMutableSet<NSNumber*>* _seenDownloads;  // ids seen (nil until the first list: those don't fly)
  NSMutableDictionary<NSNumber*, NSNumber*>* _downloadStates;  // each download's last state
  NSMutableDictionary<NSNumber*, NSString*>* _namedFrom;        // renamed by Apple Intelligence: the old name
  NSArray<NSDictionary<NSString*, id>*>* _extensions;
  BOOL _saveScheduled;
  id _terminateObserver;
  CADisplayLink* _link;
  CFTimeInterval _lastTick;
  BOOL _needsLists;
  TsubasaTab _switchTo;  // the page Chrome switches to once this frame is out (0: none)
  BOOL _switchWake, _switchQueued;
  CFTimeInterval _saidClosed;  // when the last "⇧⌘T brings it back" showed
  NSUInteger _wheelEpoch;
  void (^_testFrame)(CFTimeInterval at);  // tests: each frame
  TsubasaLook _look;
  std::vector<TsubasaPageInfo> _pages;
  std::vector<TsubasaFoldInfo> _folds;
  NSMutableDictionary<NSNumber*, NSImage*>* _favicons;
  // Favicons kept across launches, by site (a page asleep since the last run shows its own icon,
  // not a letter, before it loads): a small PNG each in the profile.
  NSString* _favDir;
  BOOL _private;  // a private window: nothing of its pages is kept
  __weak TsubasaWindowController* _mainController;  // for it: the window whose settings it follows
  NSMutableDictionary<NSNumber*, NSArray*>* _favOf;  // tab → the site its icon came with, and the icon
  NSMutableDictionary<NSString*, id>* _favKept;  // site → NSImage, or NSNull (none kept)
  NSMutableSet<NSString*>* _favSaved;            // sites written this run
  TsubasaTab _focused;
  NSPoint _lastDown;          // the last click on a page, in the root view, and when
  CFTimeInterval _lastDownAt;
  TsubasaTab _wakeClick;  // a click focused this page: it wakes (whatever the setting)
  NSMutableDictionary<NSString*, id>* _siteIcons;
  NSMutableDictionary<NSString*, NSMutableArray*>* _siteIconWaiters;  // by address: who's waiting for it  // by address: NSImage, or NSNull (asked, none yet)
  NSArray<id<TsubasaHoverable>>* _hovered;
  // The wallpaper: the key of what's shown (or being rendered), and a token
  // that debounces resizes.
  uint64_t _wallKey;
  BOOL _wallShown;
  NSUInteger _wallToken;
  // The theme popover's drag in progress: renders follow it one at a time, without a fade.
  BOOL _wallLive, _wallBusy, _wallPending;
  int _wallRetries;  // the space's image couldn't be read (yet): tries again, a few times
  NSUInteger _wallShownToken;
  // The trackpad gesture in progress belongs to Tsubasa's UI (it began outside
  // any page), including its momentum, wherever the pointer goes meanwhile.
  BOOL _scrollToUi;
  BOOL _scrollToPanel;
  BOOL _scrollGestureOver;
  // TSUBASA_BENCH: start-up marks and, while the bench script runs, each frame.
  CFTimeInterval _initStart;
  BOOL _benchRecording;
  std::vector<double> _benchTimes;   // display link timestamps
  std::vector<double> _benchWork;    // seconds of work in that frame
  std::vector<double> _benchRefresh; // the link's frame duration
  std::vector<double> _benchCpu;     // the main thread's own processor time so far
  // Per-part time while recording (seconds, summed): commands, lists by part, placing.
  double _tCmd, _tStrip, _tBar, _tOther, _tPlace;
  size_t _nReload;
}

@synthesize delegate = _delegate;

- (instancetype)initWithDylib:(NSString*)dylibPath contentSize:(NSSize)size error:(NSString**)error {
  return [self initWithContentSize:size hostWindow:nil];
}

- (instancetype)initWithDylib:(NSString*)dylibPath hostWindow:(NSWindow*)host error:(NSString**)error {
  return [self initWithContentSize:host.contentView.bounds.size hostWindow:host];
}

// Chrome's own toolbar and tab strip stay under Tsubasa's view and still see the pointer: their
// tooltips (an extension's "…access to this site", a hidden tab's title) would show over Tsubasa's
// controls. In a window Tsubasa covers, Chrome's window view asks for no tooltip at all (pages'
// own title tooltips come from their own views and still show).
static char kTsubasaCovers;
static void TsubasaSilenceChromeTooltips(NSWindow* host) {
  objc_setAssociatedObject(host, &kTsubasaCovers, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  Class cls = [host.contentView class];
  SEL sel = NSSelectorFromString(@"updateTooltipIfRequiredAt:bridge:");
  Method m = class_getInstanceMethod(cls, sel);
  if (!m) return;
  static NSMutableSet<NSString*>* done;
  if (!done) done = [NSMutableSet set];
  NSString* name = NSStringFromClass(cls);
  if ([done containsObject:name]) return;
  [done addObject:name];
  using Imp = void (*)(id, SEL, const void*, void*);
  Imp was = reinterpret_cast<Imp>(method_getImplementation(m));
  method_setImplementation(m, imp_implementationWithBlock(^(NSView* view, const void* point, void* bridge) {
    if (objc_getAssociatedObject(view.window, &kTsubasaCovers)) {
      if (view.toolTip) view.toolTip = nil;
      return;
    }
    was(view, sel, point, bridge);
  }));
}

- (instancetype)initWithContentSize:(NSSize)size hostWindow:(NSWindow*)host {
  if (!(self = [super init])) return nil;
  _initStart = CACurrentMediaTime();
  _favicons = [NSMutableDictionary dictionary];
  _favKept = [NSMutableDictionary dictionary];
  _favOf = [NSMutableDictionary dictionary];
  _favSaved = [NSMutableSet set];
  _snapshots = [NSMutableDictionary dictionary];
  _sleepPictures = [NSMutableDictionary dictionary];
  _asleep = [NSMutableSet set];
  _space = -1;
  _downloads = @[];
  _extensions = @[];
  _media = [NSMutableDictionary dictionary];
  _devtools = [NSMutableDictionary dictionary];
  _sides = [NSMutableDictionary dictionary];
  _sideWidth = -1;
  _devWidth = -1;
  _inspecting = [NSMutableSet set];
  _developer = [NSMutableDictionary dictionary];
  _shield = [NSMutableDictionary dictionary];
  _pipAuto = [NSMutableSet set];
  _pipLeaving = [NSMutableSet set];
  _pipWatched = [NSMutableSet set];
  _translated = [NSMutableSet set];
  _fitting = [NSMutableSet set];
  _logins = TsubasaMakeLoginAssist(self);
  _fitGaveUp = [NSMutableDictionary dictionary];
  _mediaOrder = [NSMutableArray array];
  _mediaLeaving = [NSMutableDictionary dictionary];
  _hovered = @[];
  if (host) {
    _window = host;
    _root = [[TsubasaRootView alloc] initWithFrame:host.contentView.bounds];
    _root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    // Over everything the host window draws (Chrome's tab strip, toolbar and
    // contents area stay underneath, hidden).
    [host.contentView addSubview:_root positioned:NSWindowAbove relativeTo:nil];
    TsubasaSilenceChromeTooltips(host);
    __weak TsubasaWindowController* weak = self;
    _eventMonitor = [NSEvent
        addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskScrollWheel | NSEventMaskLeftMouseDown |
                                             NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskFlagsChanged
                                     handler:^NSEvent*(NSEvent* event) {
                                       TsubasaWindowController* me = weak;
                                       if (!me || event.window != me->_window || !me->_core) return event;
                                       switch (event.type) {
                                         case NSEventTypeKeyDown:
                                           [me keyboardToPageIfLost];
                                           return [me handleKey:event] ? nil : event;
                                         case NSEventTypeScrollWheel:
                                           return [me routeScroll:event] ? nil : event;
                                         case NSEventTypeLeftMouseDown:
                                           [me mouseDownAt:event.locationInWindow];
                                           return event;
                                         case NSEventTypeMouseMoved:
                                         case NSEventTypeLeftMouseDragged:
                                           [me mouseMovedTo:event.locationInWindow];
                                           return event;
                                         case NSEventTypeFlagsChanged:
                                           [me modifiersChanged:event];
                                           return event;
                                         default:
                                           return event;
                                       }
                                     }];
  } else {
    _window = [[TsubasaWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    static_cast<TsubasaWindow*>(_window).controller = self;
    _window.titleVisibility = NSWindowTitleHidden;
    _window.titlebarAppearsTransparent = YES;
    _window.releasedWhenClosed = NO;
    // AeroSpace keeps windows with this title on the off-screen bench workspace.
    _window.title = @"Tsubasa (bench)";
    for (NSWindowButton b : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton}) {
      [_window standardWindowButton:b].hidden = YES;
    }
    _root = [[TsubasaRootView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    _window.contentView = _root;
  }
  _root.wantsLayer = YES;
  // Tsubasa draws the window's buttons in its bar (TsubasaTrafficLights). AppKit and Chrome lay the title
  // bar out again on some changes, so the window's own are hidden again after each.
  [self hideWindowButtons];
  for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                  NSWindowDidResizeNotification, NSWindowDidEndLiveResizeNotification,
                                  NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification ]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(hideWindowButtons) name:n object:_window];
  }
  // Debugging: TSUBASA_DEBUG_KEYWIN=1 logs each window that becomes key or main, and who made it so.
  if (getenv("TSUBASA_DEBUG_KEYWIN")) {
    for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidBecomeMainNotification ]) {
      [NSNotificationCenter.defaultCenter addObserverForName:n
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(NSNotification* note) {
                                                    NSWindow* w = note.object;
                                                    fprintf(stderr, "tsubasa-keywin: %s %s (%s) active %d\n",
                                                            note.name == NSWindowDidBecomeKeyNotification ? "KEY" : "MAIN",
                                                            w.title.UTF8String, NSStringFromClass(w.class).UTF8String, NSApp.isActive);
                                                    NSArray* stack = NSThread.callStackSymbols;
                                                    for (NSUInteger i = 1; i < MIN(stack.count, 40u); ++i) fprintf(stderr, "    %s\n", [stack[i] UTF8String]);
                                                  }];
    }
  }
  // Back from the mini window: the strip's page is the browser's active tab again (Chrome's own
  // shortcuts, ⌘R and the like, act on the active tab).
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowBecameKey) name:NSWindowDidBecomeKeyNotification object:_window];
  // Hover needs moves even where the pointer is over a page.
  _window.acceptsMouseMovedEvents = YES;

  const NSSize s = _root.bounds.size;
  _core = tsubasa_core_new(static_cast<float>(s.width), static_cast<float>(s.height),
                        static_cast<float>(_window.backingScaleFactor));
  // Debugging: TSUBASA_TEST_THEME=halftone|bayer|colourbayer|image:<path> sets the space's wallpaper.
  if (const char* theme = getenv("TSUBASA_TEST_THEME")) {
    TsubasaTheme t;
    tsubasa_core_space_theme(_core, 0, &t);
    NSString* which = @(theme);
    t.source = 1;  // cumulus
    t.grain = 0.04f;
    t.cell = 2;
    t.contrast = 1.3f;
    t.exposure = 0;
    t.dither = [which isEqualToString:@"halftone"] ? 1 : [which hasPrefix:@"image:"] ? 0 : 2;
    t.two_tone = ![which isEqualToString:@"colourbayer"];
    NSString* path = [which hasPrefix:@"image:"] ? [which substringFromIndex:6] : nil;
    if (path) t.source = 4;
    t.image = path.UTF8String;
    tsubasa_core_set_space_theme(_core, 0, &t);
  }
  // Debugging: TSUBASA_TEST_NO_LIGHTS=1 turns the bar's window buttons off.
  if (getenv("TSUBASA_TEST_NO_LIGHTS")) tsubasa_core_set(_core, 11, 0);
  // Debugging: TSUBASA_TEST_WAKE_ON_CLICK=1 starts with Asleep pages wake: When clicked.
  if (getenv("TSUBASA_TEST_WAKE_ON_CLICK")) tsubasa_core_set(_core, 13, 0);
  // Debugging: TSUBASA_TEST_DARKNESS=0–1 darkens the first space's wallpaper.
  if (const char* dark = getenv("TSUBASA_TEST_DARKNESS")) {
    TsubasaTheme t;
    tsubasa_core_space_theme(_core, 0, &t);
    t.darkness = static_cast<float>(atof(dark));
    tsubasa_core_set_space_theme(_core, 0, &t);
  }
  // Debugging: TSUBASA_SPACING=0–3 starts at that spacing (tight … airy).
  if (const char* spacing = getenv("TSUBASA_SPACING")) tsubasa_core_set(_core, 0, static_cast<uint32_t>(atoi(spacing)));
  // Bottom to top: the strip, the bar, floats and overlays, the panel.
  _strip = [[TsubasaStrip alloc] initWithRoot:_root host:self];
  _bar = [[TsubasaBar alloc] initWithRoot:_root host:self];
  _overlays = [[TsubasaOverlays alloc] initWithRoot:_root host:self];
  _panel = [[TsubasaPanel alloc] initWithRoot:_root host:self];
  _files = [[TsubasaFilePicker alloc] initWithRoot:_root host:self];
  _settings = [[TsubasaSettingsWindow alloc] initWithHost:self];
  __weak TsubasaWindowController* weakSelf = self;
  _bar.onItemHover = ^(TsubasaTab tab, NSRect rect, BOOL hovered) {
    TsubasaWindowController* me = weakSelf;
    if (me) [me->_overlays previewTab:tab at:rect shown:hovered look:me->_look];
  };
  _terminateObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification
                                                                       object:nil
                                                                        queue:nil
                                                                   usingBlock:^(NSNotification*) {
                                                                     [weakSelf saveNow];
                                                                     TsubasaSaveDownloads();
                                                                   }];
  _root.controller = self;
  _cornerProbe = [[TsubasaCornerProbe alloc] initWithFrame:_root.bounds];
  _cornerProbe.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _cornerProbe.controller = self;
  [_root addSubview:_cornerProbe positioned:NSWindowBelow relativeTo:nil];
  _link = [_root displayLinkWithTarget:self selector:@selector(tick:)];
  [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  // Search from anywhere: the browser's window only (not test hosts or off-screen test runs, which
  // would take the installed app's shortcut); TSUBASA_ANYWHERE=1 for a test host.
  if ((host || getenv("TSUBASA_ANYWHERE")) && !getenv("TSUBASA_NO_ANYWHERE") && !getenv("TSUBASA_TEST_OFFSCREEN")) {
    TsubasaStartAnywhere(^{
      [weakSelf searchFromAnywhere];
    });
  }
  return self;
}

- (void)windowBecameKey {
  if (!_core || !_focused || !_overlays.miniTab || _panel.shown || _files.shown || _bar.renaming) return;
  [self activate:_focused wake:NO];
}

// --- The mini window's keys ---

// A key in the mini window. Its page's own shortcuts act on it (not on the strip's page): ⌘L edits
// its address, ⌘F / ⌘G find in it, ⌘⇧C copies its link, ⌘W closes it, ⌘[ ⌘] ⌘R go back, forward, reload. ⌘T is ⌘T from
// anywhere. The strip's page shortcuts do nothing here; the browser's own (spaces, Overview,
// downloads…) bring the browser forward. YES when Tsubasa took it.
- (BOOL)handleMiniKey:(NSEvent*)event {
  const TsubasaTab tab = _overlays.miniTab;
  if (getenv("TSUBASA_DEBUG_KEYS")) {
    fprintf(stderr, "tsubasa-keys: mini key %s mods %lx, page %llu, panel %d anywhere %d fromMini %d\n", event.charactersIgnoringModifiers.UTF8String,
            (unsigned long)(event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask), tab, _panel.shown, _anywhere, _anywhereFromMini);
  }
  if (!tab) return NO;
  const NSEventModifierFlags m = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption |
                                                         NSEventModifierFlagControl | NSEventModifierFlagShift);
  if (!(m & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) return NO;  // the page's
  NSString* c = event.charactersIgnoringModifiers.lowercaseString ?: @"";
  const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift,
                             opt = NSEventModifierFlagOption;
  if (m == cmd && [c isEqualToString:@"l"]) {
    [self addressInMini:tab];
    return YES;
  }
  if (m == (cmd | shift) && [c isEqualToString:@"c"]) {
    std::vector<char> buf(8192);
    const uint32_t n = tsubasa_core_page_url(_core, tab, buf.data(), static_cast<uint32_t>(buf.size()));
    const char* out = nullptr;
    if (n) tsubasa_core_clean_link(_core, buf.data(), &out);
    NSString* link = out ? @(out) : @"";
    if (!link.length) {
      NSBeep();
      return YES;
    }
    NSPasteboard* pb = getenv("TSUBASA_TEST_COPY") ? [NSPasteboard pasteboardWithName:@"dev.tsubasa.test"] : NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setString:link forType:NSPasteboardTypeString];
    if (pb == NSPasteboard.generalPasteboard) _clipboardSeen = pb.changeCount;
    [_overlays miniCopiedLink];
    if (getenv("TSUBASA_TEST_COPY")) fprintf(stderr, "tsubasa: mini copied %s\n", link.UTF8String);
    return YES;
  }
  if (m == cmd) {
    const int action = [c isEqualToString:@"["] ? 0 : [c isEqualToString:@"]"] ? 1 : [c isEqualToString:@"r"] ? 2 : [c isEqualToString:@"w"] ? 3 : -1;
    if (action >= 0) {
      tsubasa_core_page(_core, tab, static_cast<uint32_t>(action));
      [self wake];
      return YES;
    }
    if ([c isEqualToString:@"t"]) {
      [self searchFromAnywhere];
      _anywhereFromMini = _anywhere;  // closed without a choice: back to the mini window
      return YES;
    }
    // Find: the header's find bar (⌘G the next match).
    if ([c isEqualToString:@"f"] || [c isEqualToString:@"g"]) {
      [self showMiniFind:tab step:[c isEqualToString:@"f"] ? 0 : 1];
      return YES;
    }
  }
  if (m == (cmd | shift) && [c isEqualToString:@"g"]) {
    [self showMiniFind:tab step:-1];
    return YES;
  }
  // The strip's page shortcuts (sleep, width, pin, folder, move): not for this page.
  if (m == (cmd | opt) && [@[ @"s", @"=", @"+", @"-", @"p", @"g" ] containsObject:c]) return YES;
  if ((m & (cmd | opt)) == (cmd | opt) && (event.keyCode == 123 || event.keyCode == 124)) return YES;
  if (m == (cmd | shift | opt) && (event.keyCode == 125 || event.keyCode == 126)) return YES;
  // ⌘⌥N: another mini window, here.
  if (m == (cmd | opt) && [c isEqualToString:@"n"]) return [self handleKey:event];
  // The browser's own: it comes forward to show them.
  if ([self handleKey:event]) {
    if (_window.isMiniaturized) [_window deminiaturize:nil];
    [_window makeKeyAndOrderFront:nil];
    return YES;
  }
  return NO;  // Chrome's (its active tab is this page while the mini window has the keyboard), or the page's
}

// ⌘F / ⌘G / ⇧⌘G in the mini window: its header's find bar, on its page (the last search there again).
- (void)showMiniFind:(TsubasaTab)tab step:(int)step {
  if (!_findTexts) _findTexts = [NSMutableDictionary dictionary];
  NSString* last = _findTexts[@(tab)] ?: @"";
  if (!_overlays.miniFinding || _findTab != tab) {
    if (_findTab && _findTab != tab) [self stopFinding];
    [_overlays beginMiniFind:last];
    if (!_overlays.miniFinding) return;
    _findTab = tab;
    if (last.length) [self findInTab:tab text:last forward:step >= 0 next:step != 0];
    return;
  }
  if (step == 0) {
    [_overlays beginMiniFind:last];  // focus the field, select its text
  } else if (last.length) {
    [self findInTab:tab text:last forward:step > 0 next:YES];
  }
}

// ⌘L in the mini window: the panel, over it, on its page's address (↵ opens what's typed there).
- (void)addressInMini:(TsubasaTab)tab {
  if (_panel.shown) return;
  tsubasa_core_panel_open_on(_core, tab);
  NSScreen* screen = _overlays.miniWindow.screen;
  if (getenv("TSUBASA_ANYWHERE_TEST")) screen = TsubasaBenchScreen() ?: screen;
  [self showPanelWindowOn:screen ?: TsubasaPointerScreen()];
  _anywhereFromMini = YES;
  [self wake];
}

// --- ⌘T from anywhere ---

- (void)searchFromAnywhere {
  if (!_core) return;
  // In the tour it's one of the stars.
  if (TsubasaTourShown() && NSApp.isActive) return TsubasaTourAnywhere();
  // Pressed again: it closes.
  if (_panel.shown) {
    tsubasa_core_panel_close(_core);
    [self wake];
    return;
  }
  NSScreen* screen = TsubasaPointerScreen();
  // Tests: on the off-screen bench display, never the person's.
  if (getenv("TSUBASA_ANYWHERE_TEST")) screen = TsubasaBenchScreen() ?: screen;
  // Tsubasa in front, on this screen: ⌘T as usual.
  if (NSApp.isActive && _window.isKeyWindow && _window.isVisible && !_window.isMiniaturized && _window.screen == screen) {
    tsubasa_core_panel_open(_core, 0);
    [self wake];
    return;
  }
  _anywhereFromMini = NO;
  [self showPanelWindowOn:screen];
  tsubasa_core_panel_open_anywhere(_core, TsubasaAnywhereOpensInBrowser() ? 1 : 0);
  [self wake];
}

// The panel in a window of its own over everything, on `screen`: ⌘T from anywhere, ⌘L in the mini window.
- (void)showPanelWindowOn:(NSScreen*)screen {
  if (!_anywhereWindow) {
    _anywhereWindow = [[TsubasaAnywhereWindow alloc] initOnScreen:screen];
    __weak TsubasaWindowController* weak = self;
    _anywhereWindow.onKey = ^BOOL(NSEvent* event) {
      TsubasaWindowController* me = weak;
      return me && [me anywhereKey:event];
    };
    _anywhereWindow.onResign = ^{
      // Another app (or Tsubasa's window) took the keyboard: it closes. Not for one of the
      // panel's own popovers (a pinned site's editor).
      dispatch_async(dispatch_get_main_queue(), ^{
        TsubasaWindowController* me = weak;
        if (!me || !me->_anywhere || !me->_panel.shown) return;
        NSWindow* key = NSApp.keyWindow;
        if (key && key != me->_window && key != me->_anywhereWindow && ![me->_overlays ownsWindow:key]) return;
        if (key == me->_anywhereWindow) return;
        tsubasa_core_panel_close(me->_core);
        [me wake];
      });
    };
  } else {
    [_anywhereWindow moveToScreen:screen];
  }
  _anywhere = YES;
  [_panel moveToRoot:_anywhereWindow.contentView anywhere:YES];
  _anywhereWindow.alphaValue = 1;
  [_anywhereWindow orderFrontRegardless];
  [_anywhereWindow makeKeyWindow];
}

// A key in the window from anywhere. Tsubasa isn't the active app, so Chrome's menus mustn't see
// ⌘ keys here (⌘W would close a page behind): the field's editing keys go to it straight, the
// rest stop here.
- (BOOL)anywhereKey:(NSEvent*)event {
  if ([self handleKey:event]) return YES;
  const NSEventModifierFlags m = event.modifierFlags;
  if (!(m & NSEventModifierFlagCommand)) return NO;
  NSString* c = event.charactersIgnoringModifiers.lowercaseString;
  SEL edit = nullptr;
  if ([c isEqualToString:@"a"]) edit = @selector(selectAll:);
  if ([c isEqualToString:@"c"]) edit = @selector(copy:);
  if ([c isEqualToString:@"v"]) edit = @selector(paste:);
  if ([c isEqualToString:@"x"]) edit = @selector(cut:);
  if ([c isEqualToString:@"z"]) edit = (m & NSEventModifierFlagShift) ? @selector(redo:) : @selector(undo:);
  if (edit) [NSApp sendAction:edit to:nil from:self];
  // ⌘⌫, ⌘← and ⌘→ edit the field.
  if (event.keyCode == 51 || event.keyCode == 123 || event.keyCode == 124) return NO;
  return YES;
}

// The panel from anywhere closed: its window goes, and Tsubasa comes forward if the choice went to
// the browser (to the mini window: the app is made active so its page gets the keyboard).
- (void)endAnywhere {
  _anywhere = NO;
  const uint32_t went = tsubasa_core_panel_went(_core);
  // ⌘L's panel over the mini window (or ⌘T from it) closed without sending anything to the browser:
  // the keyboard goes back to the mini window once the panel's window has gone (macOS would give it
  // to the browser's window as it goes).
  const BOOL backToMini = _anywhereFromMini && went != 2;
  _anywhereFromMini = NO;
  __weak TsubasaWindowController* weak = self;
  if (backToMini) [_overlays focusMini];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me || me->_anywhere) return;  // opened again meanwhile
    [me->_anywhereWindow orderOut:nil];
    [me->_panel moveToRoot:me->_root anywhere:NO];
    if (backToMini) [me->_overlays focusMini];
  });
  if (went == 2) {
    if (_window.isMiniaturized) [_window deminiaturize:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
    if (_focused) [self activate:_focused wake:NO];
  } else if (went == 1) {
    [NSApp activateIgnoringOtherApps:YES];
  }
}

// Helium builds from before 2026-11-24 still send each tab's theme-color (for the removed "take
// the site's colour"); the release build is one. Ignored; not in the header any more.
- (void)setTab:(TsubasaTab)tab colour:(NSColor*)colour {
}

- (void)hideWindowButtons {
  if (_bar) {
    [_bar hideWindowButtons];
    return;
  }
  for (NSWindowButton b : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton}) {
    NSButton* button = [_window standardWindowButton:b];
    if (button && !button.hidden) button.hidden = YES;
  }
}

- (void)dealloc {
  [self saveNow];
  if (_terminateObserver) [NSNotificationCenter.defaultCenter removeObserver:_terminateObserver];
  if (_eventMonitor) [NSEvent removeMonitor:_eventMonitor];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [_link invalidate];
  if (_core) tsubasa_core_free(_core);
}

- (NSWindow*)window {
  return _window;
}

- (TsubasaCore*)core {
  return _core;
}

// The site a kept favicon is filed under: the address's host without www., and its port when it
// has one (each server on localhost is its own site) (nil: none).
static NSString* TsubasaFavSite(NSString* url) {
  if (!url.length || ![url hasPrefix:@"http"]) return nil;
  NSURL* u = [NSURL URLWithString:url];
  NSString* host = u.host.lowercaseString;
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  if (!host.length) return nil;
  if (u.port) host = [NSString stringWithFormat:@"%@_%@", host, u.port];
  return [host stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
}

- (NSImage*)faviconForTab:(TsubasaTab)tab {
  if (NSImage* live = _favicons[@(tab)]) return live;
  if (!_favDir) return nil;
  NSString* site = TsubasaFavSite([self addressOfTab:tab]);
  if (!site) return nil;
  id kept = _favKept[site];
  if (!kept) {
    NSImage* image = [[NSImage alloc] initWithContentsOfFile:[_favDir stringByAppendingPathComponent:[site stringByAppendingString:@".png"]]];
    kept = image ?: (id)NSNull.null;
    _favKept[site] = kept;
  }
  return [kept isKindOfClass:NSImage.class] ? kept : nil;
}

// --- For the parts ---

- (NSImage*)snapshotForTab:(TsubasaTab)tab {
  return _snapshots[@(tab)];
}

- (NSImage*)sleepPictureForTab:(TsubasaTab)tab {
  return _sleepPictures[@(tab)];
}

- (void)refreshSnapshotOfTab:(TsubasaTab)tab done:(void (^)(NSImage*))done {
  __weak TsubasaWindowController* weak = self;
  [self captureTab:tab
              size:NSMakeSize(520, 340)
              done:^(NSImage* image) {
                TsubasaWindowController* me = weak;
                if (me && image) me->_snapshots[@(tab)] = image;
                if (done) done(image ?: (me ? me->_snapshots[@(tab)] : nil));
              }];
}

// A picture of a page (`size` in points; the browser renders it at 2x), or nil.
- (void)captureTab:(TsubasaTab)tab size:(NSSize)want done:(void (^)(NSImage*))done {
  NSView* column = [_strip columnOf:tab];
  NSView* page = column.subviews.firstObject;
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaSnapshotTab:size:done:)]) {
    // The browser scales the page to exactly the size asked for: ask for one of the page's own
    // shape (fitted in `want`), or a wide box squashes a tall page and its cover zooms it back.
    NSSize shape = page.bounds.size;
    if (shape.width < 1 || shape.height < 1) shape = column.bounds.size;
    if (shape.width >= 1 && shape.height >= 1 && want.width >= 1 && want.height >= 1) {
      const CGFloat fit = std::min(want.width / shape.width, want.height / shape.height);
      want = NSMakeSize(std::max<CGFloat>(1, round(shape.width * fit)), std::max<CGFloat>(1, round(shape.height * fit)));
    }
    [d tsubasaSnapshotTab:tab size:want done:done];
    return;
  }
  // Without the browser (the test host): draw the page view's layers.
  const NSSize size = page.bounds.size;
  if (!page.layer || size.width < 1 || size.height < 1) {
    done(nil);
    return;
  }
  const CGFloat scale = std::min<CGFloat>(1, want.width * 2 / size.width);
  const size_t w = static_cast<size_t>(size.width * scale), h = static_cast<size_t>(size.height * scale);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(nullptr, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  CGContextScaleCTM(ctx, scale, scale);
  // The bitmap is y-up, as an unflipped view's layer draws; a flipped view's is turned over.
  if (page.isFlipped) {
    CGContextTranslateCTM(ctx, 0, size.height);
    CGContextScaleCTM(ctx, 1, -1);
  }
  [page.layer renderInContext:ctx];
  CGImageRef cg = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  NSImage* image = [[NSImage alloc] initWithCGImage:cg size:size];
  CGImageRelease(cg);
  done(image);
}

// Sleep: keep the page's last picture for its cover, then let the browser
// discard it. A page out of sight can't be pictured: its switcher snapshot
// (or nothing) stands in.
- (void)sleepTab:(TsubasaTab)tab {
  NSView* column = [_strip columnOf:tab];
  __weak TsubasaWindowController* weak = self;
  void (^sleep)(NSImage*) = ^(NSImage* image) {
    TsubasaWindowController* me = weak;
    if (!me) return;
    image = image ?: me->_snapshots[@(tab)];
    if (image) me->_sleepPictures[@(tab)] = image;
    me->_needsLists = YES;
    [me wake];
    id<TsubasaWindowDelegate> del = me.delegate;
    if ([del respondsToSelector:@selector(tsubasaSleepTab:)]) [del tsubasaSleepTab:tab];
  };
  if (column && !column.hidden && column.window) {
    // The column's size at 1x: under the tint, sharper would cost memory for nothing.
    const NSSize size = column.bounds.size;
    [self captureTab:tab size:NSMakeSize(size.width / 2, size.height / 2) done:sleep];
  } else {
    sleep(nil);
  }
}

- (NSArray<NSDictionary<NSString*, id>*>*)downloads {
  return _downloads;
}

- (NSArray<NSDictionary<NSString*, id>*>*)extensions {
  return _extensions;
}

- (void)download:(uint32_t)download action:(uint32_t)action {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaDownload:action:)]) [d tsubasaDownload:download action:action];
}

- (void)extension:(NSString*)extensionId action:(uint32_t)action {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaExtension:action:)]) [d tsubasaExtension:extensionId action:action];
}

// --- The player ---

- (void)setTab:(TsubasaTab)tab media:(NSDictionary<NSString*, id>*)media {
  NSNumber* key = @(tab);
  NSDictionary* old = _media[key];
  [_mediaLeaving removeObjectForKey:key];
  if (!media) {
    if (!old) return;
    // Not at once: between tracks (next, previous, a playlist going on) the page's session goes
    // away for a moment and comes back with the next one. The player stays through that gap, its
    // card open, instead of vanishing and growing back.
    NSObject* token = [NSObject new];
    _mediaLeaving[key] = token;
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me || me->_mediaLeaving[key] != token) return;
      [me->_mediaLeaving removeObjectForKey:key];
      [me->_media removeObjectForKey:key];
      [me->_mediaOrder removeObject:key];
      me->_needsLists = YES;
      [me wake];
    });
    return;
  } else {
    // The newest on top: a page that starts (or starts again) playing goes first.
    const BOOL started = [media[@"playing"] boolValue] && (!old || ![old[@"playing"] boolValue]);
    if (!old || started) {
      [_mediaOrder removeObject:key];
      [_mediaOrder addObject:key];
    }
    NSMutableDictionary* m = [media mutableCopy];
    m[@"tab"] = key;
    _media[key] = m;
  }
  _needsLists = YES;
  [self wake];
}

// What plays, the one the player shows first first: pages playing before paused ones; among them
// one that isn't on screen before one that is (that one you can see and hear already); then the
// newest.
- (NSArray<NSDictionary<NSString*, id>*>*)media {
  NSMutableArray<NSDictionary*>* list = [NSMutableArray arrayWithCapacity:_mediaOrder.count];
  for (NSNumber* key in _mediaOrder.reverseObjectEnumerator) {
    if (NSDictionary* m = _media[key]) [list addObject:m];
  }
  if (list.count < 2) return list;
  const NSRect screen = [_root convertRect:_root.bounds toView:nil];
  auto rank = [&](NSDictionary* m) {
    const BOOL playing = [m[@"playing"] boolValue];
    const NSRect f = [self windowFrameOfTab:[m[@"tab"] unsignedLongLongValue]];
    const BOOL seen = !NSIsEmptyRect(NSIntersectionRect(f, screen));
    return (playing ? 0 : 2) + (seen ? 1 : 0);
  };
  NSMutableArray<NSNumber*>* ranks = [NSMutableArray arrayWithCapacity:list.count];
  for (NSDictionary* m in list) [ranks addObject:@(rank(m))];
  NSMutableArray<NSNumber*>* order = [NSMutableArray arrayWithCapacity:list.count];
  for (NSUInteger i = 0; i < list.count; ++i) [order addObject:@(i)];
  [order sortWithOptions:NSSortStable
         usingComparator:^NSComparisonResult(NSNumber* a, NSNumber* b) {
           return [ranks[a.unsignedIntegerValue] compare:ranks[b.unsignedIntegerValue]];
         }];
  NSMutableArray* sorted = [NSMutableArray arrayWithCapacity:list.count];
  for (NSNumber* i in order) [sorted addObject:list[i.unsignedIntegerValue]];
  return sorted;
}

- (void)goToTab:(TsubasaTab)tab {
  if (!tab) return;
  tsubasa_core_go(_core, tab);
  [self wake];
  [NSApp activate];
  [_root.window makeKeyAndOrderFront:nil];
}

- (void)media:(TsubasaTab)tab action:(uint32_t)action {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaMedia:action:)]) [d tsubasaMedia:tab action:action];
}

// --- Extension popups ---

- (void)showExtensionPopup:(NSView*)view size:(NSSize)size extension:(NSString*)extensionId {
  [_bar showExtensionPopup:view size:size extension:extensionId];
}

- (void)setExtensionPopupSize:(NSSize)size {
  [_bar setExtensionPopupSize:size];
}

- (void)closeExtensionPopup {
  [_bar closeExtensionPopup];
}

- (void)extensionPopupClosed {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaExtensionPopupClosed)]) [d tsubasaExtensionPopupClosed];
  // The page under it has the keyboard again.
  [self focusPageBeforeKey];
}

// --- Apple Passwords ---

- (void)setApplePasswords:(NSDictionary<NSString*, id>*)status {
  _applePasswords = [status copy];
  [_settings reload];
}

- (NSDictionary<NSString*, id>*)applePasswords {
  return _applePasswords;
}

- (BOOL)showPasskeys:(NSArray<NSDictionary<NSString*, id>*>*)passkeys forTab:(TsubasaTab)tab use:(BOOL (^)(NSInteger index))use {
  return TsubasaLoginAssistPasskeys(_logins, passkeys, tab, use);
}

- (void)applePasswords:(uint32_t)action {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaApplePasswords:)]) [d tsubasaApplePasswords:action];
}

// The login assistant's view of the window (tsubasa_passwords.mm).
- (TsubasaTab)focusedTab {
  return _focused;
}

- (TsubasaTab)peekedTab {
  return _overlays.peekTab;
}

- (TsubasaTab)miniTab {
  return _overlays.miniTab;
}

- (NSWindow*)miniWindow {
  return _overlays.miniWindow;
}

- (NSView*)pageViewOfTab:(TsubasaTab)tab {
  return TsubasaKeyViewIn([_strip columnOf:tab]);
}

// ⌘T › Fill Password: the page had no login field to go to.
- (void)applePasswordsFocusedField:(BOOL)found {
  if (!found) NSBeep();
}

- (void)appleSignInBeganForTab:(TsubasaTab)tab {
  [_appleVeil endSignedIn:NO];
  _appleVeil = nil;
  NSView* column = [_strip columnOf:tab];
  if (!column || column.hidden) return;
  TsubasaSpaceInfo spaces[32];
  const uint32_t n = tsubasa_core_spaces(_core, spaces, 32);
  NSColor* colour = NSColor.controlAccentColor;
  for (uint32_t i = 0; i < n; ++i) {
    if (spaces[i].current) colour = TsubasaColor(spaces[i].swatch, 1);
  }
  TsubasaAppleVeil* veil = [[TsubasaAppleVeil alloc] initWithFrame:column.bounds colour:colour];
  [column addSubview:veil positioned:NSWindowAbove relativeTo:nil];
  _appleVeil = veil;
  // From where the person clicked (the pointer is still there: the sheet comes a moment later),
  // over a picture of the page as it is.
  NSWindow* window = column.window;
  const NSPoint inWindow = window ? [window convertPointFromScreen:NSEvent.mouseLocation] : NSZeroPoint;
  const NSPoint point = [veil convertPoint:inWindow fromView:nil];
  __weak TsubasaAppleVeil* weakVeil = veil;
  [self captureTab:tab
              size:column.bounds.size
              done:^(NSImage* image) {
                TsubasaAppleVeil* v = weakVeil;
                if (!v) return;
                if (image) {
                  [v beginFrom:point page:image];
                } else {
                  [v removeFromSuperview];
                }
              }];
}

- (void)appleSignInEndedForTab:(TsubasaTab)tab signedIn:(BOOL)signedIn {
  [_appleVeil endSignedIn:signedIn];
  _appleVeil = nil;
}

- (void)media:(TsubasaTab)tab volume:(double)volume {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaMedia:volume:)]) [d tsubasaMedia:tab volume:volume];
}

// --- Site icons (⌘T's pinned sites) ---

- (NSImage*)iconForSite:(NSString*)url done:(void (^)(NSImage*))done {
  if (!url.length) return nil;
  if (!_siteIcons) _siteIcons = [NSMutableDictionary dictionary];
  if (id cached = _siteIcons[url]) return [cached isKindOfClass:NSImage.class] ? cached : nil;
  // One of a site Tsubasa kept (from a page of it), at once.
  if (NSString* site = TsubasaFavSite(url)) {
    id kept = _favKept[site];
    if (!kept && _favDir) {
      NSImage* image = [[NSImage alloc] initWithContentsOfFile:[_favDir stringByAppendingPathComponent:[site stringByAppendingString:@".png"]]];
      kept = image ?: (id)NSNull.null;
      _favKept[site] = kept;
    }
    if ([kept isKindOfClass:NSImage.class]) {
      _siteIcons[url] = kept;
      return kept;
    }
  }
  id<TsubasaWindowDelegate> d = self.delegate;
  if (![d respondsToSelector:@selector(tsubasaIconForURL:done:)]) return nil;
  // Asked once (NSNull while it's on its way, and when the browser has none); everyone who asks
  // meanwhile hears when it comes.
  if (!_siteIconWaiters) _siteIconWaiters = [NSMutableDictionary dictionary];
  NSMutableArray* waiting = _siteIconWaiters[url];
  if (waiting) {
    if (done) [waiting addObject:[done copy]];
    return nil;
  }
  _siteIconWaiters[url] = waiting = [NSMutableArray array];
  if (done) [waiting addObject:[done copy]];
  _siteIcons[url] = NSNull.null;
  __weak TsubasaWindowController* weak = self;
  [d tsubasaIconForURL:url
                  done:^(NSImage* image) {
                    TsubasaWindowController* me = weak;
                    if (!me) return;
                    NSArray* all = me->_siteIconWaiters[url];
                    [me->_siteIconWaiters removeObjectForKey:url];
                    if (!image) return;
                    me->_siteIcons[url] = image;
                    for (void (^w)(NSImage*) in all) w(image);
                  }];
  return nil;
}

// --- Permission prompts ---

- (void)showPermissionPrompt:(NSDictionary<NSString*, id>*)prompt forTab:(TsubasaTab)tab {
  [_strip showPrompt:prompt forTab:tab ui:_look.ui > 0 ? _look.ui : 1];
}

- (void)closePermissionPromptForTab:(TsubasaTab)tab {
  [_strip closePromptForTab:tab];
}

- (void)permissionForTab:(TsubasaTab)tab answer:(uint32_t)answer {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaPermissionForTab:answer:)]) {
    [d tsubasaPermissionForTab:tab answer:answer];
  } else {
    [_strip closePromptForTab:tab];
  }
}

- (void)themeEditing:(BOOL)live {
  _wallLive = live;
}

- (void)showSpaceTheme {
  [_window makeKeyAndOrderFront:nil];
  [_bar showPopover:8];
}

- (void)showSettings:(int)tab {
  if (_private) {
    // Settings are the main window's; this one follows them as it opens.
    [_mainController.window makeKeyAndOrderFront:nil];
    [_mainController showSettings:tab];
    return;
  }
  [_bar closePopover];
  [_settings show:tab];
}

- (void)closeOverlays {
  [_overlays switcherCancel];
  [_strip setOverview:NO look:_look];
}

- (NSView*)columnOf:(TsubasaTab)tab {
  return [_strip columnOf:tab];
}

- (void)returnColumn:(TsubasaTab)tab {
  [_strip returnColumn:tab];
  [self wake];
}

- (void)activateBrowserTab:(TsubasaTab)tab {
  [self activate:tab wake:YES];
}

- (void)activateBrowserTabKeepingAsleep:(TsubasaTab)tab {
  [self activate:tab wake:NO];
}

// Makes the tab the browser's active one with the keyboard. `wake` NO: an asleep page stays asleep
// (the keyboard only comes back to it: a popover closed, the app came back to the front).
- (void)switchNow {
  const TsubasaTab tab = _switchTo;
  _switchQueued = NO;
  _switchTo = 0;
  if (tab) [self activate:tab wake:_switchWake];
}

- (void)activate:(TsubasaTab)tab wake:(BOOL)wake {
  if (_switchTo && _switchTo != tab) _switchTo = 0;  // asked for since
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaActivateTab:wake:)]) {
    [d tsubasaActivateTab:tab wake:wake];
  } else {
    [d tsubasaActivateTab:tab];
  }
  // Chrome restores focus for the tab it just made active on its own, a moment later, and can give
  // the keyboard to its hidden toolbar under Tsubasa's view (the page's field keeps blinking, but
  // typing goes nowhere): take it back for the page.
  __weak TsubasaWindowController* weak = self;
  for (double after : {0.05, 0.25}) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      [weak keyboardToPageIfLost];
    });
  }
}

// The page's own view that takes keys (Chrome's RenderWidgetHostViewCocoa) inside a view.
static NSView* TsubasaKeyViewIn(NSView* view) {
  if (!view || view.hidden) return nil;
  if ([NSStringFromClass(view.class) containsString:@"RenderWidgetHostView"] && view.acceptsFirstResponder) return view;
  for (NSView* sub in view.subviews) {
    if (NSView* found = TsubasaKeyViewIn(sub)) return found;
  }
  return nil;
}

// The keyboard is with nothing anyone can see (Chrome's own window view: its hidden toolbar or
// tab strip, or the window itself): it goes to the page in front. Tsubasa's own fields, the
// pages, DevTools and other windows are left alone.
- (void)keyboardToPageIfLost {
  if (!_core || !_focused || !_window.isVisible) return;
  NSResponder* r = _window.firstResponder;
  NSView* content = _window.contentView;
  const BOOL lost = r == nil || r == _window || r == content ||
                    ([r isKindOfClass:NSView.class] && content != _root && ![(NSView*)r isDescendantOf:_root] &&
                     [(NSView*)r isDescendantOf:content]);
  if (!lost || _panel.shown || _files.shown || _bar.renaming || TsubasaRewindShown() || TsubasaDownloadsShown()) return;
  NSView* page = TsubasaKeyViewIn([_strip columnOf:_focused]);
  if (!page) return;
  if (getenv("TSUBASA_DEBUG_KEYS")) {
    fprintf(stderr, "tsubasa-keys: keyboard was with %s: back to page %llu\n", r ? NSStringFromClass(r.class).UTF8String : "(none)", _focused);
  }
  [_window makeFirstResponder:page];
}

- (void)setDownloads:(NSArray<NSDictionary<NSString*, id>*>*)downloads {
  // Downloads Apple Intelligence renamed say what they were called (while the name is the new one).
  NSMutableArray* shown = [NSMutableArray arrayWithCapacity:downloads.count];
  for (NSDictionary* d in downloads) {
    NSString* was = _namedFrom[d[@"id"]];
    if (was && ![was isEqualToString:d[@"name"]]) {
      NSMutableDictionary* m = [d mutableCopy];
      m[@"was"] = was;
      [shown addObject:m];
    } else {
      [shown addObject:d];
    }
  }
  [self nameFinishedDownloads:downloads];
  downloads = shown;
  _downloads = [downloads copy] ?: @[];
  TsubasaBrowserDownloads(self, _downloads);
  // A download that just started flies from the page into the downloads button (not the ones
  // already there when Tsubasa started).
  const BOOL first = _seenDownloads == nil;
  if (first) _seenDownloads = [NSMutableSet set];
  for (NSDictionary* d in _downloads) {
    NSNumber* key = [d[@"id"] isKindOfClass:NSNumber.class] ? d[@"id"] : nil;
    if (!key || [_seenDownloads containsObject:key]) continue;
    [_seenDownloads addObject:key];
    if (first || [d[@"state"] intValue] != 0) continue;
    NSView* column = _focused ? [_strip columnOf:_focused] : nil;
    const NSRect page = column && column.window ? [column convertRect:column.bounds toView:_root] : _root.bounds;
    NSString* name = [d[@"name"] isKindOfClass:NSString.class] ? d[@"name"] : @"";
    // After the bar has its new state (the ring) laid out.
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->_bar flyDownload:name from:NSMakePoint(NSMidX(page), NSMidY(page))];
    });
  }
  _needsLists = YES;
  [self wake];
}

- (NSString*)folderForDownload:(NSDictionary<NSString*, NSString*>*)file {
  return TsubasaFolderForDownload(file);
}
- (BOOL)downloadURL:(NSString*)url fromTab:(TsubasaTab)tab start:(BOOL)start {
  return TsubasaDownloadLink(self, url, tab, start);
}

- (void)downloadTookOff:(NSString*)name {
  NSView* column = _focused ? [_strip columnOf:_focused] : nil;
  const NSRect page = column && column.window ? [column convertRect:column.bounds toView:_root] : _root.bounds;
  if (TsubasaDownloadsShown()) return;  // it's seen taking off there
  dispatch_async(dispatch_get_main_queue(), ^{
    [self->_bar flyDownload:name from:NSMakePoint(NSMidX(page), NSMidY(page))];
  });
}

- (void)showDownloads:(long long)item {
  [_bar closePopover];
  // Once the panel, menu or popover it came from has gone.
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (me && TsubasaDownloadsOn(me)) TsubasaShowDownloads(me, me->_root, item);
  });
}

- (void)addDownloads:(NSString*)text {
  [_bar closePopover];
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (me && TsubasaDownloadsOn(me)) TsubasaAddDownloads(me, me->_root, text);
  });
}

- (void)showPageFiles:(TsubasaTab)tab {
  // What a private window gets is the browser's to get, and isn't kept.
  if (!TsubasaDownloadsOn(self)) return [self privateBeep];
  TsubasaPageFiles(self, _root, tab);
}

// A download that finished while Tsubasa watched it (not one already done at launch) gets a short
// descriptive name from Apple Intelligence, if the setting is on and the model is there.
- (void)nameFinishedDownloads:(NSArray<NSDictionary<NSString*, id>*>*)downloads {
  const BOOL first = _downloadStates == nil;
  if (first) _downloadStates = [NSMutableDictionary dictionary];
  if (!_namedFrom) _namedFrom = [NSMutableDictionary dictionary];
  TsubasaSettings settings;
  tsubasa_core_settings(_core, &settings);
  id<TsubasaWindowDelegate> d = self.delegate;
  const BOOL can = settings.ai_names && [d respondsToSelector:@selector(tsubasaRenameDownload:to:)] &&
                   NSClassFromString(@"TsubasaNamer") && TsubasaNamer.available;
  for (NSDictionary* item in downloads) {
    NSNumber* key = [item[@"id"] isKindOfClass:NSNumber.class] ? item[@"id"] : nil;
    if (!key) continue;
    NSNumber* before = _downloadStates[key];
    const int state = [item[@"state"] intValue];
    _downloadStates[key] = @(state);
    if (first || !can || state != 1 || !before || before.intValue != 0 || _namedFrom[key]) continue;
    NSString* original = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : @"";
    if (!original.length) continue;
    NSString* mime = [item[@"mime"] isKindOfClass:NSString.class] ? item[@"mime"] : @"";
    UTType* type = original.pathExtension.length ? [UTType typeWithFilenameExtension:original.pathExtension] : nil;
    NSString* kind = type.localizedDescription ?: mime;
    _namedFrom[key] = original;  // once per download, whatever comes of it
    const uint32_t download = key.unsignedIntValue;
    __weak TsubasaWindowController* weak = self;
    [TsubasaNamer nameWithOriginal:original
                         pageTitle:[item[@"page"] isKindOfClass:NSString.class] ? item[@"page"] : @""
                           address:[item[@"url"] isKindOfClass:NSString.class] && ![item[@"url"] hasPrefix:@"blob:"] ? item[@"url"] : @""
                              kind:kind
                        completion:^(NSString* name) {
                          TsubasaWindowController* me = weak;
                          if (!me || !name.length) return;
                          NSString* ext = original.pathExtension;
                          NSString* renamed = ext.length ? [name stringByAppendingPathExtension:ext] : name;
                          if ([renamed caseInsensitiveCompare:original] == NSOrderedSame) return;
                          if (getenv("TSUBASA_TEST_RENAME")) NSLog(@"tsubasa: naming %@ → %@", original, renamed);
                          if (TsubasaDownloadsOn(me)) TsubasaBrowserRenames(download, renamed);
                          [me.delegate tsubasaRenameDownload:download to:renamed];
                        }];
  }
}

- (void)setExtensions:(NSArray<NSDictionary<NSString*, id>*>*)extensions {
  _extensions = [extensions copy] ?: @[];
  _needsLists = YES;
  [self wake];
}

- (void)openText:(NSString*)text inTab:(TsubasaTab)tab {
  [self.delegate tsubasaOpenText:text intoTab:tab];
}

- (void)renameTab:(TsubasaTab)tab {
  [_bar beginRenameTab:tab];
}

- (void)duplicateTab:(TsubasaTab)tab {
  // Chrome copies it (history and its space's logins too); it opens beside the original.
  [self.delegate tsubasaNavigateTab:tab action:3];
}

- (void)tsubasaTab:(TsubasaTab)tab protocolEvent:(NSString*)method params:(NSDictionary*)params {
  TsubasaAgentProtocolEvent(tab, method, params);
}

- (void)tabOpened:(TsubasaTab)tab fromTab:(TsubasaTab)opener {
  if (getenv("TSUBASA_DEBUG_AGENT")) fprintf(stderr, "tsubasa: tab %llu opened from %llu\n", tab, opener);
  if (!opener) return;
  // From a page an agent is driving: the agent's own page, in its space beside the opener (a real
  // page it can work in; Peek only when it asks for one, `tsubasa open --peek`).
  if (const TsubasaTab from = TsubasaAgentAdopt(tab, opener)) {
    tsubasa_core_tab_follow_opener(_core, tab, from);
    [_strip sizeTab:tab like:from];
    [self wake];
    return;
  }
  // Peek by the settings: links in pinned pages, and (if on) links to other sites.
  TsubasaSettings settings;
  tsubasa_core_settings(_core, &settings);
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_core, 1, pages.data(), 256));
  const TsubasaPageInfo* from = nullptr;
  const TsubasaPageInfo* to = nullptr;
  for (const TsubasaPageInfo& p : pages) {
    if (p.id == opener) from = &p;
    if (p.id == tab) to = &p;
  }
  if (!from || !to) return;
  // Opened without being shown (a ⌘-click): it stays beside its page, never in Peek.
  if (!(to->flags & kTsubasaPageFocused)) return;
  const BOOL pinned = settings.peek_pinned && (from->flags & kTsubasaPagePinned);
  const BOOL cross = settings.peek_cross_site && to->domain && from->domain && *to->domain && strcmp(to->domain, from->domain) != 0;
  if (pinned || cross) {
    tsubasa_core_tab_float(_core, tab, 1);
    [self wake];
  }
}

// --- Developer tools ---

- (void)setTab:(TsubasaTab)tab devtools:(NSView*)view {
  if (!_core) return;
  NSView* had = _devtools[@(tab)];
  if (view == had) return;
  if (view) {
    _devtools[@(tab)] = view;
  } else {
    [_devtools removeObjectForKey:@(tab)];
  }
  [_strip setDevTools:view forTab:tab];
  // Open: the strip makes room for its pane (the default width unless it has one).
  if (!had || !view) tsubasa_core_tab_devtools(_core, tab, view ? static_cast<float>(_devWidth) : 0);
  _needsLists = YES;
  [self wake];
}

// --- Extensions' side panels ---

- (void)setTab:(TsubasaTab)tab side:(NSView*)view extension:(NSString*)extensionId name:(NSString*)name {
  if (!_core || !view) return;
  NSView* had = _sides[@(tab)];
  if (view == had) return;
  _sides[@(tab)] = view;
  NSImage* icon = nil;
  for (NSDictionary* e in _extensions) {
    if ([e[@"id"] isEqual:extensionId]) icon = e[@"icon"];
  }
  [_strip setSide:view name:name icon:icon forTab:tab];
  if (!had) tsubasa_core_tab_side(_core, tab, static_cast<float>(_sideWidth));
  // From Peek or the mini window, the page goes into the strip, where the drawer has room.
  if (tab == _overlays.peekTab || tab == _overlays.miniTab) tsubasa_core_tab_float(_core, tab, 0);
  _needsLists = YES;
  [self wake];
}

- (void)closeSide:(NSView*)view {
  if (!_core || !view) return;
  NSNumber* tab = [_sides allKeysForObject:view].firstObject;
  if (!tab) return;
  [_sides removeObjectForKey:tab];
  [_strip setSide:nil name:nil icon:nil forTab:tab.unsignedLongLongValue];
  tsubasa_core_tab_side(_core, tab.unsignedLongLongValue, 0);
  _needsLists = YES;
  [self wake];
}

- (void)sideWidthChosen:(CGFloat)width {
  _sideWidth = width > 0 ? width : -1;
}

- (void)closeSideOfTab:(TsubasaTab)tab {
  NSView* view = _sides[@(tab)];
  id<TsubasaWindowDelegate> d = self.delegate;
  if (view && [d respondsToSelector:@selector(tsubasaCloseSide:)]) [d tsubasaCloseSide:view];
}

// --- Moving a page by its grip ---

- (void)beginMovingTab:(TsubasaTab)tab from:(NSPoint)windowPoint {
  TsubasaCloseSiteCard();
  [_strip beginMove:tab from:[_root convertPoint:windowPoint fromView:nil]];
}

- (void)moveTabTo:(NSPoint)windowPoint {
  [_strip moveTo:[_root convertPoint:windowPoint fromView:nil]];
}

- (void)moveTab:(TsubasaTab)tab by:(int)step {
  std::vector<TsubasaPageInfo> pages(1024);
  pages.resize(tsubasa_core_pages(_core, 0, pages.data(), 1024));
  std::erase_if(pages, [](const TsubasaPageInfo& p) { return (p.flags & (kTsubasaPagePeek | kTsubasaPageMini | kTsubasaPageClosing)) != 0; });
  for (size_t i = 0; i < pages.size(); ++i) {
    if (pages[i].id != tab) continue;
    if (step < 0 && i > 0) tsubasa_core_page_place(_core, tab, pages[i - 1].id);
    if (step > 0 && i + 1 < pages.size()) tsubasa_core_page_place(_core, tab, i + 2 < pages.size() ? pages[i + 2].id : 0);
    break;
  }
  _needsLists = YES;
  [self wake];
}

- (void)endMovingTab:(BOOL)drop {
  [_strip endMove:drop];
  _needsLists = YES;
  [self wake];
}

- (void)setTab:(TsubasaTab)tab developer:(NSDictionary*)state {
  if (!state) return;
  _developer[@(tab)] = [state copy];
  _needsLists = YES;
  [self wake];
}

- (NSDictionary*)developerStateForTab:(TsubasaTab)tab {
  return _developer[@(tab)];
}

- (void)translateTab:(TsubasaTab)tab original:(BOOL)original {
  __weak TsubasaWindowController* weak = self;
  if (original) {
    [_translated removeObject:@(tab)];
  } else {
    [_translated addObject:@(tab)];
  }
  TsubasaTranslatePage(self.delegate, tab, original, ^(NSString* text, NSString* symbol) {
    TsubasaWindowController* me = weak;
    if (!me) return;
    if (getenv("TSUBASA_TEST_TRANSLATE")) fprintf(stderr, "tsubasa: translate: %s\n", text.UTF8String);
    [me->_strip toastIn:tab text:text symbol:symbol];
    [me wake];
  });
}

- (BOOL)tabTranslated:(TsubasaTab)tab {
  return [_translated containsObject:@(tab)];
}

- (void)toggleReaderForTab:(TsubasaTab)tab {
  __weak TsubasaWindowController* weak = self;
  TsubasaToggleReader(self.delegate, tab, ^(TsubasaReaderResult result) {
    TsubasaWindowController* me = weak;
    if (!me || result != TsubasaReaderNothing) return;
    [me->_strip toastIn:tab text:@"No article on this page" symbol:@"doc.plaintext"];
    [me wake];
  });
}

- (void)readerOnForTab:(TsubasaTab)tab done:(void (^)(BOOL on))done {
  TsubasaReaderIsOpen(self.delegate, tab, done);
}

- (void)setReaderLook:(NSDictionary<NSString*, id>*)look forTab:(TsubasaTab)tab {
  TsubasaSetReaderLook(look, self.delegate, tab);
}

- (int)bookmarkStateForTab:(TsubasaTab)tab {
  id<TsubasaWindowDelegate> d = self.delegate;
  return [d respondsToSelector:@selector(tsubasaBookmarkStateForTab:)] ? [d tsubasaBookmarkStateForTab:tab] : -1;
}

- (void)toggleBookmarkForTab:(TsubasaTab)tab {
  id<TsubasaWindowDelegate> d = self.delegate;
  const int now = [d respondsToSelector:@selector(tsubasaToggleBookmarkForTab:)] ? [d tsubasaToggleBookmarkForTab:tab] : -1;
  if (now < 0) {
    NSBeep();
    return;
  }
  [_strip toastIn:tab text:now ? @"Bookmarked" : @"Bookmark removed" symbol:now ? @"bookmark.fill" : @"bookmark.slash"];
  [self wake];
}

- (void)printTab:(TsubasaTab)tab {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaPrintTab:)]) {
    [d tsubasaPrintTab:tab];
  } else {
    NSBeep();
  }
}

- (NSDictionary*)agentState {
  return _agentState;
}

- (void)setAgentState:(NSDictionary*)state {
  if ([state[@"busy"] boolValue]) {
    // Its page keeps the ring a while after each command (agents think between them).
    _agentActiveUntil = CACurrentMediaTime() + 20;
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      me->_needsLists = YES;
      [me wake];
    });
  }
  if ((!state && !_agentState) || [state isEqualToDictionary:_agentState]) return;
  _agentState = [state copy];
  _needsLists = YES;
  [self wake];
}

// The agent's capsule, clicked: the chat back (if it's the chat's agent), else the agent's page,
// in whichever space it is.
- (void)showAgentPage {
  // The capsule shows the chat's agent: the chat comes back. One run elsewhere (a terminal's): its
  // page, in its own space, as a page of the strip.
  if (TsubasaAgentChatCapsule() && TsubasaAgentChatCapsuleClicked()) return;
  const TsubasaTab tab = [_agentState[@"tab"] unsignedLongLongValue];
  if (!tab) return;
  std::vector<TsubasaPageInfo> pages(1024);
  pages.resize(tsubasa_core_pages(_core, 1, pages.data(), 1024));
  for (const TsubasaPageInfo& p : pages) {
    if (p.id != tab) continue;
    // Floating in Peek (it came from an agent's link before Tsubasa knew whose it was): a page of
    // its space again.
    if (p.flags & (kTsubasaPagePeek | kTsubasaPageMini)) {
      tsubasa_core_unfloat_into(_core, tab, p.space);
      [self wake];
      return;
    }
    tsubasa_core_switch_space(_core, p.space);
    tsubasa_core_focus(_core, tab);
    [self wake];
    return;
  }
}

- (BOOL)tabSharedWithAgents:(TsubasaTab)tab {
  return tab && ([_agentTaskTabs containsObject:@(tab)] || [_agentShared containsObject:@(tab)]);
}

- (void)setAgentTaskTab:(TsubasaTab)tab {
  if (!_agentTaskTabs) _agentTaskTabs = [NSMutableSet set];
  if (tab) {
    [_agentTaskTabs addObject:@(tab)];
  } else {
    [_agentTaskTabs removeAllObjects];
  }
  _needsLists = YES;
  [self wake];
}

// The page an agent is on now (its ring, glow and pointer): while the chat's agent runs, or
// another agent acted in the last few seconds. 0: none.
- (TsubasaTab)agentInUseTab {
  if (!_agentState) return 0;
  if (!TsubasaAgentChatRunning() && CACurrentMediaTime() > _agentActiveUntil && !_agentState[@"needs"]) return 0;
  return [_agentState[@"tab"] unsignedLongLongValue];
}

- (void)agentChatChanged {
  // The chat's task just ended: its page loses the ring now, not 20 s later.
  const BOOL running = TsubasaAgentChatRunning();
  if (_agentChatRan && !running) _agentActiveUntil = 0;
  _agentChatRan = running;
  _needsLists = YES;
  [self wake];
}

- (NSRect)agentCapsuleWindowFrame {
  return [_bar windowFrameOfAgentCapsule];
}

// ⌘T's Ask an agent: the chat, in ⌘T's place. From ⌘L the page in front is already in its field.
- (void)openAgentChat:(BOOL)withPage {
  // A private window's pages stay out of agents' chats, which are kept.
  if (_private) {
    [self privateBeep];
    return;
  }
  TsubasaTab page = 0;
  if (withPage) {
    std::vector<TsubasaPageInfo> pages(256);
    pages.resize(tsubasa_core_pages(_core, 0, pages.data(), 256));
    for (const TsubasaPageInfo& p : pages) {
      if ((p.flags & kTsubasaPageFocused) && p.url && !strncmp(p.url, "http", 4)) page = p.id;
    }
  }
  // After ⌘T has closed and given the page the keyboard.
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (me) TsubasaAgentChatOpen(me, me->_root, page);
  });
}

- (void)watchesChanged {
  _needsLists = YES;
  [self wake];
}

- (void)boostsChanged {
  _needsLists = YES;
  [self wake];
}

- (void)setNews:(int)count forTab:(TsubasaTab)tab {
  [_strip setNews:count forTab:tab];
}

- (void)pictureOfTab:(TsubasaTab)tab size:(NSSize)size done:(void (^)(NSImage*))done {
  [self captureTab:tab size:size done:done];
}

// Rewind, over everything (not in a private window: nothing in it is kept).
- (void)rewind {
  if (_private) {
    [self privateBeep];
    return;
  }
  [_bar closePopover];
  // Once the panel or menu it came from has gone.
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (me) TsubasaRewindToggle(me, me->_root);
  });
}

- (void)boostToast:(NSString*)text symbol:(NSString*)symbol tab:(TsubasaTab)tab {
  [_strip toastIn:tab text:text symbol:symbol];
}

// "Boost this page…" (typed for the person to finish) and Repair (asked at once): the agent chat
// with the page in it.
- (void)boostWithAgent:(TsubasaTab)tab text:(NSString*)text send:(BOOL)send {
  // A private window's pages stay out of agents' chats, which are kept.
  if (_private) {
    [self privateBeep];
    return;
  }
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me) return;
    TsubasaAgentChatOpen(me, me->_root, tab);
    if (send) {
      TsubasaAgentChatAsk(text);
    } else {
      TsubasaAgentChatPrefill(text);
    }
  });
}

- (void)watchTab:(TsubasaTab)tab {
  // A private window's pages stay out of agents' chats, which are kept.
  if (_private) {
    [self privateBeep];
    return;
  }
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me) return;
    TsubasaAgentChatOpen(me, me->_root, tab);
    TsubasaAgentChatPrefill(@"Tell me when ");
  });
}

- (void)shareTab:(TsubasaTab)tab withAgents:(BOOL)share {
  if (!_agentShared) _agentShared = [NSMutableSet set];
  if (share) {
    [_agentShared addObject:@(tab)];
  } else {
    [_agentShared removeObject:@(tab)];
  }
  [_strip toastIn:tab
             text:share ? @"Agents can use this page" : @"Agents can't use this page now"
           symbol:share ? @"sparkle" : @"lock.fill"];
  _needsLists = YES;
  [self wake];
}

- (NSSet<NSNumber*>*)agentSharedTabs {
  return _agentShared ?: [NSSet set];
}

- (void)agentAsksForTab:(TsubasaTab)tab why:(NSString*)why done:(void (^)(BOOL))done {
  NSString* url = [self addressOfTab:tab];
  NSString* site = url ? [NSURL URLWithString:url].host : nil;
  if ([site hasPrefix:@"www."]) site = [site substringFromIndex:4];
  NSDictionary* prompt = @{
    @"site" : @"Your agent",
    @"after" : [NSString stringWithFormat:@" wants to use %@", site.length ? site : @"this page"],
    @"items" : @[ @{@"symbol" : @"sparkle", @"text" : why.length ? why : @"To read and act on it, signed in as you"} ],
    @"answers" : @[ @[ @"Not this one", @0, @NO ], @[ @"Allow", @1, @YES ] ],
  };
  [_strip showHandoff:nil site:nil forTab:tab ui:_look.ui > 0 ? _look.ui : 1 prompt:prompt done:^(uint32_t answer) { done(answer == 1); }];
}

- (void)agentPointer:(NSPoint)point tab:(TsubasaTab)tab click:(BOOL)click {
  [_strip agentPointer:point forTab:tab click:click];
}

- (void)agentHandoff:(NSString*)message tab:(TsubasaTab)tab done:(void (^)(uint32_t))done {
  NSString* url = [self addressOfTab:tab];
  NSString* site = url ? [NSURL URLWithString:url].host : nil;
  if ([site hasPrefix:@"www."]) site = [site substringFromIndex:4];
  // The card on the page and (for the chat's agent) one in the chat: whichever answers first.
  __block BOOL answered = NO;
  __weak TsubasaWindowController* weak = self;
  void (^once)(uint32_t) = ^(uint32_t answer) {
    if (answered) return;
    answered = YES;
    TsubasaWindowController* me = weak;
    [me->_strip closePromptForTab:tab];
    TsubasaAgentChatAnswered();
    done(answer);
  };
  [_strip showHandoff:message site:site forTab:tab ui:_look.ui > 0 ? _look.ui : 1 done:once];
  TsubasaAgentChatNeeds(message, once);
}

- (void)importSources:(void (^)(NSArray<NSDictionary<NSString*, id>*>*))done {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaImportSources:)]) {
    [d tsubasaImportSources:done];
  } else {
    done(@[]);
  }
}

- (void)importFrom:(NSDictionary*)source
         bookmarks:(BOOL)bookmarks
           history:(BOOL)history
            spaces:(BOOL)spaces
              done:(void (^)(NSString*))done {
  NSMutableArray<NSString*>* said = [NSMutableArray array];
  // Arc's spaces are Tsubasa's own: made here, from its sidebar file.
  NSString* sidebar = source[@"arcSidebar"];
  if (spaces && sidebar.length) {
    NSString* json = [NSString stringWithContentsOfFile:sidebar encoding:NSUTF8StringEncoding error:nil];
    uint32_t pages = 0, pins = 0;
    const uint32_t made = json ? tsubasa_core_import_arc(_core, json.UTF8String, &pages, &pins) : 0;
    if (made) {
      [said addObject:[NSString stringWithFormat:@"%u space%@ with %u pinned page%@%@", made, made == 1 ? @"" : @"s", pages,
                                                 pages == 1 ? @"" : @"s",
                                                 pins ? [NSString stringWithFormat:@", %u favorite%@ in ⌘T", pins, pins == 1 ? @"" : @"s"] : @""]];
      _needsLists = YES;
      [self wake];
    } else {
      [said addObject:@"Arc's spaces couldn't be read"];
    }
  }
  id<TsubasaWindowDelegate> d = self.delegate;
  if ((bookmarks || history) && [d respondsToSelector:@selector(tsubasaImportFrom:bookmarks:history:done:)]) {
    [d tsubasaImportFrom:source[@"id"]
               bookmarks:bookmarks
                 history:history
                    done:^(NSDictionary* r) {
                      const int b = [r[@"bookmarks"] intValue], p = [r[@"pages"] intValue];
                      if (b > 0) [said addObject:[NSString stringWithFormat:@"%d bookmark%@", b, b == 1 ? @"" : @"s"]];
                      if (p > 0) [said addObject:[NSString stringWithFormat:@"%d page%@ of history", p, p == 1 ? @"" : @"s"]];
                      if (b < 0 || p < 0) [said addObject:@"bookmarks and history"];
                      if ([r[@"error"] length]) [said addObject:r[@"error"]];
                      done(said.count ? [said componentsJoinedByString:@", "] : @"Nothing to import");
                    }];
    return;
  }
  done(said.count ? [said componentsJoinedByString:@", "] : @"Nothing to import");
}

- (void)setTab:(TsubasaTab)tab hoverURL:(NSString*)url {
  [_strip showLink:url ?: @"" forTab:tab];
}

- (void)setMemory:(NSDictionary*)memory {
  NSDictionary* tabs = [memory[@"tabs"] isKindOfClass:NSDictionary.class] ? memory[@"tabs"] : @{};
  std::vector<TsubasaId> ids;
  std::vector<uint32_t> mb;
  for (NSNumber* tab in tabs) {
    ids.push_back(tab.unsignedLongLongValue);
    mb.push_back([tabs[tab] unsignedIntValue]);
  }
  tsubasa_core_set_memory(_core, [memory[@"total"] unsignedIntValue], ids.data(), mb.data(), static_cast<uint32_t>(ids.size()));
  if (getenv("TSUBASA_DEBUG_MEMORY")) fprintf(stderr, "tsubasa: memory %u MB; pages %s\n", [memory[@"total"] unsignedIntValue], [[tabs.allValues componentsJoinedByString:@" "] UTF8String]);
  _needsLists = YES;
  [self wake];
}

- (void)setTab:(TsubasaTab)tab shield:(NSDictionary*)state {
  if (!state || [_shield[@(tab)] isEqualToDictionary:state]) return;
  _shield[@(tab)] = [state copy];
  _needsLists = YES;
  [self wake];
}

- (NSDictionary*)shieldStateForTab:(TsubasaTab)tab {
  return _shield[@(tab)];
}

// --- Picture in picture ---
// A page playing video that leaves the screen (another space, scrolled away, closed into Overview
// is still on screen) floats its video (Chromium's picture in picture), and it comes back into the
// page when the page is on screen again. On for every site; off per site (kept with the settings)
// from a page's grip or ⌘T.

- (BOOL)pipOffForTab:(TsubasaTab)tab {
  NSString* url = [self addressOfTab:tab];
  return url.length && !tsubasa_core_pip_on_for(_core, url.UTF8String);
}

- (int)pipStateForTab:(TsubasaTab)tab {
  NSDictionary* m = _media[@(tab)];
  if (![m[@"video"] boolValue]) return 0;
  return [self pipOffForTab:tab] ? 2 : 1;
}

- (void)togglePipForTab:(TsubasaTab)tab {
  NSString* url = [self addressOfTab:tab];
  if (!tab || !url.length) return;
  NSNumber* key = @(tab);
  const BOOL off = ![self pipOffForTab:tab];
  tsubasa_core_pip_site(_core, url.UTF8String, off ? 0 : 1);
  if (off) {
    if ([_media[key][@"pip"] boolValue] && [_pipAuto containsObject:key]) [self media:tab action:9];
    [_pipAuto removeObject:key];
  }
  NSString* host = [NSURL URLWithString:url].host ?: url;
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  [_strip toastIn:tab
             text:[NSString stringWithFormat:off ? @"Picture in picture off for %@" : @"Picture in picture on for %@", host]
           symbol:off ? @"pip.remove" : @"pip.enter"];
  _needsLists = YES;
  [self wake];
  [self checkPip];
}

// Whether a page is there to watch: its column on screen, most of it.
- (BOOL)pipSeen:(TsubasaTab)tab {
  const NSRect f = [self windowFrameOfTab:tab];
  if (NSIsEmptyRect(f) || !_root.window.visible) return NO;
  const NSRect in = NSIntersectionRect(f, [_root convertRect:_root.bounds toView:nil]);
  return in.size.width * in.size.height >= 0.4 * f.size.width * f.size.height;
}

- (void)checkPip {
  if (!_media.count && !_pipAuto.count) return;
  for (NSNumber* key in [_media.allKeys copy]) {
    NSDictionary* m = _media[key];
    const TsubasaTab tab = key.unsignedLongLongValue;
    const BOOL seen = [self pipSeen:tab];
    if (seen) {
      [_pipLeaving removeObject:key];
      if ([m[@"video"] boolValue] && [m[@"playing"] boolValue]) {
        [_pipWatched addObject:key];
      } else {
        [_pipWatched removeObject:key];
      }
      // Back on the page: the video goes back into it.
      if ([_pipAuto containsObject:key]) {
        [_pipAuto removeObject:key];
        if ([m[@"pip"] boolValue]) [self media:tab action:9];
      }
      continue;
    }
    // Only a video you were watching: not one that starts by itself in a page you aren't on.
    if (![_pipWatched containsObject:key] || ![m[@"video"] boolValue] || ![m[@"playing"] boolValue] || [m[@"pip"] boolValue] ||
        [self pipOffForTab:tab] || [_pipAuto containsObject:key] || [_pipLeaving containsObject:key]) {
      continue;
    }
    // Gone: float it in a moment if it's still gone (not a page the strip only swept past).
    [_pipLeaving addObject:key];
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me || ![me->_pipLeaving containsObject:key]) return;
      [me->_pipLeaving removeObject:key];
      NSDictionary* now = me->_media[key];
      if (!now || ![now[@"playing"] boolValue] || [now[@"pip"] boolValue] || [me pipOffForTab:tab] ||
          [me pipSeen:tab]) {
        return;
      }
      [me->_pipAuto addObject:key];
      [me->_pipWatched removeObject:key];
      [me media:tab action:8];
    });
  }
  // Pages that stopped playing anything (or closed) aren't Tsubasa's to bring back any more.
  for (NSNumber* key in [_pipAuto copy]) {
    if (!_media[key]) [_pipAuto removeObject:key];
  }
  for (NSNumber* key in [_pipWatched copy]) {
    if (!_media[key]) [_pipWatched removeObject:key];
  }
}

- (void)toggleShieldForTab:(TsubasaTab)tab {
  NSString* url = [self addressOfTab:tab];
  if (!url.length) return;
  const BOOL on = !tsubasa_shield_on_for(url.UTF8String);
  tsubasa_core_shield_site(_core, url.UTF8String, on);
  NSString* host = [NSURL URLWithString:url].host ?: url;
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  [_strip toastIn:tab
             text:on ? [NSString stringWithFormat:@"Shield on for %@", host] : [NSString stringWithFormat:@"Shield off for %@", host]
           symbol:on ? @"checkmark.shield.fill" : @"shield.slash"];
  id<TsubasaWindowDelegate> d = self.delegate;
  [d tsubasaNavigateTab:tab action:2];
  [self wake];
}

- (void)devToolsWidthChosen:(CGFloat)width {
  _devWidth = width > 0 ? width : -1;
}

- (BOOL)devToolsOpenForTab:(TsubasaTab)tab {
  return _devtools[@(tab)] != nil;
}

- (void)developer:(TsubasaTab)tab action:(uint32_t)action {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaDeveloper:action:)]) [d tsubasaDeveloper:tab action:action];
  // Inspect toggles picking an element (DevTools' own toggle); closing DevTools ends it. Tsubasa
  // keeps the state itself: on with Inspect, off when the page is clicked (the pick), esc, or again.
  if (action == 2) {
    [self setInspecting:![_inspecting containsObject:@(tab)] tab:tab];
  } else if (action == 0 || action == 3) {
    [self setInspecting:NO tab:tab];
  }
}

- (void)setInspecting:(BOOL)on tab:(TsubasaTab)tab {
  if (on) [_inspecting addObject:@(tab)];
  else [_inspecting removeObject:@(tab)];
  [_strip setInspecting:on forTab:tab];
}

// Without reading the page list again: that would free the strings of the list a rebuild is still
// drawing from (faviconForTab: asks this for every page in the middle of one).
- (NSString*)addressOfTab:(TsubasaTab)tab {
  if (!_core) return nil;
  char buf[2048];
  const uint32_t n = tsubasa_core_page_url(_core, tab, buf, sizeof buf);
  if (n == 0) return nil;
  if (n < sizeof buf) return @(buf);
  std::vector<char> big(n + 1);
  tsubasa_core_page_url(_core, tab, big.data(), n + 1);
  return @(big.data());
}

- (void)openExternalURL:(NSString*)url {
  if (!_core || !url.length) return;
  [_overlays openMiniEarly];
  tsubasa_core_open_mini(_core, url.UTF8String);
  [self wake];
}

- (NSDictionary<NSString*, id>*)searchEngines {
  id<TsubasaWindowDelegate> d = self.delegate;
  return [d respondsToSelector:@selector(tsubasaSearchEngines)] ? [d tsubasaSearchEngines] : nil;
}

- (void)setSearchEngine:(NSUInteger)index {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaSetSearchEngine:)]) [d tsubasaSetSearchEngine:index];
}

- (NSNumber*)preloadsPages {
  id<TsubasaWindowDelegate> d = self.delegate;
  return [d respondsToSelector:@selector(tsubasaPreloadsPages)] ? [d tsubasaPreloadsPages] : nil;
}

- (void)setPreloadsPages:(BOOL)on {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaSetPreloadsPages:)]) [d tsubasaSetPreloadsPages:on];
}

// Pages out of sight for as long as Settings says go to sleep, if the browser says nothing in them
// would be lost. `hours` < 0: as set. Returns how many.
- (NSUInteger)sleepUnseenPagesAfter:(double)hours {
  id<TsubasaWindowDelegate> d = self.delegate;
  if (![d respondsToSelector:@selector(tsubasaTabsToSleep:hiddenFor:)]) return 0;
  if (hours < 0) {
    TsubasaSettings s;
    tsubasa_core_settings(_core, &s);
    if (!s.sleep_hours) return 0;
    hours = s.sleep_hours;
  }
  std::vector<TsubasaId> ids(1024);
  const uint32_t n = tsubasa_core_may_sleep(_core, ids.data(), static_cast<uint32_t>(ids.size()));
  if (!n) return 0;
  NSMutableArray<NSNumber*>* tabs = [NSMutableArray arrayWithCapacity:n];
  for (uint32_t i = 0; i < n; ++i) [tabs addObject:@(ids[i])];
  NSArray<NSNumber*>* ready = [d tsubasaTabsToSleep:tabs hiddenFor:hours * 3600];
  for (NSNumber* tab in ready) tsubasa_core_sleep(_core, tab.unsignedLongLongValue);
  if (ready.count) [self wake];
  return ready.count;
}

- (NSRect)peekOrigin {
  if (!_lastDownAt || CACurrentMediaTime() - _lastDownAt > 4) return NSZeroRect;
  return NSMakeRect(_lastDown.x - 60, _lastDown.y - 14, 120, 28);
}

- (void)peekTab:(TsubasaTab)tab {
  tsubasa_core_tab_float(_core, tab, 1);
  [self wake];
}

- (BOOL)peekShiftClicks {
  TsubasaSettings settings;
  tsubasa_core_settings(_core, &settings);
  return settings.peek_shift != 0;
}

- (void)startPrivateFrom:(TsubasaWindowController*)main {
  _private = YES;
  _mainController = main;
  // The last password used on a site is remembered: not from here.
  _logins = nil;
  tsubasa_core_private(_core, main ? main.core : nullptr);
  _needsLists = YES;
  [self wake];
  // Opened without a page: ⌘T's up, ready to type.
  __weak TsubasaWindowController* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me || !me->_link || me->_focused || me->_panel.shown) return;
    tsubasa_core_panel_open(me->_core, 0);
    [me wake];
  });
  [self runTestActs:getenv("TSUBASA_TEST_PRIVATE_ACTS")];
}

- (void)endPrivate {
  self.delegate = nil;
  TsubasaCloseSiteCard();
  // The display link holds this controller.
  [_link invalidate];
  _link = nil;
  [_root removeFromSuperview];
  [_favicons removeAllObjects];
  [_favKept removeAllObjects];
  [_snapshots removeAllObjects];
  [_sleepPictures removeAllObjects];
}

// Debugging: TSUBASA_TEST_ACTS (TSUBASA_TEST_PRIVATE_ACTS: in a private window) = "8:bookmark,9:marks":
// what to do to the focused page, and how many seconds in. snap=<path.png> pictures the window.
- (void)runTestActs:(const char*)acts {
  if (!acts) return;
  __weak TsubasaWindowController* weak = self;
  for (NSString* act in [@(acts) componentsSeparatedByString:@","]) {
    NSRange colon = [act rangeOfString:@":"];
    if (colon.location == NSNotFound) continue;
    const double at = [act substringToIndex:colon.location].doubleValue;
    // "over click=…": to the page in Peek or the mini window (click, code, type and js only).
    NSString* whole = [act substringFromIndex:NSMaxRange(colon)];
    const BOOL over = [whole hasPrefix:@"over "];
    NSString* what = over ? [whole substringFromIndex:5] : whole;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(at * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      const TsubasaTab tab = over ? (me->_overlays.miniTab ?: me->_overlays.peekTab) : me->_focused;
      NSWindow* window = over ? ([me pageViewOfTab:tab].window ?: me->_window) : me->_window;
      NSString* said = @"";
      if ([what isEqualToString:@"bookmark"]) {
        [me toggleBookmarkForTab:tab];
        said = @([me bookmarkStateForTab:tab]).stringValue;
      } else if ([what isEqualToString:@"marks"]) {
        if ([me.delegate respondsToSelector:@selector(tsubasaBookmarksMatching:)]) {
          for (NSDictionary* mark in [me.delegate tsubasaBookmarksMatching:@""]) {
            said = [said stringByAppendingFormat:@"[%@ | %@ | %@]", mark[@"folder"], mark[@"title"], mark[@"url"]];
          }
        }
      } else if ([what isEqualToString:@"tour"]) {
        [me showTourAside:YES];
      } else if ([what hasPrefix:@"tour="]) {
        // An act in the one that's shown ("tour=key cmd+t"), or its picture: drawn again ("tour=picture
        // /path.png") or as it is on the screen ("tour=screen /path.png").
        NSString* it = [what substringFromIndex:5];
        if ([it hasPrefix:@"screen "]) {
          for (NSWindow* w in NSApp.windows) {
            if (w.visible && [w.className isEqualToString:@"TourWindow"]) said = @([me snapshot:w to:[it substringFromIndex:7]]).stringValue;
          }
        } else said = !TsubasaTourShown() ? (me->_panel.shown ? @"no tour, and ⌘T" : @"no tour")
               : [it hasPrefix:@"picture "] ? @(TsubasaTourPicture([it substringFromIndex:8])).stringValue
                                            : TsubasaTourTest(it);
      } else if ([what isEqualToString:@"reader"]) {
        [me toggleReaderForTab:tab];
      } else if ([what isEqualToString:@"readeron"]) {
        [me readerOnForTab:tab done:^(BOOL on) { fprintf(stderr, "tsubasa: act readeron: %d\n", on); }];
      } else if ([what isEqualToString:@"print"]) {
        // Unseen: macOS puts its panel on the person's screen.
        NSTimer* hide = [NSTimer timerWithTimeInterval:0.002 repeats:YES block:^(NSTimer*) {
          if (NSWindow* panel = NSApp.modalWindow) panel.alphaValue = 0;
        }];
        [NSRunLoop.mainRunLoop addTimer:hide forMode:NSRunLoopCommonModes];
        [me printTab:tab];
      } else if ([what isEqualToString:@"modal"]) {
        NSWindow* panel = NSApp.modalWindow;
        said = panel ? [NSString stringWithFormat:@"%@ \"%@\"", panel.class, panel.title] : @"none";
      } else if ([what isEqualToString:@"endmodal"]) {
        if (NSApp.modalWindow) [NSApp stopModalWithCode:NSModalResponseCancel];
      } else if ([what hasPrefix:@"key="]) {
        // ⌘ and a letter, sent to the window.
        NSString* letter = [what substringFromIndex:4];
        [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
                                         timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:me->_window.windowNumber context:nil
                                        characters:letter charactersIgnoringModifiers:letter isARepeat:NO keyCode:[letter isEqualToString:@"d"] ? 2 : 35]];
      } else if ([what isEqualToString:@"shut"] || [what isEqualToString:@"undo"]) {
        // ⌘W on the page in front; ⇧⌘T.
        NSString* letter = [what isEqualToString:@"shut"] ? @"w" : @"t";
        const NSEventModifierFlags flags = NSEventModifierFlagCommand | ([what isEqualToString:@"undo"] ? NSEventModifierFlagShift : 0);
        [me handleKey:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
                                      timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:me->_window.windowNumber context:nil
                                     characters:letter charactersIgnoringModifiers:letter isARepeat:NO keyCode:[letter isEqualToString:@"w"] ? 13 : 17]];
      } else if ([what hasPrefix:@"set="]) {
        // A setting, as tsubasa_core_set's `which value`.
        NSArray<NSString*>* v = [[what substringFromIndex:4] componentsSeparatedByString:@" "];
        if (v.count == 2) tsubasa_core_set(me->_core, static_cast<uint32_t>(v[0].intValue), static_cast<uint32_t>(v[1].intValue));
        [me wake];
      } else if ([what isEqualToString:@"strip"]) {
        // Each page's address, width and pin, in order, the one in front in brackets.
        std::vector<TsubasaPageInfo> pages(256);
        pages.resize(tsubasa_core_pages(me->_core, 0, pages.data(), 256));
        NSMutableArray* all = [NSMutableArray array];
        for (const TsubasaPageInfo& p : pages) {
          NSString* one = [NSString stringWithFormat:@"%s%s w%d", [NSURL URLWithString:@(p.url ?: "")].path.UTF8String ?: "?",
                                                     p.flags & kTsubasaPagePinned ? "*" : "", static_cast<int>(p.width)];
          [all addObject:p.flags & kTsubasaPageFocused ? [NSString stringWithFormat:@"[%@]", one] : one];
        }
        said = [all componentsJoinedByString:@" "];
      } else if ([what hasPrefix:@"menu="]) {
        // A menu bar item by its title's start, as clicked.
        said = @"no such item";
        for (NSMenuItem* top in NSApp.mainMenu.itemArray) {
          for (NSMenuItem* item in top.submenu.itemArray) {
            if (![item.title hasPrefix:[what substringFromIndex:5]]) continue;
            [top.submenu update];
            if (!item.enabled) {
              // Only the window in front has these on.
              said = [NSString stringWithFormat:@"%@ is off (active %d, key %@, main %@)", item.title, NSApp.isActive, NSApp.keyWindow.class, NSApp.mainWindow.class];
              goto done;
            }
            said = [NSString stringWithFormat:@"%@ (%@, %s)", item.title, item.keyEquivalent, item.enabled ? "on" : "off"];
            [NSApp sendAction:item.action to:item.target from:item];
            goto done;
          }
        }
      done:;
      } else if ([what hasPrefix:@"ext="]) {
        // An extension's button, by its name.
        said = @"no such extension";
        for (NSDictionary* e in me->_extensions) {
          if (![e[@"name"] isEqual:[what substringFromIndex:4]]) continue;
          [me.delegate tsubasaExtension:e[@"id"] action:0];
          said = @"pressed";
        }
      } else if ([what isEqualToString:@"side"]) {
        // The side panels showing: their page, and their frame in the window.
        for (NSNumber* t in me->_sides) {
          NSView* v = me->_sides[t];
          const NSRect f = v.window ? [v convertRect:v.bounds toView:nil] : NSZeroRect;
          said = [said stringByAppendingFormat:@"[page %@ of %u: %@, page at %@]", t, [me tsubasaTestPageCount], NSStringFromRect(f), NSStringFromRect([me windowFrameOfTab:t.unsignedLongLongValue])];
        }
      } else if ([what isEqualToString:@"rewind"]) {
        said = TsubasaRewindTest();
        [me rewind];
      } else if ([what hasPrefix:@"go="]) {
        // To the page whose address has this in it.
        std::vector<TsubasaPageInfo> pages(256);
        pages.resize(tsubasa_core_pages(me->_core, 0, pages.data(), 256));
        for (const TsubasaPageInfo& p : pages) {
          if (![@(p.url ?: "") containsString:[what substringFromIndex:3]]) continue;
          tsubasa_core_focus(me->_core, p.id);
          said = @(p.url);
          break;
        }
        [me wake];
      } else if ([what hasPrefix:@"settings="]) {
        [me showSettings:[what substringFromIndex:9].intValue];
      } else if ([what hasPrefix:@"snapkey="]) {
        // The window in front of the others (Settings), as a picture.
        for (NSWindow* w in NSApp.orderedWindows) {
          if (w == me->_window || !w.visible || w.frame.size.width < 400) continue;
          said = @([me snapshot:w to:[what substringFromIndex:8]]).stringValue;
          break;
        }
      } else if ([what hasPrefix:@"cut="]) {
        TsubasaCutOut(tab, [what substringFromIndex:4]);
      } else if ([what hasPrefix:@"carry="]) {
        // The focused page carried by its grip so many points in half a second and let go: how it
        // lands (its left edge, points from where it ends up; its scale; the longest frame).
        const TsubasaTab held = me->_focused;
        NSView* column = [me->_strip columnOf:held];
        const NSRect f = [me windowFrameOfTab:held];
        const NSPoint grab = NSMakePoint(NSMidX(f), NSMaxY(f) - 15);
        const CGFloat dx = [what substringFromIndex:6].doubleValue;
        auto mouse = ^(NSEventType t, CGFloat x) {
          [me->_window sendEvent:[NSEvent mouseEventWithType:t location:NSMakePoint(grab.x + x, grab.y - 10) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                                windowNumber:me->_window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:t == NSEventTypeLeftMouseUp ? 0 : 1]];
        };
        mouse(NSEventTypeLeftMouseDown, 0);
        for (int i = 1; i <= 50; ++i) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 10 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ mouse(NSEventTypeLeftMouseDragged, dx * i / 50); });
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          const CFTimeInterval start = CACurrentMediaTime();
          NSMutableArray<NSArray<NSNumber*>*>* frames = [NSMutableArray array];
          me->_testFrame = ^(CFTimeInterval at) {
            CALayer* l = column.layer;
            [frames addObject:@[ @((at - start) * 1000), @(NSMinX(l.frame)), @(l.transform.m11) ]];
          };
          mouse(NSEventTypeLeftMouseUp, dx);
          const double up = (CACurrentMediaTime() - start) * 1000;
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            me->_testFrame = nil;
            const double end = NSMinX(column.layer.frame);
            int late = 0;
            double worst = 0, worstAt = 0, last = up, there = 0, away = 0, jump = 0;
            NSMutableString* path = [NSMutableString string];
            for (NSUInteger i = 0; i < frames.count; ++i) {
              const double t = frames[i][0].doubleValue, off = frames[i][1].doubleValue - end, s = frames[i][2].doubleValue;
              if (i && t < 900 && t - last > worst) worst = t - last, worstAt = t;
              if (i && t < 900 && t - last > 14) ++late;
              last = t;
              if (std::abs(off) > 3 || std::abs(s - 1) > 0.004) there = t;
              if (i) {
                const double d = std::abs(off) - std::abs(frames[i - 1][1].doubleValue - end);
                if (d > 0) away += d;
                if (t > 250) jump = std::max(jump, std::abs(frames[i][1].doubleValue - frames[i - 1][1].doubleValue));
              }
              if (i % 6 == 0 && t < 800) [path appendFormat:@" %.0fms:%.0f/%.2f", t, off, s];
            }
            fprintf(stderr, "tsubasa: act carried: letting go took %.1f ms; there after %.0f ms; %.0f pt the wrong way; late jump %.0f pt; first frame %.0f ms; longest frame %.1f ms (at %.0f; %d late);%s\n", up, there, away, jump,
                    frames.count ? frames[0][0].doubleValue : -1, worst, worstAt, late, path.UTF8String);
          });
        });
      } else if ([what hasPrefix:@"drag="]) {
        // "x y x y": the mouse, from there to there, in the window's points from its top left.
        NSArray<NSString*>* n = [[what substringFromIndex:5] componentsSeparatedByString:@" "];
        if (n.count == 4) {
          auto at = ^(double x, double y) { return [me->_root convertPoint:NSMakePoint(x, y) toView:nil]; };
          const double x0 = n[0].doubleValue, y0 = n[1].doubleValue, x1 = n[2].doubleValue, y1 = n[3].doubleValue;
          auto send = ^(NSEventType t, NSPoint p) {
            [NSApp sendEvent:[NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                            windowNumber:me->_window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
          };
          send(NSEventTypeLeftMouseDown, at(x0, y0));
          for (int i = 1; i <= 8; ++i) send(NSEventTypeLeftMouseDragged, at(x0 + (x1 - x0) * i / 8, y0 + (y1 - y0) * i / 8));
          send(NSEventTypeLeftMouseUp, at(x1, y1));
        }
      } else if ([what hasPrefix:@"click="]) {
        // "x y": a click in the page in front, in its points from its top left.
        NSArray<NSString*>* n = [[what substringFromIndex:6] componentsSeparatedByString:@" "];
        NSView* page = [me pageViewOfTab:tab];
        if (n.count == 2 && page) {
          [window makeFirstResponder:page];
          const NSPoint p = [page convertPoint:NSMakePoint(n[0].doubleValue, page.bounds.size.height - n[1].doubleValue) toView:nil];
          // Off-screen the window isn't key, and AppKit keeps a first click from its views.
          NSView* under = window.isKeyWindow ? nil : [page hitTest:[page.superview convertPoint:p fromView:nil]];
          for (NSEventType t : {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp}) {
            const BOOL up = t == NSEventTypeLeftMouseUp;
            NSEvent* e = [NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                        windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1];
            [NSApp sendEvent:e];
            if (up) [under mouseUp:e];
            else [under mouseDown:e];
          }
        }
      } else if ([what hasPrefix:@"passkeys="]) {
        // As the browser hands them over: "a@b.c d@e.f", and one on another device.
        NSMutableArray* passkeys = [NSMutableArray array];
        for (NSString* user in [[what substringFromIndex:9] componentsSeparatedByString:@" "]) {
          [passkeys addObject:@{@"title" : user, @"detail" : @"Passkey • Apple Passwords", @"kind" : @0}];
        }
        [passkeys addObject:@{@"title" : @"Use Passkey from Another Device", @"detail" : @"", @"kind" : @1}];
        said = @([me showPasskeys:passkeys forTab:tab use:^BOOL(NSInteger index) {
          if (index >= 0) fprintf(stderr, "tsubasa: passkey picked: %ld\n", (long)index);
          return YES;
        }]).stringValue;
      } else if ([what isEqualToString:@"logins"]) {
        said = TsubasaLoginAssistTest(me->_logins);
      } else if ([what hasPrefix:@"js="]) {
        // An expression (no commas), and what it gives.
        [me.delegate tsubasaRunScript:[what substringFromIndex:3] inTab:tab done:^(id v) { NSLog(@"tsubasa: js %@", v); }];
      } else if ([what hasPrefix:@"isolate="]) {
        TsubasaSpaceInfo spaces[64];
        const uint32_t n = tsubasa_core_spaces(me->_core, spaces, 64);
        for (uint32_t i = 0; i < n; ++i) {
          if (spaces[i].current) tsubasa_core_space_isolate(me->_core, i, [what hasSuffix:@"1"]);
        }
        [me wake];
      } else if ([what hasPrefix:@"wheel="]) {
        // A mouse wheel with ⌥ held: the strip's, wherever the pointer is.
        CGEventRef e = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitPixel, 1, [what substringFromIndex:6].intValue);
        CGEventSetFlags(e, kCGEventFlagMaskAlternate);
        [me routeScroll:[NSEvent eventWithCGEvent:e]];
        CFRelease(e);
      } else if ([what isEqualToString:@"board"]) {
        said = @(tsubasa_core_show_board(me->_core)).stringValue;
        [me wake];
      } else if ([what hasPrefix:@"cuttings"]) {
        said = TsubasaCuttingsTest([what hasPrefix:@"cuttings="] ? [what substringFromIndex:9] : @"");
      } else if ([what isEqualToString:@"downloads"]) {
        TsubasaShowDownloads(me, me->_root, 0);
        said = TsubasaDownloadsTest(@"");
      } else if ([what hasPrefix:@"downloads="]) {
        said = TsubasaDownloadsTest([what substringFromIndex:10]);
      } else if ([what hasPrefix:@"snappop="]) {
        // A popover's window, as a picture.
        for (NSWindow* w in NSApp.windows) {
          if (!w.visible || ![w.className containsString:@"Popover"]) continue;
          said = @([me snapshot:w to:[what substringFromIndex:8]]).stringValue;
          break;
        }
      } else if ([what hasPrefix:@"snaplogins="]) {
        // The list under a sign-in field, as a picture.
        for (NSWindow* w in NSApp.windows) {
          if (w.visible && [w.className isEqualToString:@"TsubasaLoginList"]) said = @([me snapshot:w to:[what substringFromIndex:11]]).stringValue;
        }
      } else if ([what hasPrefix:@"popover="]) {
        [me->_bar showPopover:[what substringFromIndex:8].intValue];
      } else if ([what isEqualToString:@"quit"]) {
        [NSApp terminate:nil];
      } else if ([what isEqualToString:@"pagefiles"]) {
        [me showPageFiles:tab];
      } else if ([what isEqualToString:@"rewound"]) {
        said = TsubasaRewindTest();
      } else if ([what isEqualToString:@"news"]) {
        TsubasaMemoryNext(tab);
      } else if ([what isEqualToString:@"card"]) {
        TsubasaShowSiteCard(me, tab, [me->_strip gripOf:tab]);
      } else if ([what hasPrefix:@"cardpress="]) {
        said = TsubasaSiteCardTest([what substringFromIndex:10]);
      } else if ([what hasPrefix:@"type="] || [what hasPrefix:@"code="]) {
        // Characters, or a key by its code ("36", "125+shift", "36+cmd"), sent to the window.
        const BOOL code = [what hasPrefix:@"code="];
        const NSEventModifierFlags held = !code ? 0 : ([what hasSuffix:@"+cmd"] ? NSEventModifierFlagCommand : 0) | ([what hasSuffix:@"+shift"] ? NSEventModifierFlagShift : 0) | ([what hasSuffix:@"+option"] ? NSEventModifierFlagOption : 0);
        NSString* t = [what substringFromIndex:5];
        for (NSUInteger i = 0; i < (code ? 1 : t.length); ++i) {
          NSString* ch = code ? @"" : [t substringWithRange:NSMakeRange(i, 1)];
          [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:held
                                                 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
                                                characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:code ? (unsigned short)t.intValue : 0]];
        }
      } else if ([what isEqualToString:@"title"]) {
        said = me->_window.title;
      } else if ([what isEqualToString:@"needs"]) {
        [me showAgentPage];  // the bar's button
      } else if ([what isEqualToString:@"asks"]) {
        said = [me->_strip promptSaid:tab];
      } else if ([what isEqualToString:@"peek"]) {
        [me peekTab:tab];
      } else if ([what isEqualToString:@"mini"]) {
        tsubasa_core_tab_float(me->_core, tab, 2);
        [me wake];
      } else if ([what isEqualToString:@"sideclose"]) {
        for (NSNumber* t in [me->_sides copy]) [me closeSideOfTab:t.unsignedLongLongValue];
      } else if ([what isEqualToString:@"next"]) {
        // The next page takes the focus.
        NSArray<NSString*>* order = [[me tsubasaTestOrder] componentsSeparatedByString:@" "];
        const NSUInteger i = [order indexOfObject:[NSString stringWithFormat:@"%llu", tab]];
        if (i != NSNotFound) tsubasa_core_focus(me->_core, order[(i + 1) % order.count].longLongValue);
        [me wake];
      } else if ([what isEqualToString:@"panel"]) {
        said = me->_panel.shown ? @"open" : @"closed";
      } else if ([what isEqualToString:@"close"]) {
        [me->_window performClose:nil];
      } else if ([what hasPrefix:@"snap="]) {
        said = @([me snapshotTo:[what substringFromIndex:5]]).stringValue;
      }
      fprintf(stderr, "tsubasa: act %s%s: %s (tab %llu, %lu windows)\n", me->_private ? "private " : "", what.UTF8String, said.UTF8String,
              (unsigned long long)tab, (unsigned long)[NSApp.windows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"visible == YES"]].count);
    });
  }
}

// Something a private window leaves to the main one.
- (void)privateBeep {
  NSBeep();
  if (_focused) [_strip toastIn:_focused text:@"Not in a private window" symbol:@"hand.raised.fill"];
  [self wake];
}

// The tour (tsubasa_tour.mm), over the whole screen this window is on.
- (void)showTour {
  if (!_core || TsubasaTourShown()) return;
  if (_private) return [self privateBeep];
  [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"TsubasaTourSeen"];
  [self showTourAside:NO];
}

- (void)showTourAside:(BOOL)aside {
  // An empty space's ⌘T waits till it's over.
  tsubasa_core_hold_panel(_core, 1);
  __weak TsubasaWindowController* weak = self;
  TsubasaShowTour(_window, aside,
                  ^(void (^found)(NSArray<NSDictionary*>*)) { [weak importSources:found]; },
                  ^(NSDictionary* source, void (^done)(NSString*)) {
                    [weak importFrom:source
                           bookmarks:[source[@"bookmarks"] boolValue]
                             history:[source[@"history"] boolValue]
                              spaces:[source[@"arcSidebar"] length] > 0
                                done:done];
                  },
                  ^BOOL { return TsubasaIsDefaultBrowser(); },
                  ^(void (^done)(void)) { aside ? done() : TsubasaMakeDefaultBrowser(done); },
                  ^{
                    TsubasaWindowController* me = weak;
                    if (!me) return;
                    // Under it, until it has cleared.
                    if (!aside) [me->_window makeKeyWindow];
                    if (me->_core) tsubasa_core_hold_panel(me->_core, 0);
                    [me wake];
                  });
}

// Tsubasa opened on this Mac for the first time: the tour comes first, as soon as there's a window for it
// to end in.
- (void)tourWhenReady:(int)tries {
  if (!_window.isVisible && tries > 0) {
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20), dispatch_get_main_queue(), ^{ [weak tourWhenReady:tries - 1]; });
    return;
  }
  if (_window.isVisible) return getenv("TSUBASA_TEST_TOUR") ? [self showTourAside:YES] : [self showTour];
  if (_core) tsubasa_core_hold_panel(_core, 0);
}

- (void)openStore:(NSString*)path {
  const BOOL opened = tsubasa_core_open_store(_core, path.fileSystemRepresentation);
  if (opened) {
    _needsLists = YES;
    [self wake];
  }
  // Nothing kept here, and no version of Tsubasa has run on this Mac (TsubasaStartUpdates, below, notes
  // this one). Tests have a display of their own, and ask for it: TSUBASA_TEST_TOUR=1.
  NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
  if (!opened && (TsubasaBenchScreen() ? getenv("TSUBASA_TEST_TOUR") != nullptr
                                       : ![defaults objectForKey:@"TsubasaLastBuild"] && ![defaults objectForKey:@"SULastCheckTime"] && ![defaults boolForKey:@"TsubasaTourSeen"])) {
    tsubasa_core_hold_panel(_core, 1);
    [self tourWhenReady:200];
  }
  _favDir = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Tsubasa Favicons"];
  // Short tab titles (Apple Intelligence) too: a page keeps its short name from one launch to the next.
  TsubasaKeepShortTitlesIn([path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Tsubasa Short Titles.plist"]);
  // The shield's lists live beside the store (in the profile).
  TsubasaStartShield([path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Shield"]);
  // Once per launch, with the real browser (not tests or benches, which have no store).
  TsubasaStartUpdates();
  TsubasaStartCrashReports();
  TsubasaStartMemory(path.stringByDeletingLastPathComponent, self, self.delegate);
  TsubasaStartCuttings(path.stringByDeletingLastPathComponent, self, self.delegate, _root, _strip.wallpaperView);
  TsubasaStartDownloads(path.stringByDeletingLastPathComponent, self, self.delegate);
  {
    // Unseen pages go to sleep: a look every 5 minutes. TSUBASA_TEST_AUTOSLEEP=<s> looks every 2 s,
    // for pages out of sight that long, and says how many.
    static NSTimer* timer;
    [timer invalidate];
    __weak TsubasaWindowController* weak = self;
    const char* test = getenv("TSUBASA_TEST_AUTOSLEEP");
    const double hours = test ? atof(test) / 3600 : -1;
    timer = [NSTimer scheduledTimerWithTimeInterval:test ? 2 : 300
                                            repeats:YES
                                              block:^(NSTimer*) {
                                                const NSUInteger n = [weak sleepUnseenPagesAfter:hours];
                                                if (hours >= 0 && n) fprintf(stderr, "tsubasa: autosleep %lu\n", (unsigned long)n);
                                              }];
    timer.tolerance = test ? 0 : 60;
  }
  TsubasaApplyAppIcon();
  // Agents: the socket goes in the browser's user data folder (the store is in its profile, one in).
  {
    __weak TsubasaWindowController* weakSelf = self;
    g_historyController = self;
    TsubasaStartAgents(path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent, self,
                       ^id<TsubasaWindowDelegate> { return weakSelf.delegate; },
                       ^NSWindow* { return weakSelf.window; });
    // Page watches: set up by agents, checked here while Tsubasa runs.
    TsubasaWatchesStart(self, path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent);
    // Boosts: the person's own changes to sites; the browser asks for a page's as it commits.
    TsubasaBoostsStart(self, path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent,
                       ^id<TsubasaWindowDelegate> { return weakSelf.delegate; });
  }
  // Debugging: TSUBASA_TEST_LIST=<s> shows the agent chats' list that long in, and opens the first
  // 3 s later.
  if (const char* list = getenv("TSUBASA_TEST_LIST")) {
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(atof(list) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      TsubasaAgentChatOpenList(me, me->_root);
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        TsubasaAgentChatType(@"\n");
      });
    });
  }
  // Debugging: TSUBASA_TEST_EXTPAGE=1 opens Manage extensions (as the bar does) 6 s in and logs
  // where it went 3 s later.
  if (getenv("TSUBASA_TEST_EXTPAGE")) {
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      [weak extension:@"" action:3];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        TsubasaWindowController* me = weak;
        if (!me) return;
        std::vector<TsubasaPageInfo> pages(64);
        pages.resize(tsubasa_core_pages(me->_core, 1, pages.data(), 64));
        for (const TsubasaPageInfo& p : pages) fprintf(stderr, "tsubasa: page %llu %s flags %u\n", p.id, p.url ?: "", p.flags);
      });
    });
  }
  // Debugging: TSUBASA_TEST_TYPE=<text>|<text>… opens the agent chat 5 s in and types each part a
  // second apart ("\n": Return), without asking.
  if (const char* type = getenv("TSUBASA_TEST_TYPE")) {
    NSArray* parts = [@(type) componentsSeparatedByString:@"|"];
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      [weak openAgentChat:YES];
      for (NSUInteger i = 0; i < parts.count; ++i) {
        NSString* part = [parts[i] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.5 + i) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          TsubasaAgentChatType(part);
        });
      }
    });
  }
  // Debugging: TSUBASA_TEST_ASK=<question> asks the agent 5 s in, about the page in front.
  if (const char* ask = getenv("TSUBASA_TEST_ASK")) {
    NSString* q = @(ask);
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      [me openAgentChat:YES];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TsubasaAgentChatAsk(q);
      });
      // TSUBASA_TEST_REOPEN=<s>: the capsule clicked that long after asking.
      if (const char* reopen = getenv("TSUBASA_TEST_REOPEN")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(atof(reopen) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          [weak showAgentPage];
        });
      }
    });
  }
  // TSUBASA_BENCH in the browser's own mode too (a restored profile: after 10 s, once its pages
  // are back).
  if (const char* bench = getenv("TSUBASA_BENCH")) {
    NSString* out = @(bench);
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      [weak runBench:out];
    });
  }
  // Recording the website's videos: TSUBASA_DEMO=<script> acts it out (see -runDemo:).
  if (const char* demo = getenv("TSUBASA_DEMO")) {
    NSString* path = @(demo);
    const char* delay = getenv("TSUBASA_DEMO_DELAY");
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((delay ? atof(delay) : 8) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
      [weak runDemo:path];
    });
  }
  // Debugging: TSUBASA_SNAP=path.png in the browser's own mode too (its window doesn't come
  // through showOnScreen:): the window 8 s after the store opens.
  if (const char* snap = getenv("TSUBASA_SNAP")) {
    NSString* shot = @(snap);
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      fprintf(stderr, "tsubasa-window: snapshot %s: %d\n", shot.UTF8String, [weak snapshotTo:shot]);
    });
  }
  [self runTestActs:getenv("TSUBASA_TEST_ACTS")];
  // Debugging: TSUBASA_TEST_TRANSLATE=1 translates the first page 6 s in and logs its text 5 s later.
  if (getenv("TSUBASA_TEST_TRANSLATE")) {
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      std::vector<TsubasaPageInfo> pages(64);
      pages.resize(tsubasa_core_pages(me->_core, 1, pages.data(), 64));
      if (pages.empty()) return;
      const TsubasaTab tab = pages[0].id;
      [me translateTab:tab original:NO];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weak.delegate tsubasaRunScript:@"document.body.innerText.replace(/\\s+/g, ' ').slice(0, 300)"
                                  inTab:tab
                                   done:^(id text) { fprintf(stderr, "tsubasa: translated text: %s\n", [[text description] UTF8String]); }];
      });
    });
  }
}

- (void)saveNow {
  if (_core && !_storeFrozen) tsubasa_core_save(_core);
  TsubasaCuttingsSave();
}

- (void)freezeStore:(BOOL)frozen {
  if (frozen && !_storeFrozen) [self saveNow];
  _storeFrozen = frozen;
}

// Saves a moment after things settle.
- (void)scheduleSave {
  if (_saveScheduled || !tsubasa_core_needs_save(_core)) return;
  _saveScheduled = YES;
  __weak TsubasaWindowController* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me) return;
    me->_saveScheduled = NO;
    [me saveNow];
  });
}

- (NSDictionary*)siteInfoForTab:(TsubasaTab)tab {
  id<TsubasaWindowDelegate> d = self.delegate;
  return [d respondsToSelector:@selector(tsubasaSiteInfoForTab:)] ? [d tsubasaSiteInfoForTab:tab] : nil;
}

- (void)site:(TsubasaTab)tab zoom:(int)step {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaSite:zoom:)]) [d tsubasaSite:tab zoom:step];
}

- (void)site:(TsubasaTab)tab permission:(NSString*)key setting:(int)setting {
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaSite:permission:setting:)]) [d tsubasaSite:tab permission:key setting:setting];
}

// --- Tabs ---

- (void)addTab:(TsubasaTab)tab view:(NSView*)view append:(BOOL)append active:(BOOL)active {
  [_strip addTab:tab view:view];
  tsubasa_core_tab_add(_core, tab, append ? 1 : 0, active ? 1 : 0);
  [self wake];
}

- (void)replaceTab:(TsubasaTab)tab view:(NSView*)view {
  if (![_strip columnOf:tab]) return;
  [_strip addTab:tab view:view];
  [self wake];
}

- (void)setTab:(TsubasaTab)tab asleep:(BOOL)asleep {
  tsubasa_core_tab_asleep(_core, tab, asleep ? 1 : 0);
  [self wake];
}

- (void)setFullscreenTab:(TsubasaTab)tab {
  if (tab == _fullscreenTab) return;
  if (tab && ![_strip columnOf:tab]) tab = 0;
  _fullscreenTab = tab;
  if (tab && !_fullscreenView) {
    _fullscreenView = [[NSView alloc] initWithFrame:_root.bounds];
    _fullscreenView.wantsLayer = YES;
    _fullscreenView.layer.backgroundColor = NSColor.blackColor.CGColor;
    _fullscreenView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
  if (tab) {
    // In front of everything Tsubasa draws (the bar, the strip, Peek, the panel).
    [_fullscreenView removeFromSuperview];
    _fullscreenView.frame = _root.bounds;
    [_root addSubview:_fullscreenView];
    [_strip setFullscreen:0 in:nil];
    [_strip setFullscreen:tab in:_fullscreenView];
    // The keyboard stays with the page (Esc leaves full screen; a player's own keys work).
    if (NSView* page = TsubasaKeyViewIn([_strip columnOf:tab])) [_window makeFirstResponder:page];
  } else {
    [_strip setFullscreen:0 in:nil];
    [_fullscreenView removeFromSuperview];
    [self keyboardToPageIfLost];
  }
  [self wake];
}

- (void)removeTab:(TsubasaTab)tab {
  if (tab == _fullscreenTab) {
    _fullscreenTab = 0;
    [_fullscreenView removeFromSuperview];
  }
  TsubasaBoostsTabClosed(tab);
  [_fitting removeObject:@(tab)];
  [_fitGaveUp removeObjectForKey:@(tab)];
  TsubasaLoginAssistTabClosed(_logins, tab);
  [_devtools removeObjectForKey:@(tab)];
  [_sides removeObjectForKey:@(tab)];
  [_developer removeObjectForKey:@(tab)];
  [_strip removeTab:tab];
  [_favicons removeObjectForKey:@(tab)];
  [_favOf removeObjectForKey:@(tab)];
  [_snapshots removeObjectForKey:@(tab)];
  [_sleepPictures removeObjectForKey:@(tab)];
  [_asleep removeObject:@(tab)];
  [_mediaLeaving removeObjectForKey:@(tab)];
  if (_media[@(tab)]) {
    [_media removeObjectForKey:@(tab)];
    [_mediaOrder removeObject:@(tab)];
    _needsLists = YES;
  }
  tsubasa_core_tab_remove(_core, tab);
  [self wake];
}

- (void)updateTab:(TsubasaTab)tab title:(NSString*)title url:(NSString*)url loading:(float)loading audio:(uint32_t)audio {
  tsubasa_core_tab_update(_core, tab, title.UTF8String, url.UTF8String, loading, audio);
  TsubasaBoostsTab(tab, url, loading);
  TsubasaLoginAssistTab(_logins, tab, url, loading);
  if (loading < 0 && tsubasa_core_page_fit_wanted(_core, tab) && ![_fitGaveUp[@(tab)] isEqualToString:url]) {
    [self fitWhenSettled:tab tries:2];
  }
  [self wake];
}

// A fitted page on a site it isn't fitted to yet has loaded: measured once it has settled a moment
// (pages still draw after their load), again a little later if there was nothing to measure yet.
- (void)fitWhenSettled:(TsubasaTab)tab tries:(int)tries {
  if ([_fitting containsObject:@(tab)]) return;
  [_fitting addObject:@(tab)];
  __weak TsubasaWindowController* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((tries == 2 ? 0.6 : 1.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me) return;
    if (!tsubasa_core_page_fit_wanted(me->_core, tab)) {
      [me->_fitting removeObject:@(tab)];
      return;
    }
    [me measureFit:tab
              last:NO
              done:^(BOOL fitted) {
                TsubasaWindowController* me2 = weak;
                if (!me2) return;
                [me2->_fitting removeObject:@(tab)];
                if (!fitted && tries > 1) {
                  [me2 fitWhenSettled:tab tries:tries - 1];
                } else if (!fitted) {
                  me2->_fitGaveUp[@(tab)] = [me2 addressOfTab:tab] ?: @"";
                }
              }];
  });
}

- (void)fitTab:(TsubasaTab)tab done:(void (^)(BOOL fitted))done {
  [self measureFit:tab last:NO done:done];
}

// Whether a page is as wide as the strip (it can't be shown wider).
- (BOOL)tabIsStripWide:(TsubasaTab)tab {
  TsubasaLook look;
  tsubasa_core_look(_core, &look);
  NSView* column = [_strip columnOf:tab];
  return column && column.frame.size.width >= _root.bounds.size.width - 2 * look.pad - 2;
}

// Measures a page and fits it to its site. A page whose content fills it may be built wider: it
// goes as wide as the strip, and is measured again there (`last`).
- (void)measureFit:(TsubasaTab)tab last:(BOOL)last done:(void (^)(BOOL fitted))done {
  void (^reply)(BOOL) = [done copy];
  __weak TsubasaWindowController* weak = self;
  TsubasaMeasureSite(self.delegate, tab, _window.backingScaleFactor ?: 2, last || [self tabIsStripWide:tab], ^(CGFloat points) {
    TsubasaWindowController* me = weak;
    if (getenv("TSUBASA_TEST_FIT")) fprintf(stderr, "tsubasa: fit %llu measured %.0f%s\n", (unsigned long long)tab, points, last ? " (wide)" : "");
    if (!me || points < 0) {
      if (reply) reply(NO);
      return;
    }
    if (points == kTsubasaFitWider) {
      tsubasa_core_page_width(me->_core, tab, 20000);  // fitted, not measured yet: the whole strip
      [me wake];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TsubasaWindowController* me2 = weak;
        if (me2) {
          [me2 measureFit:tab last:YES done:reply];
        } else if (reply) {
          reply(NO);
        }
      });
      return;
    }
    tsubasa_core_page_fit(me->_core, tab, static_cast<float>(points));
    [me wake];
    if (reply) reply(YES);
  });
}

- (void)setFavicon:(NSImage*)image forTab:(TsubasaTab)tab {
  if (image) {
    _favicons[@(tab)] = image;
    // Going from one site to another, the first one's icon is still there when the address has
    // changed: the same picture on another site isn't that site's.
    NSString* site = TsubasaFavSite([self addressOfTab:tab]);
    NSData* bytes = image.TIFFRepresentation;
    NSArray* was = _favOf[@(tab)];
    if (site && bytes && !(was && ![was[0] isEqual:site] && [was[1] isEqual:bytes])) {
      _favOf[@(tab)] = @[ site, bytes ];
      [self keepFavicon:image site:site];
    }
  } else {
    [_favicons removeObjectForKey:@(tab)];
  }
  _needsLists = YES;
  [self wake];
}

// Writes a site's favicon for the next launch (once a run a site; 32 px, PNG, off the main thread).
- (void)keepFavicon:(NSImage*)image site:(NSString*)site {
  if (!_favDir || !site || [_favSaved containsObject:site]) return;
  [_favSaved addObject:site];
  _favKept[site] = image;
  for (NSString* url in _siteIcons.allKeys) {
    if ([TsubasaFavSite(url) isEqual:site]) [_siteIcons removeObjectForKey:url];
  }
  NSString* path = [_favDir stringByAppendingPathComponent:[site stringByAppendingString:@".png"]];
  NSString* dir = _favDir;
  NSImage* source = image;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr pixelsWide:32 pixelsHigh:32
                                                                bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                               colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = NSMakeSize(16, 16);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [source drawInRect:NSMakeRect(0, 0, 16, 16)];
    [NSGraphicsContext restoreGraphicsState];
    NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png) return;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [png writeToFile:path atomically:YES];
  });
}

- (void)tabActivated:(TsubasaTab)tab {
  tsubasa_core_tab_activated(_core, tab);
  [self wake];
}

- (void)setPanelSuggestions:(NSArray<NSDictionary<NSString*, id>*>*)items forQuery:(NSString*)query {
  // "localhost", "local", ":3000": the servers running on this Mac first.
  if (TsubasaQueryWantsLocal(query)) {
    __weak TsubasaWindowController* weak = self;
    NSArray* browser = [items copy];
    NSArray* servers = TsubasaLocalServers(^{
      TsubasaWindowController* me = weak;
      if (!me || !me->_panel.shown) return;
      if (![me->_panel.field.stringValue isEqualToString:query]) return;
      [me setPanelSuggestions:browser forQuery:query];
    });
    NSString* digits = [[query componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet] componentsJoinedByString:@""];
    NSMutableArray* local = [NSMutableArray array];
    for (NSDictionary* sv in servers) {
      NSString* port = [sv[@"port"] stringValue];
      if (digits.length && ![port hasPrefix:digits] && ![query hasPrefix:@"127"]) continue;
      NSString* title = [NSString stringWithFormat:@"localhost:%@ · %@%@", port, sv[@"name"],
                                                   [sv[@"title"] length] ? [@" — " stringByAppendingString:sv[@"title"]] : @""];
      [local addObject:@{@"title" : title, @"url" : sv[@"url"], @"search" : @NO}];
    }
    NSMutableSet* have = [NSMutableSet set];
    for (NSDictionary* l in local) [have addObject:l[@"url"]];
    for (NSDictionary* it in items) {
      NSString* u = [it[@"url"] isKindOfClass:NSString.class] ? [it[@"url"] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]] : nil;
      if (u && [have containsObject:u]) continue;
      [local addObject:it];
    }
    items = local;
  }
  std::vector<TsubasaSuggestion> list;
  list.reserve(items.count);
  for (NSDictionary* item in items) {
    NSString* url = item[@"url"];
    if (![url isKindOfClass:NSString.class]) continue;
    NSString* title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : @"";
    list.push_back({title.UTF8String, url.UTF8String, [item[@"search"] boolValue] ? 1u : 0u, 0, 0, nullptr});
  }
  tsubasa_core_panel_suggest(_core, query.UTF8String, list.data(), static_cast<uint32_t>(list.size()));
  [self wake];
}

// The day a visit falls on, as the History scope groups them: Today, Yesterday,
// the weekday within the week, then the date (with the year when it isn't this one).
static NSString* HistoryDay(NSDate* date, NSDate* now) {
  NSCalendar* cal = NSCalendar.currentCalendar;
  if ([cal isDateInToday:date]) return @"Today";
  if ([cal isDateInYesterday:date]) return @"Yesterday";
  const NSInteger days = [cal components:NSCalendarUnitDay
                                fromDate:[cal startOfDayForDate:date]
                                  toDate:[cal startOfDayForDate:now]
                                 options:0].day;
  static NSDateFormatter *weekday, *dayMonth, *dayMonthYear;
  if (!weekday) {
    weekday = [[NSDateFormatter alloc] init];
    [weekday setLocalizedDateFormatFromTemplate:@"EEEE"];
    dayMonth = [[NSDateFormatter alloc] init];
    [dayMonth setLocalizedDateFormatFromTemplate:@"EEEEdMMMM"];
    dayMonthYear = [[NSDateFormatter alloc] init];
    [dayMonthYear setLocalizedDateFormatFromTemplate:@"EEEEdMMMMy"];
  }
  if (days >= 0 && days < 7) return [weekday stringFromDate:date];
  const BOOL thisYear = [cal component:NSCalendarUnitYear fromDate:date] == [cal component:NSCalendarUnitYear fromDate:now];
  return [(thisYear ? dayMonth : dayMonthYear) stringFromDate:date];
}

// Agents asking history (`tsubasa history`): the browser's answer for that query goes to them,
// not to ⌘T.
static NSMutableDictionary<NSString*, void (^)(NSArray*)>* g_historyWaiters;
static __weak TsubasaWindowController* g_historyController;

void TsubasaAgentHistory(NSString* query, void (^done)(NSArray<NSDictionary*>* items)) {
  TsubasaWindowController* c = g_historyController;
  if (!c || ![c.delegate respondsToSelector:@selector(tsubasaHistoryQuery:before:)]) return done(@[]);
  if (!g_historyWaiters) g_historyWaiters = [NSMutableDictionary dictionary];
  g_historyWaiters[query] = [done copy];
  [c.delegate tsubasaHistoryQuery:query before:0];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    id waiting = g_historyWaiters[query];
    if (waiting != (id)done) return;
    [g_historyWaiters removeObjectForKey:query];
    done(@[]);
  });
}

- (void)setPanelHistory:(NSArray<NSDictionary<NSString*, id>*>*)items
               forQuery:(NSString*)query
                 append:(BOOL)append
                   more:(BOOL)more {
  if (void (^waiting)(NSArray*) = append ? (void (^)(NSArray*))nil : g_historyWaiters[query]) {
    [g_historyWaiters removeObjectForKey:query];
    waiting(items ?: @[]);
    return;
  }
  NSDate* now = [NSDate date];
  NSMutableArray<NSString*>* days = [NSMutableArray array];  // keeps the strings alive
  std::vector<TsubasaSuggestion> list;
  list.reserve(items.count);
  for (NSDictionary* item in items) {
    NSString* url = item[@"url"];
    if (![url isKindOfClass:NSString.class]) continue;
    NSString* title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : @"";
    const double time = [item[@"time"] isKindOfClass:NSNumber.class] ? [item[@"time"] doubleValue] : 0;
    NSString* day = time > 0 ? HistoryDay([NSDate dateWithTimeIntervalSince1970:time], now) : @"";
    [days addObject:day];
    list.push_back({title.UTF8String, url.UTF8String, 0u,
                    static_cast<uint32_t>([item[@"visits"] isKindOfClass:NSNumber.class] ? [item[@"visits"] unsignedIntValue] : 0),
                    time, day.UTF8String});
  }
  tsubasa_core_panel_history(_core, query.UTF8String, list.data(), static_cast<uint32_t>(list.size()), append, more);
  [self wake];
}

// --- Separate logins ---

- (void)setTab:(TsubasaTab)tab partition:(uint64_t)partition {
  if (!_core) return;
  tsubasa_core_tab_partition(_core, tab, partition);
  [self wake];
}

- (void)clearPartition:(uint64_t)partition {
  id<TsubasaWindowDelegate> d = self.delegate;
  if (partition && [d respondsToSelector:@selector(tsubasaClearPartition:)]) [d tsubasaClearPartition:partition];
}

// A move across spaces with different logins: the page reloads there, so ask (a sheet on the
// window; its answer goes to the core).
- (void)confirmMove {
  TsubasaPendingMove m;
  if (!_core || !tsubasa_core_pending_move(_core, &m) || _confirm) return;
  NSString* title = m.title ? @(m.title) : @"";
  NSString* space = m.space_name ? @(m.space_name) : @"";
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = [NSString stringWithFormat:@"Open “%@” in %@?", title, space];
  alert.informativeText = m.into_own ? [NSString stringWithFormat:@"%@ has its own logins, so the page reloads there and may be signed in to another account, or signed out.", space]
                                     : [NSString stringWithFormat:@"%@ uses the shared logins, so the page reloads there with them.", space];
  [alert addButtonWithTitle:[@"Open in " stringByAppendingString:space]];
  [alert addButtonWithTitle:@"Cancel"];
  alert.icon = [NSImage imageWithSystemSymbolName:@"person.2.badge.key" accessibilityDescription:nil] ?: alert.icon;
  _confirm = alert;
  __weak TsubasaWindowController* weak = self;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse response) {
                  TsubasaWindowController* me = weak;
                  if (!me) return;
                  me->_confirm = nil;
                  tsubasa_core_confirm_move(me->_core, response == NSAlertFirstButtonReturn);
                  [me wake];
                  [me focusPageBeforeKey];
                }];
}

// --- Files a page asks for ---

- (void)pickFilesWithExtensions:(NSArray<NSString*>*)extensions
                       multiple:(BOOL)multiple
                          title:(NSString*)title
                           done:(void (^)(NSArray<NSURL*>*, BOOL))done {
  if (_panel.shown) tsubasa_core_panel_close(_core);
  [self wake];
  [_files pickWithExtensions:extensions ?: @[] multiple:multiple title:title done:done];
}

- (void)cancelFilePicker {
  [_files cancel];
}

// --- Find in page ---

- (void)showFindForTab:(TsubasaTab)tab step:(int)step {
  if (!_core || !tab) return;
  if (tab != _focused) {
    tsubasa_core_focus(_core, tab);
    [self wake];
  }
  if (!_findTexts) _findTexts = [NSMutableDictionary dictionary];
  NSString* last = _findTexts[@(tab)] ?: @"";
  const BOOL open = _findTab == tab && [_strip findTextIn:tab] != nil;
  if (!open) {
    if (_findTab && _findTab != tab) [self stopFinding];
    if (![_strip beginFindIn:tab text:last]) return;
    _findTab = tab;
    [self wake];  // the strip gives the grip the find bar's width
    // Reopened on the last search: show its matches again.
    if (last.length) [self findInTab:tab text:last forward:step >= 0 next:step != 0];
    return;
  }
  if (step == 0) {
    [_strip beginFindIn:tab text:last];  // focus the field, select its text
  } else if (last.length) {
    [self findInTab:tab text:last forward:step > 0 next:YES];
  }
}

- (void)findInTab:(TsubasaTab)tab text:(NSString*)text forward:(BOOL)forward next:(BOOL)next {
  if (!_findTexts) _findTexts = [NSMutableDictionary dictionary];
  _findTexts[@(tab)] = text;
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaFindInTab:text:forward:next:)]) {
    [d tsubasaFindInTab:tab text:text forward:forward next:next];
  }
}

- (void)stopFinding {
  const TsubasaTab tab = _findTab;
  if (!tab) return;
  _findTab = 0;
  id<TsubasaWindowDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(tsubasaStopFindingInTab:)]) [d tsubasaStopFindingInTab:tab];
  if (tab == _overlays.miniTab) {
    [_overlays endMiniFind];  // the keyboard goes back to the mini window's page
    return;
  }
  [_strip endFindIn:tab];
  [self focusPageBeforeKey];
}

- (void)setFindResultForTab:(TsubasaTab)tab ordinal:(int)ordinal count:(int)count {
  if (tab != _findTab) return;
  if (tab == _overlays.miniTab) {
    [_overlays setMiniFindOrdinal:ordinal count:count];
  } else {
    [_strip setFindResultIn:tab ordinal:ordinal count:count];
  }
}

// --- What was closed can come back ---
// The page that comes in front says so in its grip: the first few times, until ⇧⌘T has been used;
// after that only for what's more to lose, several pages at once or a pinned one. A click on it
// brings them back too.

- (int)reopenCount:(NSString*)key add:(int)add {
  // A test's runs don't count for the person (the same preferences).
  static NSMutableDictionary<NSString*, NSNumber*>* tests = getenv("TSUBASA_TEST_OFFSCREEN") ? [NSMutableDictionary dictionary] : nil;
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  const int n = (tests ? tests[key].intValue : static_cast<int>([d integerForKey:key])) + add;
  if (add && tests) tests[key] = @(n);
  if (add && !tests) [d setInteger:n forKey:key];
  return n;
}

- (void)reopenUsed {
  [self reopenCount:@"TsubasaReopenUsed" add:1];
}

- (void)sayClosed:(uint32_t)n pinned:(BOOL)pinned {
  const BOOL learnt = [self reopenCount:@"TsubasaReopenUsed" add:0] >= 2 || [self reopenCount:@"TsubasaReopenSaid" add:0] >= 5;
  if (learnt && n < 2 && !pinned) return;
  NSString* text = n > 1 ? [NSString stringWithFormat:@"%u pages closed · ⇧⌘T brings them back", n]
                   : pinned ? @"Pinned page closed · ⇧⌘T brings it back" : @"Closed · ⇧⌘T brings it back";
  __weak TsubasaWindowController* weak = self;
  // Once the page in front has begun to move in.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me || !me->_focused) return;
    if (![me->_strip toastIn:me->_focused text:text symbol:@"arrow.uturn.backward" seconds:3 action:^{ [weak reopenClosed]; }]) return;
    // Several closed in a row are one time.
    const CFTimeInterval now = CACurrentMediaTime();
    if (now - me->_saidClosed > 10) [me reopenCount:@"TsubasaReopenSaid" add:1];
    me->_saidClosed = now;
  });
}

- (void)reopenClosed {
  if (!_core) return;
  tsubasa_core_undo_close(_core);
  [self wake];
}

- (void)showNewPage {
  if (!_core) return;
  tsubasa_core_panel_open(_core, 0);
  [self wake];
}

- (void)showHistory {
  if (!_core) return;
  tsubasa_core_panel_open(_core, 0);
  tsubasa_core_panel_scope(_core, 3);
  [self wake];
}

- (NSRect)windowFrameOfTab:(TsubasaTab)tab {
  NSView* c = [_strip columnOf:tab];
  return c && !c.hidden ? [c convertRect:c.bounds toView:nil] : NSZeroRect;
}

// --- Frames ---

- (void)wake {
  _link.paused = NO;
}

- (void)relist {
  _needsLists = YES;
  [self wake];
}

- (void)layoutChanged {
  if (!_core) return;
  [self applyWindowCorners];
  TsubasaAgentChatResized();
  const NSSize size = _root.bounds.size;
  tsubasa_core_resize(_core, static_cast<float>(size.width), static_cast<float>(size.height),
                   static_cast<float>(_window.backingScaleFactor));
  tsubasa_core_window_radius(_core, static_cast<float>([self windowCornerRadius]));
  [_bar layoutIn:_root.bounds look:_look];
  [_overlays layoutIn:_root.bounds];
  [_strip layoutGrain];
  if (_panel.shown && !_anywhere) [_panel layoutIn:_root.bounds];
  if (_files.shown) [_files layoutIn:_root.bounds];
  [self updateWallpaper:YES];
  [self wake];
}

// The window's corner radius: what macOS 27 says, else the system's usual one (macOS 26's windows
// are rounder than earlier ones'). Full screen has square corners.
// Concentric window corners (Settings › Layout): the window's own corners take the pages' radius
// plus the margin around them, so the window curves around the pages. AppKit has no public way to
// round a window more than the system does; its own setter (on NSWindow since macOS 11) rounds the
// window's shape, its edge and its shadow. In full screen there are no corners. YES if it changed.
- (BOOL)applyWindowCorners {
  static const SEL get = NSSelectorFromString(@"_cornerRadius");
  static const SEL set = NSSelectorFromString(@"_setCornerRadius:");
  if (![_window respondsToSelector:get] || ![_window respondsToSelector:set]) return NO;
  const BOOL full = (_window.styleMask & NSWindowStyleMaskFullScreen) != 0;
  const CGFloat want = full ? 0 : std::round(_look.window_corner);
  const CGFloat now = reinterpret_cast<CGFloat (*)(id, SEL)>(objc_msgSend)(_window, get);
  if (want > 0) {
    if (_windowCorner == 0) _systemCorner = now;
    _windowCorner = want;
    if (std::abs(now - want) < 0.5) return NO;
    reinterpret_cast<void (*)(id, SEL, CGFloat)>(objc_msgSend)(_window, set, want);
    return YES;
  }
  if (_windowCorner == 0) return NO;
  // Back to the system's (not in full screen: AppKit sets its own there).
  _windowCorner = 0;
  if (!full && _systemCorner > 0) reinterpret_cast<void (*)(id, SEL, CGFloat)>(objc_msgSend)(_window, set, _systemCorner);
  return YES;
}

- (CGFloat)windowCornerRadius {
  if (_window.styleMask & NSWindowStyleMaskFullScreen) return 0;
  // Rounded by Tsubasa: the probe doesn't see it.
  if (_windowCorner > 0) return _windowCorner;
  if (@available(macOS 27.0, *)) {
    NSViewCornerRadii* r = _cornerProbe.effectiveCornerRadii;
    if (r) return std::max(r.bottomLeft, r.bottomRight);
  }
  if (@available(macOS 26.0, *)) return 16;
  return 10;
}

- (void)tick:(CADisplayLink*)link {
  const CFTimeInterval t = link.targetTimestamp;
  const float dt = _lastTick > 0 ? static_cast<float>(t - _lastTick) : 1.0f / 60;
  _lastTick = t;
  const CFTimeInterval w0 = CACurrentMediaTime();
  const uint32_t flags = [self frame:dt];
  if (_benchRecording) {
    _benchTimes.push_back(link.timestamp);
    _benchWork.push_back(CACurrentMediaTime() - w0);
    _benchRefresh.push_back(link.targetTimestamp - link.timestamp);
    _benchCpu.push_back(static_cast<double>(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9);
  }
  if (!(flags & (kTickMoved | kTickChanged)) && !_benchRecording && !_strip.springing) {
    link.paused = YES;
    _lastTick = 0;
  }
}

// One frame: advance the core, act on its requests, rebuild what changed and
// place everything.
- (uint32_t)frame:(float)dt {
  const uint32_t flags = tsubasa_core_tick(_core, dt);
  const CFTimeInterval a = CACurrentMediaTime();
  [self drainCommands];
  const CFTimeInterval b = CACurrentMediaTime();
  if ((flags & kTickChanged) || _needsLists) {
    _needsLists = NO;
    [self reloadLists];
    if (_benchRecording) ++_nReload;
  }
  const CFTimeInterval c = CACurrentMediaTime();
  [self place];
  [self checkPip];
  if (_benchRecording) {
    _tCmd += b - a;
    _tPlace += CACurrentMediaTime() - c;
  }
  uint32_t pinned = 0;
  if (const uint32_t n = tsubasa_core_closed_note(_core, &pinned)) [self sayClosed:n pinned:pinned != 0];
  [self setPanelOpen:(flags & kTickPanel) != 0];
  [self scheduleSave];
  return flags;
}

- (void)drainCommands {
  TsubasaCommand c;
  while (tsubasa_core_command(_core, &c)) {
    id<TsubasaWindowDelegate> d = self.delegate;
    if (c.kind != kTsubasaCmdActivate) [self switchNow];  // in the order they were asked for
    switch (c.kind) {
      case kTsubasaCmdActivate: {
        // Focus moved to the page: it wakes now, or (Settings › Asleep pages wake: When clicked)
        // only when the focus came from a click on it.
        TsubasaSettings st;
        tsubasa_core_settings(_core, &st);
        const BOOL wake = st.wake_on_focus || c.id == _wakeClick;
        if (c.id == _wakeClick) _wakeClick = 0;
        // Once this frame is out: with many tabs Chrome takes a frame's time to switch, and the
        // strip has already begun to move. Passing over several pages at once switches once.
        _switchTo = c.id;
        _switchWake = wake;
        if (!_switchQueued) {
          _switchQueued = YES;
          __weak TsubasaWindowController* weak = self;
          dispatch_async(dispatch_get_main_queue(), ^{ [weak switchNow]; });
        }
        break;
      }
      case kTsubasaCmdClose:
        if ([d respondsToSelector:@selector(tsubasaCloseTabForUndo:)]) {
          [d tsubasaCloseTabForUndo:c.id];
        } else {
          [d tsubasaCloseTab:c.id];
        }
        break;
      case kTsubasaCmdBack: [d tsubasaNavigateTab:c.id action:0]; break;
      case kTsubasaCmdForward: [d tsubasaNavigateTab:c.id action:1]; break;
      case kTsubasaCmdReload: [d tsubasaNavigateTab:c.id action:2]; break;
      case kTsubasaCmdOpen:
      case kTsubasaCmdOpenMini: {
        const TsubasaTab into = c.kind == kTsubasaCmdOpen ? c.id : 0;
        // A new page gets its space's logins (into a page: it has them already).
        if (!into && [d respondsToSelector:@selector(tsubasaOpenText:intoTab:partition:)]) {
          [d tsubasaOpenText:@(c.text ?: "") intoTab:0 partition:c.partition];
        } else {
          [d tsubasaOpenText:@(c.text ?: "") intoTab:into];
        }
        break;
      }
      case kTsubasaCmdRestore:
        if ([d respondsToSelector:@selector(tsubasaRestoreURL:title:partition:asleep:)]) {
          [d tsubasaRestoreURL:@(c.text ?: "") title:@(c.title ?: "") partition:c.partition asleep:c.id != 0];
        } else if ([d respondsToSelector:@selector(tsubasaRestoreURL:partition:)]) {
          [d tsubasaRestoreURL:@(c.text ?: "") partition:c.partition];
        } else if ([d respondsToSelector:@selector(tsubasaRestoreURL:)]) {
          [d tsubasaRestoreURL:@(c.text ?: "")];
        }
        break;
      case kTsubasaCmdReopen:
        if ([d respondsToSelector:@selector(tsubasaReopenTab:partition:)]) [d tsubasaReopenTab:c.id partition:c.partition];
        break;
      case kTsubasaCmdUndoClose: {
        NSString* url = @(c.text ?: "");
        BOOL back = NO;
        if ([d respondsToSelector:@selector(tsubasaUndoCloseURL:partition:front:)]) {
          back = [d tsubasaUndoCloseURL:url partition:c.partition front:c.id != 0];
        } else if (url.length && [d respondsToSelector:@selector(tsubasaRestoreURL:partition:)]) {
          [d tsubasaRestoreURL:url partition:c.partition];
          back = YES;
        } else if (url.length && [d respondsToSelector:@selector(tsubasaRestoreURL:)]) {
          [d tsubasaRestoreURL:url];
          back = YES;
        }
        tsubasa_core_undo_done(_core);
        if (!back) {
          if (_focused) [_strip toastIn:_focused text:@"Nothing to bring back" symbol:@"arrow.uturn.backward"];
        } else if (c.id) {
          [self reopenUsed];
        }
        break;
      }
      case kTsubasaCmdSleep: [self sleepTab:c.id]; break;
      case kTsubasaCmdShow: [self show:static_cast<int>(c.id)]; break;
      case kTsubasaCmdSuggest:
        if ([d respondsToSelector:@selector(tsubasaPanelQuery:history:)]) {
          [d tsubasaPanelQuery:@(c.text ?: "") history:c.id != 0];
        }
        break;
      case kTsubasaCmdHistory:
        if ([d respondsToSelector:@selector(tsubasaHistoryQuery:before:)]) {
          [d tsubasaHistoryQuery:@(c.text ?: "") before:static_cast<double>(c.id) / 1000.0];
        } else if (c.id == 0 && [d respondsToSelector:@selector(tsubasaPanelQuery:history:)]) {
          // An older browser: its recent history, without days or more.
          [d tsubasaPanelQuery:@(c.text ?: "") history:YES];
        }
        break;
      case kTsubasaCmdDeleteHistory:
        if ([d respondsToSelector:@selector(tsubasaDeleteHistoryURL:)]) [d tsubasaDeleteHistoryURL:@(c.text ?: "")];
        break;
      case kTsubasaCmdBookmarks: [self listBookmarks:@(c.text ?: "")]; break;
      case kTsubasaCmdRemoveBookmark:
        if ([d respondsToSelector:@selector(tsubasaRemoveBookmarkURL:)]) [d tsubasaRemoveBookmarkURL:@(c.text ?: "")];
        break;
      default: break;
    }
  }
}

// The Bookmarks scope: the browser has them in memory, so they're there at once.
- (void)listBookmarks:(NSString*)query {
  id<TsubasaWindowDelegate> d = self.delegate;
  NSArray<NSDictionary<NSString*, NSString*>*>* items =
      [d respondsToSelector:@selector(tsubasaBookmarksMatching:)] ? [d tsubasaBookmarksMatching:query] : @[];
  std::vector<TsubasaSuggestion> list;
  list.reserve(items.count);
  for (NSDictionary<NSString*, NSString*>* b in items) {
    list.push_back({[b[@"title"] ?: @"" UTF8String], [b[@"url"] ?: @"" UTF8String], 0u, 0u, 0, [b[@"folder"] ?: @"" UTF8String]});
  }
  tsubasa_core_panel_bookmarks(_core, query.UTF8String, list.data(), static_cast<uint32_t>(list.size()));
  [self wake];
}

// kTsubasaCmdShow: what the view layer shows.
- (void)show:(int)what {
  switch (what) {
    case 13: {
      // Fill a password: macOS's own AutoFill at the page's password field (tsubasa_passwords.mm);
      // turned off, iCloud Passwords offers them in the page's login field. Neither (not set up,
      // or it can't reach the Passwords app): Settings › Passwords says what to do.
      if (TsubasaMacAutoFillOnThisLaunch()) {
        TsubasaLoginAssistFill(_logins);
        return;
      }
      NSDictionary* st = _applePasswords;
      if ([st[@"enabled"] boolValue] && [st[@"host"] isEqual:@"apple"]) {
        [self applePasswords:2];
      } else {
        [self showSettings:3];
      }
      return;
    }
    case 14: TsubasaOpenPasswordsApp(); return;
    case 23: _focused ? [self toggleBookmarkForTab:_focused] : NSBeep(); return;
    case 24: _focused ? [self toggleReaderForTab:_focused] : NSBeep(); return;
    case 25: _focused ? [self printTab:_focused] : NSBeep(); return;
    case 27: [self rewind]; return;
    case 31: _focused ? [self showPageFiles:_focused] : NSBeep(); return;
    case 32: [self showTour]; return;
    case 29: {
      NSString* url = _focused ? [self addressOfTab:_focused] : nil;
      if (_private) return [self privateBeep];
      TsubasaCanCut(self, url) ? TsubasaCutOut(_focused, nil) : NSBeep();
      return;
    }
    case 30: {
      // No board here yet: how one comes about.
      if (_focused && TsubasaCuttingsOn() && !_private) [self boostToast:@"No cuttings here yet: ⌥⌘X cuts one out" symbol:@"scissors" tab:_focused]; else NSBeep();
      return;
    }
    case 28: _focused ? TsubasaMemoryNext(_focused) : NSBeep(); return;
    case 26: {
      id<TsubasaWindowDelegate> d = self.delegate;
      if ([d respondsToSelector:@selector(tsubasaNewPrivateWindow)]) [d tsubasaNewPrivateWindow];
      return;
    }
    case 19:
    case 20:
      [self openAgentChat:what == 20];
      return;
    case 22:
      // ⌘T's Picture in picture: on or off for the focused page.
      // (Without a video playing yet too: it's remembered for when one does.)
      if (_focused) {
        [self togglePipForTab:_focused];
      } else {
        NSBeep();
      }
      return;
    case 21: {
      if (_private) {
        [self privateBeep];
        return;
      }
      __weak TsubasaWindowController* weak = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        TsubasaWindowController* me = weak;
        if (me) TsubasaAgentChatOpenList(me, me->_root);
      });
      return;
    }
    case 18: {
      // ⌘T's "Open copied link", chosen: read it now (the person asked) and open it.
      _clipboardSeen = NSPasteboard.generalPasteboard.changeCount;
      NSString* link = TsubasaLinkIn(TsubasaClipboardText());
      if (!link) {
        NSBeep();
        return;
      }
      tsubasa_core_open_text(_core, link.UTF8String);
      [self wake];
      return;
    }
    case 17: {
      // ⌘⇧C: the focused page's link without its trackers; its grip says so.
      const char* out = nullptr;
      const uint32_t removed = tsubasa_core_clean_link(_core, nullptr, &out);
      NSString* link = out ? @(out) : @"";
      if (!link.length || !_focused) {
        NSBeep();
        return;
      }
      // Tests copy to a pasteboard of their own (never the person's clipboard).
      NSPasteboard* pb = getenv("TSUBASA_TEST_COPY") ? [NSPasteboard pasteboardWithName:@"dev.tsubasa.test"] : NSPasteboard.generalPasteboard;
      [pb clearContents];
      [pb setString:link forType:NSPasteboardTypeString];
      if (pb == NSPasteboard.generalPasteboard) _clipboardSeen = pb.changeCount;  // ⌘T needn't offer it back
      // The same words either way: the link copied has no trackers (none to take, or taken).
      [_strip toastIn:_focused text:@"Copied without trackers" symbol:@"checkmark.shield.fill"];
      if (getenv("TSUBASA_TEST_COPY")) fprintf(stderr, "tsubasa: copied %s (%u removed)\n", link.UTF8String, removed);
      return;
    }
    case 16: {
      // ⌘L's "Move page to…": the spaces-and-folders menu under the focused page's grip.
      dispatch_async(dispatch_get_main_queue(), ^{
        const TsubasaTab tab = self->_focused;
        NSView* col = [self->_strip columnOf:tab];
        if (!tab || !col || col.hidden) return;
        TsubasaSpaceInfo spaces[32];
        const uint32_t n = tsubasa_core_spaces(self->_core, spaces, 32);
        uint32_t cur = 0;
        for (uint32_t i = 0; i < n; ++i) {
          if (spaces[i].current) cur = i;
        }
        NSMenu* menu = TsubasaMoveMenu(self, tab, cur);
        const NSRect b = col.bounds;
        const NSPoint at = NSMakePoint(NSMidX(b) - 80, col.isFlipped ? NSMinY(b) + 40 : NSMaxY(b) - 40);
        [menu popUpMenuPositioningItem:nil atLocation:at inView:col];
      });
      return;
    }
    case 15: {
      // A space was just made (⌘T's New Space): its theme popover, to name it and make it its own.
      dispatch_async(dispatch_get_main_queue(), ^{
        [self->_bar showPopover:11];
        // No space button on screen to show it from: ⌘T opens as for any empty space.
        if (!self->_bar.popoverShown) [self->_bar releasePanelHold];
      });
      return;
    }
    default: break;
  }
  switch (what) {
    case 0:
      [_bar closePopover];
      [_strip setOverview:!_strip.overviewShown look:_look];
      break;
    case 1: [self showSettings:0]; break;
    case 2:
      if (TsubasaDownloadsOn(self)) {
        [self showDownloads:0];
        break;
      }
      [_bar showPopover:what];
      break;
    case 3:
    case 4:
    case 5: [_bar showPopover:what]; break;
    case 6:
    case 7:
      [_bar closePopover];
      [_overlays switcherStep:what == 6 ? 1 : -1 look:_look];
      break;
    case 9:
    case 10:
    case 11:
      [self showFindForTab:_focused step:what == 9 ? 0 : what == 10 ? 1 : -1];
      break;
    case 12: {
      dispatch_async(dispatch_get_main_queue(), ^{
        [self confirmMove];
      });
      break;
    }
    case 8:
      // After this event: the menu runs its own loop.
      dispatch_async(dispatch_get_main_queue(), ^{
        [self->_panel showMoveMenu];
      });
      break;
  }
}

- (void)reloadLists {
  TsubasaLists lists;
  tsubasa_core_look(_core, &lists.look);
  lists.pages.resize(64);
  for (;;) {
    const uint32_t n = tsubasa_core_pages(_core, 0, lists.pages.data(), static_cast<uint32_t>(lists.pages.size()));
    if (n < lists.pages.size()) {
      lists.pages.resize(n);
      break;
    }
    lists.pages.resize(lists.pages.size() * 2);
  }
  lists.folds.resize(64);
  lists.folds.resize(tsubasa_core_folds(_core, lists.folds.data(), 64));
  lists.spaces.resize(32);
  lists.spaces.resize(tsubasa_core_spaces(_core, lists.spaces.data(), 32));
  lists.memoryMb = tsubasa_core_memory_mb(_core);
  _look = lists.look;
  if ([self applyWindowCorners]) [self layoutChanged];
  const TsubasaTab was = _focused;
  const TsubasaTab focusedBefore = _focused;
  _focused = 0;
  [_asleep removeAllObjects];
  for (const TsubasaPageInfo& p : lists.pages) {
    if (p.flags & kTsubasaPageFocused) _focused = p.id;
    if (p.flags & kTsubasaPageAsleep) {
      [_asleep addObject:@(p.id)];
    } else if (_sleepPictures[@(p.id)]) {
      [_sleepPictures removeObjectForKey:@(p.id)];  // awake: its live page shows
    }
  }
  // The page focus left is still on screen: keep its picture for the switcher.
  if (was && was != _focused) [self refreshSnapshotOfTab:was done:nil];
  // Another space: its pages slide in from the side it sits on.
  for (size_t i = 0; i < lists.spaces.size(); ++i) {
    if (!lists.spaces[i].current) continue;
    const int now = static_cast<int>(i);
    if (_space >= 0 && now != _space) [_strip pushSpace:now > _space ? 1 : -1];
    _space = now;
  }
  const CFTimeInterval t0 = CACurrentMediaTime();
  [_strip rebuild:lists];
  const CFTimeInterval t1 = CACurrentMediaTime();
  [_bar rebuild:lists];
  TsubasaCuttingsRebuild(self);
  const CFTimeInterval t2 = CACurrentMediaTime();
  if (_panel.shown) [_panel reload:lists.look];
  [_settings reload];
  [self updateWallpaper:NO];
  if (_benchRecording) {
    _tStrip += t1 - t0;
    _tBar += t2 - t1;
    _tOther += CACurrentMediaTime() - t2;
  }
  // The find bar belongs to the page it opened on: focusing another closes it.
  if (_findTab && _focused != focusedBefore && _findTab != _focused && _findTab != _overlays.miniTab) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_findTab && self->_findTab != self->_focused && self->_findTab != self->_overlays.miniTab) [self stopFinding];
    });
  }
}

- (void)place {
  if (_pages.size() < 64) _pages.resize(64);
  uint32_t n;
  while ((n = tsubasa_core_pages(_core, 2, _pages.data(), static_cast<uint32_t>(_pages.size()))) == _pages.size()) {
    _pages.resize(_pages.size() * 2);
  }
  if (_folds.size() < 64) _folds.resize(64);
  const uint32_t nf = tsubasa_core_folds(_core, _folds.data(), static_cast<uint32_t>(_folds.size()));
  TsubasaRect ring;
  const BOOL hasRing = tsubasa_core_ring(_core, &ring) != 0;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [_strip place:_pages.data() count:n folds:_folds.data() foldCount:nf ring:hasRing ? &ring : nullptr look:_look];
  [_overlays placeFloats:_pages.data() count:n look:_look];
  TsubasaCuttingsPlace(self, _strip.overviewShown);
  [CATransaction commit];
  if (_testFrame) _testFrame(CACurrentMediaTime());
}

// A web link in a clipboard string (one line, http or https, a host), else nil.
static NSString* TsubasaLinkIn(NSString* text) {
  NSString* t = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!t.length || t.length > 4096 || [t rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return nil;
  NSURL* u = [NSURL URLWithString:t];
  NSString* scheme = u.scheme.lowercaseString;
  return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) && u.host.length ? t : nil;
}

// The clipboard's text (tests: TSUBASA_TEST_CLIPBOARD stands in, the person's is never read).
static NSString* TsubasaClipboardText(void) {
  if (const char* test = getenv("TSUBASA_TEST_CLIPBOARD")) return @(test);
  return [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
}

// ⌘T opened: if the clipboard holds a web link, its first row offers to open it. macOS asks the
// person before an app reads the clipboard on its own, so unless they've said Always Allow this only
// asks macOS whether there's a link (no prompt), and the link is read when the row is chosen.
- (void)offerClipboard {
  tsubasa_core_panel_clipboard(_core, "", 0);
  NSPasteboard* pb = NSPasteboard.generalPasteboard;
  const NSInteger count = pb.changeCount;
  const BOOL test = getenv("TSUBASA_TEST_CLIPBOARD") != nullptr;
  if (!test && count == _clipboardSeen) return;
  __weak TsubasaWindowController* weak = self;
  void (^offer)(NSString*) = ^(NSString* url) {  // "": a link not read yet
    TsubasaWindowController* me = weak;
    if (!me || !me->_panel.shown || (!test && pb.changeCount != count)) return;
    tsubasa_core_panel_clipboard(me->_core, url.UTF8String, 1);
    [me wake];
  };
  if (test) {
    if (NSString* link = TsubasaLinkIn(TsubasaClipboardText())) offer(link);
    return;
  }
  if (@available(macOS 15.4, *)) {
    if (pb.accessBehavior != NSPasteboardAccessBehaviorAlwaysAllow) {
      [pb detectPatternsForPatterns:[NSSet setWithObject:NSPasteboardDetectionPatternProbableWebURL]
                  completionHandler:^(NSSet<NSPasteboardDetectionPattern>* found, NSError* error) {
                    if (![found containsObject:NSPasteboardDetectionPatternProbableWebURL]) return;
                    dispatch_async(dispatch_get_main_queue(), ^{
                      offer(@"");
                    });
                  }];
      return;
    }
  }
  if (NSString* link = TsubasaLinkIn(TsubasaClipboardText())) offer(link);
}

- (void)setPanelOpen:(BOOL)open {
  if (open == _panel.shown) return;
  if (open) {
    [_bar closePopover];
    [_panel show:_look];
    [self offerClipboard];
    return;
  }
  [_panel hide];
  if (_anywhere) {
    [self endAnywhere];
    return;
  }
  // Keyboard focus goes back to the focused page.
  if (_focused) [self activate:_focused wake:NO];
}

// --- The wallpaper ---

// Renders the current space's wallpaper on a background queue when what it
// would show changes, and cross-fades it in. `debounce`: a resize in progress
// waits until the size has been still for ~150 ms.
- (void)updateWallpaper:(BOOL)debounce {
  if (getenv("TSUBASA_NO_WALLPAPER")) return;  // debugging: memory without it
  const CGFloat scale = _window.backingScaleFactor ?: 2;
  const uint32_t W = static_cast<uint32_t>(std::lround(_root.bounds.size.width * scale));
  const uint32_t H = static_cast<uint32_t>(std::lround(_root.bounds.size.height * scale));
  if (W < 2 || H < 2) return;
  uint64_t key = 0;
  TsubasaWallpaperJob* job = tsubasa_wallpaper_job(_core, W, H, &key);
  if (!job) return;
  // Kept as cheaply as looks the same: smooth ones small, two-tone as a one-byte
  // mask, dither cells one pixel each (tsubasa_core.h, TsubasaWallpaperPlan).
  TsubasaWallpaperPlan plan{};
  // Debugging: TSUBASA_WALLPAPER_FULL=1 keeps every wallpaper full colour, full size (to compare).
  if (getenv("TSUBASA_WALLPAPER_FULL")) {
    plan.divide = 1;
  } else {
    tsubasa_wallpaper_plan(job, &plan);
  }
  uint32_t w = W, h = H;
  if (plan.divide > 1) {
    tsubasa_wallpaper_free(job);
    w = (W + plan.divide - 1) / plan.divide;
    h = (H + plan.divide - 1) / plan.divide;
    job = tsubasa_wallpaper_job(_core, w, h, &key);
    if (!job) return;
    tsubasa_wallpaper_plan(job, &plan);
  }
  key ^= (static_cast<uint64_t>(plan.kind) << 56) ^ (static_cast<uint64_t>(plan.divide) << 48);
  if (key == _wallKey) {
    tsubasa_wallpaper_free(job);
    return;
  }
  const BOOL live = _wallLive;
  if (live && _wallBusy) {
    // A drag in the theme popover: one render at a time, the newest next (never a queue of them).
    tsubasa_wallpaper_free(job);
    _wallPending = YES;
    return;
  }
  const NSUInteger token = ++_wallToken;
  if (debounce && _wallShown) {
    tsubasa_wallpaper_free(job);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      if (token == self->_wallToken) [self updateWallpaper:NO];
    });
    return;
  }
  _wallKey = key;
  const BOOL animated = _wallShown && !live;
  _wallBusy = YES;
  // What of the (rounded-up) render the window shows.
  const CGRect crop = CGRectMake(0, 0, static_cast<double>(W) / (w * std::max<uint32_t>(1, plan.divide)),
                                 static_cast<double>(H) / (h * std::max<uint32_t>(1, plan.divide)));
  __weak TsubasaWindowController* weak = self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    __block BOOL unread = NO;  // the person's image couldn't be read: a fill in its place for now
    std::vector<uint8_t> rgba(static_cast<size_t>(w) * h * 4);
    // Photos keep their wide colours (Display P3); dithered ones are quantised to sRGB colours.
    const BOOL wide = plan.kind == 0 && tsubasa_wallpaper_image(job) != nullptr;
    if (const char* path = tsubasa_wallpaper_image(job)) {
      // The person's image, decoded by ImageIO straight to the size that fills w × h (full
      // resolution, upright by its EXIF orientation, ImageIO's own high-quality downsampling),
      // then centred and cropped. The core adds their texture.
      std::vector<uint8_t> src(static_cast<size_t>(w) * h * 4, 0);
      CGColorSpaceRef sp = CGColorSpaceCreateWithName(wide ? kCGColorSpaceDisplayP3 : kCGColorSpaceSRGB);
      CGContextRef ctx = CGBitmapContextCreate(src.data(), w, h, 8, w * 4, sp, kCGImageAlphaPremultipliedLast);
      CGColorSpaceRelease(sp);
      CGContextSetRGBFillColor(ctx, 0.2, 0.2, 0.22, 1);
      CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
      CGImageRef cg = nullptr;
      NSData* builtin = TsubasaBuiltinWallpaper(@(path));
      if (CGImageSourceRef isrc = builtin ? CGImageSourceCreateWithData((__bridge CFDataRef)builtin, nullptr)
                                          : CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(path)], nullptr)) {
        CGFloat iw = 0, ih = 0;
        if (NSDictionary* props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(isrc, 0, nullptr))) {
          iw = [props[(id)kCGImagePropertyPixelWidth] doubleValue];
          ih = [props[(id)kCGImagePropertyPixelHeight] doubleValue];
          if ([props[(id)kCGImagePropertyOrientation] intValue] >= 5) std::swap(iw, ih);  // rotated a quarter turn
        }
        // The longer side at the size that fills (never larger than the image itself).
        const CGFloat fill = iw > 0 && ih > 0 ? std::max(w / iw, h / ih) : 1;
        const CGFloat longest = std::ceil(std::max(iw, ih) * std::min<CGFloat>(1, fill));
        NSMutableDictionary* opts = [@{
          (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
          (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
          (id)kCGImageSourceShouldCacheImmediately : @YES,
        } mutableCopy];
        if (longest > 0) opts[(id)kCGImageSourceThumbnailMaxPixelSize] = @(longest);
        cg = CGImageSourceCreateThumbnailAtIndex(isrc, 0, (__bridge CFDictionaryRef)opts);
        CFRelease(isrc);
      }
      if (cg) {
        const CGFloat iw = CGImageGetWidth(cg), ih = CGImageGetHeight(cg);
        const CGFloat s = std::max(w / iw, h / ih);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake((w - iw * s) / 2, (h - ih * s) / 2, iw * s, ih * s), cg);
        CGImageRelease(cg);
      } else {
        unread = YES;
      }
      CGContextRelease(ctx);
      tsubasa_wallpaper_render_image(job, src.data(), w, h, rgba.data());
    } else {
      tsubasa_wallpaper_render(job, rgba.data());
    }
    tsubasa_wallpaper_free(job);
    id contents = nil;
    if (plan.kind == 2) {
      // Two-tone: one byte a pixel (an image mask), ink where it's 0; the paper is the layer's colour.
      CFMutableDataRef data = CFDataCreateMutable(nullptr, static_cast<CFIndex>(w) * h);
      CFDataSetLength(data, static_cast<CFIndex>(w) * h);
      uint8_t* m = CFDataGetMutableBytePtr(data);
      const uint8_t* in = rgba.data();
      for (size_t i = 0, n = static_cast<size_t>(w) * h; i < n; ++i, in += 4) {
        // An image mask paints where its sample is 0: 0 at ink.
        m[i] = (in[0] == plan.ink[0] && in[1] == plan.ink[1] && in[2] == plan.ink[2]) ? 0 : 255;
      }
      CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
      CFRelease(data);
      CGImageRef mask = CGImageMaskCreate(w, h, 8, 8, w, provider, nullptr, false);
      CGDataProviderRelease(provider);
      contents = CFBridgingRelease(mask);
    } else {
      // Straight into an IOSurface (BGRA): the layer shows it without a copy of its own.
      IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{
        (id)kIOSurfaceWidth : @(w),
        (id)kIOSurfaceHeight : @(h),
        (id)kIOSurfaceBytesPerElement : @4,
        (id)kIOSurfacePixelFormat : @(static_cast<uint32_t>('BGRA')),
      });
      if (surface) {
        IOSurfaceLock(surface, 0, nullptr);
        uint8_t* base = static_cast<uint8_t*>(IOSurfaceGetBaseAddress(surface));
        const size_t stride = IOSurfaceGetBytesPerRow(surface);
        for (uint32_t y = 0; y < h; ++y) {
          const uint8_t* in = rgba.data() + static_cast<size_t>(y) * w * 4;
          uint8_t* out = base + y * stride;
          for (uint32_t x = 0; x < w; ++x, in += 4, out += 4) {
            out[0] = in[2];
            out[1] = in[1];
            out[2] = in[0];
            out[3] = 255;  // wallpapers are opaque
          }
        }
        IOSurfaceUnlock(surface, 0, nullptr);
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, wide ? kCGColorSpaceDisplayP3 : kCGColorSpaceSRGB);
        contents = CFBridgingRelease(surface);
      }
    }
    std::vector<uint8_t>().swap(rgba);
    dispatch_async(dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      me->_wallBusy = NO;
      // Right after launch the image may not be readable yet (macOS asking about the folder it's
      // in, a disk waking): don't keep the fill as this wallpaper; try again shortly.
      if (unread && key == me->_wallKey && me->_wallRetries < 6) {
        ++me->_wallRetries;
        me->_wallKey = 0;
        fprintf(stderr, "tsubasa: wallpaper image unreadable, retry %d\n", me->_wallRetries);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(me->_wallRetries * 0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         [weak updateWallpaper:NO];
                       });
      } else if (!unread) {
        me->_wallRetries = 0;
      }
      if (me->_wallPending) {
        me->_wallPending = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
          [me updateWallpaper:NO];
        });
      }
      // While dragging, any newer render shows (the latest may still be on its way).
      if (!contents || (key != me->_wallKey && !(live && token > me->_wallShownToken))) return;
      me->_wallShownToken = token;
      TsubasaWallpaper wp;
      wp.contents = contents;
      wp.mask = plan.kind == 2;
      wp.paper = [NSColor colorWithSRGBRed:plan.paper[0] / 255.0 green:plan.paper[1] / 255.0 blue:plan.paper[2] / 255.0 alpha:1];
      wp.ink = [NSColor colorWithSRGBRed:plan.ink[0] / 255.0 green:plan.ink[1] / 255.0 blue:plan.ink[2] / 255.0 alpha:1];
      wp.nearest = plan.nearest != 0;
      wp.crop = crop;
      wp.grain = plan.grain;
      [me->_strip setWallpaper:wp animated:animated];
      me->_wallShown = YES;
    });
  });
}

// --- Showing ---

- (void)showOnScreen:(NSScreen*)screen {
  // Tests (TSUBASA_TEST_OFFSCREEN=1): on the invisible "Tsubasa Bench" display, titled so AeroSpace
  // keeps it on the bench workspace; never on the person's screen.
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    for (NSScreen* s in NSScreen.screens) {
      if ([s.localizedName isEqualToString:@"Tsubasa Bench"]) screen = s;
    }
    _window.title = @"Tsubasa (bench)";
  }
  const NSRect area = screen.visibleFrame;
  [_window setFrameTopLeftPoint:NSMakePoint(NSMinX(area), NSMaxY(area))];
  [_window orderFrontRegardless];
  [self frame:1.0f / 60];  // the first frame now, not a display link later
  [self wake];
  if (getenv("TSUBASA_BENCH")) {
    [CATransaction flush];
    fprintf(stderr, "tsubasa-bench: ui init→first frame %.1f ms; first frame %.3f s after launch\n",
            (CACurrentMediaTime() - _initStart) * 1000, SinceLaunch());
    [self runBench:@(getenv("TSUBASA_BENCH"))];
  }
  // Debugging: TSUBASA_SNAP=path.png writes the window 6 s after it shows.
  if (const char* snap = getenv("TSUBASA_SNAP")) {
    NSString* path = @(snap);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      fprintf(stderr, "tsubasa-window: snapshot %s: %d\n", path.UTF8String, [self snapshotTo:path]);
    });
  }
  // Debugging: TSUBASA_TEST_TAB_TITLES=1 turns Settings › Layout › Tab titles on 8 s after it shows,
  // as its toggle does (=ai: Short titles with Apple Intelligence too); with TSUBASA_SNAP, a second
  // snapshot, <path>-titles.png, 2 s after that (6 s with =ai, for the model).
  if (getenv("TSUBASA_TEST_TAB_TITLES")) {
    __weak TsubasaWindowController* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      TsubasaWindowController* me = weak;
      if (!me) return;
      const BOOL ai = !strcmp(getenv("TSUBASA_TEST_TAB_TITLES"), "ai");
      tsubasa_core_set(me->_core, 17, 1);
      if (ai) tsubasa_core_set(me->_core, 18, 1);
      [me wake];
      fprintf(stderr, "tsubasa-window: tab titles on%s\n", ai ? " (Apple Intelligence)" : "");
      if (const char* snap = getenv("TSUBASA_SNAP")) {
        NSString* path = [@(snap).stringByDeletingPathExtension stringByAppendingString:@"-titles.png"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (ai ? 6 : 2) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          fprintf(stderr, "tsubasa-window: snapshot %s: %d\n", path.UTF8String, [weak snapshotTo:path]);
        });
      }
    });
  }
}

// The bench: after 4 s, focus steps right and left every 0.5 s for 12 s (the
// strip and ring move on their springs); every display-link frame is kept. Then
// a summary to stderr and JSON to `path`.
// A demo for the website's videos, acted out as a person would (keys go through -handleKey:, typing
// into whatever field has the keyboard), without making the app active: it runs on the off-screen
// bench display while the person works. One step a line:
//   wait 1.2            seconds
//   key cmd+alt+right   cmd ctrl alt shift + a letter, digit or symbol, or left right up down esc
//                       return tab backspace
//   release             let go of the modifiers (the ⌃⇥ switcher commits)
//   type wikipedia      a character every 70 ms (the first responder's field; the panel's if it's open)
//   mark <name>         "tsubasa-demo: mark <name> <seconds>" on stderr, to cut the recording
//   begin               the recording starts here: what comes before is setup (waking pages)
//   chat                the agent chat, with the page in front in it (as ⌘L › Ask an agent)
//   boostpage           the page's menu › Boosts › Boost this page… (the chat, typed for the person)
//   say <text>          typed into the agent chat at once; "\n" sends
//   hovermedia / unhovermedia   the pointer over the now-playing pill, and away
// "tsubasa-demo: start" (at begin, or the first step) and "tsubasa-demo: end <seconds since start>"
// frame it.
- (void)runDemo:(NSString*)path {
  NSString* script = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  if (!script) {
    fprintf(stderr, "tsubasa-demo: can't read %s\n", path.UTF8String);
    return;
  }
  __block double t0 = CACurrentMediaTime();
  const BOOL hasBegin = [script rangeOfString:@"\nbegin"].location != NSNotFound || [script hasPrefix:@"begin"];
  if (!hasBegin) fprintf(stderr, "tsubasa-demo: start\n");
  double at = 0;
  __weak TsubasaWindowController* weak = self;
  auto later = ^(double when, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(when * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
  };
  for (NSString* raw in [script componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
    NSString* line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!line.length || [line hasPrefix:@"#"]) continue;
    NSRange sp = [line rangeOfString:@" "];
    NSString* verb = sp.location == NSNotFound ? line : [line substringToIndex:sp.location];
    NSString* arg = sp.location == NSNotFound ? @"" : [line substringFromIndex:sp.location + 1];
    if ([verb isEqualToString:@"wait"]) {
      at += arg.doubleValue;
    } else if ([verb isEqualToString:@"key"]) {
      later(at, ^{ [weak demoKey:arg up:NO]; });
      at += 0.05;
    } else if ([verb isEqualToString:@"release"]) {
      later(at, ^{ [weak demoKey:@"" up:YES]; });
      at += 0.05;
    } else if ([verb isEqualToString:@"type"]) {
      for (NSUInteger i = 0; i < arg.length; ++i) {
        NSString* ch = [arg substringWithRange:NSMakeRange(i, 1)];
        later(at, ^{ [weak demoType:ch]; });
        at += 0.07;
      }
    } else if ([verb isEqualToString:@"chat"] || [verb isEqualToString:@"boostpage"] || [verb isEqualToString:@"say"] ||
               [verb isEqualToString:@"hovermedia"] || [verb isEqualToString:@"unhovermedia"]) {
      later(at, ^{ [weak demoAct:verb arg:arg]; });
      at += 0.05;
    } else if ([verb isEqualToString:@"begin"]) {
      later(at, ^{
        t0 = CACurrentMediaTime();
        fprintf(stderr, "tsubasa-demo: start\n");
      });
    } else if ([verb isEqualToString:@"mark"]) {
      later(at, ^{ fprintf(stderr, "tsubasa-demo: mark %s %.3f\n", arg.UTF8String, CACurrentMediaTime() - t0); });
    } else {
      fprintf(stderr, "tsubasa-demo: unknown step: %s\n", line.UTF8String);
    }
  }
  later(at, ^{ fprintf(stderr, "tsubasa-demo: end %.3f\n", CACurrentMediaTime() - t0); });
}

- (void)demoAct:(NSString*)verb arg:(NSString*)arg {
  if ([verb isEqualToString:@"chat"]) {
    [self openAgentChat:YES];
  } else if ([verb isEqualToString:@"boostpage"]) {
    [self boostWithAgent:_focused text:@"Boost this page: " send:NO];
  } else if ([verb isEqualToString:@"say"]) {
    TsubasaAgentChatType([arg stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"]);
  } else {
    SEL sel = NSSelectorFromString(@"mediaHovered:");
    if ([_bar respondsToSelector:sel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(_bar, sel, [verb isEqualToString:@"hovermedia"]);
  }
}

- (void)demoKey:(NSString*)combo up:(BOOL)up {
  NSEventModifierFlags flags = 0;
  NSString* key = @"";
  for (NSString* part in [combo.lowercaseString componentsSeparatedByString:@"+"]) {
    if ([part isEqualToString:@"cmd"]) flags |= NSEventModifierFlagCommand;
    else if ([part isEqualToString:@"ctrl"]) flags |= NSEventModifierFlagControl;
    else if ([part isEqualToString:@"alt"]) flags |= NSEventModifierFlagOption;
    else if ([part isEqualToString:@"shift"]) flags |= NSEventModifierFlagShift;
    else key = part;
  }
  if (up) {
    NSEvent* e = [NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:0 timestamp:0
                              windowNumber:_window.windowNumber context:nil characters:@"" charactersIgnoringModifiers:@""
                                 isARepeat:NO keyCode:59];
    [self modifiersChanged:e];
    return;
  }
  NSDictionary<NSString*, NSArray*>* special = @{
    @"left" : @[ @123, @"\uF702" ], @"right" : @[ @124, @"\uF703" ], @"up" : @[ @126, @"\uF700" ],
    @"down" : @[ @125, @"\uF701" ], @"esc" : @[ @53, @"\e" ], @"return" : @[ @36, @"\r" ],
    @"tab" : @[ @48, @"\t" ], @"backspace" : @[ @51, @"\x7f" ],
  };
  unsigned short code = 0;
  NSString* chars = key;
  if (NSArray* sp = special[key]) {
    code = [sp[0] unsignedShortValue];
    chars = sp[1];
  }
  NSEvent* e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0
                            windowNumber:_window.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars
                               isARepeat:NO keyCode:code];
  if (![self handleKey:e]) fprintf(stderr, "tsubasa-demo: key %s not taken\n", combo.UTF8String);
}

- (void)demoType:(NSString*)ch {
  NSResponder* r = _window.firstResponder;
  if (_panel.shown && ![r isKindOfClass:NSTextView.class]) {
    [_window makeFirstResponder:_panel.field];
    r = _window.firstResponder;
  }
  if ([r isKindOfClass:NSTextView.class]) [(NSTextView*)r insertText:ch replacementRange:NSMakeRange(NSNotFound, 0)];
  else TsubasaAgentChatType(ch);  // the agent chat's field (it doesn't take the window's keyboard off-screen)
}

- (void)runBench:(NSString*)path {
  __weak TsubasaWindowController* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me) return;
    me->_benchRecording = YES;
    me->_link.paused = NO;
    for (int i = 0; i < 24; ++i) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TsubasaWindowController* m = weak;
        if (!m) return;
        // Two steps one way, two back: the strip scrolls as well as the ring.
        tsubasa_core_key(m->_core, (i / 2) % 2 ? 1 : 2, 8 | 4, "");
        [m wake];
      });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaWindowController* m = weak;
      if (m) [m finishBench:path];
    });
  });
}

- (void)finishBench:(NSString*)path {
  _benchRecording = NO;
  const size_t n = _benchTimes.size();
  if (n < 2) {
    fprintf(stderr, "tsubasa-bench: no frames\n");
    return;
  }
  std::vector<double> refresh = _benchRefresh;
  std::sort(refresh.begin(), refresh.end());
  const double period = refresh[refresh.size() / 2];
  size_t missed = 0;
  double worstGap = 0;
  for (size_t i = 1; i < n; ++i) {
    const double gap = _benchTimes[i] - _benchTimes[i - 1];
    worstGap = std::max(worstGap, gap);
    if (gap > period * 1.5) {
      missed += static_cast<size_t>(std::lround(gap / period)) - 1;
      // Which: when after the last step (one each half second), and how long the frame before worked.
      if (getenv("TSUBASA_BENCH_GAPS")) {
        fprintf(stderr, "tsubasa-gap: %.0f ms long, %.0f ms after a step, frame before it worked %.1f ms, main thread ran %.1f ms\n", gap * 1000,
                std::fmod(_benchTimes[i - 1] - _benchTimes[0], 0.5) * 1000, _benchWork[i - 1] * 1000, (_benchCpu[i] - _benchCpu[i - 1]) * 1000);
      }
    }
  }
  std::vector<double> work = _benchWork;
  std::sort(work.begin(), work.end());
  auto pct = [&](double q) { return work[std::min(work.size() - 1, static_cast<size_t>(q * work.size()))] * 1000; };
  const double span = _benchTimes.back() - _benchTimes.front();
  fprintf(stderr,
          "tsubasa-bench: %zu frames in %.2f s at %.0f Hz; missed %zu (%.2f%%); worst gap %.1f ms; "
          "UI work per frame p50 %.2f ms, p95 %.2f ms, p99 %.2f ms, max %.2f ms\n",
          n, span, 1 / period, missed, 100.0 * missed / (span / period), worstGap * 1000, pct(0.5), pct(0.95), pct(0.99),
          work.back() * 1000);
  fprintf(stderr, "tsubasa-bench: %zu list rebuilds; ms summed: commands %.1f, strip %.1f, bar %.1f, panel/settings/wallpaper %.1f, place %.1f\n",
          _nReload, _tCmd * 1000, _tStrip * 1000, _tBar * 1000, _tOther * 1000, _tPlace * 1000);
  NSDictionary* json = @{
    @"frames" : @(n),
    @"seconds" : @(span),
    @"hz" : @(1 / period),
    @"missed" : @(missed),
    @"worst_gap_ms" : @(worstGap * 1000),
    @"work_ms_p50" : @(pct(0.5)),
    @"work_ms_p95" : @(pct(0.95)),
    @"work_ms_p99" : @(pct(0.99)),
    @"work_ms_max" : @(work.back() * 1000),
  };
  if (path.length && ![path isEqualToString:@"1"]) {
    [[NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
  }
  _benchTimes.clear();
  _benchWork.clear();
  _benchRefresh.clear();
  _benchCpu.clear();
}

- (void)pageOverscrolled:(CGFloat)dx {
  tsubasa_core_wheel(_core, static_cast<float>(dx));
  [self wake];
}

// test_host's hooks (declared there).
- (void)tsubasaTestSleep:(TsubasaTab)tab {
  tsubasa_core_sleep(_core, tab);
  [self wake];
}
- (uint32_t)tsubasaTestPageCount {
  std::vector<TsubasaPageInfo> pages(256);
  return tsubasa_core_pages(_core, 1, pages.data(), 256);
}
- (TsubasaTab)tsubasaTestFocused {
  return _focused;
}
// The page into the mini window; the mini window (hidden in tests).
- (NSWindow*)tsubasaTestMini:(TsubasaTab)tab {
  if (tab) {
    tsubasa_core_tab_float(_core, tab, 2);
    [self wake];
  }
  return _overlays.miniWindow;
}
- (void)tsubasaTestScroll:(CGFloat)dx {
  tsubasa_core_wheel(_core, static_cast<float>(dx));
  [self wake];
}
- (void)tsubasaTestPopover:(int)which {
  [_bar showPopover:which];
}
// A folder of `first` and `second` (named), folded or not.
- (void)tsubasaTestFolder:(TsubasaTab)first with:(TsubasaTab)second name:(NSString*)name {
  tsubasa_core_page_do(_core, first, 1);
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_core, 0, pages.data(), 256));
  for (const TsubasaPageInfo& p : pages) {
    if (p.id != first || !p.folder) continue;
    tsubasa_core_folder_rename(_core, p.folder, name.UTF8String);
    if (second) tsubasa_core_folder_add(_core, p.folder, second);
  }
  [self wake];
}
- (NSRect)tsubasaTestPeekCard {
  return [_overlays peekCardNow];
}
- (void)tsubasaTestNewSpace {
  tsubasa_core_new_space(_core, "Second");
  [self wake];
}
- (BOOL)tsubasaTestPanelShown {
  return _panel.shown;
}
- (BOOL)tsubasaTestPopoverShown {
  return _bar.popoverShown;
}
// The spaces' names, in order ("Main, Second"), the current one starred.
- (NSString*)tsubasaTestSpaceNames {
  TsubasaSpaceInfo spaces[32];
  const uint32_t n = tsubasa_core_spaces(_core, spaces, 32);
  NSMutableArray* names = [NSMutableArray array];
  for (uint32_t i = 0; i < n; ++i) {
    [names addObject:[NSString stringWithFormat:@"%s%s(%u)", spaces[i].name, spaces[i].current ? "*" : "", spaces[i].pages]];
  }
  return [names componentsJoinedByString:@", "];
}
- (void)tsubasaTestDeleteSpace:(uint32_t)space {
  TsubasaDeleteSpace(self, space);
}
// The current space's pages in strip order ("3 1 2"), and its index.
- (NSString*)tsubasaTestOrder {
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_core, 0, pages.data(), 256));
  NSMutableArray* ids = [NSMutableArray array];
  for (const TsubasaPageInfo& p : pages) {
    if (!(p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini))) [ids addObject:@(p.id)];
  }
  return [ids componentsJoinedByString:@" "];
}
- (uint32_t)tsubasaTestSpace {
  TsubasaSpaceInfo spaces[16];
  const uint32_t n = tsubasa_core_spaces(_core, spaces, 16);
  for (uint32_t i = 0; i < n; ++i) {
    if (spaces[i].current) return i;
  }
  return 0;
}
// The folder a page is in (0: none), and that folder's label in the dock (window coordinates).
- (TsubasaId)tsubasaTestFolderOf:(TsubasaTab)tab {
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_core, 0, pages.data(), 256));
  for (const TsubasaPageInfo& p : pages) {
    if (p.id == tab) return p.folder;
  }
  return 0;
}
- (void)tsubasaTestToggleFolder:(TsubasaId)folder {
  tsubasa_core_toggle_folder(_core, folder);
  [self wake];
}
- (NSRect)tsubasaTestFolderLabel:(TsubasaId)folder {
  return [_bar windowFrameOfFolderLabel:folder];
}
- (NSRect)tsubasaTestDockItem:(TsubasaTab)tab {
  return [_bar windowFrameOfDockItem:tab];
}
// The site card of a page, as its grip's button opens it (anchored on the page's top).
- (void)tsubasaTestSiteCard:(TsubasaTab)tab {
  NSView* column = [_strip columnOf:tab];
  if (column) TsubasaShowSiteCard(self, tab, column);
}
- (NSRect)tsubasaTestLens {
  return [_bar windowFrameOfLens];
}
// The corners as the look has them: "page 8 window 16 concentric 1".
- (NSString*)tsubasaTestCorners {
  TsubasaLook look;
  tsubasa_core_look(_core, &look);
  static const SEL get = NSSelectorFromString(@"_cornerRadius");
  const CGFloat actual = [_window respondsToSelector:get] ? reinterpret_cast<CGFloat (*)(id, SEL)>(objc_msgSend)(_window, get) : -1;
  return [NSString stringWithFormat:@"page %.1f window %.1f (actual %.1f) concentric %u continuous %u", look.radius, look.window_radius, actual,
                                    look.concentric, look.continuous];
}
- (uint32_t)tsubasaTestLinkRule:(NSString*)site space:(uint32_t)space {
  const uint32_t i = tsubasa_core_link_rule_add(_core, site.UTF8String, space);
  [self wake];
  return i;
}
// A page's right-click menu, as titles ("Always open figma.com in › Tsubasa, Second").
- (NSString*)tsubasaTestPageMenu:(TsubasaTab)tab {
  NSMutableArray* titles = [NSMutableArray array];
  for (NSMenuItem* it in TsubasaPageMenu(self, tab).itemArray) {
    if (it.separatorItem) continue;
    NSMutableArray* sub = [NSMutableArray array];
    for (NSMenuItem* s in it.submenu.itemArray) {
      if (!s.separatorItem) [sub addObject:[NSString stringWithFormat:@"%@%@", s.state == NSControlStateValueOn ? @"✓" : @"", s.title]];
    }
    [titles addObject:sub.count ? [NSString stringWithFormat:@"%@ › %@", it.title, [sub componentsJoinedByString:@", "]] : it.title];
  }
  return [titles componentsJoinedByString:@" | "];
}
- (void)tsubasaTestIsolate:(uint32_t)space on:(BOOL)on {
  tsubasa_core_space_isolate(_core, space, on);
  [self wake];
}
- (NSRect)tsubasaTestSpaceButton {
  return [_bar windowFrameOfSpaceButton];
}
- (NSRect)tsubasaTestPlayer {
  return [_bar windowFrameOfPlayer];
}
- (void)tsubasaTestDismissExtensionPopup {
  [_bar dismissExtensionPopupForTest];
}
- (NSRect)tsubasaTestExtensionPopup {
  return [_bar windowFrameOfExtensionPopup];
}
- (NSRect)tsubasaTestPlayerCard {
  return [_bar windowFrameOfPlayerCard];
}

- (BOOL)snapshotTo:(NSString*)path {
  return [self snapshot:_window to:path];
}

- (BOOL)snapshot:(NSWindow*)window to:(NSString*)path {
  auto create = reinterpret_cast<CreateWindowImageFn>(dlsym(RTLD_DEFAULT, "CGWindowListCreateImage"));
  if (!create) return NO;
  // kCGWindowListOptionIncludingWindow; bounds ignore framing, best resolution.
  CGImageRef image = create(CGRectNull, 1 << 3, static_cast<uint32_t>(window.windowNumber), 1 | (1 << 3));
  if (!image) return NO;
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
  CGImageRelease(image);
  return [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

// --- Input ---

- (NSView*)hitAt:(NSPoint)windowPoint {
  NSView* parent = _root.superview ?: _root;
  return [_root hitTest:[parent convertPoint:windowPoint fromView:nil]];
}

- (void)focusPageBeforeKey {
  if (_core && _focused) [self activate:_focused wake:NO];
}

- (BOOL)handleKey:(NSEvent*)event {
  if (!_core) return NO;
  // TSUBASA_DEBUG_KEYS=1: where Esc goes (the first responder, and whether Tsubasa takes it).
  if (event.keyCode == 53 && getenv("TSUBASA_DEBUG_KEYS")) {
    NSResponder* r = event.window.firstResponder;
    fprintf(stderr, "tsubasa-keys: esc, first responder %s, panel %d files %d peek %d overview %d switcher %d\n",
            r ? NSStringFromClass(r.class).UTF8String : "(none)", _panel.shown, _files.shown, _overlays.peekShown,
            _strip.overviewShown, _overlays.switcherShown);
  }
  if (const int rewind = TsubasaRewindKey(event)) return rewind == 1;
  if (const int downloads = TsubasaDownloadsKey(event)) return downloads == 1;
  // The file picker has the keyboard: its field gets keys; Tsubasa's and Chrome's shortcuts
  // wait (but the field's editing keys work).
  if (_files.shown) {
    const NSEventModifierFlags m = event.modifierFlags;
    if (!(m & NSEventModifierFlagCommand)) return NO;
    if (event.keyCode == 36 || event.keyCode == 76) {  // ⌘↵: the system's panel
      [_files useSystem];
      return YES;
    }
    NSString* c = event.charactersIgnoringModifiers.lowercaseString;
    // ⌘↑ / ⌘↓: out of a folder and into one (the picker's field has them).
    if (event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 51 || event.keyCode == 125 || event.keyCode == 126 ||
        [@[ @"a", @"c", @"v", @"x", @"z" ] containsObject:c]) {
      return NO;
    }
    return YES;
  }
  // A page being renamed in the tab bar: its field gets every key but ⌘ shortcuts.
  if (_bar.renaming) return NO;
  // The agent chat has the keyboard: its field gets keys (Esc, ⌘. and the like are its own).
  if (const int chat = TsubasaAgentChatKey(event)) return chat == 1;
  const BOOL panel = _panel.shown;
  // Never take keys from an input method composing in the panel's field.
  if (panel && _panel.composing) return NO;
  uint32_t key = kKeyText;
  NSString* text = event.charactersIgnoringModifiers ?: @"";
  switch (event.keyCode) {
    case 123: key = kKeyLeft; break;
    case 124: key = kKeyRight; break;
    case 126: key = kKeyUp; break;
    case 125: key = kKeyDown; break;
    case 53: key = kKeyEscape; break;
    case 36:
    case 76: key = kKeyEnter; break;
    case 51: key = kKeyBackspace; break;
    case 48: key = kKeyTab; break;
    default:
      text = (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))
                 ? text.lowercaseString
                 : (event.characters ?: @"");
  }
  const uint32_t mods = Mods(event.modifierFlags);
  // Overlays take Esc (and the switcher its own keys).
  if (_overlays.switcherShown) {
    if (key == kKeyEscape) {
      [_overlays switcherCancel];
      return YES;
    }
    if (key == kKeyEnter) {
      [_overlays switcherCommit];
      return YES;
    }
  }
  // Esc ends inspecting (DevTools takes it too).
  if (key == kKeyEscape && _inspecting.count) {
    for (NSNumber* t in [_inspecting copy]) [self setInspecting:NO tab:t.unsignedLongLongValue];
  }
  // Esc lets go of pages picked in the tab bar.
  if (!panel && key == kKeyEscape && [_bar clearPicked]) return YES;
  if (key == kKeyEscape && _strip.movingTab) {
    [self endMovingTab:NO];
    return YES;
  }
  if (!panel && key == kKeyEscape && _strip.overviewShown) {
    [_strip setOverview:NO look:_look];
    return YES;
  }
  // The list under a sign-in field in the peeked page takes the first Esc.
  if (!panel && key == kKeyEscape && _overlays.peekShown && !TsubasaLoginAssistListShown(_logins)) {
    [_overlays closePeek];
    return YES;
  }
  // ⌘↵ keeps the peeked page in the space, ⌥↵ makes it a mini window (plain ↵ stays the page's).
  if (!panel && key == kKeyEnter && _overlays.peekShown && (mods == 8 || mods == 4)) {
    if (mods == 8) [_overlays keepPeek]; else [_overlays miniPeek];
    return YES;
  }
  // ↵ wakes the page in front when it's asleep (Settings › Asleep pages wake: When clicked), as a
  // click on it does. Not while a field of Tsubasa's has the keyboard.
  if (!panel && key == kKeyEnter && !mods && _focused && [_asleep containsObject:@(_focused)] &&
      ![event.window.firstResponder isKindOfClass:NSText.class]) {
    _wakeClick = _focused;
    tsubasa_core_focus(_core, _focused);
    [self wake];
    return YES;
  }
  if (panel) {
    // Typing, Backspace and ←→ edit the field.
    if (key == kKeyText && !(mods & (2 | 8))) return NO;
    // → at the end of the field takes the completion shown after the text.
    if (key == kKeyRight && !mods && [_panel takeCompletion]) {
      [self wake];
      return YES;
    }
    if (key == kKeyLeft || key == kKeyRight) return NO;
    // ⌫ in an empty field while searching a site: back to all of ⌘T.
    if (key == kKeyBackspace && !mods && _panel.field.stringValue.length == 0 && tsubasa_core_panel_leave_site(_core)) {
      [self wake];
      return YES;
    }
    // ⌘⌫ closes the selected page (the core says if it took it); otherwise ⌫ is the field's.
    if (key == kKeyBackspace && !((mods & 8) && tsubasa_core_key(_core, key, mods, ""))) return NO;
    if (key == kKeyBackspace) {
      [self wake];
      return YES;
    }
  }
  const BOOL taken = tsubasa_core_key(_core, key, mods, text.UTF8String) != 0;
  if (taken) [self wake];
  return taken;
}

// ⌃ let go: the switcher goes to the chosen page.
- (void)modifiersChanged:(NSEvent*)event {
  if (_overlays.switcherShown && !(event.modifierFlags & NSEventModifierFlagControl)) {
    [_overlays switcherCommit];
  }
}

// AppKit sends each scroll event to the view under the pointer, so a swipe
// that starts over the tab bar and ends over a page would lose its end. Decide
// once, when the gesture starts, and keep the whole gesture (and its momentum)
// with that owner. YES when Tsubasa took the event.
- (BOOL)routeScroll:(NSEvent*)event {
  if (!_core) return NO;
  const BOOL momentum = event.momentumPhase != NSEventPhaseNone;
  const NSEventPhase phase = event.phase;
  // ⌥⌘ and a scroll goes back in time; once there, any scroll does (its results scroll themselves).
  if (!TsubasaRewindShown() && !TsubasaDownloadsShown() && !_private && !_panel.shown && !_files.shown && !momentum && (event.scrollingDeltaX || event.scrollingDeltaY) &&
      (event.modifierFlags & (NSEventModifierFlagOption | NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagShift)) ==
          (NSEventModifierFlagOption | NSEventModifierFlagCommand)) {
    TsubasaRewindToggle(self, _root);
    _scrollGestureOver = YES;
    return YES;
  }
  if (TsubasaRewindShown()) {
    if ([self hitAt:event.locationInWindow].enclosingScrollView) return NO;
    TsubasaRewindScroll(event);
    return YES;
  }
  // Over the downloads, only their lists scroll.
  if (TsubasaDownloadsShown()) {
    NSView* hit = [self hitAt:event.locationInWindow];
    if (TsubasaDownloadsContains(hit)) return !hit.enclosingScrollView;
  }
  const BOOL phaseless = !momentum && phase == NSEventPhaseNone;
  const BOOL starts =
      !momentum && ((phase & NSEventPhaseMayBegin) || ((phase & NSEventPhaseBegan) && _scrollGestureOver));
  if (starts || phaseless) {
    NSView* hit = [self hitAt:event.locationInWindow];
    // The panel's results scroll themselves.
    _scrollToPanel = [_panel containsView:hit] || [_files containsView:hit] || TsubasaAgentChatContains(hit);
    // Over a page a swipe is the page's (Chrome scrolls it, and its own
    // back/forward swipe works); with Option held it moves the strip.
    const BOOL option = (event.modifierFlags & NSEventModifierFlagOption) != 0;
    _scrollToUi = !_scrollToPanel && (option || [_strip tabOwning:hit] == 0);
    _scrollGestureOver = NO;
  }
  if (!momentum && (phase & (NSEventPhaseEnded | NSEventPhaseCancelled))) {
    _scrollGestureOver = YES;  // momentum may still follow, same owner
  }
  if (_scrollToPanel || !_scrollToUi) return NO;
  if (_panel.shown || _files.shown || TsubasaAgentChatShown()) return YES;  // the strip stays put under the panel
  CGFloat dx = event.scrollingDeltaX, dy = event.scrollingDeltaY;
  if (!event.hasPreciseScrollingDeltas) {
    dx *= 12;
    dy *= 12;
  }
  // A vertical wheel scrolls the strip too.
  const CGFloat d = std::fabs(dx) >= std::fabs(dy) ? dx : dy;
  tsubasa_core_wheel(_core, static_cast<float>(-d));
  [self wake];
  // Let go between the board and the first page: on to the nearer.
  const NSUInteger epoch = ++_wheelEpoch;
  __weak TsubasaWindowController* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 140 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    TsubasaWindowController* me = weak;
    if (!me || me->_wheelEpoch != epoch || !(phaseless || me->_scrollGestureOver)) return;
    tsubasa_core_settle(me->_core);
    [me wake];
  });
  return YES;
}

// Hover: tracking areas don't reach Tsubasa's views inside Chrome's window, so
// every move hit-tests the root and tells the views on the path.
- (void)mouseMovedTo:(NSPoint)windowPoint {
  if (!_core) return;
  NSMutableArray<id<TsubasaHoverable>>* path = [NSMutableArray array];
  for (NSView* v = [self hitAt:windowPoint]; v && v != _root; v = v.superview) {
    if ([v conformsToProtocol:@protocol(TsubasaHoverable)]) [path addObject:static_cast<id<TsubasaHoverable>>(v)];
  }
  for (id<TsubasaHoverable> old in _hovered) {
    if (![path containsObject:old]) [old setTsubasaHovered:NO];
  }
  for (id<TsubasaHoverable> now in path) {
    if (![_hovered containsObject:now]) [now setTsubasaHovered:YES];
  }
  _hovered = path;
  TsubasaPointAt([self hitAt:windowPoint]);
}

- (void)clearHover {
  for (id<TsubasaHoverable> old in _hovered) [old setTsubasaHovered:NO];
  _hovered = @[];
}

// A click on a page focuses it (the core asks the browser to activate it).
- (void)mouseDownAt:(NSPoint)windowPoint {
  if (!_core) return;
  NSView* hit = [self hitAt:windowPoint];
  if (getenv("TSUBASA_DEBUG_HIT")) {
    NSMutableString* chain = [NSMutableString string];
    for (NSView* v = hit; v; v = v.superview) {
      [chain appendFormat:@"%@%@", chain.length ? @" < " : @"", NSStringFromClass([v class])];
      if (v == _root) break;
    }
    const NSPoint p = [_root convertPoint:windowPoint fromView:nil];
    fprintf(stderr, "tsubasa-hit: (%.0f, %.0f) -> %s\n", p.x, p.y, chain.length ? chain.UTF8String : "(nothing)");
  }
  const TsubasaTab tab = [_strip tabOwning:hit];
  // A click on the page being inspected picks the element: inspecting ends (not one in its
  // DevTools drawer).
  if (_inspecting.count) {
    BOOL inDrawer = NO;
    for (NSView* v = hit; v; v = v.superview) inDrawer |= [v isKindOfClass:NSClassFromString(@"TsubasaDevPane")];
    if (tab && !inDrawer && [_inspecting containsObject:@(tab)]) [self setInspecting:NO tab:tab];
  }
  if (tab) {
    _lastDown = [_root convertPoint:windowPoint fromView:nil];
    _lastDownAt = CACurrentMediaTime();
  }
  // An asleep page wakes on a click even when it has focus already.
  if (tab && (tab != _focused || [_asleep containsObject:@(tab)])) {
    _wakeClick = tab;
    tsubasa_core_focus(_core, tab);
    [self wake];
  }
}

@end

NSScreen* TsubasaBenchScreen(void) {
  for (NSScreen* screen in NSScreen.screens) {
    if ([screen.localizedName isEqualToString:@"Tsubasa Bench"]) return screen;
  }
  return nil;
}
