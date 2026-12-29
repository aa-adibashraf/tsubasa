// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Settings (⌘,): always dark, in quiet near-black greys. A sidebar (a search field, then the
// sections, each with its coloured tile, the chosen one on a soft grey pill), and on the right
// back and forward over the page: a header card for the section (its tile, name and a line about
// it) and its settings in rounded, hairline-edged groups of rows (a title, maybe a line of detail,
// and a switch, menu, choice or button).
// Searching shows every row that matches, from every section. The space's
// colours live with the space (its button's popover); Settings has the rest of
// its look (wallpaper, texture, darkness) and a way there. Every change goes
// straight to the core.

#import "tsubasa_views.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <cmath>

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

const CGFloat kSidebarW = 250, kPageW = 600, kRowH = 48, kRowDetailH = 60, kCardR = 14, kTop = 52;

// The greys: the page, the sidebar (a shade lighter), a card on the page, its edge, the lines
// between rows.
NSColor* Grey(CGFloat w, CGFloat a = 1) {
  return [NSColor colorWithSRGBRed:w green:w blue:w * 1.02 alpha:a];
}
NSColor* PageColour() { return Grey(0.098); }
NSColor* SidebarColour() { return Grey(0.122); }
NSColor* CardColour() { return [NSColor colorWithWhite:1 alpha:0.045]; }
NSColor* EdgeColour() { return [NSColor colorWithWhite:1 alpha:0.06]; }
NSColor* LineColour() { return [NSColor colorWithWhite:1 alpha:0.065]; }

// Controls side by side (vertically centred, 6 pt apart), as one row's control.
NSView* HStack(NSArray<NSView*>* views) {
  CGFloat h = 0, w = 0;
  for (NSView* v in views) h = std::max(h, v.frame.size.height);
  NSView* box = [[NSView alloc] initWithFrame:NSZeroRect];
  for (NSView* v in views) {
    v.frameOrigin = NSMakePoint(w, round((h - v.frame.size.height) / 2));
    [box addSubview:v];
    w += v.frame.size.width + 6;
  }
  box.frameSize = NSMakeSize(std::max<CGFloat>(0, w - 6), h);
  return box;
}

}  // namespace

// A control's action, as a block.
@interface TsubasaSettingsAction : NSObject
@property(copy) void (^block)(id sender);
- (void)fire:(id)sender;
@end
@implementation TsubasaSettingsAction
- (void)fire:(id)sender {
  if (self.block) self.block(sender);
}
@end

// A row: what it's called, a line about it, words it's found by, and its control (made fresh
// each time the page is shown, from the core's values then).
@interface TsubasaSettingRow : NSObject
@property(copy) NSString* title;
@property(copy) NSString* detail;
@property(copy) NSString* keywords;
@property(copy) NSView* (^control)(void);
@end
@implementation TsubasaSettingRow
@end

@interface TsubasaSettingGroup : NSObject
@property(copy) NSString* title;  // may be nil
@property(copy) NSArray<TsubasaSettingRow*>* rows;
@end
@implementation TsubasaSettingGroup
@end

@interface TsubasaSettingSection : NSObject
@property(copy) NSString* name;
@property(copy) NSString* symbol;
@property(strong) NSColor* colour;
@property(copy) NSString* detail;  // the header card's line
@property(copy) NSArray<TsubasaSettingGroup*>* (^groups)(void);
@end
@implementation TsubasaSettingSection
@end

@interface TsubasaSettingsFlipped : NSView
@end
@implementation TsubasaSettingsFlipped
- (BOOL)isFlipped {
  return YES;
}
@end

@interface TsubasaSettingsWindow () <NSWindowDelegate, NSSearchFieldDelegate, NSTextFieldDelegate, NSTableViewDataSource,
                                  NSTableViewDelegate>
@end

// A section's row in the sidebar: chosen, on a soft grey pill (not the accent colour).
@interface TsubasaSettingsRowView : NSTableRowView
@end
@implementation TsubasaSettingsRowView
- (void)drawSelectionInRect:(NSRect)dirtyRect {
  [[NSColor colorWithWhite:1 alpha:0.085] setFill];
  [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 10, 1) xRadius:9 yRadius:9] fill];
}
- (NSBackgroundStyle)interiorBackgroundStyle {
  return NSBackgroundStyleNormal;  // the name stays white on the pill
}
@end

// The import sheet's browser menu calls back through this (a control's target is weak).
@interface TsubasaImportTarget : NSObject
@property(copy) void (^block)(void);
- (void)fire:(id)sender;
@end
@implementation TsubasaImportTarget
- (void)fire:(id)sender {
  if (self.block) self.block();
}
@end

// A broken boost's page, shortly: its site.
static NSString* HostOrURL(NSString* url) {
  NSString* h = [NSURL URLWithString:url ?: @""].host;
  return h.length ? ([h hasPrefix:@"www."] ? [h substringFromIndex:4] : h) : (url ?: @"a page");
}

BOOL TsubasaIsDefaultBrowser() {
  NSURL* now = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.com"]];
  return now && [now.URLByStandardizingPath isEqual:NSBundle.mainBundle.bundleURL.URLByStandardizingPath];
}

// `done` once macOS has asked and been answered, whatever the answer was.
void TsubasaMakeDefaultBrowser(void (^done)(void)) {
  NSURL* app = NSBundle.mainBundle.bundleURL;
  NSWorkspace* ws = NSWorkspace.sharedWorkspace;
  void (^finish)(NSError*) = ^(NSError*) { dispatch_async(dispatch_get_main_queue(), done); };
  [ws setDefaultApplicationAtURL:app
            toOpenURLsWithScheme:@"http"
               completionHandler:^(NSError* error) {
                 if (error) return finish(error);
                 [ws setDefaultApplicationAtURL:app toOpenURLsWithScheme:@"https" completionHandler:finish];
               }];
}

@implementation TsubasaSettingsWindow {
  __weak id<TsubasaViewsHost> _host;
  NSWindow* _window;
  NSSplitViewController* _split;
  NSSearchField* _search;
  NSTableView* _table;  // the sections (a source list)
  NSArray* _sideRows;   // the sidebar's rows: a section's index (NSNumber), or a group's heading (NSString; "" a gap)
  NSTextField* _headTitle;   // the page's header, pinned above it: the section's name
  NSTextField* _headDetail;  // and a line about it
  BOOL _selecting;      // the table's selection is being set from code
  NSSegmentedControl* _nav;
  NSMutableArray<NSNumber*>* _history;  // sections shown, for back and forward
  NSInteger _historyAt;
  NSScrollView* _scroll;
  TsubasaSettingsFlipped* _page;
  NSArray<TsubasaSettingSection*>* _sections;
  NSInteger _section;
  NSMutableArray<TsubasaSettingsAction*>* _actions;
  NSString* _shownKey;  // what the page showed (rebuilt only when it changes)
  NSPopover* _iconPopover;
  uint32_t _space;
}

- (instancetype)initWithHost:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _host = host;
  _actions = [NSMutableArray array];
  _history = [NSMutableArray array];
  _sections = [self makeSections];
  // General, Spaces and Layout; then what Tsubasa does on the web; About on its own at the end.
  _sideRows = @[ @0, @1, @2, @"On the web", @3, @4, @9, @8, @5, @6, @"", @7 ];
  return self;
}

// --- Controls ---

- (TsubasaSettingsAction*)action:(void (^)(id sender))block {
  TsubasaSettingsAction* a = [[TsubasaSettingsAction alloc] init];
  a.block = block;
  [_actions addObject:a];
  return a;
}

- (NSView*)toggle:(BOOL)on change:(void (^)(BOOL on))change {
  NSSwitch* s = [[NSSwitch alloc] initWithFrame:NSZeroRect];
  s.controlSize = NSControlSizeSmall;
  [s sizeToFit];
  s.state = on ? NSControlStateValueOn : NSControlStateValueOff;
  TsubasaSettingsAction* a = [self action:^(NSSwitch* sender) {
    change(sender.state == NSControlStateValueOn);
  }];
  s.target = a;
  s.action = @selector(fire:);
  return s;
}

- (NSView*)menu:(NSArray<NSString*>*)titles selected:(NSInteger)sel change:(void (^)(NSInteger i))change {
  NSPopUpButton* p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  p.controlSize = NSControlSizeSmall;
  p.font = TsubasaFont(12, NSFontWeightRegular);
  [p addItemsWithTitles:titles];
  [p selectItemAtIndex:std::clamp<NSInteger>(sel, 0, static_cast<NSInteger>(titles.count) - 1)];
  [p sizeToFit];
  TsubasaSettingsAction* a = [self action:^(NSPopUpButton* sender) {
    change(sender.indexOfSelectedItem);
  }];
  p.target = a;
  p.action = @selector(fire:);
  return p;
}

- (NSView*)choice:(NSArray<NSString*>*)labels selected:(NSInteger)sel change:(void (^)(NSInteger i))change {
  TsubasaSegments* s = [[TsubasaSegments alloc] initWithLabels:labels height:28 width:0];
  [s select:sel animated:NO];
  s.onPick = ^(NSInteger i) {
    change(i);
  };
  return s;
}

- (NSView*)button:(NSString*)title press:(void (^)(NSButton* b))press {
  TsubasaSettingsAction* a = [self action:^(NSButton* sender) {
    press(sender);
  }];
  NSButton* b = [NSButton buttonWithTitle:title target:a action:@selector(fire:)];
  b.controlSize = NSControlSizeSmall;
  b.font = TsubasaFont(12, NSFontWeightRegular);
  [b sizeToFit];
  return b;
}

- (NSView*)slider:(double)value min:(double)mn max:(double)mx live:(BOOL)live change:(void (^)(double v))change {
  TsubasaSettingsAction* a = [self action:^(NSSlider* sender) {
    change(sender.doubleValue);
  }];
  NSSlider* s = [NSSlider sliderWithValue:value minValue:mn maxValue:mx target:a action:@selector(fire:)];
  s.controlSize = NSControlSizeSmall;
  s.continuous = live;
  s.frameSize = NSMakeSize(180, 20);
  return s;
}

- (NSView*)textField:(NSString*)value change:(void (^)(NSString* text))change {
  NSTextField* f = [NSTextField textFieldWithString:value];
  f.controlSize = NSControlSizeSmall;
  f.font = TsubasaFont(12.5, NSFontWeightRegular);
  f.frameSize = NSMakeSize(200, 22);
  f.bezelStyle = NSTextFieldRoundedBezel;
  TsubasaSettingsAction* a = [self action:^(NSTextField* sender) {
    change(sender.stringValue);
  }];
  f.target = a;
  f.action = @selector(fire:);
  return f;
}

// The app icons side by side, the chosen one ringed in the accent colour; a click sets it.
- (NSView*)appIconPicker {
  const CGFloat s = 28, gap = 5, ring = 2.5;
  NSArray<NSString*>* names = TsubasaAppIconNames();
  NSString* chosen = TsubasaAppIcon();
  NSView* box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, names.count * (s + gap) - gap, s)];
  __weak TsubasaSettingsWindow* weak = self;
  CGFloat x = 0;
  for (NSString* name in names) {
    TsubasaSettingsAction* a = [self action:^(id sender) {
      TsubasaSetAppIcon(name);
      [weak rebuild];
    }];
    NSButton* b = [NSButton buttonWithImage:TsubasaAppIconImage(name) ?: [[NSImage alloc] init] target:a action:@selector(fire:)];
    b.bordered = NO;
    b.imageScaling = NSImageScaleProportionallyUpOrDown;
    b.frame = NSMakeRect(x, 0, s, s);
    b.toolTip = TsubasaAppIconTitle(name);
    b.accessibilityLabel = [NSString stringWithFormat:@"%@ app icon", TsubasaAppIconTitle(name)];
    b.accessibilityValue = [name isEqualToString:chosen] ? @"chosen" : nil;
    if ([name isEqualToString:chosen]) {
      // The icon's tile is 824 of its 1024 canvas: the ring sits just outside the tile.
      const CGFloat inset = s * 100 / 1024 - ring - 0.5;
      NSView* r = [[NSView alloc] initWithFrame:NSInsetRect(b.frame, inset, inset)];
      r.wantsLayer = YES;
      r.layer.borderWidth = ring;
      r.layer.borderColor = NSColor.controlAccentColor.CGColor;
      r.layer.cornerRadius = (s - 2 * inset) * 0.235;
      r.layer.cornerCurve = kCACornerCurveContinuous;
      [box addSubview:r];
    }
    [box addSubview:b];
    x += s + gap;
  }
  return box;
}

- (TsubasaSettingRow*)row:(NSString*)title detail:(NSString*)detail words:(NSString*)words control:(NSView* (^)(void))control {
  TsubasaSettingRow* r = [[TsubasaSettingRow alloc] init];
  r.title = title;
  r.detail = detail;
  r.keywords = words;
  r.control = control;
  return r;
}

- (TsubasaSettingGroup*)group:(NSString*)title rows:(NSArray<TsubasaSettingRow*>*)rows {
  TsubasaSettingGroup* g = [[TsubasaSettingGroup alloc] init];
  g.title = title;
  g.rows = rows;
  return g;
}

// --- What there is ---

- (void)set:(uint32_t)which to:(uint32_t)value {
  id<TsubasaViewsHost> host = _host;
  tsubasa_core_set(host.core, which, value);
  [host wake];
}

- (void)editTheme:(void (^)(TsubasaTheme& t))edit {
  id<TsubasaViewsHost> host = _host;
  TsubasaTheme t;
  tsubasa_core_space_theme(host.core, _space, &t);
  NSString* image = t.image ? @(t.image) : nil;
  t.image = nullptr;
  edit(t);
  if (!t.image) t.image = image.UTF8String;
  tsubasa_core_set_space_theme(host.core, _space, &t);
  [host wake];
}

