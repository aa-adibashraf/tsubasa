// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Rewind (⌥⌘Y, or ⌥⌘ and a scroll): the strip as it was. The pages stand side by side as they did,
// with the pictures Memory took of them; scrolling flies back and forth through the day, over a dial
// of every time the strip changed. Typing searches everything read, by what it said, and a result
// goes to its moment. A page clicked opens again. Without Memory on, it says what that is and offers
// to turn it on.

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cmath>
#include <vector>

#import "tsubasa_style.h"
#import "tsubasa_views.h"

namespace {

NSColor* White(CGFloat a) {
  return [NSColor colorWithWhite:1 alpha:a];
}
NSColor* Amber() {
  return [NSColor colorWithSRGBRed:1.0 green:0.78 blue:0.35 alpha:1];
}
NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : @"";
}
NSArray* List(id v) {
  return [v isKindOfClass:NSArray.class] ? v : @[];
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}
NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}
NSFont* Rounded(CGFloat size, NSFontWeight weight) {
  NSFont* f = [NSFont systemFontOfSize:size weight:weight];
  NSFontDescriptor* d = [f.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded];
  return d ? [NSFont fontWithDescriptor:d size:size] : f;
}
BOOL Calm() {
  return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

constexpr CGFloat kDial = 74;

}  // namespace

// --- The dial ---

// Every time the strip changed, a tick each; long breaks are wider, but not as wide as they were.
@interface TsubasaRewindDial : NSView
@property(nonatomic) CGFloat at;  // where the needle is, in the dial's points
@property(copy) void (^onDrag)(CGFloat dx);
@property(copy) void (^onClick)(CGFloat dx);
- (void)setTimes:(NSArray<NSNumber*>*)times;
- (CGFloat)placeOf:(NSUInteger)i;
- (NSUInteger)nearest:(CGFloat)x;
@end

