// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The site card: a page's site, from the button in its grip. Its connection; a row of tiles for
// what you'd do with the page (pop it out into the mini window, copy its link without trackers,
// translate it, watch it, picture in picture, the shield); its zoom; and what the site may
// do (notifications, location, camera, microphone: ask, allow or block). An NSPopover under the
// grip, dark like the tab bar's.

#import "tsubasa_views.h"

#include <algorithm>
#include <cmath>

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

// A permission's symbol by the browser's key.
NSString* PermissionSymbol(NSString* key) {
  static NSDictionary<NSString*, NSString*>* symbols = @{
    @"notifications" : @"bell.fill",
    @"geolocation" : @"location.fill",
    @"camera" : @"video.fill",
    @"mic" : @"mic.fill",
    @"clipboard" : @"doc.on.clipboard.fill",
    @"popups" : @"macwindow.on.rectangle",
    @"sound" : @"speaker.wave.2.fill",
    @"midi" : @"pianokeys",
  };
  return symbols[key] ?: @"hand.raised.fill";
}

// Ask, allow, block: the well behind a permission's symbol says which at a glance.
NSColor* PermissionColour(int setting) {
  switch (setting) {
    case 1: return [NSColor colorWithSRGBRed:0.20 green:0.78 blue:0.45 alpha:1];
    case 2: return [NSColor colorWithSRGBRed:1.00 green:0.34 blue:0.32 alpha:1];
    default: return [NSColor colorWithWhite:1 alpha:0.5];
  }
}

}  // namespace

@interface TsubasaSiteCard : NSObject <NSPopoverDelegate>
@property(weak) id<TsubasaViewsHost> host;
@property TsubasaTab tab;
@property(strong) NSPopover* popover;
@property BOOL reading;  // Reader is on
- (void)fill;
- (void)checkReader;
@end

// The card's two moving parts while Reader's look comes or goes: the rows under it, and the card's
// height, moved together (NSPopover's own resize moves its edge only, and the rows jumped).
@interface TsubasaCardGrowth : NSObject
@property(weak) NSPopover* popover;
@property(weak) NSView* rows;
@property(weak) NSView* options;  // coming in, or going
@property CGFloat from, to, slide, width;
@property BOOL opening;
- (void)start;
- (void)finish;
@end

static TsubasaSiteCard* gSiteCard;  // the one showing

@implementation TsubasaCardGrowth {
  CADisplayLink* _link;
  CFTimeInterval _began;
}
- (void)start {
  [self at:0];
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion || !self.popover.contentViewController.view.window) {
    [self finish];
    return;
  }
  _link = [self.popover.contentViewController.view displayLinkWithTarget:self selector:@selector(tick:)];
  [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)tick:(CADisplayLink*)link {
  if (!_began) _began = link.timestamp;
  const CGFloat t = (link.targetTimestamp - _began) / 0.34;
  if (t >= 1) {
    [self finish];
  } else {
    [self at:1 - std::pow(1 - t, 4)];
  }
}
- (void)at:(CGFloat)k {
  NSView* rows = self.rows;
  rows.frameOrigin = NSMakePoint(0, self.slide * (1 - k));
  const CGFloat seen = self.opening ? std::clamp<CGFloat>((k - 0.35) / 0.65, 0, 1) : std::clamp<CGFloat>(1 - k * 2.2, 0, 1);
  self.options.alphaValue = seen;
  NSView* root = self.popover.contentViewController.view;
  const NSSize size = NSMakeSize(self.width, round(self.from + (self.to - self.from) * k));
  root.frameSize = size;
  self.popover.contentSize = size;
}
- (void)finish {
  [_link invalidate];
  _link = nil;
  if (!self.rows) return;
  [self at:1];
  if (!self.opening) [self.options removeFromSuperview];
  self.popover.animates = YES;
  self.rows = nil;
}
@end

@implementation TsubasaSiteCard {
  NSView* _options;  // Reader's look, while it's on
  CGFloat _optionsHeight;
  TsubasaCardGrowth* _growth;
}