- (NSArray<TsubasaSettingSection*>*)makeSections {
  __weak TsubasaSettingsWindow* weak = self;
  auto section = ^(NSString* name, NSString* symbol, NSColor* colour, NSArray<TsubasaSettingGroup*>* (^groups)(void)) {
    TsubasaSettingSection* s = [[TsubasaSettingSection alloc] init];
    s.name = name;
    s.symbol = symbol;
    s.colour = colour;
    s.groups = groups;
    return s;
  };
  NSDictionary<NSString*, NSString*>* details = @{
    @"General" : @"How Tsubasa starts, and how you move between pages.",
    @"Spaces" : @"This space's name, icon and wallpaper. Its colours live with the space, in its button.",
    @"Layout" : @"Spacing, how wide new tabs open, corners, the focus ring, folders and the tab bar.",
    @"Links & Peek" : @"Which links open in Peek, a page floating over the strip.",
    @"Passwords" : @"Your passwords from Apple's Passwords app: macOS's own AutoFill, and iCloud Passwords.",
    @"Boosts" : @"Your own changes to sites, seen only in your Tsubasa. Each keeps what it's for, so an agent can repair it when the site changes.",
    @"Agents" : @"Your coding agents can use Tsubasa: they work in their own space, in the background, signed in as you.",
    @"Memory" : @"What you read, kept on this Mac for you: go back to it, search it, see what changed.",
    @"Downloads" : @"How files come down, how many at once and how fast, and where each kind goes.",
    @"About" : @"Pages side by side on a strip. Built on ungoogled-chromium.",
  };

  TsubasaSettingSection* general = section(@"General", @"gearshape.fill", NSColor.systemGrayColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    TsubasaSettings s;
    tsubasa_core_settings(me->_host.core, &s);
    static const uint32_t hours[] = {12, 24, 72, 168};
    NSInteger hi = 1;
    for (NSInteger i = 0; i < 4; ++i) {
      if (hours[i] == s.sweep_hours) hi = i;
    }
    return @[
      [me group:@"At launch"
             rows:@[
               [me row:@"Pages from last time"
                    detail:@"Pages come back asleep and wake when you focus them."
                     words:@"launch restore start open archive sweep"
                   control:^NSView* {
                     return [me menu:@[ @"Restore every page", @"Keep pinned pages only", @"Restore, sweep unused ones" ]
                            selected:s.launch
                              change:^(NSInteger i) {
                                [me set:5 to:static_cast<uint32_t>(i)];
                                [me rebuild];
                              }];
                   }],
               [me row:@"Sweep pages not used for"
                    detail:@"Swept pages go to the Archive; ⌘T finds them."
                     words:@"sweep archive unused old hours days"
                   control:^NSView* {
                     NSPopUpButton* p = static_cast<NSPopUpButton*>([me menu:@[ @"12 hours", @"A day", @"3 days", @"A week" ]
                                                                    selected:hi
                                                                      change:^(NSInteger i) {
                                                                        [me set:6 to:hours[std::clamp<NSInteger>(i, 0, 3)]];
                                                                      }]);
                     p.enabled = s.launch == 2;
                     return p;
                   }],
             ]],
      [me group:@"Moving around"
             rows:@[ [me row:@"Recent pages (⌃⇥)"
                          detail:@"Hold ⌃ and tap ⇥ to step through pages by when you last used them."
                           words:@"switcher recent control tab spaces"
                         control:^NSView* {
                           return [me choice:@[ @"This space", @"Every space" ]
                                    selected:s.switcher_all_spaces ? 1 : 0
                                      change:^(NSInteger i) {
                                        [me set:10 to:i == 1];
                                      }];
                         }],
                     [me row:@"Asleep pages wake"
                          detail:@"When clicked: going to an asleep page shows its picture until you click it, so passing by doesn't load it."
                           words:@"sleep asleep wake load visit focus click memory"
                         control:^NSView* {
                           return [me choice:@[ @"When focused", @"When clicked" ]
                                    selected:s.wake_on_focus ? 0 : 1
                                      change:^(NSInteger i) {
                                        [me set:13 to:i == 0];
                                      }];
                         }],
                     [me row:@"Unused pages go to sleep"
                          detail:@"After this long out of sight, to free memory. Not pinned pages, or ones with sound, a call or something typed."
                           words:@"sleep asleep memory saver idle unused automatic hours battery ram"
                         control:^NSView* {
                           static const uint32_t sleepHours[] = {1, 3, 12, 24, 0};
                           NSInteger sel = 1;
                           for (NSInteger i = 0; i < 5; ++i) {
                             if (sleepHours[i] == s.sleep_hours) sel = i;
                           }
                           return [me menu:@[ @"After an hour", @"After 3 hours", @"After 12 hours", @"After a day", @"Never" ]
                                  selected:sel
                                    change:^(NSInteger i) {
                                      [me set:21 to:sleepHours[std::clamp<NSInteger>(i, 0, 4)]];
                                    }];
                         }],
                     [me row:@"Search from anywhere"
                          detail:@"Opens ⌘T over any app, to search the web or go to a page. Click, then press the keys; ⌫ turns it off."
                           words:@"shortcut hotkey global anywhere search spotlight launcher command panel"
                         control:^NSView* {
                           return TsubasaAnywhereShortcutField();
                         }],
                     [me row:@"Its links and searches open in"
                          detail:@"⌘↵ opens in the other one, ⌃1–9 in that space."
                           words:@"shortcut anywhere mini window browser open search space"
                         control:^NSView* {
                           return [me choice:@[ @"Mini window", @"Browser" ]
                                    selected:TsubasaAnywhereOpensInBrowser() ? 1 : 0
                                      change:^(NSInteger i) {
                                        TsubasaSetAnywhereOpensInBrowser(i == 1);
                                      }];
                         }] ]],
      [me group:@"Web"
             rows:[me webRows]],
      [me group:@"Look"
             rows:@[ [me row:@"App icon"
                          detail:@"Shown in the Dock while Tsubasa is open."
                           words:@"app icon dock colour color sky midnight amethyst rose sunset jade graphite noir"
                         control:^NSView* {
                           return [me appIconPicker];
                         }] ]],
      [me group:@"The bar's right group" rows:[me barItemRows]],
    ];
  });

  TsubasaSettingSection* spaces = section(@"Spaces", @"square.stack.3d.up.fill", NSColor.systemIndigoColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    id<TsubasaViewsHost> host = me->_host;
    TsubasaSpaceInfo list[32];
    const uint32_t n = tsubasa_core_spaces(host.core, list, 32);
    me->_space = 0;
    for (uint32_t i = 0; i < n; ++i) {
      if (list[i].current) me->_space = i;
    }
    NSString* name = n ? Str(list[me->_space].name) : @"";
    const BOOL isolated = n && list[me->_space].isolated;
    const uint32_t pages = n ? list[me->_space].pages : 0;
    const uint32_t icon = n ? list[me->_space].icon : 3;
    const TsubasaRgb swatch = n ? list[me->_space].swatch : TsubasaRgb{0.4f, 0.4f, 0.8f};
    TsubasaTheme t;
    tsubasa_core_space_theme(host.core, me->_space, &t);
    NSString* image = t.image ? @(t.image) : nil;
    return @[
      [me group:[NSString stringWithFormat:@"This space · %@", name]
             rows:@[
               [me row:@"Name" detail:nil words:@"name rename space title" control:^NSView* {
                 return [me textField:name
                               change:^(NSString* text) {
                                 tsubasa_core_space_edit(host.core, me->_space, text.UTF8String, UINT32_MAX);
                                 [host wake];
                               }];
               }],
               [me row:@"Icon" detail:@"Dozens of symbols, by kind, with search." words:@"icon symbol emoji picture" control:^NSView* {
                 TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, 28, 28)];
                 c.cornerRadius = 14;
                 c.fill = TsubasaColor(swatch, 1);
                 c.pressScale = 0.9;
                 NSImageView* img = TsubasaSymbolView(TsubasaSpaceSymbol(icon), 12, NSFontWeightBold, NSColor.whiteColor);
                 img.frame = c.bounds;
                 [c addSubview:img];
                 __weak TsubasaControl* weakC = c;
                 c.action = ^(TsubasaControl*) {
                   [me pickIconFrom:weakC];
                 };
                 return c;
               }],
               [me row:@"Colours"
                    detail:@"Colours, presets and the wallpaper live with the space."
                     words:@"colour color theme palette presets intensity wallpaper grain texture tint light dark auto"
                   control:^NSView* {
                     return [me button:@"Edit the space’s theme…"
                                 press:^(NSButton*) {
                                   [host showSpaceTheme];
                                 }];
                   }],
               [me row:@"Separate logins"
                    detail:@"Its own cookies and logins, so you can be signed in to other accounts on the same sites."
                     words:@"separate logins accounts cookies sign in profile container isolate private storage"
                   control:^NSView* {
                     return [me toggle:isolated change:^(BOOL want) {
                       [me setSeparateLogins:want pages:pages name:name];
                     }];
                   }],
               [me row:@"This space’s logins"
                    detail:@"Signs this space out of every site and deletes its own site data. Kept when separate logins are off."
                     words:@"clear delete logins cookies sign out site data separate"
                   control:^NSView* {
                     return [me button:@"Clear…" press:^(NSButton*) {
                       [me clearLoginsOf:name];
                     }];
                   }],
             ]],
      [me group:@"Wallpaper"
             rows:@[
               [me row:@"Picture"
                    detail:image.length && t.source == 4 ? image.lastPathComponent : @"A built-in, or one of your own images."
                     words:@"wallpaper background image photo picture cumulus aurora dusk gradient"
                   control:^NSView* {
                     NSMutableArray* titles = [@[ @"Gradient", @"Cumulus", @"Aurora", @"Dusk" ] mutableCopy];
                     [titles addObject:image.length ? image.lastPathComponent : @"Your image…"];
                     return [me menu:titles
                            selected:t.source
                              change:^(NSInteger i) {
                                if (i == 4 && !image.length) {
                                  [me chooseImage];
                                  return;
                                }
                                [me editTheme:^(TsubasaTheme& x) {
                                  x.source = static_cast<uint32_t>(i);
                                }];
                                [me rebuild];
                              }];
                   }],
               [me row:@"Choose an image" detail:nil words:@"wallpaper image photo choose file" control:^NSView* {
                 return [me button:@"Choose…"
                             press:^(NSButton*) {
                               [me chooseImage];
                             }];
               }],
               [me row:@"Darkness"
                    detail:@"Darkens any wallpaper, photos included."
                     words:@"darkness dim dark wallpaper brightness"
                   control:^NSView* {
                     return [me slider:t.darkness min:0 max:1 live:YES change:^(double v) {
                       [me editTheme:^(TsubasaTheme& x) {
                         x.darkness = static_cast<float>(v);
                       }];
                     }];
                   }],
             ]],
      [me group:@"Texture"
             rows:@[
               [me row:@"Dither"
                    detail:@"Made for your own images; built-ins stay smooth."
                     words:@"dither halftone bayer noise texture pattern"
                   control:^NSView* {
                     return [me menu:@[ @"None", @"Halftone", @"Bayer", @"Noise" ]
                            selected:t.dither
                              change:^(NSInteger i) {
                                [me editTheme:^(TsubasaTheme& x) {
                                  x.dither = static_cast<uint32_t>(i);
                                }];
                                [me rebuild];
                              }];
                   }],
               [me row:@"Two-tone" detail:@"Ink and paper from your colours." words:@"two tone ink paper dither" control:^NSView* {
                 NSSwitch* s = static_cast<NSSwitch*>([me toggle:t.two_tone != 0 change:^(BOOL on) {
                   [me editTheme:^(TsubasaTheme& x) {
                     x.two_tone = on;
                   }];
                 }]);
                 s.enabled = t.dither != 0;
                 return s;
               }],
               [me row:@"Grain" detail:nil words:@"grain noise film texture" control:^NSView* {
                 return [me slider:t.grain min:0 max:0.6 live:NO change:^(double v) {
                   [me editTheme:^(TsubasaTheme& x) {
                     x.grain = static_cast<float>(v);
                   }];
                 }];
               }],
             ]],
      [me linkRulesGroup],
    ];
  });

  TsubasaSettingSection* layout = section(@"Layout", @"rectangle.split.3x1.fill", NSColor.systemBlueColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    TsubasaLook look;
    tsubasa_core_look(me->_host.core, &look);
    const NSInteger ring = look.ring == 3 ? 2 : (look.ring == 1 ? 1 : 0);
    return @[
      [me group:@"Pages"
             rows:@[
               [me row:@"Spacing"
                    detail:@"Past Compact the gap stays and the tab bar, grips and folders grow."
                     words:@"spacing gap density tight compact relaxed airy size"
                   control:^NSView* {
                     return [me choice:@[ @"Tight", @"Compact", @"Relaxed", @"Airy" ]
                              selected:look.spacing
                                change:^(NSInteger i) {
                                  [me set:0 to:static_cast<uint32_t>(i)];
                                }];
                   }],
               [me row:@"New tabs open"
                    detail:@"Fit: as wide as each site is built for, up to the window, so there's little empty space beside it. "
                           @"Double-click a page's edge to fit it."
                     words:@"new tab width default size third half full fit site wide narrow"
                   control:^NSView* {
                     TsubasaSettings st;
                     tsubasa_core_settings(me->_host.core, &st);
                     return [me choice:@[ @"⅓", @"½", @"⅔", @"Full", @"Fit" ]
                              selected:st.new_tab_width
                                change:^(NSInteger i) {
                                  [me set:19 to:static_cast<uint32_t>(i)];
                                }];
                   }],
               [me row:@"Corners"
                    detail:nil
                     words:@"corners radius squircle round shape"
                   control:^NSView* {
                 return [me choice:@[ @"Squircle", @"Round" ]
                          selected:look.continuous ? 0 : 1
                            change:^(NSInteger i) {
                   [me set:1 to:static_cast<uint32_t>(i)];
                 }];
               }],
               [me row:@"Concentric window"
                    detail:@"The window's own corners round to match the pages inside it, in either shape."
                     words:@"corners concentric nested window edge radius follow frame"
                   control:^NSView* {
                 return [me toggle:look.concentric != 0 change:^(BOOL on) {
                   [me set:20 to:on ? 1 : 0];
                 }];
               }],
               [me row:@"Focus" detail:@"How the focused page stands out." words:@"focus ring glow hairline lift" control:^NSView* {
                 return [me choice:@[ @"Glow", @"Hairline", @"Lift only" ] selected:ring change:^(NSInteger i) {
                   [me set:2 to:i == 2 ? 3 : static_cast<uint32_t>(i)];
                 }];
               }],
               [me row:@"Folders" detail:nil words:@"folders spine outline group" control:^NSView* {
                 return [me choice:@[ @"Spine", @"Outline" ] selected:look.folders change:^(NSInteger i) {
                   [me set:3 to:static_cast<uint32_t>(i)];
                 }];
               }],
             ]],
      [me group:@"Cuttings"
             rows:@[ [me row:@"Cut pieces out of pages"
                          detail:@"A page’s menu › Cut out a piece… (⌥⌘X) keeps it on the space’s board, before the first page, and shows it as it is now when you look. "
                                 @"No board until there’s a piece on it. Turned off, what’s there is kept."
                           words:@"cuttings cut out piece board widget clip pin live scissors"
                         control:^NSView* { return [me toggle:TsubasaCuttingsOn() change:^(BOOL on) { TsubasaSetCuttingsOn(on); }]; }] ]],
      [me group:@"Tab bar"
             rows:@[ [me row:@"Position" detail:nil words:@"tab bar top bottom position dock" control:^NSView* {
               return [me choice:@[ @"Bottom", @"Top" ] selected:look.bar_top change:^(NSInteger i) {
                 [me set:4 to:static_cast<uint32_t>(i)];
               }];
             }],
                     [me row:@"Window buttons"
                          detail:@"Close, minimise and full screen, left of the space button. Off: the space button starts at the edge."
                           words:@"traffic lights window buttons close minimise minimize full screen zoom"
                         control:^NSView* {
                           return [me toggle:look.window_buttons != 0 change:^(BOOL on) {
                             [me set:11 to:on];
                           }];
                         }],
                     [me row:@"Tab titles"
                          detail:@"Every tab shows its icon and title, shortened to fit, without the site's name (“– Wikipedia”). Off: only the page in front has its title."
                           words:@"tab titles names labels icons favicons text unfocused background tabs"
                         control:^NSView* {
                           return [me toggle:look.tab_titles != 0 change:^(BOOL on) {
                             [me set:17 to:on];
                           }];
                         }],
                     [me row:@"Short titles with Apple Intelligence"
                          detail:TsubasaCanShortenTitles()
                                     ? @"A long title gets a name of a few words, made on this Mac. The full title shows when you point at the tab."
                                     : @"Needs Apple Intelligence on, on this Mac (macOS 26 or later)."
                           words:@"tab titles short shorten rename apple intelligence ai names"
                         control:^NSView* {
                           NSSwitch* sw = static_cast<NSSwitch*>([me toggle:look.ai_tab_titles != 0 change:^(BOOL on) {
                             [me set:18 to:on];
                           }]);
                           sw.enabled = TsubasaCanShortenTitles();
                           return sw;
                         }] ]],
    ];
  });

  TsubasaSettingSection* links = section(@"Links & Peek", @"rectangle.on.rectangle", NSColor.systemTealColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    TsubasaSettings s;
    tsubasa_core_settings(me->_host.core, &s);
    return @[ [me group:@"Peek"
                   rows:@[
                     [me row:@"Links in pinned pages"
                          detail:@"Open above the strip in Peek instead of as a new page."
                           words:@"peek pinned links open"
                         control:^NSView* {
                           return [me toggle:s.peek_pinned change:^(BOOL on) {
                             [me set:7 to:on];
                           }];
                         }],
                     [me row:@"⇧-click a link" detail:@"Opens it in Peek." words:@"peek shift click link" control:^NSView* {
                       return [me toggle:s.peek_shift change:^(BOOL on) {
                         [me set:8 to:on];
                       }];
                     }],
                     [me row:@"Links to other sites"
                          detail:@"Open in Peek when a page links away from its own site."
                           words:@"peek cross site links other"
                         control:^NSView* {
                           return [me toggle:s.peek_cross_site change:^(BOOL on) {
                             [me set:9 to:on];
                           }];
                         }],
                   ]] ];
  });

  // Apple Passwords: macOS's own AutoFill in the page (tsubasa_passwords.mm), on or off; and
  // iCloud Passwords (Apple's extension, which can also save new ones) set up, in the bar, and
  // able to reach the Passwords app; or what's missing, with the one thing to do about it.
  TsubasaSettingSection* passwords = section(@"Passwords", @"key.fill", NSColor.systemBlueColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    id<TsubasaViewsHost> host = me->_host;
    NSDictionary* st = host.applePasswords;
    __weak id<TsubasaViewsHost> weakHost = host;
    NSMutableArray* macRows = [NSMutableArray array];
    if (TsubasaMacAutoFillAvailable()) {
      const BOOL on = TsubasaMacAutoFillOn();
      NSString* why = TsubasaPasswordsUnavailable();
      NSString* detail = why ?: @"Your logins from the Passwords app under a site's login fields, only that site's, and new ones saved "
                                @"to Passwords as you sign in. macOS asks for a code once each time Tsubasa opens.";
      [macRows addObject:[me row:@"AutoFill from Passwords"
                          detail:detail
                           words:@"passwords autofill keychain icloud touch id fill login sign in codes one-time macos native safari"
                         control:^NSView* {
                           return [me toggle:on change:^(BOOL want) {
                             TsubasaSetMacAutoFillOn(want);
                           }];
                         }]];
      [macRows addObject:[me row:@"Passwords app"
                          detail:nil
                           words:@"passwords app open keychain"
                         control:^NSView* {
                           return [me button:@"Open Passwords" press:^(NSButton*) {
                             TsubasaOpenPasswordsApp();
                           }];
                         }]];
    }
    NSArray* mac = macRows.count ? @[ [me group:@"On this Mac" rows:macRows] ] : @[];
    NSMutableArray* rows = [NSMutableArray array];
    if (!st) {
      [rows addObject:[me row:@"iCloud Passwords"
                       detail:@"This build of the browser can't set it up yet."
                        words:@"passwords icloud apple keychain extension"
                      control:nil]];
      return [mac arrayByAddingObject:[me group:@"iCloud Passwords" rows:rows]];
    }
    const BOOL installed = [st[@"installed"] boolValue], enabled = [st[@"enabled"] boolValue];
    NSString* hostState = [st[@"host"] isKindOfClass:NSString.class] ? st[@"host"] : @"missing";
    if (!installed) {
      [rows addObject:[me row:@"iCloud Passwords"
                       detail:@"Apple's extension: your passwords and codes on any page. Goes in the bar."
                        words:@"passwords icloud apple keychain extension set up install"
                      control:^NSView* {
                        return [me button:@"Set Up…" press:^(NSButton*) {
                          [weakHost applePasswords:1];
                        }];
                      }]];
    } else if (!enabled) {
      [rows addObject:[me row:@"iCloud Passwords"
                       detail:@"Installed, but turned off."
                        words:@"passwords icloud apple keychain extension turned off disabled"
                      control:^NSView* {
                        return [me button:@"Extensions…" press:^(NSButton*) {
                          [weakHost extension:@"" action:3];
                        }];
                      }]];
    } else {
      NSString* detail = [hostState isEqualToString:@"apple"]
                             ? @"Ready. Click a login field and it offers your passwords."
                             : @"Installed, but it can't reach the Passwords app.";
      [rows addObject:[me row:@"iCloud Passwords"
                       detail:detail
                        words:@"passwords icloud apple keychain extension"
                      control:^NSView* {
                        return [me button:@"Open Passwords" press:^(NSButton*) {
                          TsubasaOpenPasswordsApp();
                        }];
                      }]];
    }
    if ([hostState isEqualToString:@"other"]) {
      NSString* manifest = st[@"manifest"] ?: @"";
      NSString* program = st[@"program"];
      // Which app left it: the program's folder in Application Support, else the program's name.
      NSString* who = program.lastPathComponent ?: manifest.lastPathComponent;
      NSArray<NSString*>* parts = program.pathComponents;
      const NSUInteger support = [parts indexOfObject:@"Application Support"];
      if (support != NSNotFound && support + 1 < parts.count) who = parts[support + 1];
      const BOOL gone = program.length && ![NSFileManager.defaultManager fileExistsAtPath:program];
      [rows addObject:[me row:@"Another app is in the way"
                       detail:[NSString stringWithFormat:@"%@’s helper%@ is in the Passwords app’s place.", who,
                                                         gone ? @" (now gone)" : @""]
                        words:@"passwords icloud helper native messaging blocked other app"
                      control:^NSView* {
                        return [me button:@"Show in Finder" press:^(NSButton*) {
                          if (manifest.length) {
                            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:manifest] ]];
                          }
                        }];
                      }]];
    } else if ([hostState isEqualToString:@"missing"] && installed) {
      [rows addObject:[me row:@"The Passwords app's helper"
                       detail:@"Not found. It comes with macOS 14 and later, with iCloud Passwords on."
                        words:@"passwords icloud helper native messaging missing"
                      control:nil]];
    }
    if (!TsubasaMacAutoFillOnThisLaunch()) {
      [rows addObject:[me row:@"Fill on a page"
                       detail:@"⌘T › Fill Password goes to the page’s login field."
                        words:@"passwords fill autofill login sign in"
                      control:nil]];
    }
    return [mac arrayByAddingObject:[me group:@"iCloud Passwords" rows:rows]];
  });

  TsubasaSettingSection* boosts = section(@"Boosts", @"wand.and.stars", NSColor.systemPinkColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    NSMutableArray* rows = [NSMutableArray array];
    NSDictionary* kinds = @{@"style" : @"Style", @"zap" : @"Hidden elements", @"script" : @"Script", @"action" : @"Action for agents"};
    for (NSDictionary* b in TsubasaBoostRows()) {
      NSString* bid = b[@"id"];
      NSString* scope = [b[@"scope"] isEqualToString:@"*"] ? @"every page"
                      : [b[@"scope"] hasPrefix:@"kind:"] ? [NSString stringWithFormat:@"any %@ page", [b[@"scope"] substringFromIndex:5]]
                                                         : b[@"scope"];
      NSString* made = [b[@"made"] isEqualToString:@"you"] ? @"made by you" : [b[@"made"] isEqualToString:@"imported"] ? @"imported" : [NSString stringWithFormat:@"made by %@", b[@"made"] ?: @"an agent"];
      NSString* status = [b[@"status"] isEqualToString:@"broken"]
                             ? [NSString stringWithFormat:@"Stopped working on %@: open it and use the page's menu › Boosts › Repair.", HostOrURL(b[@"broken"][@"url"])]
                             : nil;
      NSString* detail = [NSString stringWithFormat:@"%@\n%@ · %@ · %@ · %@%@", b[@"intent"] ?: @"", kinds[b[@"kind"]] ?: b[@"kind"], scope,
                                                    TsubasaBoostPermissions(b), made, status ? [@"\n" stringByAppendingString:status] : @""];
      [rows addObject:[me row:b[@"name"] ?: bid
                       detail:detail
                        words:[NSString stringWithFormat:@"boost boosts %@ %@ %@", [b[@"name"] lowercaseString], b[@"scope"], [b[@"intent"] lowercaseString]]
                      control:^NSView* {
                        NSMutableArray* parts = [NSMutableArray array];
                        {
                          [parts addObject:[me button:@"Edit…" press:^(NSButton*) { TsubasaBoostEdit(me->_window, 0, bid); }]];
                        }
                        if ([b[@"versions"] count]) {
                          [parts addObject:[me button:@"Undo" press:^(NSButton*) {
                                   TsubasaBoostUndo(bid);
                                   [weak rebuild];
                                 }]];
                        }
                        NSButton* remove = static_cast<NSButton*>([me button:@"" press:^(NSButton*) {
                          TsubasaBoostRemove(bid);
                          [weak rebuild];
                        }]);
                        remove.image = [NSImage imageWithSystemSymbolName:@"minus.circle" accessibilityDescription:@"Delete"];
                        remove.imagePosition = NSImageOnly;
                        remove.bordered = NO;
                        remove.toolTip = @"Delete this boost";
                        remove.frameSize = NSMakeSize(22, 22);
                        [parts addObject:remove];
                        [parts addObject:[me toggle:[b[@"on"] boolValue] change:^(BOOL on) { TsubasaBoostSetOn(bid, on); }]];
                        return HStack(parts);
                      }]];
    }
    if (!rows.count) {
      [rows addObject:[me row:@"No boosts yet"
                       detail:@"On a page, its menu › Boosts: “Boost this page…” asks an agent (“hide the Shorts shelf”, “make this readable”), "
                              @"or “Hide elements…” lets you click what to hide."
                        words:@"boost boosts none make hide"
                      control:nil]];
    }
    [rows addObject:[me row:@"Write a boost"
                     detail:@"Your own CSS or JavaScript for a site. On a page, its menu › Boosts › Write a boost… can try it there first."
                      words:@"boost boosts write new css javascript js code own custom"
                    control:^NSView* { return [me button:@"New…" press:^(NSButton*) { TsubasaBoostEdit(me->_window, 0, nil); }]; }]];
    NSArray* share = @[
      [me row:@"Export boosts…"
          detail:@"All of them, as a file to keep or give someone."
           words:@"boost boosts export share file save"
         control:^NSView* { return [me button:@"Export…" press:^(NSButton*) { [weak exportBoosts]; }]; }],
      [me row:@"Import boosts…"
          detail:@"Shows what each one does first. Ones that run code come in turned off."
           words:@"boost boosts import share file open"
         control:^NSView* { return [me button:@"Import…" press:^(NSButton*) { [weak importBoosts]; }]; }],
    ];
    NSArray* how = @[ [me row:@"How boosts work"
                       detail:@"A boost keeps your words beside its code, and checks that say whether it still works. When a site changes and a check fails, "
                              @"the page's wand turns red and Repair asks an agent to fix it from your words. Boosts run by themselves: no agent, no tokens."
                        words:@"boost boosts how work repair check agent"
                      control:nil] ];
    return @[ [me group:@"Your boosts" rows:rows], [me group:@"Share" rows:share], [me group:nil rows:how] ];
  });
  TsubasaSettingSection* agents = section(@"Agents", @"sparkle", NSColor.systemPurpleColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    NSMutableArray* rows = [NSMutableArray array];
    NSArray* apps = TsubasaAgentApps();
    for (NSDictionary* app in apps) {
      NSString* name = app[@"name"];
      const BOOL connected = [app[@"connected"] boolValue];
      [rows addObject:[me row:name
                       detail:connected ? @"Connected: it can use Tsubasa." : app[@"detail"]
                        words:[@"agents agent claude code antigravity opencode codex mcp skill connect browser automation " stringByAppendingString:name.lowercaseString]
                      control:^NSView* {
                        NSButton* b = static_cast<NSButton*>([me button:connected ? @"Connected" : @"Connect"
                                                                 press:^(NSButton*) {
                                                                   TsubasaSettingsWindow* me2 = weak;
                                                                   NSString* error = nil;
                                                                   if (!TsubasaConnectAgentApp(name, &error)) {
                                                                     NSAlert* a = [[NSAlert alloc] init];
                                                                     a.messageText = [NSString stringWithFormat:@"Couldn't connect %@", name];
                                                                     a.informativeText = error ?: @"Something went wrong.";
                                                                     if (me2) [a beginSheetModalForWindow:me2->_window completionHandler:nil];
                                                                   }
                                                                   [me2 rebuild];
                                                                 }]);
                        b.enabled = !connected && TsubasaAgentCommandPath() != nil;
                        return b;
                      }]];
    }
    if (!apps.count) {
      [rows addObject:[me row:@"No agents found" detail:@"Claude Code, Antigravity, OpenCode and Codex show here once they're installed." words:@"agents agent" control:nil]];
    }
    NSArray* how = @[
      [me row:@"How they work"
           detail:@"An agent's pages open in the Agents space, in the background, and the bar shows ✦ while it works. At a login, a code or a payment it stops and asks you on the page."
            words:@"agents space background handoff login"
          control:nil],
      [me row:@"From a terminal"
           detail:@"tsubasa open example.com · tsubasa snap · tsubasa click e3 · tsubasa --help"
            words:@"agents command line cli terminal tsubasa"
          control:nil],
    ];
    // What they may do, and which of the person's pages they may use: the safe choice first, and
    // every step up says plainly what it means (and asks before it's made).
    TsubasaSettings st;
    tsubasa_core_settings(me->_host.core, &st);
    NSArray* reachTitles = @[ @"The browser only", @"The browser and reading your files", @"Everything, as in your terminal" ];
    NSArray* reachDetails = @[
      @"It can read and use web pages in the Agents space, and stops for you at logins and payments. It can't see your files or run anything on your Mac.",
      @"It can also read (not change) files on your Mac, to fill a form from a document, say. Anything it reads could end up typed into a web page.",
      @"It can do whatever it can in your terminal: change and delete files, run commands, use your accounts. A web page it reads could try to steer it into doing those. Only for tasks you'd trust it with unwatched.",
    ];
    NSArray* pagesTitles = @[ @"Only pages you share", @"Any page, after asking you", @"All your pages" ];
    NSArray* pagesDetails = @[
      @"Agents see the pages they open, and a page of yours only after you share it (its menu › Let agents use this page) or ask from it in ⌘T.",
      @"An agent can ask for the page you're looking at; a card on it lets you allow or refuse, each time.",
      @"Every page you have open, in every space, signed in as you: an agent can read your mail, messages and accounts, and act in them, without asking.",
    ];
    const NSInteger reach = std::min<NSInteger>(st.agent_reach, 2), pages = std::min<NSInteger>(st.agent_pages, 2);
    // A step up: a sheet saying what it means; only Allow makes it.
    void (^choose)(uint32_t, NSInteger, NSInteger, NSString*, NSString*) =
        ^(uint32_t which, NSInteger now, NSInteger to, NSString* title, NSString* detail) {
          TsubasaSettingsWindow* me2 = weak;
          if (!me2) return;
          if (to <= now) {
            [me2 set:which to:static_cast<uint32_t>(to)];
            [me2 rebuild];
            return;
          }
          NSAlert* a = [[NSAlert alloc] init];
          a.alertStyle = to == 2 ? NSAlertStyleCritical : NSAlertStyleWarning;
          a.messageText = [NSString stringWithFormat:@"Let agents do this: %@?", title.lowercaseString];
          a.informativeText = [detail stringByAppendingString:@"\n\nYou can turn it back down here any time."];
          [a addButtonWithTitle:@"Allow"];
          [a addButtonWithTitle:@"Cancel"];
          [a beginSheetModalForWindow:me2->_window
                    completionHandler:^(NSModalResponse r) {
                      TsubasaSettingsWindow* me3 = weak;
                      if (r == NSAlertFirstButtonReturn) [me3 set:which to:static_cast<uint32_t>(to)];
                      [me3 rebuild];  // the menu shows what's set either way
                    }];
        };
    NSArray* may = @[
      [me row:@"When you ask from ⌘T"
           detail:reachDetails[reach]
            words:@"agents ask access permission files terminal everything browser only danger"
          control:^NSView* {
            return [me menu:reachTitles
                   selected:reach
                     change:^(NSInteger i) { choose(15, reach, i, reachTitles[i], reachDetails[i]); }];
          }],
      [me row:@"Your pages"
           detail:pagesDetails[pages]
            words:@"agents share pages tabs privacy access ask all"
          control:^NSView* {
            return [me menu:pagesTitles
                   selected:pages
                     change:^(NSInteger i) { choose(16, pages, i, pagesTitles[i], pagesDetails[i]); }];
          }],
    ];
    // About you: what agents may know to fill forms for the person, in the keychain.
    NSMutableArray* you = [NSMutableArray array];
    const BOOL forAgents = TsubasaAboutYouForAgents();
    [you addObject:[me row:@"Agents may use this"
                    detail:forAgents ? @"Agents read it to fill in forms for you (an order's phone and address, say), and keep what they'll need again. Kept encrypted in this Mac's keychain, never synced. Never passwords or card numbers: those stay in Passwords."
                                     : @"Agents can't read or add to it: they'll ask you each time."
                     words:@"about you personal info data phone address name agents memory remember private keychain encrypted"
                   control:^NSView* {
                     return [me toggle:forAgents change:^(BOOL on) {
                       TsubasaSetAboutYouForAgents(on);
                       [weak rebuild];
                     }];
                   }]];
    NSDateFormatter* when = [[NSDateFormatter alloc] init];
    when.dateStyle = NSDateFormatterMediumStyle;
    when.timeStyle = NSDateFormatterNoStyle;
    when.doesRelativeDateFormatting = YES;
    for (NSDictionary* e in TsubasaAboutYou()) {
      NSString* label = e[@"label"];
      NSString* by = [e[@"by"] isEqual:@"you"] || ![e[@"by"] length] ? @"you" : e[@"by"];
      NSString* date = [e[@"time"] doubleValue] > 0 ? [when stringFromDate:[NSDate dateWithTimeIntervalSince1970:[e[@"time"] doubleValue]]] : @"";
      NSString* value = [e[@"value"] stringByReplacingOccurrencesOfString:@"\n" withString:@", "];
      [you addObject:[me row:label
                      detail:[NSString stringWithFormat:@"%@\nSaved by %@%@", value, by, date.length ? [@" · " stringByAppendingString:date] : @""]
                       words:[@"about you personal " stringByAppendingString:label.lowercaseString]
                     control:^NSView* {
                       NSView* edit = [me button:@"Edit…" press:^(NSButton*) { [weak editAboutYou:e]; }];
                       NSView* del = [me button:@"Delete" press:^(NSButton*) {
                         TsubasaAboutYouRemove(label);
                         [weak rebuild];
                       }];
                       return HStack(@[ edit, del ]);
                     }]];
    }
    [you addObject:[me row:TsubasaAboutYou().count ? @"Add something" : @"Nothing yet"
                    detail:@"Your phone, a delivery address, your name as it goes on forms… Tell an agent once and it keeps it here; or add it yourself."
                     words:@"about you add personal phone address"
                   control:^NSView* { return [me button:@"Add…" press:^(NSButton*) { [weak editAboutYou:nil]; }]; }]];
    return @[ [me group:@"Your agents" rows:rows], [me group:@"What agents may do" rows:may], [me group:@"About you" rows:you],
              [me group:nil rows:how] ];
  });
  TsubasaSettingSection* about = section(@"About", @"info.circle.fill", NSColor.systemGrayColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    NSBundle* main = NSBundle.mainBundle;
    NSString* version = [main objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSMutableArray* updates = [NSMutableArray array];
    if (TsubasaUpdatesAvailable()) {
      NSString* ready = TsubasaUpdateReady();
      [updates addObject:[me row:@"Update automatically"
                          detail:@"New versions download in the background and install when you quit Tsubasa. Off: Tsubasa asks first."
                           words:@"update updates automatic automatically download install sparkle version"
                         control:^NSView* {
                           return [me toggle:TsubasaUpdatesAutomatic() change:^(BOOL on) { TsubasaSetUpdatesAutomatic(on); }];
                         }]];
      [updates addObject:[me row:ready ? (ready.length ? [NSString stringWithFormat:@"Tsubasa %@ is ready", ready] : @"An update is ready")
                                       : [@"Version " stringByAppendingString:version]
                          detail:ready ? @"It installs when you quit, or now: Tsubasa opens again with your pages."
                                       : @"Tsubasa looks for a new version once a day."
                           words:@"update updates check now version restart"
                         control:^NSView* {
                           return ready ? [me button:@"Restart to Update" press:^(NSButton*) { TsubasaRestartToUpdate(); }]
                                        : [me button:@"Check Now" press:^(NSButton*) { TsubasaCheckForUpdates(); }];
                         }]];
    }
    // The project: a star helps others find it; problems go to its issues. Each opens as a page beside
    // the one in front, and Settings steps aside.
    void (^open)(NSString*) = ^(NSString* url) {
      TsubasaSettingsWindow* m = weak;
      if (!m) return;
      tsubasa_core_open(m->_host.core, url.UTF8String);
      [m->_host wake];
      [m->_window orderOut:nil];
    };
    TsubasaSettingGroup* project = [me group:@"Open source"
                                        rows:@[
                                          [me row:@"The tour"
                                               detail:@"A minute through Tsubasa and its shortcuts, over the whole screen."
                                                words:@"tour onboarding welcome introduction getting started tutorial learn shortcuts help"
                                              control:^NSView* {
                                                return [me button:@"Take the Tour" press:^(NSButton*) {
                                                  TsubasaSettingsWindow* m = weak;
                                                  if (!m) return;
                                                  [m->_window orderOut:nil];
                                                  [m->_host showTour];
                                                }];
                                              }],
                                          [me row:@"What's new"
                                               detail:@"Every version of Tsubasa and what changed in it."
                                                words:@"changelog what's new whats new changes release notes version history"
                                              control:^NSView* {
                                                return [me button:@"See What's New" press:^(NSButton*) {
                                                  TsubasaDismissWhatsNew();
                                                  open(TsubasaChangelogURL());
                                                }];
                                              }],
                                          [me row:@"Tsubasa is free and open source"
                                               detail:@"GPL-3.0. If you like it, a star on GitHub helps others find it."
                                                words:@"github star open source license gpl code repository support"
                                              control:^NSView* {
                                                return [me button:@"Star on GitHub" press:^(NSButton*) { open(@"https://github.com/aa-adibashraf/tsubasa"); }];
                                              }],
                                          [me row:@"Something not right?"
                                               detail:@"Tell us on GitHub: what you did, and what happened."
                                                words:@"bug report problem issue feedback github help"
                                              control:^NSView* {
                                                return [me button:@"Report a Problem" press:^(NSButton*) { open(@"https://github.com/aa-adibashraf/tsubasa/issues"); }];
                                              }],
                                        ]];
    if (NSDictionary* crash = TsubasaCrash()) {
      NSString* on = [NSDateFormatter localizedStringFromDate:crash[@"when"] dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
      project.rows = [@[ [me row:@"Tsubasa quit unexpectedly"
                          detail:[on stringByAppendingString:@". See the report, and send it if you like."]
                           words:@"crash report quit unexpectedly"
                         control:^NSView* {
                           return [me button:@"See Report…" press:^(NSButton*) {
                             TsubasaSettingsWindow* m = weak;
                             if (m) TsubasaShowCrashReport(m->_window, open);
                           }];
                         }] ] arrayByAddingObjectsFromArray:project.rows];
    }
    NSArray* groups = @[ project, [me group:nil
                   rows:@[
                     [me row:@"Tsubasa" detail:@"Pages side by side on a strip. Built on ungoogled-chromium." words:@"about version tsubasa helium" control:nil],
                     [me row:@"Keyboard"
                          detail:@"⌘T finds anything; its Commands scope lists every command with its keys."
                           words:@"keyboard shortcuts keys commands"
                         control:nil],
                   ]] ];
    return updates.count ? [@[ [me group:@"Updates" rows:updates] ] arrayByAddingObjectsFromArray:groups] : groups;
  });
  // Memory (tsubasa_memory.mm). After About, whose place in the list others know; the sidebar puts it
  // with what Tsubasa does on the web.
  TsubasaSettingSection* memory = section(@"Memory", @"clock.arrow.circlepath", NSColor.systemOrangeColor, ^NSArray* {
    TsubasaSettingsWindow* me = weak;
    const BOOL on = TsubasaMemoryRunning();
    NSMutableArray* groups = [NSMutableArray array];
    [groups addObject:[me group:nil
                           rows:@[ [me row:@"Remember what I read"
                                    detail:@"The text and a picture of the pages on your screen, so you can go back to them (⌥⌘Y). Only on this Mac, encrypted with a key in your keychain. "
                                           @"Left out: private windows, pages with a password or card field, sign-in and payment pages, and banks Tsubasa recognises by name."
                                     words:@"memory rewind remember history read record privacy recall time"
                                   control:^NSView* {
                                     return [me toggle:on change:^(BOOL to) {
                                       if (!TsubasaSetMemoryOn(to)) NSBeep();
                                       [weak rebuild];
                                     }];
                                   }] ]]];
    if (!on) return groups;
    static const int kDays[] = {7, 30, 90, 365};
    NSInteger days = 2;
    for (NSInteger i = 0; i < 4; ++i) {
      if (kDays[i] == TsubasaMemoryDays()) days = i;
    }
    [groups addObject:[me group:@"What it does"
                           rows:@[
                             [me row:@"Rewind"
                                  detail:@"Your pages as they were: hold ⌥⌘ and scroll, or press ⌥⌘Y. Type there to search what you read."
                                   words:@"memory rewind time back search"
                                 control:nil],
                             [me row:@"Show what changed"
                                  detail:@"Back on a page, what’s new since you were last there glows, and the page’s grip says how much. Not in feeds, where new posts are the point."
                                   words:@"memory changes new highlight changed since diff"
                                 control:^NSView* { return [me toggle:TsubasaMemoryChangesOn() change:^(BOOL to) { TsubasaSetMemoryChanges(to); }]; }],
                             [me row:@"Mark where a feed ends"
                                  detail:@"A line above the first post you’ve already seen: below it, there’s nothing new."
                                   words:@"memory feed end seen caught up line infinite scroll"
                                 control:^NSView* { return [me toggle:TsubasaMemoryFeedsOn() change:^(BOOL to) { TsubasaSetMemoryFeeds(to); }]; }],
                             [me row:@"Keep for"
                                  detail:nil
                                   words:@"memory keep days week month year how long"
                                 control:^NSView* {
                                   return [me choice:@[ @"A week", @"A month", @"3 months", @"A year" ] selected:days change:^(NSInteger i) { TsubasaSetMemoryDays(kDays[i]); }];
                                 }],
                           ]]];
    NSMutableArray* sites = [NSMutableArray array];
    for (NSString* site in TsubasaMemoryNeverSites()) {
      [sites addObject:[me row:site detail:nil words:[@"memory never site " stringByAppendingString:site] control:^NSView* {
               return [me button:@"Remember Again" press:^(NSButton*) { TsubasaMemoryNever(site, NO, ^{ [weak rebuild]; }); }];
             }]];
    }
    [sites addObject:[me row:@"Never remember a site"
                      detail:@"What’s kept of it is forgotten too. Also in the card under a page’s grip."
                       words:@"memory never forget site exclude add"
                     control:^NSView* {
                       NSTextField* field = [NSTextField textFieldWithString:@""];
                       field.controlSize = NSControlSizeSmall;
                       field.font = TsubasaFont(12.5, NSFontWeightRegular);
                       field.bezelStyle = NSTextFieldRoundedBezel;
                       field.placeholderString = @"example.com";
                       field.frameSize = NSMakeSize(170, 22);
                       field.target = [me action:^(NSTextField* from) {
                         NSString* t = [from.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
                         NSString* host = [NSURL URLWithString:[t containsString:@"://"] ? t : [@"https://" stringByAppendingString:t]].host;
                         if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
                         if (!t.length) return;
                         if (![host containsString:@"."]) return NSBeep();
                         TsubasaMemoryNever(host, YES, ^{ [weak rebuild]; });
                       }];
                       field.action = @selector(fire:);
                       return field;
                     }]];
    [groups addObject:[me group:@"Never remembered" rows:sites]];
    void (^forget)(NSString*, NSDictionary*) = ^(NSString* what, NSDictionary* args) {
      TsubasaSettingsWindow* me2 = weak;
      if (!me2) return;
      NSAlert* a = [[NSAlert alloc] init];
      a.messageText = [NSString stringWithFormat:@"Forget %@?", what];
      a.informativeText = @"It can’t be brought back. Your browsing history isn’t touched.";
      [a addButtonWithTitle:@"Forget"].hasDestructiveAction = YES;
      [a addButtonWithTitle:@"Cancel"];
      [a beginSheetModalForWindow:me2->_window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) TsubasaMemoryForget(args, ^{ [weak rebuild]; });
      }];
    };
    [groups addObject:[me group:@"Forget"
                           rows:@[ [me row:@"What’s remembered"
                                    detail:@"The last hour, today, or all of it."
                                     words:@"memory forget delete clear erase everything hour today"
                                   control:^NSView* {
                                     const double now = NSDate.date.timeIntervalSince1970;
                                     const double today = [NSCalendar.currentCalendar startOfDayForDate:NSDate.date].timeIntervalSince1970;
                                     return HStack(@[
                                       [me button:@"Last Hour" press:^(NSButton*) { forget(@"the last hour", @{@"since" : @(now - 3600)}); }],
                                       [me button:@"Today" press:^(NSButton*) { forget(@"today", @{@"since" : @(today)}); }],
                                       [me button:@"Everything…" press:^(NSButton*) { forget(@"everything Tsubasa remembers", @{}); }],
                                     ]);
                                   }] ]]];
    return groups;
  });
  // Downloads (tsubasa_downloads.mm); last, as Memory is, for the numbers' sake.
  TsubasaSettingSection* downloads = section(@"Downloads", @"arrow.down.circle.fill", NSColor.systemCyanColor, ^NSArray* { return [weak downloadGroups]; });
  NSArray<TsubasaSettingSection*>* all = @[ general, spaces, layout, links, passwords, boosts, agents, about, memory, downloads ];
  for (TsubasaSettingSection* x in all) x.detail = details[x.name];
  return all;
}