@implementation TsubasaRewindDial {
  std::vector<double> _times;
  std::vector<CGFloat> _places;
  std::vector<uint8_t> _kinds;  // 1: a new hour, 2: a new day
  NSMutableArray<NSString*>* _labels;
  NSPoint _down;
  BOOL _dragged;
}
- (BOOL)isFlipped {
  return YES;
}
- (void)setTimes:(NSArray<NSNumber*>*)times {
  _times.clear();
  _places.clear();
  _kinds.clear();
  _labels = [NSMutableArray array];
  NSCalendar* cal = NSCalendar.currentCalendar;
  NSDateFormatter* day = [[NSDateFormatter alloc] init];
  day.doesRelativeDateFormatting = YES;
  day.dateStyle = NSDateFormatterMediumStyle;
  NSDateFormatter* hour = [[NSDateFormatter alloc] init];
  hour.timeStyle = NSDateFormatterShortStyle;
  CGFloat x = 0;
  NSInteger wasDay = -1, wasHour = -1;
  for (NSNumber* t in times) {
    const double at = t.doubleValue;
    if (!_times.empty()) {
      const double minutes = std::max(0.0, at - _times.back()) / 60;
      x += 8 + std::min(84.0, 9 * std::log2(1 + minutes / 6));
    }
    NSDate* d = [NSDate dateWithTimeIntervalSince1970:at];
    NSDateComponents* c = [cal components:NSCalendarUnitDay | NSCalendarUnitMonth | NSCalendarUnitYear | NSCalendarUnitHour fromDate:d];
    const NSInteger dayKey = c.year * 10000 + c.month * 100 + c.day, hourKey = dayKey * 100 + c.hour;
    uint8_t kind = 0;
    NSString* label = @"";
    if (dayKey != wasDay) {
      kind = 2;
      label = [day stringFromDate:d];
      x += _times.empty() ? 0 : 26;
    } else if (hourKey != wasHour) {
      kind = 1;
      label = [hour stringFromDate:d];
    }
    wasDay = dayKey;
    wasHour = hourKey;
    _times.push_back(at);
    _places.push_back(x);
    _kinds.push_back(kind);
    [_labels addObject:label];
  }
  self.needsDisplay = YES;
}
- (CGFloat)placeOf:(NSUInteger)i {
  return i < _places.size() ? _places[i] : 0;
}
- (NSUInteger)nearest:(CGFloat)x {
  if (_places.empty()) return 0;
  const auto it = std::lower_bound(_places.begin(), _places.end(), x);
  if (it == _places.begin()) return 0;
  if (it == _places.end()) return _places.size() - 1;
  const size_t i = static_cast<size_t>(it - _places.begin());
  return x - _places[i - 1] < _places[i] - x ? i - 1 : i;
}
- (void)setAt:(CGFloat)at {
  if (at == _at) return;
  _at = at;
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
  const CGFloat W = self.bounds.size.width, mid = W / 2, base = 44;
  const auto from = std::lower_bound(_places.begin(), _places.end(), _at - mid - 120);
  CGFloat free = -CGFLOAT_MAX;
  const NSUInteger here = [self nearest:_at];
  for (size_t i = static_cast<size_t>(from - _places.begin()); i < _places.size() && _places[i] < _at + mid + 20; ++i) {
    const CGFloat x = mid + _places[i] - _at, off = std::abs(x - mid) / mid;
    const CGFloat fade = std::max<CGFloat>(0, 1 - off * off);
    const CGFloat h = _kinds[i] == 2 ? 26 : _kinds[i] == 1 ? 18 : 11;
    // The ones by the needle stand up to it.
    const CGFloat lift = 12 * std::exp(-std::pow((x - mid) / 26, 2));
    [(i == here ? Amber() : White((_kinds[i] ? 0.75 : 0.38) * fade)) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x - 1, base - h - lift, 2, h + lift) xRadius:1 yRadius:1] fill];
    NSString* label = _labels[i];
    if (label.length && x > free) {
      NSDictionary* a = @{NSFontAttributeName : TsubasaFont(10.5, _kinds[i] == 2 ? NSFontWeightSemibold : NSFontWeightRegular),
                          NSForegroundColorAttributeName : White((_kinds[i] == 2 ? 0.85 : 0.5) * fade)};
      const NSSize s = [label sizeWithAttributes:a];
      [label drawAtPoint:NSMakePoint(x - (_kinds[i] == 2 ? 1 : s.width / 2), base + 7) withAttributes:a];
      free = x + s.width + 16;
    }
  }
}
- (void)mouseDown:(NSEvent*)event {
  _down = event.locationInWindow;
  _dragged = NO;
}
- (void)mouseDragged:(NSEvent*)event {
  const CGFloat dx = event.locationInWindow.x - _down.x;
  if (!_dragged && std::abs(dx) < 3) return;
  _dragged = YES;
  _down = event.locationInWindow;
  if (self.onDrag) self.onDrag(-dx);
}
- (void)mouseUp:(NSEvent*)event {
  const CGFloat x = [self convertPoint:event.locationInWindow fromView:nil].x - self.bounds.size.width / 2;
  if (self.onClick) self.onClick(_dragged ? 0 : x);
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (NSAccessibilityRole)accessibilityRole {
  return NSAccessibilitySliderRole;
}
- (BOOL)isAccessibilityElement {
  return YES;
}
- (NSString*)accessibilityLabel {
  return @"Time";
}
@end

// --- A page as it was ---

@interface TsubasaRewindCard : TsubasaControl
@property(copy) NSString* url;
- (void)setPicture:(NSImage*)image;
- (void)setWords:(NSString*)title host:(NSString*)host icon:(nullable NSImage*)icon;
- (void)glow;
@end

@implementation TsubasaRewindCard {
  NSView* _paper;
  CALayer* _picture;
  TsubasaFavicon* _icon;
  NSTextField* _title;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.pressScale = 0.985;
    self.layer.masksToBounds = NO;
    _paper = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height - 34)];
    _paper.wantsLayer = YES;
    _paper.layer.cornerRadius = 12;
    _paper.layer.cornerCurve = kCACornerCurveContinuous;
    _paper.layer.masksToBounds = YES;
    _paper.layer.backgroundColor = White(0.09).CGColor;
    _paper.layer.borderWidth = 0.5;
    _paper.layer.borderColor = White(0.18).CGColor;
    _picture = [CALayer layer];
    _picture.actions = @{@"contents" : NSNull.null, @"bounds" : NSNull.null, @"position" : NSNull.null};
    [_paper.layer addSublayer:_picture];
    [self addSubview:_paper];
    self.layer.shadowColor = NSColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.4;
    self.layer.shadowRadius = 24;
    self.layer.shadowOffset = CGSizeMake(0, -10);
    CGPathRef path = CGPathCreateWithRoundedRect(_paper.frame, 12, 12, nullptr);
    self.layer.shadowPath = path;
    CGPathRelease(path);
  }
  return self;
}
- (void)setPicture:(NSImage*)image {
  if (!image || image.size.width < 1) return;
  const NSSize s = _paper.bounds.size;
  // The page's top, as wide as the card (or as tall, if it's a wide one).
  const CGFloat k = std::max(s.width / image.size.width, s.height * 0.98 / image.size.height);
  const CGFloat w = image.size.width * k, h = image.size.height * k;
  _picture.frame = CGRectMake((s.width - w) / 2, _paper.isFlipped || _paper.layer.contentsAreFlipped ? 0 : s.height - h, w, h);
  _picture.contents = (__bridge id)[image CGImageForProposedRect:nullptr context:nil hints:nil];
  CABasicAnimation* in = [CABasicAnimation animationWithKeyPath:@"opacity"];
  in.fromValue = @0;
  in.duration = 0.18;
  [_picture addAnimation:in forKey:@"in"];
}
- (void)setWords:(NSString*)title host:(NSString*)host icon:(NSImage*)icon {
  const CGFloat y = NSMaxY(_paper.frame) + 10, W = self.bounds.size.width;
  _icon = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(2, y, 16, 16)];
  const CGFloat hue = (host.hash % 360) / 360.0;
  NSColor* c = [[NSColor colorWithHue:hue saturation:0.5 brightness:0.7 alpha:1] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  [_icon setImage:icon letter:host.length ? [host substringToIndex:1].uppercaseString : @"" rgb:TsubasaRgb{(float)c.redComponent, (float)c.greenComponent, (float)c.blueComponent}];
  [self addSubview:_icon];
  _title = TsubasaLabel(title.length ? title : host, TsubasaFont(12, NSFontWeightMedium), White(0.8));
  _title.lineBreakMode = NSLineBreakByTruncatingTail;
  _title.frame = NSMakeRect(24, y, std::max<CGFloat>(0, W - 26), 16);
  [self addSubview:_title];
  self.accessibilityLabel = title.length ? title : host;
  self.toolTip = [NSString stringWithFormat:@"Open %@", host];
}
- (void)setIcon:(NSImage*)icon {
  if (icon) [_icon setImage:icon letter:@"" rgb:TsubasaRgb{}];
}
// The page a search came for.
- (void)glow {
  _paper.layer.borderWidth = 2;
  _paper.layer.borderColor = Amber().CGColor;
  self.layer.shadowColor = Amber().CGColor;
  self.layer.shadowOpacity = 0.55;
  self.layer.shadowOffset = CGSizeZero;
}
@end

// --- The whole view ---

@class TsubasaRewind;
@interface TsubasaRewindView : NSView
@property(weak) TsubasaRewind* owner;
@end

@interface TsubasaRewind : NSObject <NSTextFieldDelegate>
@property(weak) id<TsubasaViewsHost> host;
@property(strong) TsubasaRewindView* view;
- (void)scroll:(NSEvent*)event;
- (void)layout;
- (void)close;
@end