- (void)close {
  [self.popover close];
}

- (void)checkReader {
  __weak TsubasaSiteCard* weak = self;
  [self.host readerOnForTab:self.tab done:^(BOOL on) {
    TsubasaSiteCard* me = weak;
    if (!me || me.reading == on) return;
    me.reading = on;
    if (me.popover.shown) [me fill];
  }];
}

- (void)popoverDidClose:(NSNotification*)note {
  // What the popover left as the window's first responder goes (Chrome can't archive it), and the
  // page has the keyboard again.
  id<TsubasaViewsHost> host = self.host;
  if (host.window) TsubasaForgetForeignResponder(host.window);
  [host focusPageBeforeKey];
  if (gSiteCard == self) gSiteCard = nil;
}

// A tile: a symbol over a word, in a rounded well; lit (the accent) while what it stands for is on.
- (TsubasaControl*)tile:(NSString*)symbol word:(NSString*)word lit:(BOOL)lit frame:(NSRect)frame act:(void (^)(void))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:frame];
  c.cornerRadius = 12;
  c.pressScale = 0.94;
  NSColor* accent = NSColor.controlAccentColor;
  c.fill = lit ? [accent colorWithAlphaComponent:0.9] : [NSColor colorWithWhite:1 alpha:0.08];
  c.hoverFill = lit ? accent : [NSColor colorWithWhite:1 alpha:0.15];
  c.wantsLayer = YES;
  c.layer.borderWidth = 0.5;
  c.layer.borderColor = [NSColor colorWithWhite:1 alpha:lit ? 0.25 : 0.08].CGColor;
  NSImageView* icon = TsubasaSymbolView(symbol, 15, NSFontWeightSemibold, NSColor.whiteColor);
  icon.frame = NSMakeRect(0, 9, frame.size.width, 22);
  NSTextField* l = TsubasaLabel(word, TsubasaFont(10.5, NSFontWeightMedium), [NSColor colorWithWhite:1 alpha:lit ? 1 : 0.8]);
  l.alignment = NSTextAlignmentCenter;
  l.lineBreakMode = NSLineBreakByTruncatingTail;
  l.frame = NSMakeRect(2, 35, frame.size.width - 4, 14);
  [c addSubview:icon];
  [c addSubview:l];
  c.toolTip = word;
  c.action = ^(TsubasaControl*) {
    act();
  };
  return c;
}

// A small rounded button (zoom's − and +, Reset).
- (TsubasaControl*)button:(NSString*)symbolOrText symbol:(BOOL)symbol frame:(NSRect)frame act:(void (^)(void))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:frame];
  c.cornerRadius = 8;
  c.fill = [NSColor colorWithWhite:1 alpha:0.08];
  c.hoverFill = [NSColor colorWithWhite:1 alpha:0.16];
  if (symbol) {
    NSImageView* iv = TsubasaSymbolView(symbolOrText, 11, NSFontWeightBold, NSColor.whiteColor);
    iv.frame = c.bounds;
    [c addSubview:iv];
  } else {
    NSTextField* l = TsubasaLabel(symbolOrText, TsubasaFont(11.5, NSFontWeightMedium), NSColor.whiteColor);
    l.alignment = NSTextAlignmentCenter;
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(0, (frame.size.height - lh) / 2, frame.size.width, lh);
    [c addSubview:l];
  }
  c.action = ^(TsubasaControl*) {
    act();
  };
  return c;
}

- (NSTextField*)heading:(NSString*)text y:(CGFloat)y in:(NSView*)root width:(CGFloat)W {
  NSTextField* h = TsubasaLabel(text, TsubasaFont(10.5, NSFontWeightSemibold), [NSColor colorWithWhite:1 alpha:0.42]);
  h.frame = NSMakeRect(16, y, W - 32, 14);
  [root addSubview:h];
  return h;
}