// Settings › Downloads: the engine's own settings (tsubasa_flights.h), kept with its list.
- (NSArray*)downloadGroups {
  __weak TsubasaSettingsWindow* weak = self;
  TsubasaSettingsWindow* me = self;
  TsubasaSettings s;
  tsubasa_core_settings(_host.core, &s);
  auto number = ^(NSString* key) {
    id v = TsubasaDownloadsSetting(key);
    return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0.0;
  };
  // A switch for a setting that's on unless it was turned off, or off unless it was turned on.
  auto flag = ^NSView* (NSString* key, BOOL usually) {
    id v = TsubasaDownloadsSetting(key);
    return [me toggle:v ? [v boolValue] : usually change:^(BOOL on) { TsubasaSetDownloadsSetting(key, @(on)); }];
  };
  auto pick = ^NSView* (NSString* key, NSArray<NSNumber*>* values, NSArray<NSString*>* titles) {
    NSMutableArray<NSNumber*>* v = [values mutableCopy];
    NSMutableArray<NSString*>* t = [titles mutableCopy];
    const double now = number(key);
    NSUInteger at = [v indexOfObject:@(now)];
    if (at == NSNotFound) {
      // One set in the Downloads view that isn't a round number.
      [v addObject:@(now)];
      [t addObject:[key.lowercaseString hasSuffix:@"limit"] ? [NSString stringWithFormat:@"%g MB/s", now / 1e6] : [NSString stringWithFormat:@"%g", now]];
      at = v.count - 1;
    }
    return [me menu:t selected:static_cast<NSInteger>(at) change:^(NSInteger i) { TsubasaSetDownloadsSetting(key, v[static_cast<NSUInteger>(i)]); }];
  };
  auto folder = ^(void (^chosen)(NSString* path)) {
    NSOpenPanel* p = [NSOpenPanel openPanel];
    p.canChooseDirectories = p.canCreateDirectories = YES;
    p.canChooseFiles = NO;
    p.prompt = @"Choose";
    [p beginSheetModalForWindow:me->_window completionHandler:^(NSModalResponse r) {
      if (r == NSModalResponseOK) chosen(p.URL.path);
    }];
  };
  auto hour = ^NSView* (NSString* key) {
    NSMutableArray* titles = [NSMutableArray array];
    for (int i = 0; i < 48; ++i) [titles addObject:[NSString stringWithFormat:@"%02d:%02d", i / 2, i % 2 * 30]];
    return [me menu:titles selected:std::clamp(static_cast<NSInteger>(number(key) / 30), NSInteger{0}, NSInteger{47}) change:^(NSInteger i) { TsubasaSetDownloadsSetting(key, @(i * 30)); }];
  };
  NSMutableArray* groups = [NSMutableArray array];
  [groups addObject:[me group:@"How they come down" rows:@[
    [me row:@"Connections for each file" detail:@"A large file comes down in parts, several at once. More isn’t always faster, and some servers mind."
      words:@"downloads connections parallel segments parts speed wings" control:^NSView* { return pick(@"wings", @[ @1, @2, @4, @6, @8, @12, @16 ], @[ @"1", @"2", @"4", @"6", @"8", @"12", @"16" ]); }],
    [me row:@"Files at once" detail:@"The rest wait their turn on the wire." words:@"downloads queue simultaneous at once many"
      control:^NSView* { return pick(@"most", @[ @1, @2, @3, @5, @8, @12, @20 ], @[ @"1", @"2", @"3", @"5", @"8", @"12", @"20" ]); }],
    [me row:@"Take large downloads over from the page" detail:@"One you start on a page comes down Tsubasa’s way: in parts, and it can be paused and picked up again. Only when its server can send parts."
      words:@"downloads take over browser chrome accelerate resume" control:^NSView* { return flag(@"takeOver", YES); }],
    [me row:@"Carry on after a restart" detail:nil words:@"downloads resume restart launch continue" control:^NSView* { return flag(@"carryOn", YES); }],
  ]]];
  [groups addObject:[me group:@"How fast, and when" rows:@[
    [me row:@"Speed limit" detail:@"For all of them together." words:@"downloads speed limit throttle bandwidth slow"
      control:^NSView* { return pick(@"limit", @[ @0, @500000, @1000000, @2000000, @5000000, @10000000, @25000000 ], @[ @"None", @"0.5 MB/s", @"1 MB/s", @"2 MB/s", @"5 MB/s", @"10 MB/s", @"25 MB/s" ]); }],
    [me row:@"Only at certain hours" detail:@"Outside them, downloads wait. One you start with “Start now” doesn’t." words:@"downloads schedule hours night quiet time"
      control:^NSView* { return HStack(@[ hour(@"from"), hour(@"to"), flag(@"hours", NO) ]); }],
    [me row:@"Wait while on a hotspot" detail:@"Your phone’s, or another network that says it costs." words:@"downloads hotspot tether metered mobile data" control:^NSView* { return flag(@"hotspot", NO); }],
  ]]];
  NSString* usual = TsubasaDownloadsSetting(@"folder");
  if (![usual isKindOfClass:NSString.class]) usual = @"";
  NSMutableArray* where = [NSMutableArray arrayWithObject:[me row:@"The usual folder" detail:nil words:@"downloads folder location where save directory" control:^NSView* {
    return [me menu:@[ usual.length ? usual.lastPathComponent : @"Downloads", @"Choose…", @"Downloads (as macOS has it)" ] selected:0 change:^(NSInteger i) {
      if (i == 1) folder(^(NSString* path) {
        TsubasaSetDownloadsSetting(@"folder", path);
        [weak rebuild];
      });
      if (i == 2) TsubasaSetDownloadsSetting(@"folder", nil);
      if (i) [weak rebuild];
    }];
  }]];
  NSArray* rules = TsubasaDownloadsSetting(@"rules");
  if (![rules isKindOfClass:NSArray.class]) rules = @[];
  // Sets, or with nil drops, the rule for `match`. Sites come before kinds: the first that fits counts.
  auto set = ^(NSString* match, NSString* path) {
    NSMutableArray* next = [NSMutableArray array];
    for (NSDictionary* r in rules) {
      if (![r[@"match"] isEqual:match]) [next addObject:r];
    }
    if (path) [next insertObject:@{@"match" : match, @"folder" : path} atIndex:[match hasPrefix:@"kind:"] ? next.count : 0];
    TsubasaSetDownloadsSetting(@"rules", next);
    [weak rebuild];
  };
  NSArray* kinds = @[ @[ @"picture", @"Pictures" ], @[ @"film", @"Films" ], @[ @"music", @"Music" ], @[ @"paper", @"Documents" ], @[ @"archive", @"Archives" ], @[ @"app", @"Apps" ] ];
  for (NSArray* k in kinds) {
    NSString *match = [@"kind:" stringByAppendingString:k[0]], *now = nil;
    for (NSDictionary* r in rules) {
      if ([r[@"match"] isEqual:match]) now = r[@"folder"];
    }
    [where addObject:[me row:k[1] detail:nil words:[@"downloads folder rule kind " stringByAppendingString:k[1]] control:^NSView* {
      return [me menu:now ? @[ now.lastPathComponent, @"Choose…", @"The usual folder" ] : @[ @"The usual folder", @"Choose…" ] selected:0 change:^(NSInteger i) {
        if (i == 1) {
          folder(^(NSString* path) { set(match, path); });
          [weak rebuild];
        }
        if (i == 2) set(match, nil);
      }];
    }]];
  }
  for (NSDictionary* r in rules) {
    NSString* match = r[@"match"];
    if (![match isKindOfClass:NSString.class] || [match hasPrefix:@"kind:"]) continue;
    [where addObject:[me row:[@"From " stringByAppendingString:match] detail:[@"To " stringByAppendingString:[r[@"folder"] stringByAbbreviatingWithTildeInPath]] words:[@"downloads folder rule site " stringByAppendingString:match] control:^NSView* {
      return [me button:@"Remove" press:^(NSButton*) { set(match, nil); }];
    }]];
  }
  [where addObject:[me row:@"A folder for a site’s files" detail:@"A site (github.com), or an extension (*.psd)." words:@"downloads folder rule site extension add" control:^NSView* {
    NSTextField* field = [NSTextField textFieldWithString:@""];
    field.controlSize = NSControlSizeSmall;
    field.font = TsubasaFont(12.5, NSFontWeightRegular);
    field.bezelStyle = NSTextFieldRoundedBezel;
    field.placeholderString = @"github.com";
    field.frameSize = NSMakeSize(170, 22);
    field.target = [me action:^(NSTextField* from) {
      NSString* t = [from.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
      if (!t.length) return;
      if (![t hasPrefix:@"*."]) {
        t = [NSURL URLWithString:[t containsString:@"://"] ? t : [@"https://" stringByAppendingString:t]].host;
        if ([t hasPrefix:@"www."]) t = [t substringFromIndex:4];
        if (![t containsString:@"."]) return NSBeep();
      }
      folder(^(NSString* path) { set(t, path); });
    }];
    field.action = @selector(fire:);
    return field;
  }]];
  [groups addObject:[me group:@"Where they go" rows:where]];
  [groups addObject:[me group:@"When one has landed" rows:@[
    [me row:@"Tell me" detail:@"A notification, when you’re in another app." words:@"downloads notification notify done finished" control:^NSView* { return flag(@"notify", YES); }],
    [me row:@"Unpack archives" detail:@"With Archive Utility, beside the archive." words:@"downloads unzip unpack extract archive zip" control:^NSView* { return flag(@"unpack", NO); }],
    [me row:@"Name downloads with Apple Intelligence"
          detail:TsubasaCanNameDownloads() ? @"A finished download gets a short name from its page and its own name, made on this Mac."
                                           : @"Needs Apple Intelligence on, on this Mac (macOS 26 or later)."
           words:@"downloads name rename apple intelligence ai file"
         control:^NSView* {
           NSSwitch* sw = static_cast<NSSwitch*>([me toggle:s.ai_names != 0 change:^(BOOL on) { [me set:12 to:on]; }]);
           sw.enabled = TsubasaCanNameDownloads();
           return sw;
         }],
  ]]];
  return groups;
}

// One row each for what the bar's right group can show (also a right-click on the group).
- (NSArray*)barItemRows {
  __weak TsubasaSettingsWindow* weak = self;
  NSDictionary* details = @{
    @"pins" : @"Extensions you pinned, each its own button.",
    @"extensions" : @"The puzzle piece: every extension and what it may do on a site.",
    @"downloads" : @"Shows itself anyway while something downloads.",
    @"memory" : @"How much memory Tsubasa uses; a click shows each page's share.",
    @"search" : @"Opens ⌘T.",
    @"searchWords" : @"“Search ⌘T” in words, or just the magnifier.",
    @"layout" : @"Spacing, corners, the focus ring and folders.",
  };
  NSMutableArray* rows = [NSMutableArray array];
  for (NSArray<NSString*>* it in TsubasaBarItems()) {
    NSString* item = it[0];
    [rows addObject:[self row:it[1]
                       detail:details[item]
                        words:[@"bar status right group show hide customize customise items " stringByAppendingString:it[1].lowercaseString]
                      control:^NSView* {
                        NSSwitch* sw = static_cast<NSSwitch*>([weak toggle:TsubasaBarShows(item) change:^(BOOL on) {
                          TsubasaBarSetShows(item, on);
                          [weak rebuild];
                        }]);
                        if ([item isEqualToString:@"searchWords"]) sw.enabled = TsubasaBarShows(@"search");
                        return sw;
                      }]];
  }
  return rows;
}

// Adds (entry nil) or edits one thing in About you: a sheet with its name and what it is.
- (void)editAboutYou:(NSDictionary*)entry {
  NSAlert* a = [[NSAlert alloc] init];
  a.messageText = entry ? [NSString stringWithFormat:@"Edit “%@”", entry[@"label"]] : @"Tell your agents something about you";
  a.informativeText = @"Agents use it to fill in forms for you. Not for passwords or card numbers.";
  NSView* box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 112)];
  NSTextField* label = [NSTextField textFieldWithString:entry[@"label"] ?: @""];
  label.placeholderString = @"What it is (Phone, Delivery address…)";
  label.frame = NSMakeRect(0, 86, 300, 24);
  NSTextField* value = [NSTextField textFieldWithString:entry[@"value"] ?: @""];
  value.placeholderString = @"The details";
  value.frame = NSMakeRect(0, 0, 300, 80);
  value.usesSingleLineMode = NO;
  value.cell.wraps = YES;
  value.cell.scrollable = NO;
  [box addSubview:label];
  [box addSubview:value];
  a.accessoryView = box;
  [a addButtonWithTitle:entry ? @"Save" : @"Add"];
  [a addButtonWithTitle:@"Cancel"];
  a.window.initialFirstResponder = entry ? value : label;
  __weak TsubasaSettingsWindow* weak = self;
  [a beginSheetModalForWindow:_window
            completionHandler:^(NSModalResponse r) {
              TsubasaSettingsWindow* me = weak;
              if (!me || r != NSAlertFirstButtonReturn) return;
              NSString* error = nil;
              if (!TsubasaAboutYouSet(label.stringValue, value.stringValue, @"you", entry[@"label"], &error)) {
                NSAlert* no = [[NSAlert alloc] init];
                no.messageText = @"Not kept";
                no.informativeText = error ?: @"Something went wrong.";
                [no beginSheetModalForWindow:me->_window completionHandler:nil];
              }
              [me rebuild];
            }];
}