static TsubasaRewind* gRewind;

@implementation TsubasaRewindView
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstResponder {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)mouseDown:(NSEvent*)event {
  [self.owner close];
}
- (void)rightMouseDown:(NSEvent*)event {
}
- (void)scrollWheel:(NSEvent*)event {
  [self.owner scroll:event];
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self.owner layout];
}
@end

@implementation TsubasaRewind {
  NSArray<NSNumber*>* _times;
  TsubasaRewindDial* _dial;
  NSView *_stage, *_scene, *_results;
  NSTextField *_time, *_sub, *_hint, *_field, *_empty;
  NSView *_fieldGlass, *_intro;
  TsubasaControl *_openAll, *_now;
  NSInteger _shown;       // the moment on the stage (-1: none)
  CGFloat _to;            // where the needle is going
  CADisplayLink* _link;
  CFTimeInterval _lastTick, _lastScroll, _lastScene, _lastStage;
  BOOL _asking;
  NSString* _look;        // the address a search came for
  NSMutableDictionary<NSNumber*, NSImage*>* _pictures;
  NSArray<NSDictionary*>* _hits;
  NSInteger _picked;
  NSUInteger _query;
  BOOL _fromResults;
  NSArray<NSDictionary*>* _pages;
}

- (void)openIn:(NSView*)root {
  _pictures = [NSMutableDictionary dictionary];
  _shown = -1;
  TsubasaRewindView* v = [[TsubasaRewindView alloc] initWithFrame:root.bounds];
  v.owner = self;
  v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  v.wantsLayer = YES;
  v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  CAGradientLayer* night = [CAGradientLayer layer];
  night.colors = @[ (id)[NSColor colorWithSRGBRed:0.05 green:0.05 blue:0.09 alpha:1].CGColor, (id)[NSColor colorWithSRGBRed:0.09 green:0.07 blue:0.12 alpha:1].CGColor,
                    (id)[NSColor colorWithSRGBRed:0.17 green:0.11 blue:0.10 alpha:1].CGColor ];
  night.frame = v.bounds;
  night.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  // Dark above, a little dusk at the dial.
  night.startPoint = CGPointMake(0.5, v.layer.contentsAreFlipped ? 0 : 1);
  night.endPoint = CGPointMake(0.5, v.layer.contentsAreFlipped ? 1 : 0);
  [v.layer addSublayer:night];
  self.view = v;
  [root addSubview:v];
  v.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* c) {
    c.duration = Calm() ? 0.1 : 0.26;
    v.animator.alphaValue = 1;
  }];
  if (TsubasaMemoryRunning()) [self build]; else [self buildIntro];
  [root.window makeFirstResponder:v];
  v.accessibilityElement = YES;
  v.accessibilityRole = NSAccessibilityGroupRole;
  v.accessibilityLabel = @"Rewind";
}

- (void)close {
  if (!self.view) return;
  [_link invalidate];
  _link = nil;
  NSView* v = self.view;
  self.view = nil;
  // gRewind is all that keeps this alive, and what closed it (a key, a click, the lines below) isn't
  // done with it yet: it goes once they are.
  TsubasaRewind* me = self;
  dispatch_async(dispatch_get_main_queue(), ^{ (void)me.view; });
  if (gRewind == self) gRewind = nil;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* c) {
    c.duration = 0.18;
    v.animator.alphaValue = 0;
  } completionHandler:^{
    [v removeFromSuperview];
  }];
  [self.host focusPageBeforeKey];
}

// --- Without Memory ---

- (TsubasaControl*)button:(NSString*)word strong:(BOOL)strong act:(void (^)(void))act {
  NSTextField* l = TsubasaLabel(word, TsubasaFont(13, NSFontWeightSemibold), strong ? [NSColor colorWithWhite:0.08 alpha:1] : White(0.85));
  const CGFloat w = TsubasaTextWidth(l) + 34, h = 34;
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
  c.cornerRadius = h / 2;
  c.fill = strong ? Amber() : White(0.1);
  c.hoverFill = strong ? [Amber() blendedColorWithFraction:0.25 ofColor:NSColor.whiteColor] : White(0.18);
  l.alignment = NSTextAlignmentCenter;
  const CGFloat lh = l.intrinsicContentSize.height;
  l.frame = NSMakeRect(0, (h - lh) / 2, w, lh);
  [c addSubview:l];
  c.action = ^(TsubasaControl*) { act(); };
  return c;
}

