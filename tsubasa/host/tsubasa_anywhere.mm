// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Search from anywhere: a shortcut of the person's (⌥⇧Space to start with; Settings › General)
// opens ⌘T over whatever app is in front, in a window of its own on the screen with the pointer.
// The shortcut is a Carbon hot key (no Accessibility permission needed); it's kept in the app's
// defaults, as it belongs to this Mac, with where the panel's links open (the mini window unless
// set to the browser).

#import "tsubasa_views.h"

#import <Carbon/Carbon.h>

#include <algorithm>

namespace {

NSString* const kKeyDefault = @"TsubasaAnywhereKey";      // key code; -1 off
NSString* const kModsDefault = @"TsubasaAnywhereMods";    // NSEventModifierFlags
NSString* const kLabelDefault = @"TsubasaAnywhereLabel";  // "⌥ ⇧ Space"
NSString* const kBrowserDefault = @"TsubasaAnywhereOpensInBrowser";

const uint16_t kSpace = 49;
// ⌥⇧Space: ⌘⇧Space brought up Siri on the person's Mac, ⌥Space is Raycast's, ⌃Space and ⌃⌥Space
// switch input sources, ⌃⌘Space is the emoji picker and ⌥⌘Space a Finder search.
const NSEventModifierFlags kDefaultMods = NSEventModifierFlagOption | NSEventModifierFlagShift;
const NSEventModifierFlags kModMask =
    NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift;

EventHotKeyRef g_hotKey = nullptr;
EventHandlerRef g_handler = nullptr;
void (^g_fired)(void) = nil;
BOOL g_paused = NO;

UInt32 CarbonMods(NSEventModifierFlags m) {
  UInt32 c = 0;
  if (m & NSEventModifierFlagCommand) c |= cmdKey;
  if (m & NSEventModifierFlagOption) c |= optionKey;
  if (m & NSEventModifierFlagControl) c |= controlKey;
  if (m & NSEventModifierFlagShift) c |= shiftKey;
  return c;
}

OSStatus HotKeyPressed(EventHandlerCallRef, EventRef event, void*) {
  EventHotKeyID id{};
  GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr, sizeof id, nullptr, &id);
  if (id.signature == 'TsAw' && g_fired && !g_paused) {
    void (^fired)(void) = g_fired;
    dispatch_async(dispatch_get_main_queue(), fired);
  }
  return noErr;
}

void Unregister() {
  if (g_hotKey) UnregisterEventHotKey(g_hotKey);
  g_hotKey = nullptr;
}

void Register() {
  Unregister();
  if (!g_fired) return;
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  const NSInteger key = [d objectForKey:kKeyDefault] ? [d integerForKey:kKeyDefault] : kSpace;
  if (key < 0) return;  // off
  const NSEventModifierFlags mods = [d objectForKey:kModsDefault]
                                        ? static_cast<NSEventModifierFlags>([d integerForKey:kModsDefault])
                                        : kDefaultMods;
  if (!g_handler) {
    EventTypeSpec spec{kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(&HotKeyPressed, 1, &spec, nullptr, &g_handler);
  }
  const EventHotKeyID id{'TsAw', 1};
  const OSStatus st =
      RegisterEventHotKey(static_cast<UInt32>(key), CarbonMods(mods), id, GetApplicationEventTarget(), 0, &g_hotKey);
  if (st != noErr) {
    g_hotKey = nullptr;
    NSLog(@"Tsubasa: the search-from-anywhere shortcut couldn't be registered (%d)", static_cast<int>(st));
  }
}

// A key as the shortcut shows it.
NSString* KeyName(NSEvent* event) {
  switch (event.keyCode) {
    case 49: return @"Space";
    case 36: return @"↩";
    case 48: return @"⇥";
    case 51: return @"⌫";
    case 117: return @"⌦";
    case 123: return @"←";
    case 124: return @"→";
    case 125: return @"↓";
    case 126: return @"↑";
    case 115: return @"Home";
    case 119: return @"End";
    case 116: return @"Page Up";
    case 121: return @"Page Down";
    case 122: return @"F1";
    case 120: return @"F2";
    case 99: return @"F3";
    case 118: return @"F4";
    case 96: return @"F5";
    case 97: return @"F6";
    case 98: return @"F7";
    case 100: return @"F8";
    case 101: return @"F9";
    case 109: return @"F10";
    case 103: return @"F11";
    case 111: return @"F12";
    default: break;
  }
  NSString* c = event.charactersIgnoringModifiers.uppercaseString;
  return c.length ? c : [NSString stringWithFormat:@"key %u", event.keyCode];
}

NSString* ModsLabel(NSEventModifierFlags m) {
  NSMutableArray* parts = [NSMutableArray array];
  if (m & NSEventModifierFlagControl) [parts addObject:@"⌃"];
  if (m & NSEventModifierFlagOption) [parts addObject:@"⌥"];
  if (m & NSEventModifierFlagShift) [parts addObject:@"⇧"];
  if (m & NSEventModifierFlagCommand) [parts addObject:@"⌘"];
  return [parts componentsJoinedByString:@" "];
}

}  // namespace

void TsubasaStartAnywhere(void (^fired)(void)) {
  g_fired = [fired copy];
  Register();
}