// --- The window ---

- (void)build {
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kSidebarW + kPageW + 40, 680)
                                        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                  NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
  _window.title = @"Tsubasa Settings";
  _window.titleVisibility = NSWindowTitleHidden;
  _window.titlebarAppearsTransparent = YES;
  _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  _window.backgroundColor = PageColour();
  _window.releasedWhenClosed = NO;
  _window.restorable = NO;  // nothing to restore; and nothing of Tsubasa's in a restorable archive
  _window.delegate = self;

  // The sidebar: below the window's buttons, search, then the sections.
  NSViewController* sideVC = [[NSViewController alloc] init];
  NSView* side = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, 680)];
  side.wantsLayer = YES;
  side.layer.backgroundColor = SidebarColour().CGColor;
  sideVC.view = side;
  _search = [[NSSearchField alloc] initWithFrame:NSZeroRect];
  _search.placeholderString = @"Search settings…";
  _search.delegate = self;
  _search.controlSize = NSControlSizeLarge;
  _search.font = TsubasaFont(13.5, NSFontWeightRegular);
  _search.translatesAutoresizingMaskIntoConstraints = NO;
  [side addSubview:_search];
  _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
  _table.style = NSTableViewStylePlain;
  _table.headerView = nil;
  _table.rowHeight = 34;
  _table.intercellSpacing = NSMakeSize(0, 3);
  _table.backgroundColor = NSColor.clearColor;
  _table.focusRingType = NSFocusRingTypeNone;
  NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"section"];
  col.resizingMask = NSTableColumnAutoresizingMask;
  [_table addTableColumn:col];
  _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
  _table.dataSource = self;
  _table.delegate = self;
  NSScrollView* list = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  list.documentView = _table;
  list.drawsBackground = NO;
  list.hasVerticalScroller = YES;
  list.scrollerStyle = NSScrollerStyleOverlay;
  list.automaticallyAdjustsContentInsets = NO;
  list.contentInsets = NSEdgeInsetsMake(4, 0, 12, 0);
  list.translatesAutoresizingMaskIntoConstraints = NO;
  [side addSubview:list];
  [NSLayoutConstraint activateConstraints:@[
    [_search.topAnchor constraintEqualToAnchor:side.topAnchor constant:kTop],
    [_search.leadingAnchor constraintEqualToAnchor:side.leadingAnchor constant:14],
    [_search.trailingAnchor constraintEqualToAnchor:side.trailingAnchor constant:-14],
    [list.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:12],
    [list.leadingAnchor constraintEqualToAnchor:side.leadingAnchor],
    [list.trailingAnchor constraintEqualToAnchor:side.trailingAnchor],
    [list.bottomAnchor constraintEqualToAnchor:side.bottomAnchor],
  ]];

  // The page: back and forward at its top, then the section, scrolling.
  NSViewController* pageVC = [[NSViewController alloc] init];
  NSView* pageView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kPageW + 40, 680)];
  _nav = [NSSegmentedControl segmentedControlWithImages:@[
    [NSImage imageWithSystemSymbolName:@"chevron.left" accessibilityDescription:@"Back"],
    [NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:@"Forward"]
  ]
                                           trackingMode:NSSegmentSwitchTrackingMomentary
                                                 target:self
                                                 action:@selector(navigate:)];
  _nav.controlSize = NSControlSizeRegular;
  _nav.translatesAutoresizingMaskIntoConstraints = NO;
  [pageView addSubview:_nav];
  // The header: the section's name and a line about it, pinned while the page scrolls under it.
  _headTitle = TsubasaLabel(@"", TsubasaFont(22, NSFontWeightSemibold), NSColor.whiteColor);
  _headTitle.translatesAutoresizingMaskIntoConstraints = NO;
  [pageView addSubview:_headTitle];
  _headDetail = [NSTextField wrappingLabelWithString:@""];
  _headDetail.font = TsubasaFont(13.5, NSFontWeightRegular);
  _headDetail.textColor = [NSColor colorWithWhite:1 alpha:0.55];
  _headDetail.maximumNumberOfLines = 2;
  _headDetail.translatesAutoresizingMaskIntoConstraints = NO;
  [_headDetail setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
  [pageView addSubview:_headDetail];
  NSBox* rule = [[NSBox alloc] initWithFrame:NSZeroRect];
  rule.boxType = NSBoxCustom;
  rule.borderWidth = 0;
  rule.fillColor = [NSColor colorWithWhite:1 alpha:0.09];
  rule.translatesAutoresizingMaskIntoConstraints = NO;
  [pageView addSubview:rule];
  _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.scrollerStyle = NSScrollerStyleOverlay;
  _scroll.automaticallyAdjustsContentInsets = NO;
  _scroll.translatesAutoresizingMaskIntoConstraints = NO;
  _page = [[TsubasaSettingsFlipped alloc] initWithFrame:NSZeroRect];
  _scroll.documentView = _page;
  [pageView addSubview:_scroll];
  [NSLayoutConstraint activateConstraints:@[
    [_headTitle.topAnchor constraintEqualToAnchor:pageView.topAnchor constant:30],
    [_headTitle.leadingAnchor constraintEqualToAnchor:pageView.leadingAnchor constant:40],
    [_headTitle.trailingAnchor constraintLessThanOrEqualToAnchor:_nav.leadingAnchor constant:-12],
    [_nav.centerYAnchor constraintEqualToAnchor:_headTitle.centerYAnchor],
    [_nav.trailingAnchor constraintEqualToAnchor:pageView.trailingAnchor constant:-28],
    [_headDetail.topAnchor constraintEqualToAnchor:_headTitle.bottomAnchor constant:3],
    [_headDetail.leadingAnchor constraintEqualToAnchor:_headTitle.leadingAnchor],
    [_headDetail.trailingAnchor constraintEqualToAnchor:pageView.trailingAnchor constant:-40],
    [rule.topAnchor constraintEqualToAnchor:_headDetail.bottomAnchor constant:16],
    [rule.leadingAnchor constraintEqualToAnchor:pageView.leadingAnchor],
    [rule.trailingAnchor constraintEqualToAnchor:pageView.trailingAnchor],
    [rule.heightAnchor constraintEqualToConstant:1],
    [_scroll.topAnchor constraintEqualToAnchor:rule.bottomAnchor],
    [_scroll.leadingAnchor constraintEqualToAnchor:pageView.leadingAnchor],
    [_scroll.trailingAnchor constraintEqualToAnchor:pageView.trailingAnchor],
    [_scroll.bottomAnchor constraintEqualToAnchor:pageView.bottomAnchor],
  ]];
  pageVC.view = pageView;

  _split = [[NSSplitViewController alloc] init];
  _split.splitView.dividerStyle = NSSplitViewDividerStyleThin;
  NSSplitViewItem* sideItem = [NSSplitViewItem splitViewItemWithViewController:sideVC];
  sideItem.canCollapse = NO;
  sideItem.minimumThickness = kSidebarW;
  sideItem.maximumThickness = kSidebarW;
  sideItem.holdingPriority = NSLayoutPriorityDefaultHigh;
  NSSplitViewItem* pageItem = [NSSplitViewItem splitViewItemWithViewController:pageVC];
  pageItem.minimumThickness = kPageW + 40;
  [_split addSplitViewItem:sideItem];
  [_split addSplitViewItem:pageItem];
  _window.contentViewController = _split;
  [_window setContentSize:NSMakeSize(kSidebarW + kPageW + 40, 680)];
  [self updateNav];
  [_table reloadData];
}