- (void)buildIntro {
  const CGFloat W = 460;
  TsubasaPassView* box = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, W, 10)];
  CGFloat y = 0;
  NSImageView* icon = TsubasaSymbolView(@"clock.arrow.circlepath", 40, NSFontWeightMedium, Amber());
  icon.frame = NSMakeRect((W - 64) / 2, y, 64, 56);
  [box addSubview:icon];
  y += 72;
  auto add = [&](NSString* text, NSFont* font, NSColor* color, CGFloat after) {
    NSTextField* l = TsubasaLabel(text, font, color);
    l.alignment = NSTextAlignmentCenter;
    l.maximumNumberOfLines = 0;
    l.lineBreakMode = NSLineBreakByWordWrapping;
    l.cell.wraps = YES;
    const CGFloat h = [l.cell cellSizeForBounds:NSMakeRect(0, 0, W, 1000)].height;
    l.frame = NSMakeRect(0, y, W, h);
    [box addSubview:l];
    y += h + after;
  };
  add(@"Rewind needs Memory", Rounded(26, NSFontWeightBold), White(0.96), 10);
  add(@"With Memory on, Tsubasa keeps the text and a picture of the pages you read. You can go back to any moment, find a page by what it said, "
      @"see what changed since you were last on it, and know where you left off in a feed.",
      TsubasaFont(14, NSFontWeightRegular), White(0.75), 14);
  add(@"It stays on this Mac, encrypted with a key in your keychain. Private windows, sign-in and payment pages and banks Tsubasa recognises are left out, "
      @"and Settings › Memory forgets a site, a day or everything.",
      TsubasaFont(12.5, NSFontWeightRegular), White(0.5), 24);
  __weak TsubasaRewind* weak = self;
  TsubasaControl* on = [self button:@"Turn On Memory" strong:YES act:^{
    TsubasaRewind* me = weak;
    if (!me || !TsubasaSetMemoryOn(YES)) return NSBeep();
    [me->_intro removeFromSuperview];
    me->_intro = nil;
    [me build];
  }];
  TsubasaControl* no = [self button:@"Not Now" strong:NO act:^{ [weak close]; }];
  const CGFloat both = on.frame.size.width + 10 + no.frame.size.width;
  no.frameOrigin = NSMakePoint((W - both) / 2, y);
  on.frameOrigin = NSMakePoint(NSMaxX(no.frame) + 10, y);
  [box addSubview:no];
  [box addSubview:on];
  y += 34;
  box.frameSize = NSMakeSize(W, y);
  _intro = box;
  [self.view addSubview:box];
  [self layout];
}

// --- With it ---