- (void)fill {
  id<TsubasaViewsHost> host = self.host;
  NSView* root = self.popover.contentViewController.view;
  if (!host || !root) return;
  [_growth finish];
  NSView* oldOptions = _options;
  const CGFloat oldOptionsHeight = _optionsHeight, oldHeight = root.frame.size.height;
  _options = nil;
  _optionsHeight = 0;
  for (NSView* v in [root.subviews copy]) [v removeFromSuperview];
  const TsubasaTab tab = self.tab;
  TsubasaCore* core = host.core;
  TsubasaPageInfo pages[256];
  const uint32_t n = tsubasa_core_pages(core, 1, pages, 256);
  NSString *domain = @"", *letter = @"", *url = @"";
  TsubasaRgb rgb{};
  for (uint32_t i = 0; i < n; ++i) {
    if (pages[i].id != tab) continue;
    domain = Str(pages[i].domain);
    letter = Str(pages[i].fav_letter);
    url = Str(pages[i].url);
    rgb = pages[i].fav_rgb;
  }
  NSDictionary* info = [host siteInfoForTab:tab];
  const CGFloat W = 312;
  __weak TsubasaSiteCard* weak = self;
  // Changes show at once (the browser answers synchronously); the card is made again after them.
  void (^refill)(void) = ^{
    dispatch_async(dispatch_get_main_queue(), ^{
      [weak fill];
    });
  };
  void (^done)(void) = ^{
    [weak close];
  };

  // The site: its icon, its name, its connection.
  CGFloat y = 16;
  TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(16, y, 34, 34)];
  [fav setImage:[host faviconForTab:tab] letter:letter rgb:rgb];
  fav.wantsLayer = YES;
  fav.layer.cornerRadius = 9;
  fav.layer.cornerCurve = kCACornerCurveContinuous;
  fav.layer.masksToBounds = YES;
  [root addSubview:fav];
  NSTextField* name = TsubasaLabel(domain.length ? domain : @"This page", TsubasaFont(15, NSFontWeightSemibold), NSColor.whiteColor);
  name.lineBreakMode = NSLineBreakByTruncatingMiddle;
  name.frame = NSMakeRect(60, y, W - 76, 19);
  [root addSubview:name];
  const int secure = [info[@"secure"] intValue];
  NSString* sec = !info ? @"Tsubasa can’t say about this page" : secure == 1 ? @"Secure connection"
                                                               : secure == 2 ? @"Tsubasa’s own page"
                                                                             : @"Not secure";
  NSColor* secColour = info && secure == 0 ? NSColor.systemOrangeColor : [NSColor colorWithWhite:1 alpha:0.55];
  NSImageView* lock = TsubasaSymbolView(secure == 1 ? @"lock.fill" : secure == 2 ? @"sparkles" : info ? @"exclamationmark.triangle.fill" : @"info.circle",
                                        9.5, NSFontWeightSemibold, secColour);
  lock.frame = NSMakeRect(60, y + 21, 12, 14);
  NSTextField* secLabel = TsubasaLabel(sec, TsubasaFont(11.5, NSFontWeightRegular), secColour);
  secLabel.frame = NSMakeRect(75, y + 21, W - 91, 15);
  [root addSubview:lock];
  [root addSubview:secLabel];
  y += 50;

  // What you'd do with the page: tiles, four to a row.
  struct Tile {
    NSString* symbol;
    NSString* word;
    BOOL lit;
    void (^act)(void);
  };
  std::vector<Tile> tiles;
  tiles.push_back({@"macwindow.on.rectangle", @"Pop out", NO, ^{
                     id<TsubasaViewsHost> h = weak.host;
                     done();
                     if (!h) return;
                     tsubasa_core_tab_float(h.core, tab, 2);
                     [h wake];
                   }});
  if ([url hasPrefix:@"http"]) {
    tiles.push_back({@"link", @"Copy link", NO, ^{
                       id<TsubasaViewsHost> h = weak.host;
                       if (!h) return;
                       const char* out = nullptr;
                       tsubasa_core_clean_link(h.core, url.UTF8String, &out);
                       NSString* link = out && *out ? @(out) : url;
                       // Tests copy to a pasteboard of their own (never the person's clipboard).
                       NSPasteboard* pb = getenv("TSUBASA_TEST_COPY") ? [NSPasteboard pasteboardWithName:@"dev.tsubasa.test"] : NSPasteboard.generalPasteboard;
                       [pb clearContents];
                       [pb setString:link forType:NSPasteboardTypeString];
                       done();
                       [h boostToast:@"Copied without trackers" symbol:@"checkmark.shield.fill" tab:tab];
                     }});
    const BOOL translated = [host tabTranslated:tab];
    tiles.push_back({@"translate", translated ? @"Original" : @"Translate", translated, ^{
                       id<TsubasaViewsHost> h = weak.host;
                       done();
                       [h translateTab:tab original:translated];
                     }});
    tiles.push_back({@"eye", @"Watch", NO, ^{
                       id<TsubasaViewsHost> h = weak.host;
                       done();
                       [h watchTab:tab];
                     }});
  }
  if (TsubasaCanCut(host, url)) {
    tiles.push_back({@"scissors", @"Cut out", NO, ^{
                       done();
                       TsubasaCutOut(tab, nil);
                     }});
  }
  if (const int marked = [host bookmarkStateForTab:tab]; marked >= 0) {
    tiles.push_back({marked ? @"bookmark.fill" : @"bookmark", @"Bookmark", marked == 1, ^{
                       [weak.host toggleBookmarkForTab:tab];
                       refill();
                     }});
  }
  if ([url hasPrefix:@"http"]) {
    tiles.push_back({@"doc.plaintext", @"Reader", self.reading, ^{
                       TsubasaSiteCard* card = weak;
                       if (!card) return;
                       [card.host toggleReaderForTab:tab];
                       // The card follows at once; if there was nothing to read (the grip says so), it goes back.
                       card.reading = !card.reading;
                       [card fill];
                       dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                         [weak checkReader];
                       });
                     }});
  }
  const int pip = [host pipStateForTab:tab];
  if (pip) {
    tiles.push_back({pip == 1 ? @"pip.enter" : @"pip.remove", @"Float video", pip == 1, ^{
                       [weak.host togglePipForTab:tab];
                       refill();
                     }});
  }
  if (tsubasa_shield_ads() && [url hasPrefix:@"http"]) {
    NSDictionary* shield = [host shieldStateForTab:tab];
    const BOOL on = !shield || [shield[@"on"] boolValue];
    const int blocked = [shield[@"blocked"] intValue];
    tiles.push_back({on ? @"shield.lefthalf.filled" : @"shield.slash",
                     on && blocked ? [NSString stringWithFormat:@"%d blocked", blocked] : on ? @"Shield on" : @"Shield off", on, ^{
                       [weak.host toggleShieldForTab:tab];
                       refill();
                     }});
  }
  // Up to four in a row; more, and they split into two even rows, each row's tiles sharing its width.
  const CGFloat gap = 8, th = 56;
  const size_t count = tiles.size(), perRow = count <= 4 ? count : (count + 1) / 2;
  for (size_t row = 0, i = 0; i < count; ++row) {
    const size_t inRow = std::min(perRow, count - i);
    const CGFloat tw = std::floor((W - 32 - (inRow - 1) * gap) / inRow);
    for (size_t k = 0; k < inRow; ++k, ++i) {
      const NSRect f = NSMakeRect(16 + k * (tw + gap), y + row * (th + gap), tw, th);
      [root addSubview:[self tile:tiles[i].symbol word:tiles[i].word lit:tiles[i].lit frame:f act:tiles[i].act]];
    }
  }
  y += ((count + perRow - 1) / std::max<size_t>(perRow, 1)) * (th + gap) + 6;

  if (self.reading) {
    // Reader's look: its theme, then its size and typeface. Each changes in place (the card isn't
    // made again, so the lens glides).
    const CGFloat top = y;
    TsubasaPassView* options = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, W, y)];
    [root addSubview:options];
    void (^set)(NSString*, id) = ^(NSString* key, id value) {
      NSMutableDictionary* next = [TsubasaReaderLook() mutableCopy];
      next[key] = value;
      [weak.host setReaderLook:next forTab:tab];
    };
    NSDictionary* look = TsubasaReaderLook();
    NSArray<NSString*>* themes = @[ @"auto", @"light", @"sepia", @"dark" ];
    TsubasaSegments* theme = [[TsubasaSegments alloc] initWithLabels:@[ @"Auto", @"Light", @"Sepia", @"Dark" ] height:28 width:W - 32];
    [theme select:static_cast<NSInteger>([themes indexOfObject:look[@"theme"]]) animated:NO];
    theme.onPick = ^(NSInteger i) { set(@"theme", themes[i]); };
    theme.frameOrigin = NSMakePoint(16, y);
    [options addSubview:theme];
    y += 36;
    TsubasaSegments* face = [[TsubasaSegments alloc] initWithLabels:@[ @"Sans", @"Serif" ] height:28 width:130];
    [face select:[look[@"serif"] boolValue] ? 1 : 0 animated:NO];
    face.onPick = ^(NSInteger i) { set(@"serif", @(i == 1)); };
    face.frameOrigin = NSMakePoint(16, y);
    [options addSubview:face];
    NSTextField* pt = TsubasaLabel([look[@"size"] stringValue], TsubasaMono(12, NSFontWeightSemibold), NSColor.whiteColor);
    pt.alignment = NSTextAlignmentCenter;
    pt.frame = NSMakeRect(W - 16 - 28 - 40, y + 6, 40, 16);
    [options addSubview:pt];
    __weak NSTextField* weakPt = pt;
    void (^bySize)(int) = ^(int step) {
      set(@"size", @([TsubasaReaderLook()[@"size"] intValue] + step));
      weakPt.stringValue = [TsubasaReaderLook()[@"size"] stringValue];
    };
    TsubasaControl* larger = [self button:@"textformat.size.larger" symbol:YES frame:NSMakeRect(W - 16 - 28, y, 28, 28) act:^{ bySize(1); }];
    TsubasaControl* smaller = [self button:@"textformat.size.smaller" symbol:YES frame:NSMakeRect(W - 16 - 28 - 40 - 28, y, 28, 28) act:^{ bySize(-1); }];
    larger.accessibilityLabel = @"Larger text";
    smaller.accessibilityLabel = @"Smaller text";
    [options addSubview:larger];
    [options addSubview:smaller];
    y += 40;
    options.frameSize = NSMakeSize(W, y);
    _options = options;
    _optionsHeight = y - top;
  }

  // Everything under it, in one view: it slides as Reader's look comes and goes.
  TsubasaPassView* rows = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, W, y)];
  [root addSubview:rows];
  if (info) {
    // Zoom: − 100% +, Reset when it isn't 100%.
    NSView* sep = [[NSView alloc] initWithFrame:NSMakeRect(16, y, W - 32, 1)];
    sep.wantsLayer = YES;
    sep.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.08].CGColor;
    [rows addSubview:sep];
    y += 12;
    NSImageView* zi = TsubasaSymbolView(@"plus.magnifyingglass", 12, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:0.7]);
    zi.frame = NSMakeRect(16, y + 3, 26, 22);
    NSTextField* zl = TsubasaLabel(@"Zoom", TsubasaFont(12.5, NSFontWeightMedium), NSColor.whiteColor);
    zl.frame = NSMakeRect(48, y + 6, 80, 16);
    [rows addSubview:zi];
    [rows addSubview:zl];
    const int zoom = [info[@"zoom"] intValue] ?: 100;
    CGFloat x = W - 16 - 28;
    [rows addSubview:[self button:@"plus" symbol:YES frame:NSMakeRect(x, y, 28, 28) act:^{
            [weak.host site:tab zoom:1];
            refill();
          }]];
    NSTextField* pct = TsubasaLabel([NSString stringWithFormat:@"%d%%", zoom], TsubasaMono(12, NSFontWeightSemibold), NSColor.whiteColor);
    pct.alignment = NSTextAlignmentCenter;
    x -= 50;
    pct.frame = NSMakeRect(x, y + 6, 50, 16);
    [rows addSubview:pct];
    x -= 28;
    [rows addSubview:[self button:@"minus" symbol:YES frame:NSMakeRect(x, y, 28, 28) act:^{
            [weak.host site:tab zoom:-1];
            refill();
          }]];
    if (zoom != 100) {
      [rows addSubview:[self button:@"Reset" symbol:NO frame:NSMakeRect(x - 60, y, 52, 28) act:^{
              [weak.host site:tab zoom:0];
              refill();
            }]];
    }
    y += 40;

    // What the site may do.
    NSArray<NSDictionary*>* perms = info[@"permissions"];
    if (perms.count) {
      [self heading:[NSString stringWithFormat:@"%@ MAY USE", domain.length ? domain.uppercaseString : @"THIS SITE"] y:y in:rows width:W];
      y += 22;
    }
    for (NSDictionary* p in perms) {
      const int setting = [p[@"setting"] intValue];
      NSView* well = [[NSView alloc] initWithFrame:NSMakeRect(16, y + 1, 26, 26)];
      well.wantsLayer = YES;
      well.layer.cornerRadius = 8;
      well.layer.cornerCurve = kCACornerCurveContinuous;
      well.layer.backgroundColor = [PermissionColour(setting) colorWithAlphaComponent:setting ? 0.9 : 0.14].CGColor;
      NSImageView* icon = TsubasaSymbolView(PermissionSymbol(p[@"key"]), 11.5, NSFontWeightSemibold, NSColor.whiteColor);
      icon.frame = well.bounds;
      [well addSubview:icon];
      [rows addSubview:well];
      NSTextField* l = TsubasaLabel(p[@"name"] ?: @"", TsubasaFont(12.5, NSFontWeightMedium), NSColor.whiteColor);
      l.frame = NSMakeRect(50, y + 6, 100, 16);
      [rows addSubview:l];
      TsubasaSegments* seg = [[TsubasaSegments alloc] initWithLabels:@[ @"Ask", @"Allow", @"Block" ] height:28 width:150];
      [seg select:setting animated:NO];
      NSString* key = p[@"key"];
      seg.onPick = ^(NSInteger i) {
        [weak.host site:tab permission:key setting:static_cast<int>(i)];
        refill();
      };
      seg.frameOrigin = NSMakePoint(W - 16 - seg.frame.size.width, y);
      [rows addSubview:seg];
      y += 36;
    }
  }
  // Memory: whether the site is remembered (its past goes with Never).
  if (TsubasaMemoryRunning() && domain.length) {
    const int remembered = TsubasaMemorySite(url);
    NSImageView* mi = TsubasaSymbolView(@"clock.arrow.circlepath", 12, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:0.7]);
    mi.frame = NSMakeRect(16, y + 3, 26, 22);
    NSTextField* ml = TsubasaLabel(@"Memory", TsubasaFont(12.5, NSFontWeightMedium), NSColor.whiteColor);
    ml.frame = NSMakeRect(48, y + 6, 90, 16);
    [rows addSubview:mi];
    [rows addSubview:ml];
    if (remembered >= 0) {
      TsubasaSegments* seg = [[TsubasaSegments alloc] initWithLabels:@[ @"Remember", @"Never" ] height:28 width:150];
      [seg select:remembered ? 0 : 1 animated:NO];
      seg.onPick = ^(NSInteger i) { TsubasaMemoryNever(domain, i == 1, nil); };
      seg.frameOrigin = NSMakePoint(W - 16 - seg.frame.size.width, y);
      [rows addSubview:seg];
    } else {
      NSTextField* no = TsubasaLabel(@"Not kept", TsubasaFont(12, NSFontWeightRegular), [NSColor colorWithWhite:1 alpha:0.5]);
      no.alignment = NSTextAlignmentRight;
      no.frame = NSMakeRect(W - 16 - 120, y + 6, 120, 16);
      [rows addSubview:no];
    }
    y += 36;
  }
  y += 8;
  const NSSize size = NSMakeSize(W, y);
  rows.frameSize = size;
  const BOOL grows = self.popover.shown && _optionsHeight != oldOptionsHeight;
  if (grows) {
    if (oldOptions) [root addSubview:oldOptions positioned:NSWindowBelow relativeTo:rows];  // while it fades
    self.popover.animates = NO;
    _growth = [[TsubasaCardGrowth alloc] init];
    _growth.popover = self.popover;
    _growth.rows = rows;
    _growth.options = _options ?: oldOptions;
    _growth.opening = _options != nil;
    _growth.from = oldHeight;
    _growth.to = y;
    _growth.width = W;
    _growth.slide = oldOptionsHeight - _optionsHeight;
    [_growth start];
  } else {
    root.frameSize = size;
    self.popover.contentSize = size;
  }
  root.wantsLayer = YES;
  root.layer.backgroundColor = [NSColor colorWithWhite:0.06 alpha:0.5].CGColor;
}