// --- Back and forward ---

- (void)navigate:(NSSegmentedControl*)c {
  const NSInteger to = _historyAt + (c.selectedSegment == 0 ? -1 : 1);
  if (to < 0 || to >= static_cast<NSInteger>(_history.count)) return;
  _historyAt = to;
  _search.stringValue = @"";
  [self show:_history[static_cast<NSUInteger>(to)].integerValue remember:NO];
}
- (void)updateNav {
  [_nav setEnabled:_historyAt > 0 forSegment:0];
  [_nav setEnabled:_historyAt + 1 < static_cast<NSInteger>(_history.count) forSegment:1];
}

// --- The sections' list ---

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
  return static_cast<NSInteger>(_sideRows.count);
}
- (CGFloat)tableView:(NSTableView*)tableView heightOfRow:(NSInteger)row {
  id r = _sideRows[static_cast<NSUInteger>(row)];
  if ([r isKindOfClass:NSString.class]) return [r length] ? 36 : 14;
  return 34;
}
- (BOOL)tableView:(NSTableView*)tableView shouldSelectRow:(NSInteger)row {
  return [_sideRows[static_cast<NSUInteger>(row)] isKindOfClass:NSNumber.class];
}
- (NSTableRowView*)tableView:(NSTableView*)tableView rowViewForRow:(NSInteger)row {
  return [[TsubasaSettingsRowView alloc] initWithFrame:NSZeroRect];
}
- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)column row:(NSInteger)row {
  id r = _sideRows[static_cast<NSUInteger>(row)];
  NSTableCellView* cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, 34)];
  // A group's heading: small and dim, low in its row so it sits with the sections under it.
  if ([r isKindOfClass:NSString.class]) {
    NSTextField* h = TsubasaLabel(r, TsubasaFont(12.5, NSFontWeightMedium), [NSColor colorWithWhite:1 alpha:0.42]);
    h.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:h];
    [NSLayoutConstraint activateConstraints:@[
      [h.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:22],
      [h.bottomAnchor constraintEqualToAnchor:cell.bottomAnchor constant:-6],
    ]];
    return cell;
  }
  // A section: its symbol as a plain line drawing, then its name.
  TsubasaSettingSection* s = _sections[[r unsignedIntegerValue]];
  NSString* symbol = [s.symbol stringByReplacingOccurrencesOfString:@".fill" withString:@""];
  NSImageView* icon = TsubasaSymbolView(symbol, 15, NSFontWeightRegular, [NSColor colorWithWhite:1 alpha:0.82]);
  icon.translatesAutoresizingMaskIntoConstraints = NO;
  NSTextField* name = [NSTextField labelWithString:s.name];
  name.font = TsubasaFont(14, NSFontWeightRegular);
  name.textColor = [NSColor colorWithWhite:1 alpha:0.92];
  name.translatesAutoresizingMaskIntoConstraints = NO;
  cell.textField = name;
  [cell addSubview:icon];
  [cell addSubview:name];
  [NSLayoutConstraint activateConstraints:@[
    [icon.centerXAnchor constraintEqualToAnchor:cell.leadingAnchor constant:32],
    [icon.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    [name.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:52],
    [name.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-14],
    [name.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
  ]];
  return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification*)note {
  if (_selecting || _table.selectedRow < 0) return;
  id r = _sideRows[static_cast<NSUInteger>(_table.selectedRow)];
  if (![r isKindOfClass:NSNumber.class]) return;
  _search.stringValue = @"";
  [self show:[r integerValue] remember:YES];
}

- (void)select:(NSInteger)section {
  [self show:section remember:YES];
}

// Shows a section (remember: a step in back/forward's history).
- (void)show:(NSInteger)section remember:(BOOL)remember {
  _section = std::clamp<NSInteger>(section, 0, static_cast<NSInteger>(_sections.count) - 1);
  if (remember && (_history.count == 0 || _history[static_cast<NSUInteger>(_historyAt)].integerValue != _section)) {
    if (_history.count) [_history removeObjectsInRange:NSMakeRange(static_cast<NSUInteger>(_historyAt) + 1, _history.count - static_cast<NSUInteger>(_historyAt) - 1)];
    [_history addObject:@(_section)];
    _historyAt = static_cast<NSInteger>(_history.count) - 1;
  }
  [self updateNav];
  _selecting = YES;
  if (_search.stringValue.length) {
    [_table deselectAll:nil];
  } else {
    const NSUInteger row = [_sideRows indexOfObject:@(_section)];
    if (row != NSNotFound && _table.selectedRow != static_cast<NSInteger>(row)) {
      [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    }
  }
  _selecting = NO;
  [self rebuild];
  [self scrollToTop];
}

// The top of the page, below the toolbar (the scroll view's inset).
- (void)scrollToTop {
  [_scroll.contentView scrollToPoint:NSMakePoint(0, -_scroll.contentView.contentInsets.top)];
  [_scroll reflectScrolledClipView:_scroll.contentView];
}

- (void)controlTextDidChange:(NSNotification*)note {
  if (note.object == _search) [self show:_section remember:NO];
}

// The page: the section's groups, or (searching) every matching row by section.
// Default browser (links from other apps open in the mini window) and the search engine.
- (NSArray*)webRows {
  __weak TsubasaSettingsWindow* weak = self;
  NSWorkspace* ws = NSWorkspace.sharedWorkspace;
  NSURL* app = NSBundle.mainBundle.bundleURL;
  const BOOL isDefault = TsubasaIsDefaultBrowser();
  NSMutableArray* rows = [NSMutableArray array];
  [rows addObject:[self row:@"Default browser"
                     detail:isDefault ? @"Tsubasa is your default browser. Links from other apps open in the mini window."
                                      : @"Links from other apps would open in Tsubasa's mini window. macOS asks you to confirm."
                      words:@"default browser links other apps mini window open http"
                    control:^NSView* {
                      if (isDefault) return nil;
                      return [weak button:@"Make Default"
                                    press:^(NSButton*) { TsubasaMakeDefaultBrowser(^{ [weak rebuild]; }); }];
                    }]];
  // PDFs: Tsubasa says it can view them, but macOS keeps whichever app had them until asked.
  UTType* pdf = UTTypePDF;
  NSURL* pdfApp = [ws URLForApplicationToOpenContentType:pdf];
  const BOOL opensPDFs = pdfApp && [pdfApp.URLByStandardizingPath isEqual:app.URLByStandardizingPath];
  NSString* pdfOwner = pdfApp ? [NSFileManager.defaultManager displayNameAtPath:pdfApp.path].stringByDeletingPathExtension : nil;
  [rows addObject:[self row:@"PDFs"
                     detail:opensPDFs ? @"PDFs you open from Finder and other apps open in Tsubasa."
                                      : [NSString stringWithFormat:@"PDFs you open from Finder and other apps open in %@.", pdfOwner ?: @"another app"]
                      words:@"pdf document default open files viewer finder preview acrobat"
                    control:^NSView* {
                      if (opensPDFs) return nil;
                      return [weak button:@"Open in Tsubasa"
                                    press:^(NSButton*) {
                                      [NSWorkspace.sharedWorkspace setDefaultApplicationAtURL:app
                                                                         toOpenContentType:pdf
                                                                         completionHandler:^(NSError*) {
                                                                           dispatch_async(dispatch_get_main_queue(), ^{
                                                                             [weak rebuild];
                                                                           });
                                                                         }];
                                    }];
                    }]];
  [rows addObject:[self row:@"Import from another browser"
                     detail:@"Bookmarks and history from Helium, Chrome, Arc, Dia, Brave, Firefox, Zen or Safari; Arc's spaces and pinned tabs too."
                      words:@"import bookmarks history arc spaces pinned tabs helium chrome dia brave edge firefox zen safari migrate switch"
                    control:^NSView* {
                      return [weak button:@"Import…" press:^(NSButton*) { [weak showImport]; }];
                    }]];
  NSDictionary* engines = _host.searchEngines;
  NSArray<NSString*>* names = [engines[@"names"] isKindOfClass:NSArray.class] ? engines[@"names"] : nil;
  if (names.count) {
    const NSInteger cur = [engines[@"current"] integerValue];
    [rows addObject:[self row:@"Search with"
                       detail:@"What ⌘T searches when what you type isn't an address."
                        words:@"search engine default duckduckgo google bing brave ecosia query"
                      control:^NSView* {
                        TsubasaSettingsWindow* me = weak;
                        return [me menu:names
                               selected:cur
                                 change:^(NSInteger i) {
                                   TsubasaSettingsWindow* me2 = weak;
                                   if (me2 && i >= 0) [me2->_host setSearchEngine:static_cast<NSUInteger>(i)];
                                 }];
                      }]];
  }
  if (NSNumber* preloads = _host.preloadsPages) {
    [rows addObject:[self row:@"Preload pages"
                       detail:@"Gets links you're likely to open ready ahead of the click. Those sites may see a visit you don't make."
                        words:@"preload prefetch prerender preconnect faster speed privacy links predict"
                      control:^NSView* {
                        TsubasaSettingsWindow* me = weak;
                        return [me toggle:preloads.boolValue change:^(BOOL on) {
                          TsubasaSettingsWindow* me2 = weak;
                          if (me2) [me2->_host setPreloadsPages:on];
                        }];
                      }]];
  }
  return rows;
}

// The import sheet: which browser (and profile), and what to bring.
- (void)showImport {
  __weak TsubasaSettingsWindow* weak = self;
  [_host importSources:^(NSArray<NSDictionary*>* sources) {
    dispatch_async(dispatch_get_main_queue(), ^{
      TsubasaSettingsWindow* me = weak;
      if (me && me->_window) [me importFrom:sources];
    });
  }];
}

- (void)importFrom:(NSArray<NSDictionary*>*)sources {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Import from another browser";
  if (!sources.count) {
    alert.informativeText = @"No other browsers with bookmarks or history were found on this Mac.";
    [alert beginSheetModalForWindow:_window completionHandler:nil];
    return;
  }
  alert.informativeText = @"Bookmarks go in a folder of their own; history fills ⌘T's suggestions.";
  NSView* box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 112)];
  NSPopUpButton* which = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 82, 300, 26) pullsDown:NO];
  for (NSDictionary* s in sources) {
    NSString* profile = s[@"profile"];
    NSString* title = profile.length && ![profile isEqualToString:@"Default"] ? [NSString stringWithFormat:@"%@ — %@", s[@"browser"], profile] : s[@"browser"];
    if (![s[@"bookmarks"] boolValue] && ![s[@"history"] boolValue] && !s[@"arcSidebar"]) title = [title stringByAppendingString:@" (needs Full Disk Access)"];
    [which addItemWithTitle:title];
  }
  NSButton* (^check)(NSString*, CGFloat) = ^NSButton*(NSString* t, CGFloat y) {
    NSButton* b = [NSButton checkboxWithTitle:t target:nil action:nil];
    b.frame = NSMakeRect(2, y, 296, 20);
    b.state = NSControlStateValueOn;
    [box addSubview:b];
    return b;
  };
  [box addSubview:which];
  NSButton* bookmarks = check(@"Bookmarks", 54);
  NSButton* history = check(@"History", 30);
  NSButton* spaces = check(@"Spaces and pinned tabs (Arc)", 6);
  void (^update)(void) = ^{
    NSDictionary* s = sources[static_cast<NSUInteger>(std::max<NSInteger>(0, which.indexOfSelectedItem))];
    bookmarks.enabled = [s[@"bookmarks"] boolValue];
    history.enabled = [s[@"history"] boolValue];
    spaces.hidden = s[@"arcSidebar"] == nil;
  };
  update();
  TsubasaImportTarget* target = [TsubasaImportTarget new];
  target.block = update;
  which.target = target;
  which.action = @selector(fire:);
  alert.accessoryView = box;
  [alert addButtonWithTitle:@"Import"];
  [alert addButtonWithTitle:@"Cancel"];
  __weak TsubasaSettingsWindow* weak = self;
  id keep = target;  // the popup's target lives as long as the sheet
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse r) {
                  (void)keep;
                  TsubasaSettingsWindow* me = weak;
                  if (!me || r != NSAlertFirstButtonReturn) return;
                  NSDictionary* s = sources[static_cast<NSUInteger>(std::max<NSInteger>(0, which.indexOfSelectedItem))];
                  const BOOL b = bookmarks.enabled && bookmarks.state == NSControlStateValueOn;
                  const BOOL h = history.enabled && history.state == NSControlStateValueOn;
                  const BOOL sp = !spaces.hidden && spaces.state == NSControlStateValueOn;
                  [me->_host importFrom:s
                              bookmarks:b
                                history:h
                                 spaces:sp
                                   done:^(NSString* summary) {
                                     dispatch_async(dispatch_get_main_queue(), ^{
                                       TsubasaSettingsWindow* me2 = weak;
                                       if (!me2 || !me2->_window) return;
                                       NSAlert* doneAlert = [[NSAlert alloc] init];
                                       doneAlert.messageText = [NSString stringWithFormat:@"Imported from %@", s[@"browser"]];
                                       doneAlert.informativeText = [summary stringByAppendingString:@"."];
                                       [doneAlert beginSheetModalForWindow:me2->_window completionHandler:nil];
                                     });
                                   }];
                }];
}