NSString* TsubasaAnywhereShortcut(void) {
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  if ([d objectForKey:kKeyDefault] && [d integerForKey:kKeyDefault] < 0) return @"";
  return [d stringForKey:kLabelDefault] ?: @"⌥ ⇧ Space";
}

BOOL TsubasaAnywhereOpensInBrowser(void) {
  return [NSUserDefaults.standardUserDefaults boolForKey:kBrowserDefault];
}

void TsubasaSetAnywhereOpensInBrowser(BOOL browser) {
  [NSUserDefaults.standardUserDefaults setBool:browser forKey:kBrowserDefault];
}

// --- Settings' shortcut field: click, then press the keys (Esc keeps the old one, ⌫ turns it off) ---

@interface TsubasaShortcutField : NSButton
@end

@implementation TsubasaShortcutField {
  id _monitor;
}

- (instancetype)init {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 140, 24)])) return nil;
  self.bezelStyle = NSBezelStylePush;
  self.controlSize = NSControlSizeRegular;
  self.target = self;
  self.action = @selector(record:);
  [self showCurrent];
  return self;
}

- (void)showCurrent {
  NSString* now = TsubasaAnywhereShortcut();
  self.title = now.length ? now : @"Off";
  [self sizeToFit];
  NSRect f = self.frame;
  f.size.width = std::max<CGFloat>(f.size.width, 140);
  self.frame = f;
}

- (void)record:(id)sender {
  if (_monitor) {
    [self stop];
    return;
  }
  g_paused = YES;  // the current shortcut is typed here, not acted on
  Unregister();
  self.title = @"Type a shortcut…";
  __weak TsubasaShortcutField* weak = self;
  _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                   handler:^NSEvent*(NSEvent* event) {
                                                     TsubasaShortcutField* me = weak;
                                                     if (!me) return event;
                                                     [me take:event];
                                                     return nil;
                                                   }];
}

- (void)take:(NSEvent*)event {
  const NSEventModifierFlags mods = event.modifierFlags & kModMask;
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  if (event.keyCode == 53 && !mods) {  // Esc: as it was
    [self stop];
    return;
  }
  if ((event.keyCode == 51 || event.keyCode == 117) && !mods) {  // ⌫: off
    [d setInteger:-1 forKey:kKeyDefault];
    [self stop];
    return;
  }
  // A shortcut needs ⌘, ⌥ or ⌃ (⇧ alone would take a letter from every app).
  if (!(mods & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl))) {
    NSBeep();
    return;
  }
  [d setInteger:event.keyCode forKey:kKeyDefault];
  [d setInteger:static_cast<NSInteger>(mods) forKey:kModsDefault];
  [d setObject:[NSString stringWithFormat:@"%@ %@", ModsLabel(mods), KeyName(event)] forKey:kLabelDefault];
  [self stop];
}

- (void)stop {
  if (_monitor) [NSEvent removeMonitor:_monitor];
  _monitor = nil;
  g_paused = NO;
  Register();
  [self showCurrent];
}

- (void)viewWillMoveToWindow:(NSWindow*)window {
  if (!window && _monitor) [self stop];
  [super viewWillMoveToWindow:window];
}

@end

NSView* TsubasaAnywhereShortcutField(void) {
  return [[TsubasaShortcutField alloc] init];
}

// --- The window ⌘T shows in from anywhere ---

@implementation TsubasaAnywhereWindow

- (instancetype)initOnScreen:(NSScreen*)screen {
  const NSRect frame = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1200, 800);
  if (!(self = [super initWithContentRect:frame
                                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                  backing:NSBackingStoreBuffered
                                    defer:NO])) {
    return nil;
  }
  self.opaque = NO;
  self.backgroundColor = NSColor.clearColor;
  self.hasShadow = NO;
  self.level = NSPopUpMenuWindowLevel;
  self.floatingPanel = YES;
  self.hidesOnDeactivate = NO;
  self.releasedWhenClosed = NO;
  self.restorable = NO;
  self.title = @"Tsubasa search";
  // Over full-screen apps too, on whichever desktop is showing.
  self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
                            NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
  NSView* content = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
  content.wantsLayer = YES;
  self.contentView = content;
  return self;
}

- (void)moveToScreen:(NSScreen*)screen {
  if (screen) [self setFrame:screen.visibleFrame display:NO];
}

- (BOOL)canBecomeKeyWindow {
  return YES;
}

- (BOOL)canBecomeMainWindow {
  return NO;
}

- (BOOL)performKeyEquivalent:(NSEvent*)event {
  if (event.type == NSEventTypeKeyDown && self.onKey && self.onKey(event)) return YES;
  return [super performKeyEquivalent:event];
}

- (void)sendEvent:(NSEvent*)event {
  if (event.type == NSEventTypeKeyDown && self.onKey && self.onKey(event)) return;
  [super sendEvent:event];
}

- (void)resignKeyWindow {
  [super resignKeyWindow];
  if (self.onResign) self.onResign();
}

@end

// The screen with the pointer (where the person is looking).
NSScreen* TsubasaPointerScreen(void) {
  const NSPoint p = NSEvent.mouseLocation;
  for (NSScreen* s in NSScreen.screens) {
    if (NSPointInRect(p, s.frame)) return s;
  }
  return NSScreen.mainScreen;
}