@end

void TsubasaShowSiteCard(id<TsubasaViewsHost> host, TsubasaTab tab, NSView* anchor) {
  if (gSiteCard.popover.shown) {
    const BOOL same = gSiteCard.tab == tab;
    [gSiteCard close];
    if (same) return;
  }
  TsubasaSiteCard* card = [[TsubasaSiteCard alloc] init];
  card.host = host;
  card.tab = tab;
  NSPopover* popover = [[NSPopover alloc] init];
  popover.behavior = NSPopoverBehaviorTransient;
  popover.animates = YES;
  popover.delegate = card;
  popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  NSViewController* vc = [[NSViewController alloc] init];
  vc.view = [[TsubasaHoverRoot alloc] initWithFrame:NSMakeRect(0, 0, 312, 100)];
  vc.view.appearance = popover.appearance;
  popover.contentViewController = vc;
  card.popover = popover;
  gSiteCard = card;
  [card fill];
  [card checkReader];
  // Under the grip (the anchor is flipped: its bottom is max y).
  [popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:anchor.isFlipped ? NSRectEdgeMaxY : NSRectEdgeMinY];
}

BOOL TsubasaSiteCardShownFor(TsubasaTab tab) {
  return gSiteCard.popover.shown && gSiteCard.tab == tab;
}

void TsubasaCloseSiteCard(void) {
  [gSiteCard close];
}

NSString* TsubasaSiteCardTest(NSString* word) {
  NSView* root = gSiteCard.popover.contentViewController.view;
  if (!root) return @"no card";
  __block __weak BOOL (^weakPress)(NSView*);
  BOOL (^press)(NSView*) = ^BOOL(NSView* v) {
    for (NSView* sub in v.subviews) {
      if ([sub isKindOfClass:TsubasaControl.class] && [sub.accessibilityLabel isEqualToString:word]) return [sub accessibilityPerformPress];
      if (weakPress(sub)) return YES;
    }
    return NO;
  };
  weakPress = press;
  const BOOL pressed = word.length && press(root);
  NSMutableArray* ys = [NSMutableArray array];
  for (NSView* v in root.subviews) {
    if ([v isKindOfClass:TsubasaPassView.class] && v.subviews.count) [ys addObject:[NSString stringWithFormat:@"%.0f", v.frame.origin.y]];
  }
  return [NSString stringWithFormat:@"%s, height %.0f, parts at %@", pressed ? "pressed" : "-", root.frame.size.height, [ys componentsJoinedByString:@" "]];
}