- (void)rebuild {
  if (!_window) return;
  for (NSView* v in [_page.subviews copy]) [v removeFromSuperview];
  [_actions removeAllObjects];
  [_split.view layoutSubtreeIfNeeded];
  const CGFloat W = _scroll.contentView.bounds.size.width, inner = W - 48;
  __block CGFloat y = 22;
  NSString* q = [_search.stringValue.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  TsubasaSettingsFlipped* page = _page;
  // A card: a faint lift off the page, round corners, a hairline edge.
  NSView* (^card)(CGFloat) = ^NSView*(CGFloat top) {
    TsubasaSettingsFlipped* c = [[TsubasaSettingsFlipped alloc] initWithFrame:NSMakeRect(24, top, inner, 10)];
    c.wantsLayer = YES;
    c.layer.cornerRadius = kCardR;
    c.layer.cornerCurve = kCACornerCurveContinuous;
    c.layer.backgroundColor = CardColour().CGColor;
    c.layer.borderColor = EdgeColour().CGColor;
    c.layer.borderWidth = 1;
    return c;
  };
  void (^addGroup)(NSString*, NSArray<TsubasaSettingRow*>*) = ^(NSString* groupTitle, NSArray<TsubasaSettingRow*>* rows) {
    if (groupTitle.length) {
      NSTextField* t = TsubasaLabel(groupTitle, TsubasaFont(13.5, NSFontWeightSemibold), [NSColor colorWithWhite:1 alpha:0.88]);
      t.frame = NSMakeRect(40, y, inner - 32, 18);
      [page addSubview:t];
      y += 28;
    }
    NSView* box = card(y);
    CGFloat by = 0;
    for (NSUInteger i = 0; i < rows.count; ++i) {
      TsubasaSettingRow* r = rows[i];
      NSView* control = r.control ? r.control() : nil;
      const CGFloat cw = control ? control.frame.size.width : 0;
      const CGFloat textW = inner - 32 - (cw ? cw + 20 : 0);
      // The line about it wraps (it used to be cut short).
      NSTextField* d = nil;
      CGFloat dh = 0;
      if (r.detail.length) {
        d = [NSTextField wrappingLabelWithString:r.detail];
        d.font = TsubasaFont(12.5, NSFontWeightRegular);
        d.textColor = [NSColor colorWithWhite:1 alpha:0.5];
        d.preferredMaxLayoutWidth = textW;
        dh = std::ceil([d.cell cellSizeForBounds:NSMakeRect(0, 0, textW, CGFLOAT_MAX)].height);
      }
      const CGFloat h = d ? std::max<CGFloat>(kRowDetailH, 13 + 18 + 3 + dh + 13) : kRowH;
      if (i > 0) {
        NSBox* line = [[NSBox alloc] initWithFrame:NSMakeRect(16, by, inner - 32, 1)];
        line.boxType = NSBoxCustom;
        line.borderWidth = 0;
        line.fillColor = LineColour();
        [box addSubview:line];
      }
      NSTextField* title = TsubasaLabel(r.title, TsubasaFont(14, NSFontWeightRegular), [NSColor colorWithWhite:1 alpha:0.94]);
      title.frame = NSMakeRect(16, by + (d ? 13 : (h - 18) / 2), textW, 18);
      [box addSubview:title];
      if (d) {
        d.frame = NSMakeRect(16, by + 13 + 18 + 3, textW, dh);
        [box addSubview:d];
      }
      if (control) {
        control.frameOrigin = NSMakePoint(inner - 16 - cw, by + round((h - control.frame.size.height) / 2));
        [box addSubview:control];
      }
      by += h;
    }
    box.frameSize = NSMakeSize(inner, by);
    [page addSubview:box];
    y += by + 26;
  };
  if (q.length) {
    _headTitle.stringValue = [NSString stringWithFormat:@"Results for “%@”", _search.stringValue];
    _headDetail.stringValue = @"Settings from every section that match.";
    BOOL any = NO;
    for (TsubasaSettingSection* s in _sections) {
      for (TsubasaSettingGroup* g in s.groups()) {
        NSMutableArray* hits = [NSMutableArray array];
        for (TsubasaSettingRow* r in g.rows) {
          NSString* words = [@[ r.title, r.detail ?: @"", r.keywords ?: @"", s.name, g.title ?: @"" ] componentsJoinedByString:@" "];
          if ([words.lowercaseString containsString:q]) [hits addObject:r];
        }
        if (!hits.count) continue;
        any = YES;
        addGroup([NSString stringWithFormat:@"%@%@%@", s.name, g.title.length ? @" › " : @"", g.title ?: @""], hits);
      }
    }
    if (!any) {
      NSTextField* none = TsubasaLabel(@"Nothing matches.", TsubasaFont(13, NSFontWeightRegular), NSColor.secondaryLabelColor);
      none.frame = NSMakeRect(28, y, inner, 18);
      [page addSubview:none];
      y += 30;
    }
  } else {
    TsubasaSettingSection* s = _sections[_section];
    _headTitle.stringValue = s.name;
    _headDetail.stringValue = s.detail ?: @"";
    for (TsubasaSettingGroup* g in s.groups()) addGroup(g.title, g.rows);
  }
  _page.frame = NSMakeRect(0, 0, W, std::max<CGFloat>(y + 20, _scroll.contentSize.height));
  _shownKey = [self valuesKey];
}

// Separate logins on or off for this space: its pages reload with the other storage, so ask
// first when it has any. Off keeps its own logins (on again signs it back in).
- (void)setSeparateLogins:(BOOL)on pages:(uint32_t)pages name:(NSString*)name {
  id<TsubasaViewsHost> host = _host;
  const uint32_t space = _space;
  void (^apply)(void) = ^{
    tsubasa_core_space_isolate(host.core, space, on);
    [host wake];
  };
  if (!pages) {
    apply();
    return;
  }
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = on ? [NSString stringWithFormat:@"Give %@ its own logins?", name]
                         : [NSString stringWithFormat:@"Use the shared logins in %@?", name];
  NSString* pagesText = pages == 1 ? @"Its page reloads" : [NSString stringWithFormat:@"Its %u pages reload", pages];
  alert.informativeText = on ? [pagesText stringByAppendingString:@", signed out of the sites in it until you sign in there."]
                             : [pagesText stringByAppendingString:@" with the shared logins. This space’s own logins are kept for when you turn this on again."];
  [alert addButtonWithTitle:on ? @"Turn On" : @"Turn Off"];
  [alert addButtonWithTitle:@"Cancel"];
  __weak TsubasaSettingsWindow* weak = self;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse response) {
                  if (response == NSAlertFirstButtonReturn) apply();
                  [weak rebuild];  // the switch shows what's true
                }];
}