- (void)build {
  __weak TsubasaRewind* weak = self;
  NSView* v = self.view;
  _stage = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _stage.wantsLayer = YES;
  [v addSubview:_stage];
  _time = TsubasaLabel(@"", Rounded(30, NSFontWeightBold), White(0.96));
  _time.alignment = NSTextAlignmentCenter;
  _sub = TsubasaLabel(@"", TsubasaFont(13, NSFontWeightMedium), White(0.5));
  _sub.alignment = NSTextAlignmentCenter;
  [v addSubview:_time];
  [v addSubview:_sub];
  _dial = [[TsubasaRewindDial alloc] initWithFrame:NSZeroRect];
  _dial.onDrag = ^(CGFloat dx) { [weak move:dx]; };
  _dial.onClick = ^(CGFloat dx) {
    TsubasaRewind* me = weak;
    if (!me) return;
    [me goTo:[me->_dial nearest:me->_dial.at + dx]];
  };
  [v addSubview:_dial];
  _hint = TsubasaLabel(@"Scroll through time  ·  type to search  ·  click a page to open it  ·  esc", TsubasaFont(11.5, NSFontWeightRegular), White(0.36));
  _hint.alignment = NSTextAlignmentCenter;
  [v addSubview:_hint];

  _fieldGlass = TsubasaMakeGlass(20, NO);
  NSView* in = TsubasaGlassContent(_fieldGlass);
  NSImageView* lens = TsubasaSymbolView(@"magnifyingglass", 13, NSFontWeightSemibold, White(0.6));
  lens.frame = NSMakeRect(14, 11, 18, 18);
  [in addSubview:lens];
  _field = [[NSTextField alloc] initWithFrame:NSMakeRect(40, 10, 400, 20)];
  _field.bordered = NO;
  _field.drawsBackground = NO;
  _field.focusRingType = NSFocusRingTypeNone;
  _field.font = TsubasaFont(14, NSFontWeightMedium);
  _field.textColor = White(0.95);
  _field.placeholderAttributedString = [[NSAttributedString alloc] initWithString:@"Search everything you’ve read"
                                                                       attributes:@{NSFontAttributeName : _field.font, NSForegroundColorAttributeName : White(0.4)}];
  _field.delegate = self;
  _field.accessibilityLabel = @"Search everything you’ve read";
  [in addSubview:_field];
  [v addSubview:_fieldGlass];

  _openAll = [self button:@"Open These Pages" strong:NO act:^{ [weak openAll]; }];
  _now = [self button:@"Now" strong:NO act:^{ [weak close]; }];
  _openAll.hidden = YES;
  [v addSubview:_openAll];
  [v addSubview:_now];
  _empty = TsubasaLabel(@"", TsubasaFont(15, NSFontWeightMedium), White(0.55));
  _empty.alignment = NSTextAlignmentCenter;
  _empty.hidden = YES;
  [v addSubview:_empty];
  [self layout];

  _link = [v displayLinkWithTarget:self selector:@selector(tick:)];
  [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  _link.paused = YES;
  TsubasaMemoryAsk(@"timeline", nil, ^(id times) {
    TsubasaRewind* me = weak;
    if (!me.view) return;
    me->_times = List(times);
    [me->_dial setTimes:me->_times];
    if (!me->_times.count) {
      me->_empty.stringValue = @"Nothing to go back to yet. Read a few pages, and they’ll be here.";
      me->_empty.hidden = NO;
      me->_time.stringValue = @"Just now";
      return;
    }
    me->_to = me->_dial.at = [me->_dial placeOf:me->_times.count - 1];
    [me show:static_cast<NSInteger>(me->_times.count) - 1];
  });
}

- (void)layout {
  NSView* v = self.view;
  if (!v) return;
  const CGFloat W = v.bounds.size.width, H = v.bounds.size.height;
  if (_intro) {
    _intro.frameOrigin = NSMakePoint(round((W - _intro.frame.size.width) / 2), round((H - _intro.frame.size.height) / 2));
    return;
  }
  if (!_stage) return;
  const CGFloat fw = std::min<CGFloat>(460, W - 260);
  _fieldGlass.frame = NSMakeRect(round((W - fw) / 2), 18, fw, 40);
  _field.frame = NSMakeRect(40, 10, fw - 56, 20);
  _time.frame = NSMakeRect(0, 72, W, 38);
  _sub.frame = NSMakeRect(0, 110, W, 18);
  _dial.frame = NSMakeRect(0, H - kDial - 26, W, kDial);
  _hint.frame = NSMakeRect(0, H - 26, W, 16);
  _stage.frame = NSMakeRect(0, 142, W, std::max<CGFloat>(80, H - 142 - kDial - 40));
  _openAll.frameOrigin = NSMakePoint(W - 18 - _openAll.frame.size.width, 21);
  _now.frameOrigin = NSMakePoint(18, 21);
  _empty.frame = NSMakeRect(0, NSMidY(_stage.frame) - 12, W, 24);
  if (_hits) [self showResults];
  else if (_shown >= 0) [self stage:_pages from:0];
}

// --- Moving through time ---

- (void)move:(CGFloat)dx {
  if (!_times.count) return;
  const CGFloat last = [_dial placeOf:_times.count - 1];
  _dial.at = _to = std::clamp<CGFloat>(_dial.at + dx, -30, last + 30);
  _lastScroll = CACurrentMediaTime();
  _look = nil;
  [self follow];
  _link.paused = NO;
}

- (void)scroll:(NSEvent*)event {
  if (_hits || !_times.count) return;
  CGFloat dx = event.scrollingDeltaX, dy = event.scrollingDeltaY;
  if (!event.hasPreciseScrollingDeltas) {
    dx *= 10;
    dy *= 10;
  }
  // As a page scrolls back up: down or to the right goes back.
  const CGFloat d = std::fabs(dx) >= std::fabs(dy) ? dx : dy;
  if (d) [self move:-d * 0.7];
}

- (void)goTo:(NSUInteger)i {
  if (i >= _times.count) return;
  _to = [_dial placeOf:i];
  _lastScroll = 0;
  _link.paused = NO;
  if (Calm()) _dial.at = _to;
}

- (void)tick:(CADisplayLink*)link {
  const CFTimeInterval dt = _lastTick ? std::min(0.05, link.targetTimestamp - _lastTick) : 1.0 / 60;
  _lastTick = link.targetTimestamp;
  const CFTimeInterval now = CACurrentMediaTime();
  if (now - _lastScroll < 0.12) return;
  // Let go: to the nearest moment.
  if (_lastScroll > 0) {
    _to = [_dial placeOf:[_dial nearest:_dial.at]];
    _lastScroll = 0;
  }
  const CGFloat left = _to - _dial.at;
  if (std::abs(left) < 0.4) {
    _dial.at = _to;
    [self follow];
    if (!_asking) {
      _link.paused = YES;
      _lastTick = 0;
    }
    return;
  }
  _dial.at += left * (1 - std::exp(-13 * dt));
  [self follow];
}

- (void)follow {
  const NSInteger i = static_cast<NSInteger>([_dial nearest:_dial.at]);
  if (i != _shown) [self show:i];
}

- (void)show:(NSInteger)i {
  if (_asking || i < 0 || i >= static_cast<NSInteger>(_times.count)) return;
  // Flying past: not every one of them.
  const CFTimeInterval now = CACurrentMediaTime();
  if (_shown >= 0 && now - _lastScene < 0.05) return;
  _lastScene = now;
  _asking = YES;
  const int way = _shown < 0 ? 0 : i < _shown ? -1 : 1;
  __weak TsubasaRewind* weak = self;
  TsubasaMemoryAsk(@"at", @{@"at" : _times[static_cast<NSUInteger>(i)]}, ^(NSDictionary* was) {
    TsubasaRewind* me = weak;
    if (!me.view) return;
    me->_asking = NO;
    me->_shown = i;
    if (me->_hits || ![was isKindOfClass:NSDictionary.class]) return;
    me->_pages = List(was[@"pages"]);
    [me stage:me->_pages from:way];
    [me say:Number(was[@"at"]) space:Text(was[@"space"])];
  });
}

- (void)say:(double)at space:(NSString*)space {
  NSString* when = TsubasaMemoryWhen(at);
  _time.stringValue = when.length ? [[when substringToIndex:1].localizedUppercaseString stringByAppendingString:[when substringFromIndex:1]] : @"";
  // A day further back says its time as well.
  if (NSDate.date.timeIntervalSince1970 - at > 6 * 86400) {
    NSDateFormatter* f = [[NSDateFormatter alloc] init];
    f.timeStyle = NSDateFormatterShortStyle;
    _time.stringValue = [NSString stringWithFormat:@"%@, %@", _time.stringValue, [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:at]]];
  }
  _sub.stringValue = space;
  _dial.accessibilityValue = _time.stringValue;
}

