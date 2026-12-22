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

static TsubasaSiteCard* gSiteCard;  // the one showing

@implementation TsubasaSiteCard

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
  if (const int marked = [host bookmarkStateForTab:tab]; marked >= 0) {
    tiles.push_back({marked ? @"bookmark.fill" : @"bookmark", @"Bookmark", marked == 1, ^{
                       [weak.host toggleBookmarkForTab:tab];
                       refill();
                     }});
  }
  if ([url hasPrefix:@"http"]) {
    tiles.push_back({@"doc.plaintext", @"Reader", self.reading, ^{
                       id<TsubasaViewsHost> h = weak.host;
                       [h toggleReaderForTab:tab];
                       // Its look shows here once it's on (nothing to read: the grip says so).
                       dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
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
    // Reader's look: its theme, then its size and typeface.
    NSDictionary* look = TsubasaReaderLook();
    void (^set)(NSString*, id) = ^(NSString* key, id value) {
      NSMutableDictionary* next = [TsubasaReaderLook() mutableCopy];
      next[key] = value;
      [weak.host setReaderLook:next forTab:tab];
      refill();
    };
    NSArray<NSString*>* themes = @[ @"auto", @"light", @"sepia", @"dark" ];
    TsubasaSegments* theme = [[TsubasaSegments alloc] initWithLabels:@[ @"Auto", @"Light", @"Sepia", @"Dark" ] height:28 width:W - 32];
    [theme select:static_cast<NSInteger>([themes indexOfObject:look[@"theme"]]) animated:NO];
    theme.onPick = ^(NSInteger i) { set(@"theme", themes[i]); };
    theme.frameOrigin = NSMakePoint(16, y);
    [root addSubview:theme];
    y += 36;
    TsubasaSegments* face = [[TsubasaSegments alloc] initWithLabels:@[ @"Sans", @"Serif" ] height:28 width:130];
    [face select:[look[@"serif"] boolValue] ? 1 : 0 animated:NO];
    face.onPick = ^(NSInteger i) { set(@"serif", @(i == 1)); };
    face.frameOrigin = NSMakePoint(16, y);
    [root addSubview:face];
    const int size = [look[@"size"] intValue];
    [root addSubview:[self button:@"textformat.size.larger" symbol:YES frame:NSMakeRect(W - 16 - 28, y, 28, 28) act:^{ set(@"size", @(size + 1)); }]];
    NSTextField* pt = TsubasaLabel([NSString stringWithFormat:@"%d", size], TsubasaMono(12, NSFontWeightSemibold), NSColor.whiteColor);
    pt.alignment = NSTextAlignmentCenter;
    pt.frame = NSMakeRect(W - 16 - 28 - 40, y + 6, 40, 16);
    [root addSubview:pt];
    [root addSubview:[self button:@"textformat.size.smaller" symbol:YES frame:NSMakeRect(W - 16 - 28 - 40 - 28, y, 28, 28) act:^{ set(@"size", @(size - 1)); }]];
    y += 40;
  }

  if (info) {
    // Zoom: − 100% +, Reset when it isn't 100%.
    NSView* sep = [[NSView alloc] initWithFrame:NSMakeRect(16, y, W - 32, 1)];
    sep.wantsLayer = YES;
    sep.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.08].CGColor;
    [root addSubview:sep];
    y += 12;
    NSImageView* zi = TsubasaSymbolView(@"plus.magnifyingglass", 12, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:0.7]);
    zi.frame = NSMakeRect(16, y + 3, 26, 22);
    NSTextField* zl = TsubasaLabel(@"Zoom", TsubasaFont(12.5, NSFontWeightMedium), NSColor.whiteColor);
    zl.frame = NSMakeRect(48, y + 6, 80, 16);
    [root addSubview:zi];
    [root addSubview:zl];
    const int zoom = [info[@"zoom"] intValue] ?: 100;
    CGFloat x = W - 16 - 28;
    [root addSubview:[self button:@"plus" symbol:YES frame:NSMakeRect(x, y, 28, 28) act:^{
            [weak.host site:tab zoom:1];
            refill();
          }]];
    NSTextField* pct = TsubasaLabel([NSString stringWithFormat:@"%d%%", zoom], TsubasaMono(12, NSFontWeightSemibold), NSColor.whiteColor);
    pct.alignment = NSTextAlignmentCenter;
    x -= 50;
    pct.frame = NSMakeRect(x, y + 6, 50, 16);
    [root addSubview:pct];
    x -= 28;
    [root addSubview:[self button:@"minus" symbol:YES frame:NSMakeRect(x, y, 28, 28) act:^{
            [weak.host site:tab zoom:-1];
            refill();
          }]];
    if (zoom != 100) {
      [root addSubview:[self button:@"Reset" symbol:NO frame:NSMakeRect(x - 60, y, 52, 28) act:^{
              [weak.host site:tab zoom:0];
              refill();
            }]];
    }
    y += 40;

    // What the site may do.
    NSArray<NSDictionary*>* perms = info[@"permissions"];
    if (perms.count) {
      [self heading:[NSString stringWithFormat:@"%@ MAY USE", domain.length ? domain.uppercaseString : @"THIS SITE"] y:y in:root width:W];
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
      [root addSubview:well];
      NSTextField* l = TsubasaLabel(p[@"name"] ?: @"", TsubasaFont(12.5, NSFontWeightMedium), NSColor.whiteColor);
      l.frame = NSMakeRect(50, y + 6, 100, 16);
      [root addSubview:l];
      TsubasaSegments* seg = [[TsubasaSegments alloc] initWithLabels:@[ @"Ask", @"Allow", @"Block" ] height:28 width:150];
      [seg select:setting animated:NO];
      NSString* key = p[@"key"];
      seg.onPick = ^(NSInteger i) {
        [weak.host site:tab permission:key setting:static_cast<int>(i)];
        refill();
      };
      seg.frameOrigin = NSMakePoint(W - 16 - seg.frame.size.width, y);
      [root addSubview:seg];
      y += 36;
    }
  }
  y += 8;
  const NSSize size = NSMakeSize(W, y);
  root.frameSize = size;
  self.popover.contentSize = size;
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