- (void)clearLoginsOf:(NSString*)name {
  id<TsubasaViewsHost> host = _host;
  const uint64_t partition = tsubasa_core_space_partition(host.core, _space);
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = [NSString stringWithFormat:@"Clear %@’s own logins?", name];
  alert.informativeText = @"This signs the space out of every site and deletes the cookies and site data it keeps apart. It can’t be undone. The shared logins aren’t touched.";
  [alert addButtonWithTitle:@"Clear"];
  [alert addButtonWithTitle:@"Cancel"];
  alert.buttons.firstObject.hasDestructiveAction = YES;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse response) {
                  if (response == NSAlertFirstButtonReturn) [host clearPartition:partition];
                }];
}

// Settings › Spaces › Open links in a space: a row per site (its space, and remove), then a row
// to add one. A site's new pages open in its space (and Tsubasa goes there with them).
- (TsubasaSettingGroup*)linkRulesGroup {
  id<TsubasaViewsHost> host = _host;
  TsubasaCore* core = host.core;
  TsubasaSpaceInfo list[32];
  const uint32_t n = tsubasa_core_spaces(core, list, 32);
  NSMutableArray<NSString*>* names = [NSMutableArray array];
  NSInteger current = 0;
  for (uint32_t i = 0; i < n; ++i) {
    [names addObject:Str(list[i].name)];
    if (list[i].current) current = i;
  }
  TsubasaLinkRule rules[64];
  const uint32_t count = tsubasa_core_link_rules(core, rules, 64);
  __weak TsubasaSettingsWindow* weak = self;
  NSMutableArray<TsubasaSettingRow*>* rows = [NSMutableArray array];
  for (uint32_t i = 0; i < count; ++i) {
    NSString* site = Str(rules[i].pattern);
    const uint32_t space = rules[i].space;
    NSString* detail = space == UINT32_MAX ? @"Its space is gone: pick another." : nil;
    [rows addObject:[self row:site detail:detail words:[@"link links rule site open space " stringByAppendingString:site] control:^NSView* {
            TsubasaSettingsWindow* me = weak;
            NSMutableArray<NSString*>* titles = [names mutableCopy];
            if (space == UINT32_MAX) [titles insertObject:@"—" atIndex:0];
            NSView* pick = [me menu:titles selected:space == UINT32_MAX ? 0 : space change:^(NSInteger k) {
              const NSInteger to = space == UINT32_MAX ? k - 1 : k;
              if (to < 0) return;
              tsubasa_core_link_rule_space(core, i, static_cast<uint32_t>(to));
              [host wake];
            }];
            NSButton* remove = static_cast<NSButton*>([me button:@"" press:^(NSButton*) {
              tsubasa_core_link_rule_remove(core, i);
              [host wake];
              [weak rebuild];
            }]);
            remove.image = [NSImage imageWithSystemSymbolName:@"minus.circle" accessibilityDescription:@"Remove"];
            remove.imagePosition = NSImageOnly;
            remove.bordered = NO;
            remove.toolTip = [NSString stringWithFormat:@"Stop opening %@ in a space", site];
            remove.frameSize = NSMakeSize(22, 22);
            return HStack(@[ pick, remove ]);
          }]];
  }
  [rows addObject:[self row:@"Add a site"
                     detail:@"figma.com, or *.figma.com for all of it."
                      words:@"link links rule site open space add domain"
                    control:^NSView* {
                      TsubasaSettingsWindow* me = weak;
                      NSTextField* field = [NSTextField textFieldWithString:@""];
                      field.controlSize = NSControlSizeSmall;
                      field.font = TsubasaFont(12.5, NSFontWeightRegular);
                      field.bezelStyle = NSTextFieldRoundedBezel;
                      field.placeholderString = @"figma.com";
                      field.frameSize = NSMakeSize(150, 22);
                      __block NSInteger to = current;
                      NSView* pick = [me menu:names selected:to change:^(NSInteger k) {
                        to = k;
                      }];
                      __weak NSTextField* weakField = field;
                      void (^add)(void) = ^{
                        NSString* text = weakField.stringValue;
                        if (!text.length) return;
                        if (tsubasa_core_link_rule_add(core, text.UTF8String, static_cast<uint32_t>(to)) == UINT32_MAX) {
                          NSBeep();
                          return;
                        }
                        [host wake];
                        [weak rebuild];
                      };
                      field.target = [me action:^(id) {
                        add();
                      }];
                      field.action = @selector(fire:);
                      NSView* button = [me button:@"Add" press:^(NSButton*) {
                        add();
                      }];
                      return HStack(@[ field, pick, button ]);
                    }]];
  return [self group:@"Open links in a space" rows:rows];
}