// The pages on the stage as they stood, the one in front in the middle. `way`: -1 further back
// (these come from behind the ones there), 1 nearer now.
- (void)stage:(NSArray<NSDictionary*>*)pages from:(int)way {
  NSView* old = _scene;
  // One leaving at a time.
  for (NSView* v in [_stage.subviews copy]) {
    if (v != old) [v removeFromSuperview];
  }
  // One after another, quickly: each takes the last one's place at once, with a small step.
  const CFTimeInterval stageNow = CACurrentMediaTime();
  const BOOL flying = stageNow - _lastStage < 0.3;
  _lastStage = stageNow;
  const NSSize S = _stage.bounds.size;
  TsubasaPassView* scene = [[TsubasaPassView alloc] initWithFrame:_stage.bounds];
  scene.wantsLayer = YES;
  const CGFloat rootW = self.view.bounds.size.width, rootH = std::max<CGFloat>(200, self.view.bounds.size.height - 60);
  const CGFloat cardH = S.height, k = (cardH - 34) / rootH, gap = 16;
  std::vector<CGFloat> xs;
  CGFloat x = 0, front = 0;
  for (NSDictionary* p in pages) {
    const CGFloat w = round(std::max<CGFloat>(120, Number(p[@"w"]) * rootW * k));
    if ([p[@"focus"] boolValue]) front = x + w / 2;
    xs.push_back(x);
    x += w + gap;
  }
  const CGFloat total = x - gap;
  const CGFloat left = total <= S.width - 40 ? (S.width - total) / 2 : std::clamp<CGFloat>(S.width / 2 - front, S.width - 20 - total, 20);
  id<TsubasaViewsHost> host = self.host;
  __weak TsubasaRewind* weak = self;
  BOOL any = NO;
  for (NSUInteger i = 0; i < pages.count; ++i) {
    NSDictionary* p = pages[i];
    const CGFloat w = (i + 1 < pages.count ? xs[i + 1] : x) - gap - xs[i];
    const NSRect f = NSMakeRect(round(left + xs[i]), 0, w, cardH);
    if (NSMaxX(f) < -40 || NSMinX(f) > S.width + 40) continue;
    TsubasaRewindCard* card = [[TsubasaRewindCard alloc] initWithFrame:f];
    [scene addSubview:card];
    if ([p[@"hidden"] boolValue]) {
      NSImageView* eye = TsubasaSymbolView(@"eye.slash", 20, NSFontWeightMedium, White(0.3));
      eye.frame = NSMakeRect(0, (cardH - 34) / 2 - 30, w, 28);
      NSTextField* l = TsubasaLabel(@"Not remembered", TsubasaFont(12, NSFontWeightMedium), White(0.35));
      l.alignment = NSTextAlignmentCenter;
      l.frame = NSMakeRect(0, (cardH - 34) / 2 + 4, w, 16);
      [card addSubview:eye];
      [card addSubview:l];
      continue;
    }
    any = YES;
    NSString* url = Text(p[@"url"]);
    card.url = url;
    __weak TsubasaRewindCard* weakCard = card;
    NSImage* icon = [host iconForSite:url done:^(NSImage* got) { [weakCard setIcon:got]; }];
    [card setWords:Text(p[@"title"]) host:HostOf(url) icon:icon];
    card.action = ^(TsubasaControl*) { [weak open:url]; };
    if (_look.length && [url isEqualToString:_look]) [card glow];
    [self picture:(long long)Number(p[@"visit"]) for:card];
  }
  _openAll.hidden = !any;
  _empty.hidden = YES;
  [_stage addSubview:scene];
  _scene = scene;
  if (!way || Calm() || flying) [old removeFromSuperview];
  if (!way || Calm()) return;
  if (flying) old = nil;
  // Going back, the pages there pass by and the older ones come up from behind them.
  const CGFloat in = flying ? (way < 0 ? 0.985 : 1.015) : way < 0 ? 0.93 : 1.05, out = way < 0 ? 1.06 : 0.94;
  auto fly = ^(NSView* v, CGFloat a, CGFloat b, CGFloat from, CGFloat to, CFTimeInterval time) {
    CABasicAnimation* t = [CABasicAnimation animationWithKeyPath:@"transform"];
    t.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(v.bounds.size, a, 0)];
    t.toValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(v.bounds.size, b, 0)];
    CABasicAnimation* o = [CABasicAnimation animationWithKeyPath:@"opacity"];
    o.fromValue = @(from);
    o.toValue = @(to);
    CAAnimationGroup* g = [CAAnimationGroup animation];
    g.animations = @[ t, o ];
    g.duration = time;
    g.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.8 :0.25 :1];
    g.fillMode = kCAFillModeForwards;
    g.removedOnCompletion = NO;
    [v.layer addAnimation:g forKey:@"fly"];
  };
  const CFTimeInterval time = flying ? 0.14 : 0.32;
  fly(scene, in, 1, flying ? 0.75 : 0, 1, time);
  if (old) {
    fly(old, 1, out, 1, 0, time * 0.8);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(time * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [old removeFromSuperview]; });
  }
}

- (void)picture:(long long)visit for:(TsubasaRewindCard*)card {
  if (!visit) return;
  if (NSImage* had = _pictures[@(visit)]) {
    [card setPicture:had];
    return;
  }
  __weak TsubasaRewind* weak = self;
  __weak TsubasaRewindCard* to = card;
  TsubasaMemoryPicture(visit, ^(NSImage* image) {
    TsubasaRewind* me = weak;
    if (!me || !image) return;
    if (me->_pictures.count > 60) [me->_pictures removeAllObjects];
    me->_pictures[@(visit)] = image;
    [to setPicture:image];
  });
}

// --- Opening ---

// The page if it's still in a space, else its address in a new one.
- (BOOL)go:(NSString*)url {
  id<TsubasaViewsHost> host = self.host;
  std::vector<TsubasaPageInfo> pages(1024);
  pages.resize(tsubasa_core_pages(host.core, 1, pages.data(), 1024));
  for (const TsubasaPageInfo& p : pages) {
    if (!p.url || (p.flags & kTsubasaPageClosing) || ![@(p.url) isEqualToString:url]) continue;
    tsubasa_core_switch_space(host.core, p.space);
    tsubasa_core_focus(host.core, p.id);
    return YES;
  }
  tsubasa_core_open(host.core, url.UTF8String);
  return NO;
}

- (void)open:(NSString*)url {
  if (!url.length) return;
  [self go:url];
  [self close];
  [self.host wake];
}

- (void)openAll {
  std::vector<TsubasaPageInfo> pages(1024);
  pages.resize(tsubasa_core_pages(self.host.core, 1, pages.data(), 1024));
  NSMutableSet* open = [NSMutableSet set];
  for (const TsubasaPageInfo& p : pages) {
    if (p.url && !(p.flags & kTsubasaPageClosing)) [open addObject:@(p.url)];
  }
  for (NSDictionary* p in _pages) {
    NSString* url = Text(p[@"url"]);
    if (url.length && ![open containsObject:url]) tsubasa_core_open(self.host.core, url.UTF8String);
  }
  [self close];
  [self.host wake];
}

// --- Searching ---

- (void)controlTextDidChange:(NSNotification*)note {
  NSString* q = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  const NSUInteger mine = ++_query;
  if (!q.length) {
    [self leaveResults];
    return;
  }
  __weak TsubasaRewind* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 110 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    TsubasaRewind* me = weak;
    if (!me.view || me->_query != mine) return;
    TsubasaMemoryAsk(@"search", @{@"q" : q, @"at" : @(NSDate.date.timeIntervalSince1970), @"limit" : @24}, ^(id hits) {
      TsubasaRewind* me2 = weak;
      if (!me2.view || me2->_query != mine) return;
      me2->_hits = List(hits);
      me2->_picked = 0;
      [me2 showResults];
    });
  });
}

- (void)leaveResults {
  if (!_hits) return;
  _hits = nil;
  [_results removeFromSuperview];
  _results = nil;
  _scene.hidden = _dial.hidden = NO;
  _empty.hidden = YES;
  if (_shown >= 0) {
    const NSInteger i = _shown;
    _shown = -1;
    [self show:i];
  }
}

- (void)showResults {
  [_results removeFromSuperview];
  _scene.hidden = YES;
  _dial.hidden = YES;
  _openAll.hidden = YES;
  const NSUInteger n = _hits.count;
  _time.stringValue = n ? [NSString stringWithFormat:@"%lu page%@", (unsigned long)n, n == 1 ? @"" : @"s"] : @"";
  _sub.stringValue = n ? @"↵ goes to when you read it  ·  ⌘↵ opens it" : @"";
  _empty.stringValue = @"Nothing you’ve read says that.";
  _empty.hidden = n != 0;
  const NSRect area = NSMakeRect(0, NSMinY(_stage.frame), self.view.bounds.size.width, self.view.bounds.size.height - NSMinY(_stage.frame) - 34);
  NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:area];
  scroll.drawsBackground = NO;
  scroll.hasVerticalScroller = YES;
  scroll.scrollerStyle = NSScrollerStyleOverlay;
  const CGFloat gap = 20, want = 270;
  const NSUInteger across = std::clamp<NSUInteger>(static_cast<NSUInteger>((area.size.width - 80 + gap) / (want + gap)), 1, std::max<NSUInteger>(1, std::min<NSUInteger>(n, 4)));
  const CGFloat w = std::min<CGFloat>(330, floor((area.size.width - 80 - gap * (across - 1)) / across)), ph = round(w * 0.6), h = ph + 34 + 70;
  const CGFloat left = round((area.size.width - (w * across + gap * (across - 1))) / 2);
  TsubasaPassView* doc = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, area.size.width, std::max<CGFloat>(area.size.height, ((n + across - 1) / across) * (h + gap) + 20))];
  NSSet* words = [NSSet setWithArray:[_field.stringValue.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]];
  __weak TsubasaRewind* weak = self;
  for (NSUInteger i = 0; i < n; ++i) {
    NSDictionary* hit = _hits[i];
    NSString* url = Text(hit[@"url"]);
    const NSRect f = NSMakeRect(left + (i % across) * (w + gap), 6 + (i / across) * (h + gap), w, ph + 34);
    TsubasaRewindCard* card = [[TsubasaRewindCard alloc] initWithFrame:f];
    __weak TsubasaRewindCard* weakCard = card;
    NSImage* icon = [self.host iconForSite:url done:^(NSImage* got) { [weakCard setIcon:got]; }];
    [card setWords:Text(hit[@"title"]) host:HostOf(url) icon:icon];
    if (static_cast<NSInteger>(i) == _picked) [card glow];
    [self picture:(long long)Number(hit[@"id"]) for:card];
    card.action = ^(TsubasaControl*) {
      if (NSEvent.modifierFlags & NSEventModifierFlagCommand) [weak open:url]; else [weak goToHit:i];
    };
    card.accessibilityValue = Text(hit[@"snippet"]);
    [doc addSubview:card];
    // What it said, the words looked for brighter; and when.
    NSString* when = TsubasaMemoryWhen(Number(hit[@"at"]));
    NSMutableAttributedString* said = [[NSMutableAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"%@  %@", when, Text(hit[@"snippet"])]
            attributes:@{NSFontAttributeName : TsubasaFont(11.5, NSFontWeightRegular), NSForegroundColorAttributeName : White(0.52)}];
    [said addAttributes:@{NSForegroundColorAttributeName : Amber(), NSFontAttributeName : TsubasaFont(11.5, NSFontWeightSemibold)} range:NSMakeRange(0, when.length)];
    for (NSString* word in words) {
      if (word.length < 2) continue;
      NSRange in = NSMakeRange(when.length, said.length - when.length);
      for (NSRange r; (r = [said.string rangeOfString:word options:NSCaseInsensitiveSearch range:in]).location != NSNotFound;) {
        [said addAttributes:@{NSForegroundColorAttributeName : White(0.98), NSFontAttributeName : TsubasaFont(11.5, NSFontWeightSemibold)} range:r];
        in = NSMakeRange(NSMaxRange(r), said.length - NSMaxRange(r));
      }
    }
    NSTextField* l = TsubasaLabel(@"", TsubasaFont(11.5, NSFontWeightRegular), White(0.5));
    l.maximumNumberOfLines = 4;
    l.cell.wraps = YES;
    l.lineBreakMode = NSLineBreakByWordWrapping;
    l.cell.truncatesLastVisibleLine = YES;
    l.attributedStringValue = said;
    l.frame = NSMakeRect(NSMinX(f) + 2, NSMaxY(f) - 2, w - 4, 62);
    [doc addSubview:l];
  }
  scroll.documentView = doc;
  _results = scroll;
  [self.view addSubview:scroll];
}