// What the page shows from the core, to rebuild only when it changes (reload runs on every list change).
- (NSString*)valuesKey {
  id<TsubasaViewsHost> host = _host;
  TsubasaSettings s;
  tsubasa_core_settings(host.core, &s);
  TsubasaLook look;
  tsubasa_core_look(host.core, &look);
  TsubasaSpaceInfo list[32];
  const uint32_t n = tsubasa_core_spaces(host.core, list, 32);
  uint32_t cur = 0;
  for (uint32_t i = 0; i < n; ++i) {
    if (list[i].current) cur = i;
  }
  TsubasaTheme t;
  tsubasa_core_space_theme(host.core, cur, &t);
  NSMutableString* rules = [NSMutableString string];
  TsubasaLinkRule lr[64];
  const uint32_t nr = tsubasa_core_link_rules(host.core, lr, 64);
  for (uint32_t i = 0; i < nr; ++i) [rules appendFormat:@"%s>%u,", lr[i].pattern, lr[i].space];
  for (uint32_t i = 0; i < n; ++i) [rules appendFormat:@"%@;", Str(list[i].name)];
  [rules appendFormat:@"ai%u wk%u nt%u sl%u pre%@", s.ai_names, s.wake_on_focus, s.new_tab_width, s.sleep_hours, host.preloadsPages];
  // Apple Passwords' state comes from the browser, not the core.
  NSDictionary* pw = host.applePasswords;
  [rules appendFormat:@"maf%d%@", TsubasaMacAutoFillOn(), TsubasaPasswordsUnavailable() ?: @""];
  [rules appendFormat:@"pw%@%@%@%@%@", pw[@"installed"], pw[@"enabled"], pw[@"host"], pw[@"manifest"], pw[@"program"]];
  for (uint32_t i = 0; i < n; ++i) [rules appendFormat:@"iso%u", list[i].isolated];
  for (NSDictionary* b in TsubasaBoostRows()) {
    [rules appendFormat:@"bst%@%@%@%lu%@", b[@"id"], b[@"on"], b[@"status"], (unsigned long)[b[@"versions"] count], b[@"changed"]];
  }
  return [rules stringByAppendingFormat:@"|%u %u %u %u %u %u|%u %u %u %u %u %u|%u %@ %u|%u %u %u %.3f %.3f %@", s.launch, s.sweep_hours,
                                    s.peek_pinned, s.peek_shift, s.peek_cross_site, s.switcher_all_spaces, look.spacing,
                                    look.continuous, look.ring, look.folders, look.bar_top, look.window_buttons * 4 + look.tab_titles * 2 + look.ai_tab_titles, cur, n ? Str(list[cur].name) : @"",
                                    n ? list[cur].icon : 0, t.source, t.dither, t.two_tone, t.grain, t.darkness, Str(t.image)];
}

// --- Boosts: export and import ---

- (void)exportBoosts {
  NSSavePanel* panel = [NSSavePanel savePanel];
  panel.nameFieldStringValue = @"Tsubasa Boosts.json";
  panel.allowedContentTypes = @[ UTTypeJSON ];
  [panel beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse r) {
                  if (r != NSModalResponseOK || !panel.URL) return;
                  [TsubasaBoostsExport(nil) writeToURL:panel.URL atomically:YES];
                }];
}

- (void)importBoosts {
  NSOpenPanel* panel = [NSOpenPanel openPanel];
  panel.allowedContentTypes = @[ UTTypeJSON ];
  __weak TsubasaSettingsWindow* weak = self;
  [panel beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse r) {
                  if (r != NSModalResponseOK || !panel.URL) return;
                  dispatch_async(dispatch_get_main_queue(), ^{ [weak confirmImport:[NSData dataWithContentsOfURL:panel.URL]]; });
                }];
}

// What's in the file, each with what it may do, before keeping any.
- (void)confirmImport:(NSData*)data {
  NSArray<NSDictionary*>* found = TsubasaBoostsRead(data);
  NSAlert* alert = [[NSAlert alloc] init];
  if (!found.count) {
    alert.messageText = @"No boosts in that file";
    alert.informativeText = @"It isn't a file of Tsubasa boosts, or none of them could be read.";
    [alert beginSheetModalForWindow:_window completionHandler:nil];
    return;
  }
  NSMutableString* text = [NSMutableString string];
  BOOL code = NO;
  for (NSDictionary* b in found) {
    [text appendFormat:@"• %@ (%@): %@\n   %@\n", b[@"name"], b[@"scope"], b[@"intent"] ?: @"", TsubasaBoostPermissions(b)];
    code |= [b[@"kind"] isEqualToString:@"script"] || [b[@"kind"] isEqualToString:@"action"];
  }
  if (code) [text appendString:@"\nOnes that run code come in turned off: read them in Settings › Boosts, then turn them on."];
  alert.messageText = found.count == 1 ? @"Import 1 boost?" : [NSString stringWithFormat:@"Import %lu boosts?", (unsigned long)found.count];
  alert.informativeText = text;
  [alert addButtonWithTitle:@"Import"];
  [alert addButtonWithTitle:@"Cancel"];
  __weak TsubasaSettingsWindow* weak = self;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse r) {
                  if (r != NSAlertFirstButtonReturn) return;
                  TsubasaBoostsImport(found);
                  [weak rebuild];
                }];
}

- (void)pickIconFrom:(NSView*)anchor {
  [_iconPopover close];
  _iconPopover = [[NSPopover alloc] init];
  _iconPopover.behavior = NSPopoverBehaviorTransient;
  __weak TsubasaSettingsWindow* weak = self;
  NSViewController* vc = [[NSViewController alloc] init];
  vc.view = TsubasaIconPickerView(_host, _space, ^{
    TsubasaSettingsWindow* me = weak;
    [me->_iconPopover close];
    [me rebuild];
  });
  _iconPopover.contentViewController = vc;
  _iconPopover.contentSize = vc.view.frame.size;
  [_iconPopover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSRectEdgeMaxY];
}

- (void)chooseImage {
  NSOpenPanel* open = [NSOpenPanel openPanel];
  open.allowedContentTypes = @[ UTTypeImage ];
  open.message = @"Choose a picture for this space’s wallpaper";
  __weak TsubasaSettingsWindow* weak = self;
  [open beginSheetModalForWindow:_window
               completionHandler:^(NSModalResponse r) {
                 TsubasaSettingsWindow* me = weak;
                 if (!me) return;
                 if (r == NSModalResponseOK && open.URL) {
                   NSString* path = open.URL.path;
                   [me editTheme:^(TsubasaTheme& x) {
                     x.source = 4;
                     x.image = path.UTF8String;
                   }];
                 }
                 [me rebuild];
               }];
}

// --- Showing ---

- (void)show:(int)tab {
  if (!_window) [self build];
  // 0 this space, 1 layout, 2 behaviour (the old tabs' numbers), 3 passwords, 4 boosts, 5 about, 6 memory, 7 downloads.
  const NSInteger sections[] = {1, 2, 0, 4, 5, 7, 8, 9};
  _search.stringValue = @"";
  [self select:sections[std::clamp(tab, 0, 7)]];
  NSWindow* host = _host.window;
  const NSRect hf = host.frame;
  if (!_window.visible) {
    [_window setFrameOrigin:NSMakePoint(NSMidX(hf) - _window.frame.size.width / 2, NSMidY(hf) - _window.frame.size.height / 2)];
  }
  [_window makeKeyAndOrderFront:nil];
}

- (void)reload {
  if (!_window.visible) return;
  // Not while typing in a field of the page or dragging a slider: that would replace it.
  NSResponder* fr = _window.firstResponder;
  if ([fr isKindOfClass:NSTextView.class] && [static_cast<NSView*>(fr) isDescendantOf:_page]) return;
  if (NSApp.currentEvent.type == NSEventTypeLeftMouseDragged) return;
  if ([[self valuesKey] isEqualToString:_shownKey]) return;
  [self rebuild];
}

@end