// To the moment a page was read.
- (void)goToHit:(NSUInteger)i {
  if (i >= _hits.count) return;
  NSDictionary* hit = _hits[i];
  const double at = Number(hit[@"at"]);
  NSUInteger moment = 0;
  for (NSUInteger k = 0; k < _times.count && _times[k].doubleValue <= at + 2; ++k) moment = k;
  if (!_times.count) return [self open:Text(hit[@"url"])];
  _look = Text(hit[@"url"]);
  _fromResults = YES;
  _dial.at = _to = [_dial placeOf:moment];
  _shown = static_cast<NSInteger>(moment);
  [self leaveResults];
  [self.view.window makeFirstResponder:self.view];
}

// 1: taken, -1: the field's.
- (int)key:(NSEvent*)event {
  const NSEventModifierFlags m = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift);
  const BOOL cmd = (m & NSEventModifierFlagCommand) != 0, typing = _field.currentEditor != nil;
  NSString* c = event.charactersIgnoringModifiers.lowercaseString ?: @"";
  switch (event.keyCode) {
    case 53:  // esc: a step back at a time
      if (_hits) {
        _field.stringValue = @"";
        ++_query;
        [self leaveResults];
        [self.view.window makeFirstResponder:self.view];
      } else if (_fromResults && _field.stringValue.length) {
        _fromResults = NO;
        [self.view.window makeFirstResponder:_field];
        [self controlTextDidChange:[NSNotification notificationWithName:@"" object:nil]];
      } else {
        [self close];
      }
      return 1;
    case 36:
    case 76:
      if (_hits.count) {
        if (cmd) [self open:Text(_hits[static_cast<NSUInteger>(_picked)][@"url"])]; else [self goToHit:static_cast<NSUInteger>(_picked)];
      } else if (!_hits) {
        for (NSDictionary* p in _pages) {
          if (_look.length ? [Text(p[@"url"]) isEqualToString:_look] : [p[@"focus"] boolValue]) {
            [self open:Text(p[@"url"])];
            break;
          }
        }
      }
      return 1;
    case 123:
    case 124:
    case 125:
    case 126: {
      const int step = event.keyCode == 123 || event.keyCode == 126 ? -1 : 1;
      if (_hits.count) {
        if (event.keyCode < 125 && typing && _field.stringValue.length && !_hits.count) return -1;
        _picked = std::clamp<NSInteger>(_picked + step, 0, static_cast<NSInteger>(_hits.count) - 1);
        [self showResults];
      } else if (_times.count) {
        NSInteger to = static_cast<NSInteger>([_dial nearest:_to]) + step;
        // ⌥: a day at a time.
        if (m & NSEventModifierFlagOption) {
          NSCalendar* cal = NSCalendar.currentCalendar;
          NSDate* day = [NSDate dateWithTimeIntervalSince1970:_times[[_dial nearest:_to]].doubleValue];
          while (to > 0 && to < static_cast<NSInteger>(_times.count) - 1 && [cal isDate:day inSameDayAsDate:[NSDate dateWithTimeIntervalSince1970:_times[static_cast<NSUInteger>(to)].doubleValue]]) to += step;
        }
        _look = nil;
        [self goTo:static_cast<NSUInteger>(std::clamp<NSInteger>(to, 0, static_cast<NSInteger>(_times.count) - 1))];
      }
      return 1;
    }
    default: break;
  }
  if (cmd) {
    if ((m & NSEventModifierFlagOption) && [c isEqualToString:@"y"]) {
      [self close];
      return 1;
    }
    if ([@[ @"a", @"c", @"v", @"x", @"z" ] containsObject:c]) return typing ? -1 : 1;
    if ([c isEqualToString:@"f"]) [self.view.window makeFirstResponder:_field];
    // ⌘W and ⌘T are for the pages: out of the way first.
    if ([c isEqualToString:@"q"] || [c isEqualToString:@","] || [c isEqualToString:@"h"] || [c isEqualToString:@"m"]) return -1;
    return 1;
  }
  if (typing) return -1;
  // Typing starts a search.
  if (!m || m == NSEventModifierFlagShift) {
    NSString* t = event.characters ?: @"";
    if (_field && t.length && [t characterAtIndex:0] >= 32 && [t characterAtIndex:0] < 0xF700) {
      [self.view.window makeFirstResponder:_field];
      _field.stringValue = [_field.stringValue stringByAppendingString:t];
      _field.currentEditor.selectedRange = NSMakeRange(_field.stringValue.length, 0);
      [self controlTextDidChange:[NSNotification notificationWithName:@"" object:nil]];
      return 1;
    }
  }
  return 1;
}

- (NSString*)test {
  return [NSString stringWithFormat:@"moment %ld of %lu, \"%@\", %lu cards, %ld results", (long)_shown, (unsigned long)_times.count, _time.stringValue,
                                    (unsigned long)_scene.subviews.count, _hits ? (long)_hits.count : -1];
}
@end

// --- What the window uses ---

BOOL TsubasaRewindShown(void) {
  return gRewind.view != nil;
}

void TsubasaRewindToggle(id<TsubasaViewsHost> host, NSView* root) {
  if (gRewind.view) {
    [gRewind close];
    return;
  }
  gRewind = [[TsubasaRewind alloc] init];
  gRewind.host = host;
  [gRewind openIn:root];
}

int TsubasaRewindKey(NSEvent* event) {
  return gRewind.view ? [gRewind key:event] : 0;
}

void TsubasaRewindScroll(NSEvent* event) {
  [gRewind scroll:event];
}

BOOL TsubasaRewindContains(NSView* view) {
  return gRewind.view && [view isDescendantOf:gRewind.view];
}

NSString* TsubasaRewindTest(void) {
  return gRewind.view ? [gRewind test] : @"closed";
}
