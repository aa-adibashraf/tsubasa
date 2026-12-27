// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// How the downloads look (tsubasa_downloads.h): the Downloads view (⌥⌘L), their sky over a list of
// everything, its cards (new ones, a page's files, a question), and the bar's popover.

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <cmath>
#include <vector>

#import "tsubasa_downloads.h"
#import "tsubasa_sky.h"

namespace {

NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : @"";
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}
long long Whole(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v longLongValue] : 0;
}
int State(NSDictionary* f) {
  return static_cast<int>(Whole(f[@"state"]));
}
double Done(NSDictionary* f) {
  const double size = Number(f[@"size"]);
  return State(f) == TsubasaFlightLanded ? 1 : size > 0 ? std::clamp(Number(f[@"got"]) / size, 0.0, 1.0) : 0;
}
NSColor* White(CGFloat a) {
  return [NSColor colorWithWhite:1 alpha:a];
}
NSColor* Amber() {
  return [NSColor colorWithSRGBRed:1.0 green:0.78 blue:0.35 alpha:1];
}
NSColor* Red() {
  return [NSColor colorWithSRGBRed:1.0 green:0.50 blue:0.46 alpha:1];
}
NSColor* Green() {
  return [NSColor colorWithSRGBRed:0.45 green:0.88 blue:0.62 alpha:1];
}
NSFont* Rounded(CGFloat size, NSFontWeight weight) {
  NSFont* f = [NSFont systemFontOfSize:size weight:weight];
  NSFontDescriptor* d = [f.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded];
  return d ? [NSFont fontWithDescriptor:d size:size] : f;
}
BOOL Calm() {
  return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}
NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host.lowercaseString ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}
BOOL There(NSDictionary* f) {
  return TsubasaDownloadThere(f);
}
// Held back by the browser until the person says it may land.
BOOL Held(NSDictionary* f) {
  return [f[@"why"] isEqual:@"held"];
}
NSString* Count(NSUInteger n, NSString* one, NSString* many) {
  return n == 1 ? [@"1 " stringByAppendingString:one] : [NSString stringWithFormat:@"%lu %@", (unsigned long)n, many];
}
NSTextField* Words(NSString* text, CGFloat size, NSFontWeight weight, NSColor* color) {
  return TsubasaLabel(text, TsubasaFont(size, weight), color);
}

// What's on a pasteboard, as text with links in it.
NSString* Dropped(NSPasteboard* board) {
  NSMutableArray* all = [NSMutableArray array];
  for (NSURL* u in [board readObjectsForClasses:@[ NSURL.class ] options:nil]) {
    if (!u.fileURL) {
      [all addObject:u.absoluteString];
    } else if ([u.pathExtension.lowercaseString isEqualToString:@"webloc"]) {
      NSString* to = Text([NSDictionary dictionaryWithContentsOfURL:u error:nil][@"URL"]);
      if (to.length) [all addObject:to];
    } else if ([@[ @"txt", @"md", @"csv", @"html" ] containsObject:u.pathExtension.lowercaseString]) {
      // A list of links kept in a file.
      NSString* text = [NSString stringWithContentsOfURL:u encoding:NSUTF8StringEncoding error:nil];
      if (text.length && text.length < 2'000'000) [all addObject:text];
    }
  }
  if (!all.count) {
    if (NSString* s = [board stringForType:NSPasteboardTypeString]) [all addObject:s];
  }
  return [all componentsJoinedByString:@"\n"];
}
NSArray<NSString*>* Links(NSString* text) {
  NSArray* l = text.length ? TsubasaDownloadsThink(@"links", @{@"text" : text}) : nil;
  return [l isKindOfClass:NSArray.class] ? l : @[];
}

// Small pictures of files that are here, made once each.
NSImage* Thumb(NSDictionary* f, void (^later)(void)) {
  static NSCache<NSString*, NSImage*>* made;
  static NSMutableSet<NSString*>* asked;
  if (!made) {
    made = [[NSCache alloc] init];
    made.totalCostLimit = 40 << 20;  // bytes of them
    asked = [NSMutableSet set];
  }
  NSString *name = Text(f[@"name"]), *path = Text(f[@"path"]);
  if (There(f)) {
    if (NSImage* had = [made objectForKey:path]) return had;
    if (![asked containsObject:path]) {
      // Once each: one let go since is its icon, until it's asked for afresh.
      if (asked.count > 500) [asked removeAllObjects];
      [asked addObject:path];
      QLThumbnailGenerationRequest* r = [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:[NSURL fileURLWithPath:path] size:CGSizeMake(320, 220) scale:2
                                                                            representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
      [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:r completionHandler:^(QLThumbnailRepresentation* t, NSError*) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (!t.NSImage) return;
          [made setObject:t.NSImage forKey:path cost:CGImageGetWidth(t.CGImage) * CGImageGetHeight(t.CGImage) * 4];
          if (later) later();
        });
      }];
    }
    return [NSWorkspace.sharedWorkspace iconForFile:path];
  }
  UTType* type = name.pathExtension.length ? [UTType typeWithFilenameExtension:name.pathExtension] : nil;
  return [NSWorkspace.sharedWorkspace iconForContentType:type ?: UTTypeData];
}

TsubasaControl* IconButton(NSString* symbol, CGFloat size, NSString* tip, void (^act)(TsubasaControl* c)) {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, size, size)];
  c.cornerRadius = size / 2;
  c.hoverFill = White(0.16);
  c.toolTip = tip;
  NSImageView* i = TsubasaSymbolView(symbol, round(size * 0.42), NSFontWeightSemibold, White(0.92));
  i.frame = c.bounds;
  [c addSubview:i];
  c.info = i;
  c.action = act;
  return c;
}
void SetSymbol(TsubasaControl* c, NSString* symbol, NSColor* tint) {
  NSImageView* i = [c.info isKindOfClass:NSImageView.class] ? c.info : nil;
  i.image = TsubasaSymbol(symbol, round(c.frame.size.width * 0.42), NSFontWeightSemibold);
  i.contentTintColor = tint;
}
TsubasaControl* WordButton(NSString* words, NSString* symbol, BOOL strong, void (^act)(TsubasaControl* c)) {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  c.cornerRadius = 15;
  c.fill = strong ? White(0.94) : White(0.12);
  c.hoverFill = strong ? NSColor.whiteColor : White(0.2);
  NSColor* ink = strong ? [NSColor colorWithSRGBRed:0.08 green:0.13 blue:0.32 alpha:1] : White(0.95);
  NSTextField* l = Words(words, 12.5, NSFontWeightSemibold, ink);
  CGFloat x = 14;
  if (symbol) {
    NSImageView* i = TsubasaSymbolView(symbol, 12, NSFontWeightSemibold, ink);
    i.frame = NSMakeRect(12, 0, 16, 30);
    [c addSubview:i];
    x = 33;
  }
  const CGFloat w = ceil(TsubasaTextWidth(l)) + 4;
  l.frame = NSMakeRect(x, 7, w, 17);
  [c addSubview:l];
  c.info = l;
  c.frameSize = NSMakeSize(x + w + 12, 30);
  c.action = act;
  return c;
}
void Say(TsubasaControl* c, NSString* words) {
  NSTextField* l = c.info;
  if (![l isKindOfClass:NSTextField.class] || [l.stringValue isEqualToString:words]) return;
  l.stringValue = words;
  const CGFloat w = ceil(TsubasaTextWidth(l)) + 4;
  l.frameSize = NSMakeSize(w, l.frame.size.height);
  c.frameSize = NSMakeSize(l.frame.origin.x + w + 12, c.frame.size.height);
}
void PopUp(NSMenu* menu, NSView* from) {
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(from.bounds) + 6) inView:from];
}

}  // namespace

// --- How far along a file is, slice by slice ---

@interface TsubasaFeatherBar : NSView
@property(nonatomic) NSUInteger slices;
- (void)show:(NSDictionary*)item;
@end
@implementation TsubasaFeatherBar {
  NSArray<NSNumber*>* _got;
  NSColor* _color;
  NSString* _key;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) _slices = 28;
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)p {
  return nil;
}
- (void)show:(NSDictionary*)f {
  _got = TsubasaSlices([f[@"feathers"] isKindOfClass:NSArray.class] ? f[@"feathers"] : nil, _slices, Done(f));
  // Its size unknown, all that can be said is that it's coming.
  const int state = State(f);
  _color = state == TsubasaFlightFailed ? Red() : state == TsubasaFlightFlying ? TsubasaKindColor(f[@"kind"]) : White(0.55);
  NSMutableString* key = [NSMutableString stringWithFormat:@"%d%@", state, f[@"kind"]];
  for (NSNumber* n in _got) [key appendFormat:@"|%.0f", n.doubleValue * 40];
  if ([key isEqualToString:_key]) return;
  _key = key;
  self.needsDisplay = YES;
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
  const CGFloat gap = 2, w = (self.bounds.size.width - gap * (_slices - 1)) / _slices, h = self.bounds.size.height, slant = std::min<CGFloat>(3, h * 0.45);
  for (NSUInteger i = 0; i < _slices; ++i) {
    // Each leans, as feathers do.
    const CGFloat x = i * (w + gap);
    NSBezierPath* p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x + (i ? slant : 1), 0)];
    [p lineToPoint:NSMakePoint(x + w + (i + 1 < _slices ? slant : 0), 0)];
    [p lineToPoint:NSMakePoint(x + w, h)];
    [p lineToPoint:NSMakePoint(x, h)];
    [p closePath];
    [White(0.14) setFill];
    [p fill];
    const double got = i < _got.count ? _got[i].doubleValue : 0;
    if (got <= 0) continue;
    [NSGraphicsContext saveGraphicsState];
    [p addClip];
    [_color setFill];
    NSRectFillUsingOperation(NSMakeRect(x, 0, (w + slant) * got, h), NSCompositingOperationSourceOver);
    [NSGraphicsContext restoreGraphicsState];
  }
}
- (BOOL)isAccessibilityElement {
  return NO;
}
@end

// --- The last minute's speed ---

@interface TsubasaSpeedRibbon : NSView
@property(nonatomic, copy) NSArray<NSNumber*>* speeds;
@end
@implementation TsubasaSpeedRibbon
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)p {
  return nil;
}
- (void)setSpeeds:(NSArray<NSNumber*>*)speeds {
  // From the ground up.
  _speeds = speeds.count && speeds.count < 119 ? [@[ @0 ] arrayByAddingObjectsFromArray:speeds] : [speeds copy];
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
  const NSUInteger n = _speeds.count;
  double top = 0;
  for (NSNumber* s in _speeds) top = std::max(top, s.doubleValue);
  if (n < 3 || top < 1) return;
  // It grows from the left; once it's as long as there's room for, it's the last minute.
  const CGFloat W = self.bounds.size.width, H = self.bounds.size.height, step = W / (std::max<NSUInteger>(n, 30) - 1);
  auto at = [&](NSUInteger i) {
    // Three together, so it's a line and not a comb.
    double sum = 0;
    int k = 0;
    for (NSInteger j = static_cast<NSInteger>(i) - 1; j <= static_cast<NSInteger>(i) + 1; ++j) {
      if (j < 0 || j >= static_cast<NSInteger>(n)) continue;
      sum += self->_speeds[static_cast<NSUInteger>(j)].doubleValue;
      ++k;
    }
    return NSMakePoint(i * step, H - 1 - (H - 4) * (sum / k) / top);
  };
  NSBezierPath* line = [NSBezierPath bezierPath];
  NSPoint was = at(0);
  [line moveToPoint:was];
  for (NSUInteger i = 1; i < n; ++i) {
    const NSPoint p = at(i);
    [line curveToPoint:p controlPoint1:NSMakePoint((was.x + p.x) / 2, was.y) controlPoint2:NSMakePoint((was.x + p.x) / 2, p.y)];
    was = p;
  }
  NSBezierPath* under = [line copy];
  [under lineToPoint:NSMakePoint(was.x, H)];
  [under lineToPoint:NSMakePoint(at(0).x, H)];
  [under closePath];
  [[[NSGradient alloc] initWithStartingColor:White(0.36) endingColor:White(0.03)] drawInBezierPath:under angle:90];
  line.lineWidth = 1.5;
  [White(0.9) setStroke];
  [line stroke];
  [NSColor.whiteColor setFill];
  [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(std::min(was.x, W - 3) - 2.5, was.y - 2.5, 5, 5)] fill];
}
@end

// --- A list of thousands that has only what's seen ---

@interface TsubasaLongList : NSScrollView
@property(copy) NSView* (^make)(NSString* kind);
@property(copy) void (^fill)(NSView* view, NSUInteger line);
- (void)setKinds:(NSArray<NSString*>*)kinds heights:(NSArray<NSNumber*>*)heights;
- (void)refresh;  // what's seen, filled again
- (void)reveal:(NSUInteger)line;
- (nullable NSView*)viewOf:(NSUInteger)line;
- (NSRect)rectOf:(NSUInteger)line;
@end
@interface TsubasaLongPage : TsubasaPassView
@end
@implementation TsubasaLongPage
@end
@implementation TsubasaLongList {
  NSArray<NSString*>* _kinds;
  std::vector<CGFloat> _tops;  // one more than there are lines
  NSMutableDictionary<NSNumber*, NSView*>* _seen;
  NSMutableDictionary<NSString*, NSMutableArray<NSView*>*>* _spare;
  NSMutableDictionary<NSNumber*, NSString*>* _seenKind;
  CAGradientLayer* _fade;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.drawsBackground = NO;
    self.hasVerticalScroller = YES;
    self.scrollerStyle = NSScrollerStyleOverlay;
    self.autohidesScrollers = YES;
    self.automaticallyAdjustsContentInsets = NO;
    self.verticalScrollElasticity = NSScrollElasticityAllowed;
    self.documentView = [[TsubasaLongPage alloc] initWithFrame:NSZeroRect];
    _seen = [NSMutableDictionary dictionary];
    _seenKind = [NSMutableDictionary dictionary];
    _spare = [NSMutableDictionary dictionary];
    _tops = {0};
    // Its foot fades: there's more below.
    self.wantsLayer = YES;
    _fade = [CAGradientLayer layer];
    _fade.colors = @[ (id)NSColor.blackColor.CGColor, (id)NSColor.blackColor.CGColor, (id)NSColor.clearColor.CGColor ];
    self.layer.mask = _fade;
    self.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:self.contentView];
  }
  return self;
}
- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)setKinds:(NSArray<NSString*>*)kinds heights:(NSArray<NSNumber*>*)heights {
  for (NSNumber* i in _seen.allKeys) [self put:i];
  _kinds = [kinds copy];
  _tops.assign(1, 0);
  for (NSNumber* h in heights) _tops.push_back(_tops.back() + h.doubleValue);
  [self size];
  [self place:YES];
}
- (void)put:(NSNumber*)i {
  NSView* v = _seen[i];
  NSString* kind = _seenKind[i];
  v.hidden = YES;
  if (!_spare[kind]) _spare[kind] = [NSMutableArray array];
  [_spare[kind] addObject:v];
  [_seen removeObjectForKey:i];
  [_seenKind removeObjectForKey:i];
}
- (void)size {
  self.documentView.frameSize = NSMakeSize(self.contentSize.width, std::max<CGFloat>(_tops.back(), 1));
}
- (void)setFrameSize:(NSSize)size {
  const BOOL changed = !NSEqualSizes(size, self.frame.size);
  [super setFrameSize:size];
  if (!changed || !_seen) return;
  [self size];
  [self place:YES];
}
- (void)scrolled:(NSNotification*)note {
  [self place:NO];
  [self fade];
}
- (void)fade {
  const CGFloat h = std::max<CGFloat>(1, self.bounds.size.height), below = _tops.back() - NSMaxY(self.contentView.bounds);
  const CGFloat run = std::clamp<CGFloat>(below, 0, 36);
  [CATransaction begin];
  CATransaction.disableActions = YES;
  _fade.frame = self.bounds;
  // A scroll view's layer may count up from the bottom.
  const BOOL down = self.layer.contentsAreFlipped;
  _fade.startPoint = CGPointMake(0.5, down ? 0 : 1);
  _fade.endPoint = CGPointMake(0.5, down ? 1 : 0);
  _fade.locations = @[ @0, @(1 - run / h), @1 ];
  [CATransaction commit];
}
- (void)refresh {
  [self place:YES];
}
- (void)place:(BOOL)all {
  const NSRect v = self.contentView.bounds;
  const NSInteger count = static_cast<NSInteger>(_kinds.count);
  NSInteger from = std::upper_bound(_tops.begin(), _tops.end(), NSMinY(v) - 40) - _tops.begin() - 1, to = from;
  from = std::clamp<NSInteger>(from, 0, count);
  for (to = from; to < count && _tops[static_cast<size_t>(to)] < NSMaxY(v) + 40; ++to) {}
  for (NSNumber* i in _seen.allKeys) {
    if (i.integerValue < from || i.integerValue >= to) [self put:i];
  }
  if (all) [self fade];
  const CGFloat W = self.contentSize.width;
  for (NSInteger i = from; i < to; ++i) {
    NSView* view = _seen[@(i)];
    const BOOL fresh = !view;
    if (fresh) {
      NSString* kind = _kinds[static_cast<NSUInteger>(i)];
      view = _spare[kind].lastObject;
      if (view) [_spare[kind] removeLastObject]; else {
        view = self.make(kind);
        [self.documentView addSubview:view];
      }
      view.hidden = NO;
      _seen[@(i)] = view;
      _seenKind[@(i)] = kind;
    }
    const NSRect r = NSMakeRect(0, _tops[static_cast<size_t>(i)], W, _tops[static_cast<size_t>(i) + 1] - _tops[static_cast<size_t>(i)]);
    if (!NSEqualRects(view.frame, r)) view.frame = r;
    if (fresh || all) self.fill(view, static_cast<NSUInteger>(i));
  }
}
- (NSView*)viewOf:(NSUInteger)line {
  return _seen[@(line)];
}
- (NSRect)rectOf:(NSUInteger)line {
  return line + 1 < _tops.size() ? NSMakeRect(0, _tops[line], self.contentSize.width, _tops[line + 1] - _tops[line]) : NSZeroRect;
}
- (void)reveal:(NSUInteger)line {
  [self.documentView scrollRectToVisible:NSInsetRect([self rectOf:line], 0, -6)];
}
@end

// --- A download's row ---

@interface TsubasaDownloadRow : TsubasaControl <NSDraggingSource>
- (instancetype)initSmall:(BOOL)small;
@property(readonly) long long item;
@property(nonatomic) BOOL picked;
@property(copy) void (^onPress)(long long item, NSEvent* event);
@property(copy) NSArray<NSNumber*>* (^group)(long long item);  // what goes along when it's dragged
@property(copy) void (^onAct)(void);  // one of its buttons was used
- (void)show:(NSDictionary*)item;
@end
@implementation TsubasaDownloadRow {
  BOOL _small, _dragging;
  NSImageView* _icon;
  NSTextField *_name, *_detail;
  TsubasaFeatherBar* _bar;
  TsubasaControl *_first, *_second;
  CALayer* _dot;
  NSDictionary* _f;
  NSString *_firstDoes, *_secondDoes, *_symbol;
  NSPoint _down;
}
- (instancetype)initSmall:(BOOL)small {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 300, small ? 48 : 62)])) return nil;
  _small = small;
  self.cornerRadius = 12;
  self.hoverFill = White(0.07);
  _icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
  _icon.imageScaling = NSImageScaleProportionallyUpOrDown;
  _icon.wantsLayer = YES;
  _icon.layer.cornerRadius = 5;
  _icon.layer.masksToBounds = YES;
  _dot = [CALayer layer];
  _dot.cornerRadius = 3.5;
  _dot.zPosition = 1;
  _name = Words(@"", small ? 12.5 : 13.5, NSFontWeightMedium, White(0.96));
  _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _detail = Words(@"", small ? 11 : 11.5, NSFontWeightRegular, White(0.62));
  _bar = [[TsubasaFeatherBar alloc] initWithFrame:NSZeroRect];
  if (small) _bar.slices = 18;
  __weak TsubasaDownloadRow* weak = self;
  _first = IconButton(@"pause.fill", small ? 26 : 30, @"", ^(TsubasaControl*) { [weak act:0]; });
  _second = IconButton(@"xmark", small ? 26 : 30, @"", ^(TsubasaControl*) { [weak act:1]; });
  for (NSView* v in @[ _icon, _name, _detail, _bar, _first, _second ]) [self addSubview:v];
  [self.layer addSublayer:_dot];
  self.action = ^(TsubasaControl*) {
    TsubasaDownloadRow* me = weak;
    if (me && State(me->_f) == TsubasaFlightLanded) TsubasaDownloadsDo(@"open", @[ @(me.item) ]);
  };
  self.onHover = ^(TsubasaControl*, BOOL) { [weak dress]; };
  return self;
}
- (long long)item {
  return Whole(_f[@"id"]);
}
- (void)act:(int)which {
  NSString* what = which ? _secondDoes : _firstDoes;
  if (what) TsubasaDownloadsDo(what, @[ @(self.item) ]);
  if (self.onAct) self.onAct();
}
- (void)setPicked:(BOOL)picked {
  _picked = picked;
  self.fill = picked ? White(0.13) : nil;
  self.hoverFill = White(picked ? 0.16 : 0.07);
  [self dress];
}
- (void)show:(NSDictionary*)f {
  const BOOL same = Whole(f[@"id"]) == self.item && _f;
  const int was = State(_f);
  _f = f;
  const int state = State(f);
  if (!same || state != was || !_icon.image || state == TsubasaFlightLanded) {
    __weak TsubasaDownloadRow* weak = self;
    const long long item = self.item;
    _icon.image = Thumb(f, ^{
      TsubasaDownloadRow* me = weak;
      if (me && me.item == item) [me show:me->_f];
    });
  }
  _icon.alphaValue = state == TsubasaFlightLanded ? (Text(f[@"path"]).length && !There(f) ? 0.35 : 1) : 0.85;
  _name.stringValue = Text(f[@"name"]);
  _name.textColor = state == TsubasaFlightLanded && Text(f[@"path"]).length && !There(f) ? White(0.5) : White(0.96);
  NSString* detail = TsubasaDownloadDetail(f);
  if (![_detail.stringValue isEqualToString:detail]) _detail.stringValue = detail;
  _detail.textColor = state == TsubasaFlightFailed ? Red() : White(0.62);
  _detail.toolTip = detail.length > 60 ? detail : nil;
  _dot.backgroundColor = TsubasaKindColor(f[@"kind"]).CGColor;
  _bar.hidden = state == TsubasaFlightLanded || (state == TsubasaFlightFailed && Done(f) <= 0) || (state != TsubasaFlightFlying && Done(f) <= 0);
  [_bar show:f];
  switch (state) {
    case TsubasaFlightFlying: [self first:@"pause" symbol:@"pause.fill" tip:@"Pause" second:@"cancel" tip:@"Cancel"]; break;
    case TsubasaFlightWaiting: [self first:@"now" symbol:@"bolt.fill" tip:@"Start now" second:@"cancel" tip:@"Cancel"]; break;
    case TsubasaFlightPaused: [self first:@"resume" symbol:@"play.fill" tip:@"Resume" second:@"cancel" tip:@"Cancel"]; break;
    case TsubasaFlightFailed:
      if (Held(f)) [self first:@"dare" symbol:@"checkmark" tip:@"Keep it" second:@"remove" tip:@"Throw it away"];
      else [self first:[f[@"why"] isEqual:@"sum"] ? @"again" : [f[@"why"] isEqual:@"danger"] ? nil : @"resume" symbol:@"arrow.clockwise" tip:@"Try again" second:@"remove" tip:@"Remove"]; break;
    default: [self first:There(f) ? @"show" : @"again" symbol:There(f) ? @"magnifyingglass" : @"arrow.clockwise" tip:There(f) ? @"Show in Finder" : @"Download again" second:@"remove" tip:@"Remove from the list"]; break;
  }
  [self dress];
  self.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", _name.stringValue, detail];
  self.needsLayout = YES;
}
- (void)first:(NSString*)first symbol:(NSString*)symbol tip:(NSString*)tip second:(NSString*)second tip:(NSString*)tip2 {
  if (![symbol isEqualToString:_symbol]) SetSymbol(_first, symbol, White(0.92));
  _symbol = symbol;
  _firstDoes = first;
  _secondDoes = second;
  _first.toolTip = tip;
  _second.toolTip = tip2;
}
// What's done can wait for the pointer; what's on its way has its buttons out.
- (void)dress {
  const BOOL out = self.hovered || _picked || State(_f) != TsubasaFlightLanded;
  _first.alphaValue = _firstDoes && out ? 1 : 0;
  _second.alphaValue = out && (self.hovered || _small || State(_f) != TsubasaFlightLanded) ? 1 : 0;
}
- (void)layout {
  [super layout];
  const CGFloat W = self.bounds.size.width, H = self.bounds.size.height, i = _small ? 30 : 40, b = _first.frame.size.width;
  _icon.frame = NSMakeRect(_small ? 10 : 14, round((H - i) / 2), i, i);
  const CGFloat x = NSMaxX(_icon.frame) + 12, right = W - 10 - 2 * b - 4 - 10;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  _dot.frame = CGRectMake(NSMaxX(_icon.frame) - 5, NSMaxY(_icon.frame) - 6, 7, 7);
  [CATransaction commit];
  if (_bar.hidden) {
    _name.frame = NSMakeRect(x, round(H / 2) - (_small ? 17 : 19), right - x, 18);
    _detail.frame = NSMakeRect(x, round(H / 2) + (_small ? 1 : 2), right - x, 16);
  } else {
    _name.frame = NSMakeRect(x, _small ? 4 : 7, right - x, 18);
    _detail.frame = NSMakeRect(x, _small ? 21 : 26, right - x, 16);
    _bar.frame = NSMakeRect(x + 2, _small ? 40 : 47, right - x - 2, _small ? 4 : 5);
  }
  _second.frameOrigin = NSMakePoint(W - 10 - b, round((H - b) / 2));
  _first.frameOrigin = NSMakePoint(W - 10 - 2 * b - 4, round((H - b) / 2));
}
// --- Pressed, opened, dragged out ---
- (void)mouseDown:(NSEvent*)event {
  _down = event.locationInWindow;
  _dragging = NO;
  if (event.modifierFlags & NSEventModifierFlagControl) return [self rightMouseDown:event];
  if (self.onPress) self.onPress(self.item, event); else [super mouseDown:event];
}
- (void)mouseDragged:(NSEvent*)event {
  if (_dragging || std::hypot(event.locationInWindow.x - _down.x, event.locationInWindow.y - _down.y) < 5) return;
  _dragging = YES;
  NSMutableArray<NSDraggingItem*>* files = [NSMutableArray array];
  for (NSNumber* n in self.group ? self.group(self.item) : @[ @(self.item) ]) {
    NSDictionary* f = TsubasaDownloadItem(n.longLongValue);
    if (State(f) != TsubasaFlightLanded || !There(f)) continue;
    NSDraggingItem* d = [[NSDraggingItem alloc] initWithPasteboardWriter:[NSURL fileURLWithPath:f[@"path"]]];
    [d setDraggingFrame:NSOffsetRect(_icon.frame, files.count * 4.0, files.count * 4.0) contents:Thumb(f, nil)];
    [files addObject:d];
  }
  if (files.count) [self beginDraggingSessionWithItems:files event:event source:self];
}
- (void)mouseUp:(NSEvent*)event {
  if (!self.onPress) [super mouseUp:event];
}
- (NSDragOperation)draggingSession:(NSDraggingSession*)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
  return context == NSDraggingContextOutsideApplication ? NSDragOperationCopy | NSDragOperationMove | NSDragOperationLink | NSDragOperationGeneric : NSDragOperationCopy;
}
@end

// --- A line that heads a group ---

@interface TsubasaListHead : TsubasaPassView
@property(readonly) NSTextField* words;
@end
@implementation TsubasaListHead
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _words = Words(@"", 11.5, NSFontWeightSemibold, White(0.55));
    [self addSubview:_words];
  }
  return self;
}
- (void)layout {
  [super layout];
  _words.frame = NSMakeRect(16, self.bounds.size.height - 22, self.bounds.size.width - 32, 16);
}
@end

// --- A file found on a page ---

@interface TsubasaFoundRow : TsubasaControl
@property(nonatomic) BOOL on;
- (void)show:(NSDictionary*)f;
@end
@implementation TsubasaFoundRow {
  NSImageView *_tick, *_kind;
  NSTextField *_name, *_from;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.cornerRadius = 9;
  self.hoverFill = White(0.07);
  self.pressScale = 0.99;
  _tick = TsubasaSymbolView(@"circle", 15, NSFontWeightMedium, White(0.4));
  _kind = TsubasaSymbolView(@"doc", 13, NSFontWeightMedium, White(0.8));
  _name = Words(@"", 12.5, NSFontWeightMedium, White(0.95));
  _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _from = Words(@"", 11, NSFontWeightRegular, White(0.5));
  for (NSView* v in @[ _tick, _kind, _name, _from ]) [self addSubview:v];
  return self;
}
- (void)setOn:(BOOL)on {
  _on = on;
  _tick.image = TsubasaSymbol(on ? @"checkmark.circle.fill" : @"circle", 15, NSFontWeightMedium);
  _tick.contentTintColor = on ? Green() : White(0.4);
  self.accessibilityValue = on ? @"chosen" : @"not chosen";
}
- (void)show:(NSDictionary*)f {
  _kind.image = TsubasaSymbol(TsubasaKindSymbol(f[@"k"]), 13, NSFontWeightMedium);
  _kind.contentTintColor = TsubasaKindColor(f[@"k"]);
  _name.stringValue = Text(f[@"n"]);
  NSString* about = Text(f[@"t"]);
  const int w = static_cast<int>(Number(f[@"w"]));
  _from.stringValue = [NSString stringWithFormat:@"%@%@%@", HostOf(f[@"u"]), w ? [NSString stringWithFormat:@"  ·  %d wide", w] : @"", about.length && ![about isEqualToString:Text(f[@"n"])] ? [@"  ·  " stringByAppendingString:about] : @""];
  self.toolTip = f[@"u"];
}
- (void)layout {
  [super layout];
  const CGFloat W = self.bounds.size.width;
  _tick.frame = NSMakeRect(8, 9, 22, 22);
  _kind.frame = NSMakeRect(34, 9, 22, 22);
  _name.frame = NSMakeRect(64, 3, W - 74, 17);
  _from.frame = NSMakeRect(64, 20, W - 74, 15);
}
@end

// --- The view ---

@class TsubasaHangar;
@interface TsubasaHangarView : NSView
@property(weak) TsubasaHangar* owner;
@end

@interface TsubasaCard : TsubasaPassView  // a card over the view
@property NSView* glass;
@property TsubasaPassView* body;
@property CGFloat wide, tall;
@property(copy) void (^go)(void);        // return
@property(copy) void (^fit)(void);       // laid out again
@property(strong) id keep;
@property(copy) NSString* says;            // for the tests
@end
@implementation TsubasaCard
@end

@interface TsubasaHangar : NSObject <NSTextFieldDelegate, NSTextViewDelegate>
@property(weak) id<TsubasaViewsHost> host;
@property(strong) TsubasaHangarView* view;
@property(strong) TsubasaCard* card;
- (void)layout;
- (void)close;
- (void)closeCard;
- (void)refresh;
- (int)key:(NSEvent*)event;
- (void)add:(NSString*)text;
- (void)files:(NSArray*)files tab:(TsubasaTab)tab;
@end

static TsubasaHangar* gHangar;

@implementation TsubasaHangarView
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
  [self.window makeFirstResponder:self];
}
- (void)rightMouseDown:(NSEvent*)event {
}
- (void)scrollWheel:(NSEvent*)event {
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self.owner layout];
}
// Links let go anywhere over it.
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
  if ([info.draggingSource isKindOfClass:TsubasaDownloadRow.class]) return NSDragOperationNone;
  return Links(Dropped(info.draggingPasteboard)).count ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
  NSString* text = Dropped(info.draggingPasteboard);
  if (!Links(text).count) return NO;
  dispatch_async(dispatch_get_main_queue(), ^{ [self.owner add:text]; });
  return YES;
}
// Quick Look.
- (BOOL)acceptsPreviewPanelControl:(id)panel {
  return YES;
}
- (void)beginPreviewPanelControl:(id)panel {
  [panel setValue:self.owner forKey:@"dataSource"];
  [panel setValue:self.owner forKey:@"delegate"];
}
- (void)endPreviewPanelControl:(id)panel {
}
@end

@implementation TsubasaHangar {
  TsubasaSkyView* _sky;
  NSTextField *_title, *_sub;
  TsubasaSpeedRibbon* _ribbon;
  NSView *_tools, *_sheet;
  TsubasaControl *_pauseAll, *_speed, *_whenDone, *_done;
  TsubasaSegments* _which;
  NSMutableArray<TsubasaControl*>* _kindChips;
  NSMutableSet<NSString*>* _kinds;
  NSTextField* _search;
  NSView* _searchBack;
  TsubasaLongList* _list;
  NSTextField *_none, *_noneMore;
  NSView* _line;
  TsubasaPassView* _side;
  NSScrollView* _sideScroll;
  NSString* _sideKey;
  NSMutableArray<void (^)(void)>* _live;  // the side's words, said again as they change
  id _token;
  NSArray<NSDictionary*>* _all;     // everything
  NSArray* _lines;                  // the list: an item's id, or a heading
  NSString* _linesKey;
  NSMutableDictionary<NSNumber*, NSDictionary*>* _byId;
  NSMutableOrderedSet<NSNumber*>* _picked;
  long long _anchor;
  NSUInteger _query;
}

- (void)openIn:(NSView*)root pick:(long long)item {
  _picked = [NSMutableOrderedSet orderedSet];
  _kinds = [NSMutableSet set];
  _live = [NSMutableArray array];
  if (item) [_picked addObject:@(item)];
  TsubasaHangarView* v = [[TsubasaHangarView alloc] initWithFrame:root.bounds];
  v.owner = self;
  v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  v.wantsLayer = YES;
  v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  [v registerForDraggedTypes:@[ NSPasteboardTypeURL, NSPasteboardTypeString, NSPasteboardTypeFileURL ]];
  self.view = v;
  [self build];
  [root addSubview:v];
  __weak TsubasaHangar* weak = self;
  _token = TsubasaWatchDownloads(^{ [weak refresh]; });
  [self refresh];
  [self layout];
  v.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* c) {
    c.duration = Calm() ? 0.1 : 0.24;
    v.animator.alphaValue = 1;
  }];
  [root.window makeFirstResponder:v];
  v.accessibilityElement = YES;
  v.accessibilityRole = NSAccessibilityGroupRole;
  v.accessibilityLabel = @"Downloads";
  if (item) [self reveal:item];
}

- (void)close {
  if (!self.view) return;
  _token = nil;
  NSView* v = self.view;
  self.view = nil;
  self.card = nil;
  if (Class panel = NSClassFromString(@"QLPreviewPanel"); panel && [[panel valueForKey:@"sharedPreviewPanelExists"] boolValue]) {
    NSWindow* w = [panel valueForKey:@"sharedPreviewPanel"];
    if (w.visible) [w orderOut:nil];
  }
  // As Rewind: what closed it isn't done with it yet.
  TsubasaHangar* me = self;
  dispatch_async(dispatch_get_main_queue(), ^{ (void)me.view; });
  if (gHangar == self) gHangar = nil;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* c) {
    c.duration = 0.16;
    v.animator.alphaValue = 0;
  } completionHandler:^{
    [v removeFromSuperview];
  }];
  [self.host focusPageBeforeKey];
}

- (void)build {
  __weak TsubasaHangar* weak = self;
  TsubasaHangarView* v = self.view;
  _sky = [[TsubasaSkyView alloc] initSmall:NO];
  _sky.onPick = ^(long long item) {
    TsubasaHangar* me = weak;
    if (!me) return;
    if (item) [me pick:item]; else [me->_picked removeAllObjects];
    [me refresh];
    [me.view.window makeFirstResponder:me.view];
  };
  _sky.menuFor = ^NSMenu*(long long item) { return [weak menuFor:item]; };
  [v addSubview:_sky];
  _title = TsubasaLabel(@"Downloads", Rounded(30, NSFontWeightBold), NSColor.whiteColor);
  _sub = Words(@"", 13.5, NSFontWeightMedium, White(0.92));
  for (NSTextField* l in @[ _title, _sub ]) {
    NSShadow* s = [[NSShadow alloc] init];
    s.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
    s.shadowBlurRadius = 6;
    s.shadowOffset = NSMakeSize(0, -1);
    l.shadow = s;
    [v addSubview:l];
  }
  _ribbon = [[TsubasaSpeedRibbon alloc] initWithFrame:NSZeroRect];
  [v addSubview:_ribbon];

  _tools = TsubasaMakeGlass(20, NO);
  [v addSubview:_tools];
  TsubasaControl* add = IconButton(@"plus", 32, @"Add downloads (⌘N, or paste)", ^(TsubasaControl*) { [weak add:nil]; });
  add.onDrop = ^BOOL(NSPasteboard* board) {
    NSString* text = Dropped(board);
    if (!Links(text).count) return NO;
    [weak add:text];
    return YES;
  };
  _pauseAll = IconButton(@"pause.fill", 32, @"Pause everything", ^(TsubasaControl*) { [weak pauseAll]; });
  _speed = IconButton(@"tortoise", 32, @"Speed limit and hours", ^(TsubasaControl* c) { PopUp(TsubasaDownloadsSpeedMenu(^(NSString* what, NSArray* items) { [weak ask:what items:items]; }), c); });
  _whenDone = IconButton(@"moon.zzz", 32, @"When everything has landed", ^(TsubasaControl* c) { PopUp(TsubasaDownloadsDoneMenu(), c); });
  TsubasaControl* more = IconButton(@"ellipsis", 32, @"More", ^(TsubasaControl* c) { PopUp([weak moreMenu], c); });
  _done = IconButton(@"xmark", 32, @"Close (esc)", ^(TsubasaControl*) { [weak close]; });
  CGFloat x = 4;
  for (TsubasaControl* c in @[ add, _pauseAll, _speed, _whenDone, more, _done ]) {
    c.frameOrigin = NSMakePoint(x, 4);
    [TsubasaGlassContent(_tools) addSubview:c];
    x += 34;
  }
  _tools.frameSize = NSMakeSize(x + 2, 40);

  _sheet = TsubasaMakeGlass(22, YES);
  TsubasaShadeGlass(_sheet, 22);
  [v addSubview:_sheet];
  NSView* in = TsubasaGlassContent(_sheet);
  _which = [[TsubasaSegments alloc] initWithLabels:@[ @"All", @"In the air", @"On the wire", @"Landed" ] height:30 width:0];
  _which.toolTip = @"On the wire: waiting for their turn, paused, or stopped by trouble";
  [_which select:0 animated:NO];
  _which.onPick = ^(NSInteger) {
    TsubasaHangar* me = weak;
    if (!me) return;
    [me sifted];
  };
  [in addSubview:_which];
  _kindChips = [NSMutableArray array];
  for (NSString* k in @[ @"picture", @"film", @"music", @"paper", @"archive", @"app", @"other" ]) {
    NSDictionary* names = @{@"picture" : @"Pictures", @"film" : @"Films", @"music" : @"Music", @"paper" : @"Documents", @"archive" : @"Archives", @"app" : @"Apps", @"other" : @"Everything else"};
    TsubasaControl* c = IconButton(TsubasaKindSymbol(k), 30, names[k], ^(TsubasaControl* me) { [weak kind:k]; });
    c.accessibilityLabel = names[k];
    SetSymbol(c, TsubasaKindSymbol(k), White(0.55));
    c.identifier = k;
    [_kindChips addObject:c];
    [in addSubview:c];
  }
  _searchBack = [[NSView alloc] initWithFrame:NSZeroRect];
  _searchBack.wantsLayer = YES;
  _searchBack.layer.cornerRadius = 15;
  _searchBack.layer.backgroundColor = White(0.10).CGColor;
  [in addSubview:_searchBack];
  _search = [[NSTextField alloc] initWithFrame:NSZeroRect];
  _search.bordered = NO;
  _search.drawsBackground = NO;
  _search.focusRingType = NSFocusRingTypeNone;
  _search.font = TsubasaFont(12.5, NSFontWeightRegular);
  _search.textColor = NSColor.whiteColor;
  _search.placeholderAttributedString = [[NSAttributedString alloc] initWithString:@"Search downloads" attributes:@{NSForegroundColorAttributeName : White(0.45), NSFontAttributeName : _search.font}];
  _search.cell.scrollable = YES;
  _search.cell.usesSingleLineMode = YES;
  _search.delegate = self;
  [in addSubview:_search];

  _list = [[TsubasaLongList alloc] initWithFrame:NSZeroRect];
  _list.make = ^NSView*(NSString* kind) { return [weak make:kind]; };
  _list.fill = ^(NSView* view, NSUInteger line) { [weak fill:view line:line]; };
  [in addSubview:_list];
  _none = TsubasaLabel(@"", Rounded(17, NSFontWeightSemibold), White(0.9));
  _noneMore = Words(@"", 13, NSFontWeightRegular, White(0.6));
  for (NSTextField* l in @[ _none, _noneMore ]) {
    l.alignment = NSTextAlignmentCenter;
    l.hidden = YES;
    [in addSubview:l];
  }
  _line = [[NSView alloc] initWithFrame:NSZeroRect];
  _line.wantsLayer = YES;
  _line.layer.backgroundColor = White(0.10).CGColor;
  [in addSubview:_line];
  _side = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _sideScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _sideScroll.drawsBackground = NO;
  _sideScroll.hasVerticalScroller = YES;
  _sideScroll.scrollerStyle = NSScrollerStyleOverlay;
  _sideScroll.documentView = _side;
  [in addSubview:_sideScroll];
}

- (NSMenu*)moreMenu {
  __weak TsubasaHangar* weak = self;
  NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
  __block uint64_t tab = 0;
  std::vector<TsubasaPageInfo> pages(512);
  pages.resize(tsubasa_core_pages(self.host.core, 0, pages.data(), 512));
  for (const TsubasaPageInfo& p : pages) {
    if ((p.flags & kTsubasaPageFocused) && p.url && !strncmp(p.url, "http", 4)) tab = p.id;
  }
  if (tab) [m addItem:TsubasaMenuItem(@"Get files from this page…", @"square.and.arrow.down.on.square", ^{ [weak.host showPageFiles:tab]; })];
  [m addItem:TsubasaMenuItem(@"Resume everything", @"play.fill", ^{ [weak resumeAll]; })];
  [m addItem:TsubasaMenuItem(@"Try the failed ones again", @"arrow.clockwise", ^{ [weak retryAll]; })];
  [m addItem:NSMenuItem.separatorItem];
  [m addItem:TsubasaMenuItem(@"Open the downloads folder", @"folder", ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[TsubasaTheFlights() folderFor:@{}]]]; })];
  [m addItem:TsubasaMenuItem(@"Copy every address", @"link", ^{
       TsubasaHangar* me = weak;
       if (me) TsubasaDownloadsDo(@"copy", [me->_all valueForKey:@"id"]);
     })];
  [m addItem:NSMenuItem.separatorItem];
  [m addItem:TsubasaMenuItem(@"Clear the landed from the list", @"sparkles", ^{ [weak each:@[ @(TsubasaFlightLanded) ] do:@"remove"]; })];
  [m addItem:TsubasaMenuItem(@"Downloads settings…", @"gearshape", ^{
       id<TsubasaViewsHost> host = weak.host;
       [weak close];
       [host showSettings:7];
     })];
  return m;
}

- (void)each:(NSArray<NSNumber*>*)states do:(NSString*)what {
  NSMutableArray* items = [NSMutableArray array];
  for (NSDictionary* f in _all) {
    if ([states containsObject:@(State(f))]) [items addObject:f[@"id"]];
  }
  if (items.count) TsubasaDownloadsDo(what, items);
}
- (void)pauseAll {
  BOOL any = NO;
  for (NSDictionary* f in _all) any |= State(f) == TsubasaFlightFlying || State(f) == TsubasaFlightWaiting;
  if (any) [self each:@[ @(TsubasaFlightFlying), @(TsubasaFlightWaiting) ] do:@"pause"]; else [self resumeAll];
}
// Not those that were stopped as dangerous, are held back, or are over: what was cancelled is there too.
- (void)retryAll {
  NSMutableArray* items = [NSMutableArray array];
  for (NSDictionary* f in _all) {
    if (State(f) == TsubasaFlightFailed && !f[@"over"] && !Held(f) && ![f[@"why"] isEqual:@"danger"]) [items addObject:f[@"id"]];
  }
  if (items.count) TsubasaDownloadsDo(@"resume", items); else NSBeep();
}
- (void)resumeAll {
  [self each:@[ @(TsubasaFlightPaused) ] do:@"resume"];
}

- (void)kind:(NSString*)k {
  if ([_kinds containsObject:k]) [_kinds removeObject:k]; else [_kinds addObject:k];
  for (TsubasaControl* c in _kindChips) {
    const BOOL on = [_kinds containsObject:c.identifier];
    c.fill = on ? White(0.18) : nil;
    SetSymbol(c, TsubasaKindSymbol(c.identifier), on ? TsubasaKindColor(c.identifier) : White(0.55));
  }
  [self sifted];
}
// Others show: from the top, and nothing picked that isn't among them.
- (void)sifted {
  _linesKey = nil;
  [self refresh];
  NSSet* shown = [NSSet setWithArray:_lines];
  if (_picked.count && ![_picked.set isSubsetOfSet:shown]) {
    [_picked intersectSet:shown];
    [self refresh];
  }
  [_list.documentView scrollPoint:NSZeroPoint];
}

// --- Where everything goes ---

- (void)layout {
  NSView* v = self.view;
  if (!v) return;
  const CGFloat W = v.bounds.size.width, H = v.bounds.size.height;
  const CGFloat m = W < 760 ? 14 : 26;
  const CGFloat band = std::clamp<CGFloat>(round(H * 0.45), 220, 460);
  _sky.frame = v.bounds;
  _sky.ground = H - band;
  _title.frame = NSMakeRect(m + 6, 22, 320, 38);
  const CGFloat tools = _tools.frame.size.width;
  _sub.frame = NSMakeRect(m + 8, 60, std::max<CGFloat>(100, W - 2 * m - tools - 20), 19);
  _tools.frameOrigin = NSMakePoint(W - m - tools, 24);
  const CGFloat after = m + 6 + ceil(TsubasaTextWidth(_title)) + 20;
  _ribbon.frame = NSMakeRect(after, 28, std::clamp<CGFloat>(W - m - tools - after - 24, 0, 170), 27);
  _sky.topLeft = NSMakeSize(W < 760 ? W : m + 380, 84);
  _sky.topRight = NSMakeSize(tools + m, 70);
  const CGFloat w = std::min<CGFloat>(W - 2 * m, 1320);
  const NSRect sheet = NSMakeRect(round((W - w) / 2), band + 4, w, H - band - 4 - m);
  _sheet.frame = sheet;
  const BOOL side = w >= 860;
  const CGFloat sideW = side ? std::clamp<CGFloat>(w * 0.29, 290, 360) : 0, listW = w - sideW;
  _which.frameOrigin = NSMakePoint(14, 14);
  const CGFloat searchW = std::clamp<CGFloat>(listW * 0.26, 120, 220);
  _searchBack.frame = NSMakeRect(listW - 14 - searchW, 14, searchW, 30);
  _search.frame = NSMakeRect(listW - 14 - searchW + 13, 21, searchW - 24, 17);
  CGFloat x = NSMaxX(_which.frame) + 14;
  const BOOL chips = x + 7 * 31 < listW - 14 - searchW - 10;
  for (TsubasaControl* c in _kindChips) {
    c.hidden = !chips;
    c.frameOrigin = NSMakePoint(x, 14);
    x += 31;
  }
  _list.frame = NSMakeRect(8, 54, listW - 16, sheet.size.height - 54 - 8);
  _none.frame = NSMakeRect(20, 54 + (sheet.size.height - 54) * 0.36, listW - 40, 24);
  _noneMore.frame = NSMakeRect(20, NSMaxY(_none.frame) + 6, listW - 40, 18);
  _line.hidden = _sideScroll.hidden = !side;
  _line.frame = NSMakeRect(listW, 16, 1, sheet.size.height - 32);
  const NSRect s = NSMakeRect(listW + 1, 0, sideW - 1, sheet.size.height);
  if (!NSEqualRects(s, _sideScroll.frame)) {
    _sideScroll.frame = s;
    _sideKey = nil;
    [self tellSide];
  }
  [self layoutCard];
}

- (void)layoutCard {
  TsubasaCard* c = self.card;
  if (!c) return;
  const NSSize s = self.view.bounds.size;
  c.frame = self.view.bounds;
  const CGFloat w = std::min<CGFloat>(c.wide, s.width - 32), h = std::min<CGFloat>(c.tall, s.height - 32);
  c.glass.frame = NSMakeRect(round((s.width - w) / 2), round((s.height - h) * 0.42), w, h);
  c.body.frame = NSMakeRect(0, 0, w, h);
  if (c.fit) c.fit();
}

// --- What's in it ---

- (BOOL)fits:(NSDictionary*)f {
  const int s = State(f);
  switch (_which.selected) {
    case 1: if (s != TsubasaFlightFlying) return NO; break;
    case 2: if ((s != TsubasaFlightWaiting && s != TsubasaFlightPaused && s != TsubasaFlightFailed) || f[@"over"]) return NO; break;
    case 3: if (s != TsubasaFlightLanded) return NO; break;
    default: break;
  }
  NSString* k = Text(f[@"kind"]).length ? f[@"kind"] : @"other";
  if (_kinds.count && ![_kinds containsObject:k]) return NO;
  for (NSString* w in [_search.stringValue componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
    if (!w.length) continue;
    BOOL found = NO;
    for (NSString* key in @[ @"name", @"url", @"title", @"page", @"was" ]) {
      found |= [Text(f[key]) rangeOfString:w options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound;
    }
    if (!found) return NO;
  }
  return YES;
}

- (void)refresh {
  if (!self.view) return;
  _all = TsubasaDownloadItems();
  _byId = [NSMutableDictionary dictionaryWithCapacity:_all.count];
  for (NSDictionary* f in _all) _byId[f[@"id"]] = f;
  for (NSNumber* n in [self chosen]) {
    if (!_byId[n]) [_picked removeObject:n];
  }
  NSMutableArray<NSDictionary*>*air = [NSMutableArray array], *wire = [NSMutableArray array], *landed = [NSMutableArray array];
  double speed = TsubasaTheFlights().speed, left = 0;
  NSUInteger flying = 0, sitting = 0;
  for (NSDictionary* f in _all) {
    const int s = State(f);
    if (s == TsubasaFlightFlying) {
      ++flying;
      if (f[@"browser"]) speed += Number(f[@"speed"]);
      if (Number(f[@"left"]) > 0) left = std::max(left, Number(f[@"left"]));
    } else if (s != TsubasaFlightLanded && !f[@"over"]) {
      ++sitting;
    }
    if (![self fits:f]) continue;
    [(s == TsubasaFlightFlying ? air : s == TsubasaFlightLanded || f[@"over"] ? landed : wire) addObject:f];
  }
  // Those that wait, in the order they'll go.
  [wire sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    const int x = State(a) == TsubasaFlightWaiting ? 0 : 1, y = State(b) == TsubasaFlightWaiting ? 0 : 1;
    if (x != y) return x < y ? NSOrderedAscending : NSOrderedDescending;
    if (x) return NSOrderedSame;
    return Number(a[@"order"]) < Number(b[@"order"]) ? NSOrderedAscending : NSOrderedDescending;
  }];
  NSMutableArray* lines = [NSMutableArray array];
  auto group = [&](NSString* head, NSArray<NSDictionary*>* items) {
    if (!items.count) return;
    [lines addObject:head];
    [lines addObjectsFromArray:[items valueForKey:@"id"]];
  };
  group(@"In the air", air);
  group(@"On the wire", wire);
  NSDateFormatter* day = [[NSDateFormatter alloc] init];
  day.doesRelativeDateFormatting = YES;
  day.dateStyle = NSDateFormatterFullStyle;
  NSString* was = nil;
  for (NSDictionary* f in landed) {
    const double at = Number(f[@"landed"]);
    NSString* head = at < 1e6 ? @"Earlier" : [day stringFromDate:[NSDate dateWithTimeIntervalSince1970:at]];
    if (![head isEqualToString:was]) [lines addObject:was = head];
    [lines addObject:f[@"id"]];
  }
  NSString* key = [lines componentsJoinedByString:@"|"];
  _lines = lines;
  if (![key isEqualToString:_linesKey]) {
    _linesKey = key;
    NSMutableArray *kinds = [NSMutableArray array], *heights = [NSMutableArray array];
    for (id l in lines) {
      const BOOL head = [l isKindOfClass:NSString.class];
      [kinds addObject:head ? @"head" : @"row"];
      [heights addObject:head ? @34 : @64];
    }
    [_list setKinds:kinds heights:heights];
  } else {
    [_list refresh];
  }
  _none.hidden = _noneMore.hidden = lines.count > 0;
  if (!lines.count) {
    const BOOL looking = _search.stringValue.length || _kinds.count || _which.selected;
    _none.stringValue = looking ? @"Nothing like that" : @"Nothing has come down yet";
    _noneMore.stringValue = looking ? @"Another word, or All, may find it." : @"Paste a link with ⌘V, drop one here, or press + to send for something.";
  }
  // The sky, and what it says over it.
  NSMutableArray* birds = [NSMutableArray array];
  for (NSDictionary* f in _all) {
    if (State(f) != TsubasaFlightLanded && !f[@"over"]) [birds addObject:f];
  }
  _sky.picked = _picked.count == 1 ? _picked.firstObject.longLongValue : 0;
  [_sky setFlights:birds speed:speed];
  NSMutableArray* say = [NSMutableArray array];
  if (!TsubasaTheFlights().online && flying) {
    [say addObject:@"No connection. They go on by themselves when it’s back"];
  } else if (flying) {
    [say addObject:[NSString stringWithFormat:@"%lu in the air", (unsigned long)flying]];
    if (speed > 0) [say addObject:TsubasaSpeed(speed)];
    if (left > 0) [say addObject:TsubasaTimeLeft(left)];
  } else if (sitting) {
    [say addObject:@"Nothing in the air"];
  } else {
    [say addObject:@"A quiet sky. Paste a link and it takes off"];
  }
  if (sitting) [say addObject:[NSString stringWithFormat:@"%lu on the wire", (unsigned long)sitting]];
  if (const int what = TsubasaDownloadsWhenDone()) [say addObject:what == 1 ? @"then the Mac sleeps" : @"then Tsubasa quits"];
  NSString* sub = [say componentsJoinedByString:@"  ·  "];
  if (![_sub.stringValue isEqualToString:sub]) _sub.stringValue = sub;
  _ribbon.speeds = flying ? TsubasaTheFlights().speeds : @[];
  _ribbon.hidden = !flying || _ribbon.frame.size.width < 60;
  BOOL any = NO, stopped = NO;
  for (NSDictionary* f in _all) {
    any |= State(f) == TsubasaFlightFlying || State(f) == TsubasaFlightWaiting;
    stopped |= State(f) == TsubasaFlightPaused;
  }
  SetSymbol(_pauseAll, any || !stopped ? @"pause.fill" : @"play.fill", White(any || stopped ? 0.92 : 0.35));
  _pauseAll.toolTip = any || !stopped ? @"Pause everything" : @"Resume everything";
  const BOOL slow = Number(TsubasaDownloadsSetting(@"limit")) > 0 || [TsubasaDownloadsSetting(@"hours") boolValue];
  SetSymbol(_speed, @"tortoise", slow ? Amber() : White(0.92));
  SetSymbol(_whenDone, @"moon.zzz", TsubasaDownloadsWhenDone() ? Amber() : White(0.92));
  [self tellSide];
}

- (NSView*)make:(NSString*)kind {
  if ([kind isEqualToString:@"head"]) return [[TsubasaListHead alloc] initWithFrame:NSZeroRect];
  __weak TsubasaHangar* weak = self;
  TsubasaDownloadRow* row = [[TsubasaDownloadRow alloc] initSmall:NO];
  __weak TsubasaDownloadRow* weakRow = row;
  row.onPress = ^(long long item, NSEvent* event) { [weak press:item event:event]; };
  row.group = ^NSArray<NSNumber*>*(long long item) {
    TsubasaHangar* me = weak;
    return me && [me->_picked containsObject:@(item)] ? [me chosen] : @[ @(item) ];
  };
  row.menuProvider = ^NSMenu* { return [weak menuFor:weakRow.item]; };
  return row;
}
- (void)fill:(NSView*)view line:(NSUInteger)i {
  if (i >= _lines.count) return;
  if ([view isKindOfClass:TsubasaListHead.class]) {
    ((TsubasaListHead*)view).words.stringValue = Text(_lines[i]);
    return;
  }
  TsubasaDownloadRow* row = (TsubasaDownloadRow*)view;
  [row show:_byId[_lines[i]]];
  const BOOL picked = [_picked containsObject:_lines[i]];
  if (picked != row.picked) row.picked = picked;
}

// --- Picking ---

// Those picked, as they are now (the set's own array follows it as it changes).
- (NSArray<NSNumber*>*)chosen {
  return [_picked.array copy];
}

- (NSArray<NSNumber*>*)shown {
  return [_lines filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id l, NSDictionary*) { return [l isKindOfClass:NSNumber.class]; }]];
}
- (void)pick:(long long)item {
  [_picked removeAllObjects];
  [_picked addObject:@(item)];
  _anchor = item;
}
- (void)press:(long long)item event:(NSEvent*)event {
  [self.view.window makeFirstResponder:self.view];
  if (event.clickCount == 2) {
    NSDictionary* f = _byId[@(item)];
    TsubasaDownloadsDo(State(f) == TsubasaFlightLanded ? @"open" : State(f) == TsubasaFlightFlying ? @"pause" : @"resume", @[ @(item) ]);
    return;
  }
  NSNumber* n = @(item);
  if (event.modifierFlags & NSEventModifierFlagCommand) {
    if ([_picked containsObject:n]) [_picked removeObject:n]; else [_picked addObject:n];
    _anchor = item;
  } else if ((event.modifierFlags & NSEventModifierFlagShift) && _anchor) {
    NSArray* shown = [self shown];
    const NSUInteger a = [shown indexOfObject:@(_anchor)], b = [shown indexOfObject:n];
    if (a != NSNotFound && b != NSNotFound) {
      [_picked removeAllObjects];
      [_picked addObjectsFromArray:[shown subarrayWithRange:NSMakeRange(std::min(a, b), std::max(a, b) - std::min(a, b) + 1)]];
    }
  } else if (!([_picked containsObject:n] && _picked.count > 1)) {
    [self pick:item];
  }
  [self refresh];
}
- (NSMenu*)menuFor:(long long)item {
  if (![_picked containsObject:@(item)]) {
    [self pick:item];
    [self refresh];
  }
  __weak TsubasaHangar* weak = self;
  return TsubasaDownloadMenu([self chosen], ^(NSString* what, NSArray* items) { [weak ask:what items:items]; });
}
- (void)reveal:(long long)item {
  const NSUInteger i = [_lines indexOfObject:@(item)];
  if (i != NSNotFound) [_list reveal:i];
}
- (void)step:(int)by grow:(BOOL)grow {
  NSArray<NSNumber*>* shown = [self shown];
  if (!shown.count) return;
  NSNumber* last = _picked.lastObject;
  const NSUInteger at = last ? [shown indexOfObject:last] : NSNotFound;
  const NSInteger to = at == NSNotFound ? (by > 0 ? 0 : static_cast<NSInteger>(shown.count) - 1) : std::clamp<NSInteger>(static_cast<NSInteger>(at) + by, 0, static_cast<NSInteger>(shown.count) - 1);
  NSNumber* n = shown[static_cast<NSUInteger>(to)];
  if (grow) {
    [_picked removeObject:n];
    [_picked addObject:n];
  } else {
    [self pick:n.longLongValue];
  }
  [self refresh];
  [self reveal:n.longLongValue];
  [self lookAgain];
}

// --- Quick Look ---

- (void)look {
  if (![self previewable].count) return NSBeep();
  if (!NSClassFromString(@"QLPreviewPanel")) [[NSBundle bundleWithPath:@"/System/Library/Frameworks/Quartz.framework/Frameworks/QuickLookUI.framework"] load];
  Class c = NSClassFromString(@"QLPreviewPanel");
  NSPanel* p = [c valueForKey:@"sharedPreviewPanel"];
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    fprintf(stderr, "tsubasa: look %s\n", Text([self previewable].firstObject[@"name"]).UTF8String);
    return;
  }
  if (p.visible) [p orderOut:nil]; else [p makeKeyAndOrderFront:nil];
}
- (void)lookAgain {
  Class c = NSClassFromString(@"QLPreviewPanel");
  if (!c || ![[c valueForKey:@"sharedPreviewPanelExists"] boolValue]) return;
  id p = [c valueForKey:@"sharedPreviewPanel"];
  if ([p isVisible]) [p performSelector:@selector(reloadData)];
}
- (NSArray<NSDictionary*>*)previewable {
  NSMutableArray* a = [NSMutableArray array];
  for (NSNumber* n in _picked) {
    if (There(_byId[n]) && State(_byId[n]) == TsubasaFlightLanded) [a addObject:_byId[n]];
  }
  return a;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(id)panel {
  return static_cast<NSInteger>([self previewable].count);
}
- (id)previewPanel:(id)panel previewItemAtIndex:(NSInteger)i {
  NSArray* a = [self previewable];
  return i < static_cast<NSInteger>(a.count) ? [NSURL fileURLWithPath:a[static_cast<NSUInteger>(i)][@"path"]] : nil;
}
- (BOOL)previewPanel:(id)panel handleEvent:(NSEvent*)event {
  if (event.type != NSEventTypeKeyDown || (event.keyCode != 125 && event.keyCode != 126)) return NO;
  [self step:event.keyCode == 125 ? 1 : -1 grow:NO];
  return YES;
}

// --- Beside the list: the one picked, or the logbook ---

- (void)fact:(NSString*)label say:(NSString* (^)(void))say y:(CGFloat*)y {
  const CGFloat W = _side.frame.size.width;
  NSTextField* l = Words(label, 11.5, NSFontWeightRegular, White(0.5));
  l.frame = NSMakeRect(20, *y, 92, 16);
  NSTextField* v = Words(@"", 12, NSFontWeightMedium, White(0.92));
  v.selectable = YES;
  v.lineBreakMode = NSLineBreakByTruncatingMiddle;
  v.frame = NSMakeRect(112, *y, W - 112 - 18, 16);
  [_side addSubview:l];
  [_side addSubview:v];
  void (^tell)(void) = ^{
    NSString* s = say() ?: @"";
    if (![v.stringValue isEqualToString:s]) {
      v.stringValue = s;
      v.toolTip = s.length > 28 ? s : nil;
    }
  };
  tell();
  [_live addObject:tell];
  *y += 23;
}

// How many picked are in each state, and how big they are.
- (NSString*)pickedAre {
  NSUInteger n[8] = {};
  double bytes = 0;
  for (NSNumber* p in _picked) {
    ++n[std::clamp<NSInteger>(State(_byId[p]), 0, 7)];
    bytes += std::max(0.0, Number(_byId[p][@"size"]));
  }
  return [NSString stringWithFormat:@"%lu,%lu,%lu,%lu,%lu,%.0f", (unsigned long)n[0], (unsigned long)n[1], (unsigned long)n[2], (unsigned long)n[3], (unsigned long)n[4], bytes];
}

- (void)tellSide {
  if (_sideScroll.hidden) return;
  NSDictionary* f = _picked.count == 1 ? _byId[_picked.firstObject] : nil;
  NSString* key = f ? [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%@|%@", f[@"id"], f[@"state"], f[@"name"], f[@"sum"], f[@"sumOk"], f[@"why"], f[@"mirrors"]]
                    : [NSString stringWithFormat:@"%lu|%@|%lu", (unsigned long)_picked.count, [self pickedAre], (unsigned long)[[_all valueForKey:@"state"] indexesOfObjectsPassingTest:^BOOL(NSNumber* s, NSUInteger, BOOL*) { return s.intValue == TsubasaFlightLanded; }].count];
  if ([key isEqualToString:_sideKey]) {
    for (void (^tell)(void) in _live) tell();
    return;
  }
  _sideKey = key;
  [_live removeAllObjects];
  for (NSView* v in [_side.subviews copy]) [v removeFromSuperview];
  const CGFloat W = _sideScroll.contentSize.width;
  _side.frameSize = NSMakeSize(W, 10);
  const CGFloat h = f ? [self about:f] : _picked.count > 1 ? [self aboutMany] : [self logbook];
  _side.frameSize = NSMakeSize(W, std::max(h, _sideScroll.contentSize.height));
}

- (CGFloat)buttons:(NSArray<TsubasaControl*>*)all y:(CGFloat)y {
  const CGFloat W = _side.frame.size.width;
  CGFloat x = 18;
  for (TsubasaControl* c in all) {
    if (x > 18 && x + c.frame.size.width > W - 14) {
      x = 18;
      y += 37;
    }
    c.frameOrigin = NSMakePoint(x, y);
    x += c.frame.size.width + 7;
    [_side addSubview:c];
  }
  return y + 30;
}

- (CGFloat)about:(NSDictionary*)first {
  __weak TsubasaHangar* weak = self;
  const long long item = Whole(first[@"id"]);
  NSArray* me = @[ @(item) ];
  NSDictionary* (^now)(void) = ^NSDictionary* {
    TsubasaHangar* h = weak;
    return h ? h->_byId[@(item)] : nil;
  };
  const CGFloat W = _side.frame.size.width;
  const int state = State(first);
  CGFloat y = 18;
  NSString* kind = Text(first[@"kind"]);
  // Its picture; one still coming has its slices instead.
  if (state == TsubasaFlightLanded) {
    NSImageView* i = [[NSImageView alloc] initWithFrame:NSMakeRect(18, y, W - 36, 150)];
    i.imageScaling = NSImageScaleProportionallyUpOrDown;
    i.wantsLayer = YES;
    i.layer.cornerRadius = 12;
    i.layer.masksToBounds = YES;
    i.layer.backgroundColor = White(0.05).CGColor;
    __weak NSImageView* weakImage = i;
    i.image = Thumb(first, ^{ weakImage.image = Thumb(now(), nil); });
    [_side addSubview:i];
    y += 164;
  } else {
    TsubasaFeatherBar* big = [[TsubasaFeatherBar alloc] initWithFrame:NSMakeRect(20, y + 4, W - 40, 22)];
    big.slices = 40;
    [_side addSubview:big];
    NSTextField* pct = TsubasaLabel(@"", Rounded(26, NSFontWeightBold), NSColor.whiteColor);
    pct.frame = NSMakeRect(18, y + 34, 140, 32);
    [_side addSubview:pct];
    NSTextField* how = Words(@"", 12, NSFontWeightMedium, White(0.7));
    how.alignment = NSTextAlignmentRight;
    how.frame = NSMakeRect(120, y + 45, W - 140, 16);
    [_side addSubview:how];
    void (^tell)(void) = ^{
      NSDictionary* f = now();
      [big show:f];
      pct.stringValue = Number(f[@"size"]) > 0 ? [NSString stringWithFormat:@"%d%%", static_cast<int>(Done(f) * 100)] : Number(f[@"got"]) > 0 ? TsubasaBytes(Number(f[@"got"])) : @"Not begun";
      how.stringValue = State(f) == TsubasaFlightFlying ? TsubasaSpeed(Number(f[@"speed"])) : @"";
    };
    tell();
    [_live addObject:tell];
    y += 78;
  }
  NSTextField* name = Words(Text(first[@"name"]), 15, NSFontWeightSemibold, NSColor.whiteColor);
  name.maximumNumberOfLines = 3;
  name.lineBreakMode = NSLineBreakByCharWrapping;
  name.selectable = YES;
  const CGFloat nh = std::min<CGFloat>(60, ceil([name.cell cellSizeForBounds:NSMakeRect(0, 0, W - 36, 400)].height));
  name.frame = NSMakeRect(18, y, W - 36, nh);
  [_side addSubview:name];
  y += nh + 8;
  if (state == TsubasaFlightFailed) {
    NSTextField* why = [NSTextField wrappingLabelWithString:Text(first[@"error"])];
    why.font = TsubasaFont(12, NSFontWeightRegular);
    why.textColor = Red();
    const CGFloat h = ceil([why.cell cellSizeForBounds:NSMakeRect(0, 0, W - 36, 400)].height);
    why.frame = NSMakeRect(18, y, W - 36, h);
    [_side addSubview:why];
    y += h + 10;
  }
  auto does = ^TsubasaControl*(NSString* words, NSString* symbol, BOOL strong, NSString* what) {
    return WordButton(words, symbol, strong, ^(TsubasaControl*) { TsubasaDownloadsDo(what, me); });
  };
  auto asks = ^TsubasaControl*(NSString* words, NSString* symbol, BOOL strong, NSString* what) {
    return WordButton(words, symbol, strong, ^(TsubasaControl*) { [weak ask:what items:me]; });
  };
  const BOOL theirs = first[@"browser"] != nil;
  NSMutableArray<TsubasaControl*>* b = [NSMutableArray array];
  if (state == TsubasaFlightLanded) {
    if (There(first)) {
      [b addObject:does(@"Open", nil, YES, @"open")];
      [b addObject:does(@"Show", @"folder", NO, @"show")];
      [b addObject:WordButton(@"Look", @"eye", NO, ^(TsubasaControl*) { [weak look]; })];
    } else {
      [b addObject:does(@"Download again", @"arrow.clockwise", YES, @"again")];
    }
  } else if (state == TsubasaFlightFlying) {
    [b addObject:does(@"Pause", @"pause.fill", YES, @"pause")];
    if (!theirs) [b addObject:asks(@"Limit", @"tortoise", NO, @"limit")];
  } else if (state == TsubasaFlightWaiting) {
    [b addObject:does(@"Start now", @"bolt.fill", YES, @"now")];
    [b addObject:asks(@"Later", @"clock", NO, @"at")];
  } else if (state == TsubasaFlightPaused) {
    [b addObject:does(@"Resume", @"play.fill", YES, @"resume")];
  } else if (Held(first)) {
    [b addObject:does(@"Keep it", @"checkmark.shield", NO, @"dare")];
    [b addObject:does(@"Throw it away", nil, YES, @"remove")];
  } else {
    NSString* why = Text(first[@"why"]);
    if ([why isEqualToString:@"login"]) [b addObject:asks(@"Sign in…", @"key", YES, @"login")];
    else if ([why isEqualToString:@"gone"]) [b addObject:asks(@"New address…", @"link", YES, @"url")];
    else if ([why isEqualToString:@"sum"] || [why isEqualToString:@"changed"]) [b addObject:does(@"Get it again", @"arrow.clockwise", YES, @"again")];
    if (![why isEqualToString:@"sum"] && ![why isEqualToString:@"changed"]) {
      [b addObject:does([why isEqualToString:@"danger"] ? @"Get it anyway" : @"Try again", @"arrow.clockwise", !b.count && ![why isEqualToString:@"danger"], [why isEqualToString:@"danger"] ? @"dare" : @"resume")];
    }
    if ([why isEqualToString:@"sum"]) [b addObject:WordButton(@"Keep it", nil, NO, ^(TsubasaControl*) { [TsubasaTheFlights() keepAnyway:item]; })];
  }
  [b addObject:WordButton(@"More", nil, NO, ^(TsubasaControl* c) { PopUp([weak menuFor:item], c); })];
  y = [self buttons:b y:y + 4] + 20;

  NSString *page = Text(first[@"page"]), *title = Text(first[@"title"]);
  [self fact:@"From" say:^{ return HostOf(Text(now()[@"url"])); } y:&y];
  if (page.length || title.length) [self fact:@"Found on" say:^{ return title.length ? title : HostOf(page); } y:&y];
  [self fact:@"Size" say:^{
    NSDictionary* f = now();
    const double size = Number(f[@"size"]);
    if (size < 0) return Number(f[@"got"]) > 0 ? @"Its server doesn’t say" : @"Not known yet";
    return State(f) == TsubasaFlightLanded ? TsubasaBytes(size) : [NSString stringWithFormat:@"%@ of %@", TsubasaBytes(Number(f[@"got"])), TsubasaBytes(size)];
  } y:&y];
  if (state == TsubasaFlightLanded) {
    if (Number(first[@"landed"]) > 1e6) [self fact:@"Landed" say:^{ return TsubasaMemoryWhen(Number(now()[@"landed"])); } y:&y];
    if (Number(first[@"spent"]) >= 1) {
      [self fact:@"Took" say:^{
        const double s = Number(now()[@"spent"]);
        NSString* t = s < 60 ? [NSString stringWithFormat:@"%.0f s", s] : s < 3600 ? [NSString stringWithFormat:@"%d min %d s", static_cast<int>(s / 60), static_cast<int>(s) % 60] : [NSString stringWithFormat:@"%d h %d min", static_cast<int>(s / 3600), static_cast<int>(s / 60) % 60];
        return [NSString stringWithFormat:@"%@, at %@", t, TsubasaSpeed(Number(now()[@"size"]) / s)];
      } y:&y];
    }
    if (Text(first[@"path"]).length) [self fact:@"In" say:^{ return Text(now()[@"path"]).stringByDeletingLastPathComponent.stringByAbbreviatingWithTildeInPath; } y:&y];
    if (Text(first[@"was"]).length) [self fact:@"Was called" say:^{ return Text(now()[@"was"]); } y:&y];
  } else {
    if (state == TsubasaFlightFlying || Text(first[@"note"]).length) [self fact:state == TsubasaFlightFlying ? @"Left" : @"Now" say:^{
      NSString* t = [TsubasaTimeLeft(Number(now()[@"left"])) stringByReplacingOccurrencesOfString:@" left" withString:@""];
      return t.length ? t : Text(now()[@"note"]).length ? Text(now()[@"note"]) : @"–";
    } y:&y];
    if (state == TsubasaFlightFlying && !theirs) [self fact:@"Connections" say:^{
      const long long n = Whole(now()[@"flying"]);
      return Number(now()[@"size"]) > 0 && now()[@"ranges"] && ![now()[@"ranges"] boolValue] ? @"1: its server sends it only whole" : [NSString stringWithFormat:@"%lld", n];
    } y:&y];
    if (Number(first[@"limit"])) [self fact:@"Held to" say:^{ return TsubasaSpeed(Number(now()[@"limit"])); } y:&y];
    if (!theirs) [self fact:@"Goes to" say:^{ return [TsubasaTheFlights() folderFor:now() ?: @{}].stringByAbbreviatingWithTildeInPath; } y:&y];
    if ([first[@"mirrors"] count]) [self fact:@"Mirrors" say:^{ return [NSString stringWithFormat:@"%lu", (unsigned long)[now()[@"mirrors"] count]]; } y:&y];
  }
  if (Number(first[@"size"]) > 0) [self fact:@"Flies as" say:^{ return TsubasaDownloadSpecies(Number(now()[@"size"])); } y:&y];
  // Its checksum: the one it was promised, or its own to compare.
  if (!theirs) {
    NSArray* sum = [first[@"sum"] isKindOfClass:NSArray.class] ? first[@"sum"] : nil;
    if (sum.count == 2) {
      [self fact:[Text(sum[0]) uppercaseString] say:^{
        NSNumber* ok = now()[@"sumOk"];
        return ok ? (ok.boolValue ? @"✓ matches what it should be" : @"✗ isn’t what it should be") : @"checked when it lands";
      } y:&y];
    } else if (state == TsubasaFlightLanded && There(first)) {
      y += 6;
      TsubasaControl* c = WordButton(@"Its SHA-256…", @"number", NO, nil);
      c.action = ^(TsubasaControl* me2) {
        __weak TsubasaControl* button = me2;
        if ([me2.identifier length]) {
          [NSPasteboard.generalPasteboard clearContents];
          [NSPasteboard.generalPasteboard setString:me2.identifier forType:NSPasteboardTypeString];
          Say(me2, @"Copied");
          return;
        }
        Say(me2, @"Reading it…");
        [TsubasaTheFlights() sum:@"sha256" of:item done:^(NSString* hex) {
          if (!hex) return Say(button, @"It can’t be read");
          button.identifier = hex;
          button.toolTip = [hex stringByAppendingString:@"\nClick to copy it"];
          Say(button, [NSString stringWithFormat:@"%@…%@", [hex substringToIndex:10], [hex substringFromIndex:54]]);
        }];
      };
      y = [self buttons:@[ c ] y:y] + 8;
    }
  }
  (void)kind;
  return y + 16;
}

- (CGFloat)aboutMany {
  __weak TsubasaHangar* weak = self;
  // Only what does something to one of them.
  double bytes = 0;
  BOOL unknown = NO, moving = NO, still = NO, here = NO;
  for (NSNumber* n in _picked) {
    NSDictionary* f = _byId[n];
    const double size = Number(f[@"size"]);
    const NSInteger state = State(f);
    bytes += std::max(0.0, size);
    unknown |= size <= 0;
    moving |= state == TsubasaFlightFlying || state == TsubasaFlightWaiting;
    still |= state == TsubasaFlightPaused || state == TsubasaFlightFailed;
    here |= state == TsubasaFlightLanded && There(f);
  }
  NSString* together = bytes <= 0 ? @"Their sizes aren’t known yet" : [TsubasaBytes(bytes) stringByAppendingString:unknown ? @" together, and some not known yet" : @" together"];
  CGFloat y = 26;
  NSTextField* t = TsubasaLabel([NSString stringWithFormat:@"%lu picked", (unsigned long)_picked.count], Rounded(22, NSFontWeightBold), NSColor.whiteColor);
  t.frame = NSMakeRect(18, y, _side.frame.size.width - 36, 28);
  [_side addSubview:t];
  NSTextField* s = Words(together, 13, NSFontWeightRegular, White(0.65));
  s.frame = NSMakeRect(18, y + 32, _side.frame.size.width - 36, 18);
  [_side addSubview:s];
  y += 66;
  auto does = ^TsubasaControl*(NSString* words, NSString* symbol, NSString* what) {
    return WordButton(words, symbol, NO, ^(TsubasaControl*) {
      TsubasaHangar* me = weak;
      if (me) TsubasaDownloadsDo(what, [me chosen]);
    });
  };
  NSMutableArray* all = [NSMutableArray array];
  if (moving) [all addObject:does(@"Pause", @"pause.fill", @"pause")];
  if (still) [all addObject:does(@"Resume", @"play.fill", @"resume")];
  if (here) [all addObject:does(@"Show", @"folder", @"show")];
  [all addObject:does(@"Copy addresses", @"link", @"copy")];
  [all addObject:does(@"Remove", @"minus.circle", @"remove")];
  return [self buttons:all y:y] + 20;
}

// How far they've flown, all together: a kilometre a megabyte.
- (CGFloat)logbook {
  const CGFloat W = _side.frame.size.width;
  NSDictionary* log = TsubasaDownloadsLog();
  const double bytes = Number(log[@"bytes"]), km = bytes / 1e6;
  CGFloat y = 24;
  NSTextField* head = Words(@"Logbook", 11.5, NSFontWeightSemibold, White(0.5));
  head.frame = NSMakeRect(20, y, W - 40, 16);
  [_side addSubview:head];
  y += 22;
  if (!Number(log[@"files"])) {
    NSTextField* t = [NSTextField wrappingLabelWithString:@"What has landed is counted here.\n\nEach file is a bird, and its wing’s feathers are the file’s slices: they fill as they arrive. The faster it comes, the harder it beats."];
    t.font = TsubasaFont(12.5, NSFontWeightRegular);
    t.textColor = White(0.65);
    const CGFloat h = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, W - 40, 600)].height);
    t.frame = NSMakeRect(20, y + 4, W - 40, h);
    [_side addSubview:t];
    return y + h + 24;
  }
  NSNumberFormatter* n = [[NSNumberFormatter alloc] init];
  n.numberStyle = NSNumberFormatterDecimalStyle;
  n.maximumFractionDigits = km < 10 ? 1 : 0;
  NSTextField* far = TsubasaLabel([[n stringFromNumber:@(km)] stringByAppendingString:@" km"], Rounded(34, NSFontWeightBold), NSColor.whiteColor);
  far.frame = NSMakeRect(18, y, W - 36, 42);
  [_side addSubview:far];
  y += 44;
  // What birds do.
  struct { double km; NSString* like; } flights[] = {
      {10, @"flown, at a km a megabyte. Most house sparrows settle nearer than that to where they hatched."},
      {300, @"flown, at a km a megabyte. On its way to Africa a swallow does 300 in a day."},
      {2000, @"flown, at a km a megabyte: a few days of a swallow’s way to Africa."},
      {11000, @"flown, at a km a megabyte: well along a swallow’s way to the Cape."},
      {40000, @"flown, at a km a megabyte. A bar-tailed godwit has done 13,500 without landing once."},
      {90000, @"flown, at a km a megabyte: more than once round the Earth."},
      {1e18, @"flown, at a km a megabyte. An Arctic tern does 90,000 in a year, from pole to pole and back."},
  };
  NSString* like = @"";
  for (auto& f : flights) {
    if (km < f.km) {
      like = f.like;
      break;
    }
  }
  NSTextField* t = [NSTextField wrappingLabelWithString:like];
  t.font = TsubasaFont(12.5, NSFontWeightRegular);
  t.textColor = White(0.65);
  const CGFloat h = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, W - 40, 400)].height);
  t.frame = NSMakeRect(20, y, W - 40, h);
  [_side addSubview:t];
  y += h + 20;
  // By kind, one bar.
  NSDictionary<NSString*, NSNumber*>* kinds = log[@"kinds"];
  NSArray<NSString*>* order = [kinds keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber* a, NSNumber* b) { return [b compare:a]; }];
  NSView* bar = [[NSView alloc] initWithFrame:NSMakeRect(20, y, W - 40, 8)];
  bar.wantsLayer = YES;
  bar.layer.cornerRadius = 4;
  bar.layer.masksToBounds = YES;
  bar.layer.backgroundColor = White(0.08).CGColor;
  [_side addSubview:bar];
  CGFloat x = 0;
  y += 20;
  NSDictionary* names = @{@"picture" : @"Pictures", @"film" : @"Films", @"music" : @"Music", @"paper" : @"Documents", @"archive" : @"Archives", @"app" : @"Apps", @"other" : @"Everything else"};
  for (NSString* k in order) {
    if (bytes <= 0 || kinds[k].doubleValue <= 0) continue;
    CALayer* part = [CALayer layer];
    part.backgroundColor = TsubasaKindColor(k).CGColor;
    const CGFloat w = (W - 40) * kinds[k].doubleValue / bytes;
    part.frame = CGRectMake(x, 0, std::max<CGFloat>(1, w - 1), 8);
    x += w;
    [bar.layer addSublayer:part];
    NSView* dot = [[NSView alloc] initWithFrame:NSMakeRect(20, y + 5, 7, 7)];
    dot.wantsLayer = YES;
    dot.layer.cornerRadius = 3.5;
    dot.layer.backgroundColor = TsubasaKindColor(k).CGColor;
    [_side addSubview:dot];
    NSTextField* l = Words(names[k], 12, NSFontWeightRegular, White(0.75));
    l.frame = NSMakeRect(35, y, 130, 16);
    [_side addSubview:l];
    NSTextField* v = Words(TsubasaBytes(kinds[k].doubleValue), 12, NSFontWeightMedium, White(0.92));
    v.alignment = NSTextAlignmentRight;
    v.frame = NSMakeRect(W - 130, y, 110, 16);
    [_side addSubview:v];
    y += 22;
  }
  y += 12;
  [self fact:@"Landed" say:^{ return Count(static_cast<NSUInteger>(Number(log[@"files"])), @"file", @"files"); } y:&y];
  if (Number(log[@"best"]) > 0) [self fact:@"Fastest" say:^{ return TsubasaSpeed(Number(log[@"best"])); } y:&y];
  return y + 14;
}

// --- Cards ---

- (TsubasaCard*)cardWide:(CGFloat)w tall:(CGFloat)h title:(NSString*)title {
  [self closeCard];
  TsubasaCard* c = [[TsubasaCard alloc] initWithFrame:self.view.bounds];
  c.wide = w;
  c.tall = h;
  TsubasaControl* veil = [[TsubasaControl alloc] initWithFrame:c.bounds];
  veil.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  veil.cornerRadius = 0;
  veil.pressScale = 1;
  veil.fill = [NSColor colorWithSRGBRed:0.02 green:0.04 blue:0.12 alpha:0.42];
  __weak TsubasaHangar* weak = self;
  veil.action = ^(TsubasaControl*) { [weak closeCard]; };
  veil.accessibilityLabel = @"Close the card";
  [c addSubview:veil];
  c.glass = TsubasaMakeGlass(24, YES);
  TsubasaShadeGlass(c.glass, 24);
  [c addSubview:c.glass];
  // Under everything in it: a click between its controls isn't one on the veil.
  c.body = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
  [TsubasaGlassContent(c.glass) addSubview:c.body];
  NSTextField* t = TsubasaLabel(title, Rounded(19, NSFontWeightBold), NSColor.whiteColor);
  t.frame = NSMakeRect(24, 20, w - 48, 26);
  [c.body addSubview:t];
  self.card = c;
  [self.view addSubview:c];
  c.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* a) {
    a.duration = 0.16;
    c.animator.alphaValue = 1;
  }];
  return c;
}
- (void)closeCard {
  TsubasaCard* c = self.card;
  if (!c) return;
  self.card = nil;
  c.go = nil;
  c.fit = nil;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* a) {
    a.duration = 0.12;
    c.animator.alphaValue = 0;
  } completionHandler:^{
    [c removeFromSuperview];
  }];
  [self.view.window makeFirstResponder:self.view];
}
- (NSTextField*)field:(NSString*)hint frame:(NSRect)r in:(NSView*)in {
  NSView* back = [[NSView alloc] initWithFrame:r];
  back.wantsLayer = YES;
  back.layer.cornerRadius = 9;
  back.layer.backgroundColor = White(0.10).CGColor;
  [in addSubview:back];
  NSTextField* f = [[NSTextField alloc] initWithFrame:NSMakeRect(r.origin.x + 10, r.origin.y + (r.size.height - 18) / 2, r.size.width - 20, 18)];
  f.bordered = NO;
  f.drawsBackground = NO;
  f.focusRingType = NSFocusRingTypeNone;
  f.font = TsubasaFont(13, NSFontWeightRegular);
  f.textColor = NSColor.whiteColor;
  f.placeholderAttributedString = [[NSAttributedString alloc] initWithString:hint attributes:@{NSForegroundColorAttributeName : White(0.42), NSFontAttributeName : f.font}];
  f.cell.scrollable = YES;
  f.cell.usesSingleLineMode = YES;
  f.cell.lineBreakMode = NSLineBreakByTruncatingTail;
  [in addSubview:f];
  return f;
}

// New ones: links, or anything with links in it.
- (void)add:(NSString*)text {
  if (!text.length) {
    // What was copied, if it's a link.
    NSString* copied = Dropped(NSPasteboard.generalPasteboard);
    if (copied.length < 20000 && Links(copied).count && ![self has:Links(copied)]) text = copied;
  }
  const CGFloat W = 600;
  TsubasaCard* card = [self cardWide:W tall:452 title:@"Add downloads"];
  NSView* in = card.body;
  __weak TsubasaHangar* weak = self;
  NSTextField* about = Words(@"Links, or any text with links in it. A pattern makes many: photo[001-120].jpg, {small,large}.png", 12, NSFontWeightRegular, White(0.6));
  about.frame = NSMakeRect(24, 48, W - 48, 16);
  [in addSubview:about];
  NSView* back = [[NSView alloc] initWithFrame:NSMakeRect(22, 74, W - 44, 112)];
  back.wantsLayer = YES;
  back.layer.cornerRadius = 12;
  back.layer.backgroundColor = White(0.09).CGColor;
  [in addSubview:back];
  NSScrollView* scroll = [NSTextView scrollableTextView];
  scroll.frame = NSInsetRect(back.frame, 6, 6);
  scroll.drawsBackground = NO;
  scroll.scrollerStyle = NSScrollerStyleOverlay;
  NSTextView* words = scroll.documentView;
  words.drawsBackground = NO;
  words.richText = NO;
  words.font = TsubasaMono(12, NSFontWeightRegular);
  words.textColor = White(0.95);
  words.insertionPointColor = NSColor.whiteColor;
  words.automaticQuoteSubstitutionEnabled = words.automaticDashSubstitutionEnabled = words.automaticTextReplacementEnabled = words.automaticSpellingCorrectionEnabled = NO;
  words.continuousSpellCheckingEnabled = NO;
  words.delegate = self;
  words.string = text ?: @"";
  words.accessibilityLabel = @"Links";
  [in addSubview:scroll];

  NSTextField* found = Words(@"", 13, NSFontWeightSemibold, White(0.95));
  found.frame = NSMakeRect(24, 198, W - 48, 18);
  [in addSubview:found];
  NSMutableArray<NSTextField*>* names = [NSMutableArray array];
  for (int i = 0; i < 3; ++i) {
    NSTextField* l = Words(@"", 12, NSFontWeightRegular, White(0.62));
    l.lineBreakMode = NSLineBreakByTruncatingMiddle;
    l.frame = NSMakeRect(24, 219 + i * 18, W - 48, 16);
    [in addSubview:l];
    [names addObject:l];
  }
  // How they go: each a menu, and all of it left as usual unless touched.
  NSMutableDictionary* how = [NSMutableDictionary dictionary];
  NSTextField* called = [self field:@"Name (as its server says)" frame:NSMakeRect(22, 284, (W - 54) / 2, 32) in:in];
  NSTextField* sum = [self field:@"Checksum (none)" frame:NSMakeRect(22 + (W - 54) / 2 + 10, 284, (W - 54) / 2, 32) in:in];
  TsubasaControl* folder = WordButton(@"To the usual folder", @"folder", NO, nil);
  TsubasaControl* when = WordButton(@"In turn", @"clock", NO, nil);
  TsubasaControl* wings = WordButton([NSString stringWithFormat:@"%@ connections", TsubasaDownloadsSetting(@"wings")], @"point.3.connected.trianglepath.dotted", NO, nil);
  TsubasaControl* limit = WordButton(@"Full speed", @"hare", NO, nil);
  NSArray<TsubasaControl*>* choices = @[ folder, when, wings, limit ];
  void (^line)(void) = ^{
    CGFloat x = 22;
    for (TsubasaControl* c in choices) {
      c.frameOrigin = NSMakePoint(x, 328);
      x += c.frame.size.width + 8;
    }
  };
  for (TsubasaControl* c in choices) [in addSubview:c];
  line();
  folder.action = ^(TsubasaControl* c) {
    NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
    [m addItem:TsubasaMenuItem(@"The usual folder", @"folder", ^{
         [how removeObjectForKey:@"folder"];
         Say(c, @"To the usual folder");
         line();
       })];
    [m addItem:TsubasaMenuItem(@"Another…", @"folder.badge.plus", ^{
         NSOpenPanel* p = [NSOpenPanel openPanel];
         p.canChooseDirectories = p.canCreateDirectories = YES;
         p.canChooseFiles = NO;
         p.prompt = @"Download here";
         [p beginSheetModalForWindow:c.window completionHandler:^(NSModalResponse r) {
           if (r != NSModalResponseOK) return;
           how[@"folder"] = p.URL.path;
           Say(c, [@"To " stringByAppendingString:p.URL.lastPathComponent]);
           line();
         }];
       })];
    PopUp(m, c);
  };
  when.action = ^(TsubasaControl* c) {
    NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
    auto option = ^(NSString* title, NSString* symbol, void (^set)(void)) {
      [m addItem:TsubasaMenuItem(title, symbol, ^{
           [how removeObjectsForKeys:@[ @"now", @"at", @"paused" ]];
           set();
           Say(c, title);
           line();
         })];
    };
    option(@"In turn", @"clock", ^{});
    option(@"Right now", @"bolt.fill", ^{ how[@"now"] = @YES; });
    option(@"When I say so", @"pause.fill", ^{ how[@"paused"] = @YES; });
    [m addItem:NSMenuItem.separatorItem];
    for (NSArray* t in [TsubasaHangar times]) option(t[0], @"moon.stars", ^{ how[@"at"] = t[1]; });
    PopUp(m, c);
  };
  wings.action = ^(TsubasaControl* c) {
    NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
    for (NSNumber* n in @[ @1, @2, @4, @6, @8, @12, @16 ]) {
      [m addItem:TsubasaMenuItem(Count(n.unsignedIntegerValue, @"connection", @"connections"), nil, ^{
           how[@"wings"] = n;
           Say(c, Count(n.unsignedIntegerValue, @"connection", @"connections"));
           line();
         })];
    }
    PopUp(m, c);
  };
  limit.action = ^(TsubasaControl* c) {
    NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
    for (NSNumber* n in @[ @0, @250000, @500000, @1000000, @2000000, @5000000, @10000000 ]) {
      NSString* title = n.intValue ? TsubasaSpeed(n.doubleValue) : @"Full speed";
      [m addItem:TsubasaMenuItem(title, nil, ^{
           how[@"limit"] = n;
           Say(c, title);
           line();
         })];
    }
    PopUp(m, c);
  };
  TsubasaControl* go = WordButton(@"Download", @"arrow.down", YES, ^(TsubasaControl*) {
    TsubasaHangar* me = weak;
    if (me.card.go) me.card.go();
  });
  TsubasaControl* no = WordButton(@"Cancel", nil, NO, ^(TsubasaControl*) { [weak closeCard]; });
  [in addSubview:go];
  [in addSubview:no];
  __weak TsubasaCard* weakCard = card;
  void (^look)(void) = ^{
    TsubasaHangar* me = weak;
    if (!me) return;
    NSArray<NSString*>* links = Links(words.string);
    const NSUInteger had = [me known:links];
    NSMutableString* say = [NSMutableString string];
    if (!links.count) [say appendString:words.string.length ? @"No web links in that" : @"Nothing yet"];
    else [say appendString:Count(links.count, @"file", @"files")];
    if (had) [say appendFormat:@"  ·  %@", had == links.count ? (had == 1 ? @"you have it already" : @"you have them all already") : [NSString stringWithFormat:@"%lu you have already", (unsigned long)had]];
    found.stringValue = say;
    found.textColor = links.count ? White(0.95) : White(0.5);
    for (NSUInteger i = 0; i < names.count; ++i) {
      NSString* s = i < links.count ? [NSString stringWithFormat:@"%@   %@", Text(TsubasaDownloadsThink(@"name", @{@"url" : links[i], @"disposition" : @"", @"mime" : @""})), HostOf(links[i])] : @"";
      if (i == names.count - 1 && links.count > names.count) s = [NSString stringWithFormat:@"and %lu more, to %@", (unsigned long)(links.count - i), Text(TsubasaDownloadsThink(@"name", @{@"url" : links.lastObject, @"disposition" : @"", @"mime" : @""}))];
      names[i].stringValue = s;
    }
    called.enabled = sum.enabled = links.count < 2;
    called.superview.alphaValue = 1;
    called.alphaValue = sum.alphaValue = links.count < 2 ? 1 : 0.35;
    Say(go, links.count > 1 ? [NSString stringWithFormat:@"Download %lu files", (unsigned long)links.count] : @"Download");
    go.enabled = links.count > 0;
    go.alphaValue = links.count ? 1 : 0.45;
    if (weakCard.fit) weakCard.fit();
  };
  card.keep = look;
  card.fit = ^{
    TsubasaCard* c = weakCard;
    if (!c) return;
    const CGFloat w = c.body.frame.size.width, h = c.body.frame.size.height;
    go.frameOrigin = NSMakePoint(w - 22 - go.frame.size.width, h - 22 - 30);
    no.frameOrigin = NSMakePoint(go.frame.origin.x - 8 - no.frame.size.width, h - 22 - 30);
  };
  card.go = ^{
    TsubasaHangar* me = weak;
    NSArray<NSString*>* links = Links(words.string);
    if (!me || !links.count) return;
    NSMutableArray* files = [NSMutableArray array];
    for (NSString* url in links) {
      NSMutableDictionary* f = TsubasaDownloadFrom(url, 0);
      // Pasted here, not found on the page behind.
      [f removeObjectsForKeys:@[ @"page", @"title" ]];
      [f addEntriesFromDictionary:how];
      if (links.count == 1) {
        if (called.stringValue.length) f[@"name"] = called.stringValue;
        NSArray* s = sum.stringValue.length ? TsubasaDownloadsThink(@"checksum", @{@"text" : sum.stringValue, @"name" : @""}) : nil;
        if (sum.stringValue.length && !s) {
          sum.textColor = Red();
          return NSBeep();
        }
        if (s) f[@"sum"] = s;
      }
      [files addObject:f];
    }
    NSArray* ids = [TsubasaTheFlights() add:files];
    [me closeCard];
    if (ids.count) [me pick:[ids.firstObject longLongValue]];
    [me->_which select:0 animated:YES];
    [me refresh];
  };
  look();
  [self layoutCard];
  [self.view.window makeFirstResponder:words];
  [words selectAll:nil];
}

- (void)textDidChange:(NSNotification*)note {
  void (^look)(void) = self.card.keep;
  if (look) look();
}

- (NSUInteger)known:(NSArray<NSString*>*)links {
  NSMutableSet* had = [NSMutableSet set];
  for (NSDictionary* f in _all) {
    if (State(f) == TsubasaFlightFlying || State(f) == TsubasaFlightWaiting || (State(f) == TsubasaFlightLanded && There(f))) [had addObject:Text(f[@"url"])];
  }
  NSUInteger n = 0;
  for (NSString* l in links) n += [had containsObject:l];
  return n;
}
- (BOOL)has:(NSArray<NSString*>*)links {
  return [self known:links] == links.count;
}

+ (NSArray<NSArray*>*)times {
  NSCalendar* cal = NSCalendar.currentCalendar;
  NSDate* now = NSDate.date;
  NSDate* night = [cal nextDateAfterDate:now matchingHour:1 minute:0 second:0 options:NSCalendarMatchNextTime];
  NSDate* morning = [cal nextDateAfterDate:now matchingHour:9 minute:0 second:0 options:NSCalendarMatchNextTime];
  return @[
    @[ @"In an hour", @(now.timeIntervalSince1970 + 3600) ],
    @[ @"Tonight at one", @(night.timeIntervalSince1970) ],
    @[ [cal isDateInToday:morning] ? @"Nine this morning" : @"Nine tomorrow", @(morning.timeIntervalSince1970) ],
  ];
}

// A question about one, or several.
- (void)ask:(NSString*)what items:(NSArray<NSNumber*>*)items {
  TsubasaFlights* flights = TsubasaTheFlights();
  const long long item = items.firstObject.longLongValue;
  NSDictionary* f = TsubasaDownloadItem(item);
  __weak TsubasaHangar* weak = self;
  NSDictionary<NSString*, NSArray*>* cards = @{
    @"limit" : @[ @"Limit its speed", @"In megabytes a second. Nothing: as fast as it goes.", @"2.5" ],
    @"allLimit" : @[ @"Limit all downloads", @"In megabytes a second, all of them together. Nothing: as fast as they go.", @"2.5" ],
    @"rename" : @[ @"Rename", @"What the file is called on your disk.", @"Name" ],
    @"url" : @[ @"A new address", @"For a link that has expired: what’s here already stays, and it goes on from the new one.", @"https://" ],
    @"sum" : @[ @"Check it against a checksum", @"SHA-256, SHA-1, SHA-512 or MD5, as its site gives it. It’s checked before it gets its name.", @"e3b0c442 98fc1c14…" ],
    @"mirror" : @[ @"Add a mirror", @"The same file somewhere else: both send parts of it.", @"https://" ],
    @"login" : @[ @"Sign in to its server", @"Sent to that server only, and not kept.", @"Name" ],
    @"at" : @[ @"Start at a time", @"It waits on the wire until then.", @"" ],
  };
  NSArray* c = cards[what];
  if (!c || !flights) return;
  const CGFloat W = 440;
  const BOOL login = [what isEqualToString:@"login"], at = [what isEqualToString:@"at"];
  TsubasaCard* card = [self cardWide:W tall:login ? 232 : at ? 226 : 192 title:c[0]];
  NSView* in = card.body;
  NSTextField* about = [NSTextField wrappingLabelWithString:c[1]];
  about.font = TsubasaFont(12.5, NSFontWeightRegular);
  about.textColor = White(0.62);
  about.frame = NSMakeRect(24, 49, W - 48, 34);
  [in addSubview:about];
  NSTextField *field = nil, *second = nil;
  NSDatePicker* date = nil;
  if (at) {
    date = [[NSDatePicker alloc] initWithFrame:NSMakeRect(24, 82, 230, 28)];
    date.datePickerStyle = NSDatePickerStyleTextFieldAndStepper;
    date.datePickerElements = NSDatePickerElementFlagYearMonthDay | NSDatePickerElementFlagHourMinute;
    date.minDate = NSDate.date;
    date.dateValue = Number(f[@"at"]) > 0 ? [NSDate dateWithTimeIntervalSince1970:Number(f[@"at"])] : [NSDate dateWithTimeIntervalSinceNow:3600];
    [in addSubview:date];
    CGFloat x = 22;
    for (NSArray* t in [TsubasaHangar times]) {
      TsubasaControl* b = WordButton(t[0], nil, NO, ^(TsubasaControl*) {
        for (NSNumber* n in items) [flights set:@"at" to:t[1] flight:n.longLongValue];
        [weak closeCard];
      });
      b.frameOrigin = NSMakePoint(x, 122);
      x += b.frame.size.width + 7;
      [in addSubview:b];
    }
  } else {
    field = [self field:c[2] frame:NSMakeRect(22, 90, W - 44, 34) in:in];
    if (login) {
      // A field that hides what's typed.
      NSView* back = [[NSView alloc] initWithFrame:NSMakeRect(22, 130, W - 44, 34)];
      back.wantsLayer = YES;
      back.layer.cornerRadius = 9;
      back.layer.backgroundColor = White(0.10).CGColor;
      [in addSubview:back];
      second = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(32, 138, W - 64, 18)];
      second.bordered = NO;
      second.drawsBackground = NO;
      second.focusRingType = NSFocusRingTypeNone;
      second.font = TsubasaFont(13, NSFontWeightRegular);
      second.textColor = NSColor.whiteColor;
      second.placeholderAttributedString = [[NSAttributedString alloc] initWithString:@"Password" attributes:@{NSForegroundColorAttributeName : White(0.42), NSFontAttributeName : second.font}];
      [in addSubview:second];
      field.nextKeyView = second;
      second.nextKeyView = field;
    }
    const double limit = [what isEqualToString:@"allLimit"] ? Number(TsubasaDownloadsSetting(@"limit")) : Number(f[@"limit"]);
    if ([what isEqualToString:@"rename"]) field.stringValue = Text(f[@"name"]);
    if ([what isEqualToString:@"url"]) field.stringValue = Text(f[@"url"]);
    if ([what hasSuffix:@"imit"] && limit) field.stringValue = [NSString stringWithFormat:@"%g", limit / 1e6];
  }
  TsubasaControl* go = WordButton([what isEqualToString:@"rename"] ? @"Rename" : [what isEqualToString:@"login"] ? @"Sign in" : @"Done", nil, YES, ^(TsubasaControl*) {
    TsubasaHangar* me = weak;
    if (me.card.go) me.card.go();
  });
  TsubasaControl* no = WordButton(at ? @"No time" : @"Cancel", nil, NO, ^(TsubasaControl*) {
    if (at) {
      for (NSNumber* n in items) [flights set:@"at" to:nil flight:n.longLongValue];
    }
    [weak closeCard];
  });
  [in addSubview:go];
  [in addSubview:no];
  const CGFloat y = card.tall - 22 - 30;
  go.frameOrigin = NSMakePoint(W - 22 - go.frame.size.width, y);
  no.frameOrigin = NSMakePoint(go.frame.origin.x - 8 - no.frame.size.width, y);
  card.go = ^{
    NSString* said = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL right = YES;
    if (at) {
      for (NSNumber* n in items) [flights set:@"at" to:@(date.dateValue.timeIntervalSince1970) flight:n.longLongValue];
    } else if ([what hasSuffix:@"imit"]) {
      NSScanner* s = [NSScanner scannerWithString:[said stringByReplacingOccurrencesOfString:@"," withString:@"."]];
      double mb = 0;
      right = !said.length || ([s scanDouble:&mb] && mb >= 0 && mb < 100000);
      if ([said rangeOfString:@"k" options:NSCaseInsensitiveSearch].location != NSNotFound) mb /= 1000;
      if (right && [what isEqualToString:@"allLimit"]) [flights setSetting:@"limit" to:@(round(mb * 1e6))];
      else if (right) {
        for (NSNumber* n in items) [flights set:@"limit" to:@(round(mb * 1e6)) flight:n.longLongValue];
      }
    } else if ([what isEqualToString:@"rename"]) {
      if (said.length) TsubasaRenameDownload(item, said);
    } else if ([what isEqualToString:@"url"] || [what isEqualToString:@"mirror"]) {
      NSString* link = Links(said).firstObject;
      right = link != nil;
      if (right && [what isEqualToString:@"url"]) {
        [flights set:@"url" to:link flight:item];
        [flights resume:@[ @(item) ]];
      } else if (right) {
        NSArray* had = [f[@"mirrors"] isKindOfClass:NSArray.class] ? f[@"mirrors"] : @[];
        [flights set:@"mirrors" to:[had arrayByAddingObject:link] flight:item];
      }
    } else if ([what isEqualToString:@"sum"]) {
      NSArray* sum = TsubasaDownloadsThink(@"checksum", @{@"text" : said, @"name" : Text(f[@"name"])});
      right = sum != nil || !said.length;
      if (right) [flights set:@"sum" to:sum flight:item];
    } else if (login) {
      right = said.length > 0;
      if (right) {
        [flights set:@"login" to:@{@"user" : said, @"password" : second.stringValue} flight:item];
        [flights resume:@[ @(item) ]];
      }
    }
    if (!right) {
      field.textColor = Red();
      return NSBeep();
    }
    [weak closeCard];
  };
  [self layoutCard];
  [self.view.window makeFirstResponder:at ? (NSView*)date : field];
  if ([what isEqualToString:@"rename"]) {
    NSString* stem = Text(f[@"name"]).stringByDeletingPathExtension;
    field.currentEditor.selectedRange = NSMakeRange(0, stem.length);
  }
}

// A page's files, to pick from.
- (void)files:(NSArray<NSDictionary*>*)files tab:(TsubasaTab)tab {
  const CGFloat W = 640;
  TsubasaCard* card = [self cardWide:W tall:std::min<CGFloat>(620, self.view.bounds.size.height - 60) title:@"Files on this page"];
  NSView* in = card.body;
  __weak TsubasaHangar* weak = self;
  __weak TsubasaCard* weakCard = card;
  if (!files.count) {
    card.tall = 170;
    NSTextField* none = [NSTextField wrappingLabelWithString:@"It links to no files Tsubasa can see, and shows no pictures worth having. What a page plays in pieces (most streaming) isn’t a file to get."];
    none.font = TsubasaFont(12.5, NSFontWeightRegular);
    none.textColor = White(0.62);
    none.frame = NSMakeRect(24, 50, W - 48, 36);
    [in addSubview:none];
    TsubasaControl* ok = WordButton(@"All right", nil, YES, ^(TsubasaControl*) { [weak closeCard]; });
    ok.frameOrigin = NSMakePoint(W - 22 - ok.frame.size.width, 118);
    [in addSubview:ok];
    card.go = ^{ [weak closeCard]; };
    [self layoutCard];
    [self.view.window makeFirstResponder:self.view];
    return;
  }
  NSCountedSet<NSString*>* kinds = [NSCountedSet set];
  for (NSDictionary* f in files) [kinds addObject:Text(f[@"k"])];
  NSMutableSet<NSString*>* only = [NSMutableSet set];
  NSMutableSet<NSString*>* chosen = [NSMutableSet set];
  // Files it links to come chosen; pictures it only shows don't.
  for (NSDictionary* f in files) {
    if (![f[@"k"] isEqualToString:@"picture"]) [chosen addObject:f[@"u"]];
  }
  NSTextField* filter = [self field:@"Narrow it: a word, .pdf…" frame:NSMakeRect(22, 56, 200, 32) in:in];
  filter.delegate = self;
  __block BOOL large = NO;
  NSMutableArray<NSDictionary*>* shown = [NSMutableArray array];
  TsubasaLongList* list = [[TsubasaLongList alloc] initWithFrame:NSMakeRect(14, 100, W - 28, 380)];
  [in addSubview:list];
  TsubasaControl* go = WordButton(@"Download", @"arrow.down", YES, ^(TsubasaControl*) {
    if (weakCard.go) weakCard.go();
  });
  TsubasaControl* no = WordButton(@"Cancel", nil, NO, ^(TsubasaControl*) { [weak closeCard]; });
  TsubasaControl* all = WordButton(@"Choose all", @"checklist", NO, nil);
  for (NSView* v in @[ go, no, all ]) [in addSubview:v];
  void (^count)(void) = ^{
    NSUInteger n = 0;
    BOOL every = shown.count > 0;
    for (NSDictionary* f in shown) every &= [chosen containsObject:f[@"u"]];
    n = chosen.count;
    Say(go, n ? [NSString stringWithFormat:@"Download %@", Count(n, @"file", @"files")] : @"Download");
    weakCard.says = [NSString stringWithFormat:@"%lu files, %lu shown, %lu chosen", (unsigned long)files.count, (unsigned long)shown.count, (unsigned long)n];
    go.enabled = n > 0;
    go.alphaValue = n ? 1 : 0.45;
    Say(all, every ? @"Choose none" : @"Choose all");
    if (weakCard.fit) weakCard.fit();
  };
  void (^sift)(void) = ^{
    [shown removeAllObjects];
    NSString* w = [filter.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    for (NSDictionary* f in files) {
      if (only.count && ![only containsObject:Text(f[@"k"])]) continue;
      if (large && [f[@"k"] isEqualToString:@"picture"] && Number(f[@"w"]) < 600) continue;
      if (w.length && [[NSString stringWithFormat:@"%@ %@ %@", f[@"n"], f[@"u"], f[@"t"]] rangeOfString:w options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
      [shown addObject:f];
    }
    NSMutableArray *k = [NSMutableArray array], *h = [NSMutableArray array];
    for (NSUInteger i = 0; i < shown.count; ++i) {
      [k addObject:@"file"];
      [h addObject:@41];
    }
    [list setKinds:k heights:h];
    count();
  };
  __weak TsubasaLongList* weakList = list;
  list.make = ^NSView*(NSString*) {
    TsubasaFoundRow* r = [[TsubasaFoundRow alloc] initWithFrame:NSZeroRect];
    r.action = ^(TsubasaControl* c) {
      NSString* u = Text(c.info);
      if ([chosen containsObject:u]) [chosen removeObject:u]; else [chosen addObject:u];
      [weakList refresh];
      count();
    };
    return r;
  };
  list.fill = ^(NSView* v, NSUInteger i) {
    if (i >= shown.count) return;
    TsubasaFoundRow* r = (TsubasaFoundRow*)v;
    r.info = shown[i][@"u"];
    [r show:shown[i]];
    r.on = [chosen containsObject:shown[i][@"u"]];
  };
  all.action = ^(TsubasaControl*) {
    BOOL every = shown.count > 0;
    for (NSDictionary* f in shown) every &= [chosen containsObject:f[@"u"]];
    for (NSDictionary* f in shown) {
      if (every) [chosen removeObject:f[@"u"]]; else [chosen addObject:f[@"u"]];
    }
    [weakList refresh];
    count();
  };
  CGFloat x = 232;
  for (NSString* k in @[ @"picture", @"film", @"music", @"paper", @"archive", @"app", @"other" ]) {
    const NSUInteger n = [kinds countForObject:k];
    if (!n) continue;
    TsubasaControl* c = WordButton([NSString stringWithFormat:@"%lu", (unsigned long)n], TsubasaKindSymbol(k), NO, nil);
    c.toolTip = [NSString stringWithFormat:@"Only these (%@)", k];
    c.action = ^(TsubasaControl* me) {
      if ([only containsObject:k]) [only removeObject:k]; else [only addObject:k];
      me.fill = [only containsObject:k] ? [TsubasaKindColor(k) colorWithAlphaComponent:0.45] : White(0.12);
      sift();
    };
    c.frameOrigin = NSMakePoint(x, 57);
    if (x + c.frame.size.width > W - 22) break;
    x += c.frame.size.width + 6;
    [in addSubview:c];
  }
  if ([kinds countForObject:@"picture"] > 3) {
    TsubasaControl* c = WordButton(@"Large only", nil, NO, ^(TsubasaControl* me) {
      large = !large;
      me.fill = large ? White(0.3) : White(0.12);
      sift();
    });
    c.toolTip = @"Leave out pictures less than 600 points wide";
    c.frameOrigin = NSMakePoint(x, 57);
    if (x + c.frame.size.width < W - 14) [in addSubview:c];
  }
  card.keep = sift;
  card.fit = ^{
    TsubasaCard* c = weakCard;
    if (!c) return;
    const CGFloat w = c.body.frame.size.width, h = c.body.frame.size.height;
    list.frame = NSMakeRect(14, 100, w - 28, h - 100 - 66);
    go.frameOrigin = NSMakePoint(w - 22 - go.frame.size.width, h - 20 - 30);
    no.frameOrigin = NSMakePoint(go.frame.origin.x - 8 - no.frame.size.width, h - 20 - 30);
    all.frameOrigin = NSMakePoint(22, h - 20 - 30);
  };
  card.go = ^{
    TsubasaHangar* me = weak;
    if (!me || !chosen.count) return;
    NSMutableArray* go2 = [NSMutableArray array];
    for (NSDictionary* f in files) {
      if (![chosen containsObject:f[@"u"]]) continue;
      NSMutableDictionary* d = TsubasaDownloadFrom(f[@"u"], tab);
      [go2 addObject:d];
    }
    [TsubasaTheFlights() add:go2];
    [me closeCard];
    [me refresh];
  };
  sift();
  [self layoutCard];
  [self.view.window makeFirstResponder:filter];
}

// --- Fields and keys ---

- (void)controlTextDidChange:(NSNotification*)note {
  if (note.object == _search) return [self sifted];
  void (^again)(void) = self.card.keep;
  if (again) again();
}

- (int)key:(NSEvent*)event {
  const NSEventModifierFlags m = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift);
  const BOOL cmd = (m & NSEventModifierFlagCommand) != 0;
  NSResponder* r = self.view.window.firstResponder;
  const BOOL typing = [r isKindOfClass:NSTextView.class] && [(NSView*)r isDescendantOf:self.view];
  NSString* c = event.charactersIgnoringModifiers.lowercaseString ?: @"";
  if (self.card) {
    if (event.keyCode == 53) {
      [self closeCard];
      return 1;
    }
    if (event.keyCode == 36 || event.keyCode == 76) {
      // In the box for links a return is a new line; ⌘ and one sends them off.
      if (typing && !((NSTextView*)r).fieldEditor && !cmd) return -1;
      if (self.card.go) self.card.go();
      return 1;
    }
    if (cmd && ![@[ @"a", @"c", @"v", @"x", @"z", @"q", @"h", @"m" ] containsObject:c]) return 1;
    return -1;
  }
  const BOOL searching = typing && _search.currentEditor;
  switch (event.keyCode) {
    case 53:
      if (_search.stringValue.length || searching) {
        _search.stringValue = @"";
        _linesKey = nil;
        [self refresh];
        [self.view.window makeFirstResponder:self.view];
      } else if (_picked.count) {
        [_picked removeAllObjects];
        [self refresh];
      } else {
        [self close];
      }
      return 1;
    case 125:
    case 126: {
      const int by = event.keyCode == 125 ? 1 : -1;
      if (m & NSEventModifierFlagOption) {
        // Along the wire: earlier or later in line.
        if (_picked.count) TsubasaDownloadsDo(by > 0 ? @"last" : @"next", [self chosen]);
      } else {
        [self step:by grow:(m & NSEventModifierFlagShift) != 0];
      }
      return 1;
    }
    case 36:
    case 76:
      if (_picked.count) {
        BOOL landed = NO;
        for (NSNumber* n in _picked) landed |= State(_byId[n]) == TsubasaFlightLanded;
        TsubasaDownloadsDo(landed ? (cmd ? @"show" : @"open") : @"now", [self chosen]);
      }
      return 1;
    case 51:
    case 117:
      if (searching) return -1;
      if (_picked.count) {
        NSArray* gone = [self chosen];
        [self step:1 grow:NO];
        if ([gone containsObject:_picked.firstObject ?: @0]) [_picked removeAllObjects];
        TsubasaDownloadsDo(cmd ? @"trash" : @"remove", gone);
      }
      return 1;
    default: break;
  }
  if (cmd) {
    if ((m & NSEventModifierFlagOption) && [c isEqualToString:@"l"]) {
      [self close];
      return 1;
    }
    if (searching && [@[ @"a", @"c", @"v", @"x", @"z" ] containsObject:c]) return -1;
    if ([c isEqualToString:@"v"]) {
      NSString* text = Dropped(NSPasteboard.generalPasteboard);
      if (Links(text).count) [self add:text]; else NSBeep();
    } else if ([c isEqualToString:@"n"]) {
      [self add:nil];
    } else if ([c isEqualToString:@"a"]) {
      [_picked removeAllObjects];
      [_picked addObjectsFromArray:[self shown]];
      [self refresh];
    } else if ([c isEqualToString:@"c"]) {
      if (_picked.count) TsubasaDownloadsDo(@"copy", [self chosen]);
    } else if ([c isEqualToString:@"f"]) {
      [self.view.window makeFirstResponder:_search];
    } else if ([c isEqualToString:@"w"]) {
      [self close];
    }
    return [c isEqualToString:@"q"] || [c isEqualToString:@","] || [c isEqualToString:@"h"] || [c isEqualToString:@"m"] ? -1 : 1;
  }
  if (searching) return -1;
  if (event.keyCode == 49) {
    // Space: a look at what's here, a rest for what isn't.
    if ([self previewable].count) {
      [self look];
    } else if (_picked.count) {
      BOOL moving = NO;
      for (NSNumber* n in _picked) moving |= State(_byId[n]) == TsubasaFlightFlying || State(_byId[n]) == TsubasaFlightWaiting;
      TsubasaDownloadsDo(moving ? @"pause" : @"resume", [self chosen]);
    }
    return 1;
  }
  // Typing searches.
  NSString* t = event.characters ?: @"";
  if ((!m || m == NSEventModifierFlagShift) && t.length && [t characterAtIndex:0] > 32 && [t characterAtIndex:0] < 0xF700 && [t characterAtIndex:0] != 127) {
    [self.view.window makeFirstResponder:_search];
    _search.stringValue = [_search.stringValue stringByAppendingString:t];
    _search.currentEditor.selectedRange = NSMakeRange(_search.stringValue.length, 0);
    [self controlTextDidChange:[NSNotification notificationWithName:@"" object:_search]];
  }
  return 1;
}

- (NSString*)test:(NSString*)act {
  NSArray<NSString*>* a = [act componentsSeparatedByString:@" "];
  NSString *op = a.firstObject, *rest = act.length > op.length ? [act substringFromIndex:op.length + 1] : @"";
  if ([op isEqualToString:@"add"]) [self add:rest];
  else if ([op isEqualToString:@"go"]) {
    if (self.card.go) self.card.go();
  } else if ([op isEqualToString:@"ask"] && _picked.count) [self ask:rest items:[self chosen]];
  else if ([op isEqualToString:@"pick"]) {
    NSArray* shown = [self shown];
    const NSUInteger i = static_cast<NSUInteger>(rest.integerValue);
    if (i < shown.count) [self pick:[shown[i] longLongValue]];
    [self refresh];
  } else if ([op isEqualToString:@"which"]) {
    [_which select:rest.integerValue animated:NO];
    [self sifted];
  } else if ([op isEqualToString:@"kind"]) [self kind:rest];
  else if ([op isEqualToString:@"do"] && _picked.count) TsubasaDownloadsDo(rest, [self chosen]);
  else if ([op isEqualToString:@"search"]) {
    _search.stringValue = rest;
    [self controlTextDidChange:[NSNotification notificationWithName:@"" object:_search]];
  } else if ([op isEqualToString:@"cancel"]) [self closeCard];
  NSUInteger states[5] = {};
  for (NSDictionary* f in _all) ++states[std::clamp(State(f), 0, 4)];
  return [NSString stringWithFormat:@"open, %lu lines, %lu waiting %lu flying %lu paused %lu landed %lu failed, picked %lu, card %@, \"%@\", sky %@", (unsigned long)_lines.count, (unsigned long)states[0], (unsigned long)states[1],
                                    (unsigned long)states[2], (unsigned long)states[3], (unsigned long)states[4], (unsigned long)_picked.count, self.card ? [@"yes" stringByAppendingString:self.card.says ? [@": " stringByAppendingString:self.card.says] : @""] : @"no", _sub.stringValue, [_sky test]];
}
@end

// --- The bar's popover: what's up now, at a glance ---

@interface TsubasaDownloadsGlance : TsubasaPassView
@property(copy) void (^again)(void);
@end
@implementation TsubasaDownloadsGlance {
  @public
  id _token;
  TsubasaSkyView* _sky;
  NSTextField* _sub;
  NSMutableArray<TsubasaDownloadRow*>* _rows;
  NSString* _key;
}
+ (NSArray<NSDictionary*>*)few {
  NSMutableArray<NSDictionary*>*now = [NSMutableArray array], *then = [NSMutableArray array];
  for (NSDictionary* f in TsubasaDownloadItems()) [(State(f) == TsubasaFlightLanded || f[@"over"] ? then : now) addObject:f];
  [now sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    const int x = State(a) == TsubasaFlightFlying ? 0 : 1, y = State(b) == TsubasaFlightFlying ? 0 : 1;
    return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
  }];
  [now addObjectsFromArray:then];
  return [now subarrayWithRange:NSMakeRange(0, std::min<NSUInteger>(now.count, 6))];
}
+ (NSString*)keyOf:(NSArray<NSDictionary*>*)few {
  NSMutableString* k = [NSMutableString string];
  for (NSDictionary* f in few) [k appendFormat:@"%@|", f[@"id"]];
  return k;
}
- (void)tick {
  if (!self.window) return;
  NSArray<NSDictionary*>* few = [TsubasaDownloadsGlance few];
  if (![[TsubasaDownloadsGlance keyOf:few] isEqualToString:_key]) {
    if (self.again) self.again();
    return;
  }
  for (NSUInteger i = 0; i < few.count && i < _rows.count; ++i) [_rows[i] show:few[i]];
  [self say];
}
- (void)say {
  NSMutableArray* birds = [NSMutableArray array];
  NSUInteger flying = 0;
  for (NSDictionary* f in TsubasaDownloadItems()) {
    if (State(f) == TsubasaFlightLanded || f[@"over"]) continue;
    [birds addObject:f];
    flying += State(f) == TsubasaFlightFlying;
  }
  double speed = TsubasaTheFlights().speed;
  for (NSDictionary* f in birds) speed += f[@"browser"] ? Number(f[@"speed"]) : 0;
  [_sky setFlights:birds speed:speed];
  _sub.stringValue = flying ? [NSString stringWithFormat:@"%lu in the air%@", (unsigned long)flying, speed > 0 ? [@"  ·  " stringByAppendingString:TsubasaSpeed(speed)] : @""] : birds.count ? [NSString stringWithFormat:@"%lu on the wire", (unsigned long)birds.count] : @"";
}
@end

CGFloat TsubasaFillDownloadsGlance(id<TsubasaViewsHost> host, NSView* root, void (^close)(void), void (^again)(void)) {
  const CGFloat W = root.frame.size.width;
  TsubasaDownloadsGlance* g = [[TsubasaDownloadsGlance alloc] initWithFrame:NSMakeRect(0, 0, W, 10)];
  g.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  g.again = again;
  __weak id<TsubasaViewsHost> weak = host;
  CGFloat y = 0;
  g->_sky = [[TsubasaSkyView alloc] initSmall:YES];
  // Past the popover's own arrow and edges, so there's sky to its corners.
  g->_sky.frame = NSMakeRect(0, 0, W, 104);
  g->_sky.onPick = ^(long long item) {
    close();
    [weak showDownloads:item];
  };
  [g addSubview:g->_sky];
  y = 104 + 10;
  NSTextField* t = TsubasaLabel(@"Downloads", Rounded(14, NSFontWeightBold), White(0.96));
  t.frame = NSMakeRect(14, y + 3, 100, 19);
  [g addSubview:t];
  g->_sub = Words(@"", 11.5, NSFontWeightMedium, White(0.6));
  g->_sub.frame = NSMakeRect(98, y + 6, W - 98 - 82, 16);
  [g addSubview:g->_sub];
  TsubasaControl* add = IconButton(@"plus", 26, @"Add downloads", ^(TsubasaControl*) {
    close();
    [weak addDownloads:nil];
  });
  TsubasaControl* open = IconButton(@"arrow.up.left.and.arrow.down.right", 26, @"All downloads (⌥⌘L)", ^(TsubasaControl*) {
    close();
    [weak showDownloads:0];
  });
  open.frameOrigin = NSMakePoint(W - 10 - 26, y);
  add.frameOrigin = NSMakePoint(W - 10 - 26 - 30, y);
  [g addSubview:add];
  [g addSubview:open];
  y += 34;
  NSArray<NSDictionary*>* few = [TsubasaDownloadsGlance few];
  g->_key = [TsubasaDownloadsGlance keyOf:few];
  g->_rows = [NSMutableArray array];
  if (!few.count) {
    NSTextField* none = Words(@"Nothing has come down yet. Drop a link on the bar’s button, or press +.", 12, NSFontWeightRegular, White(0.6));
    none.maximumNumberOfLines = 2;
    none.lineBreakMode = NSLineBreakByWordWrapping;
    none.frame = NSMakeRect(14, y, W - 28, 34);
    [g addSubview:none];
    y += 40;
  }
  for (NSDictionary* f in few) {
    TsubasaDownloadRow* row = [[TsubasaDownloadRow alloc] initSmall:YES];
    row.frame = NSMakeRect(6, y, W - 12, 48);
    [row show:f];
    __weak TsubasaDownloadRow* weakRow = row;
    row.menuProvider = ^NSMenu* {
      return TsubasaDownloadMenu(@[ @(weakRow.item) ], ^(NSString* what, NSArray* items) {
        // A question needs the room the full view has.
        close();
        [weak showDownloads:[items.firstObject longLongValue]];
        dispatch_async(dispatch_get_main_queue(), ^{ [gHangar ask:what items:items]; });
      });
    };
    void (^openFile)(TsubasaControl*) = row.action;
    row.action = ^(TsubasaControl* c) {
      if (State(TsubasaDownloadItem(weakRow.item)) == TsubasaFlightLanded) return openFile(c);
      close();
      [weak showDownloads:weakRow.item];
    };
    [g addSubview:row];
    [g->_rows addObject:row];
    y += 50;
  }
  y += 6;
  g.frame = NSMakeRect(0, 0, W, y);
  [root addSubview:g];
  [g say];
  __weak TsubasaDownloadsGlance* weakG = g;
  g->_token = TsubasaWatchDownloads(^{ [weakG tick]; });
  return y;
}

// --- What the window uses ---

BOOL TsubasaDownloadsShown(void) {
  return gHangar.view != nil;
}
void TsubasaShowDownloads(id<TsubasaViewsHost> host, NSView* root, long long item) {
  if (gHangar.view) {
    if (item) {
      [gHangar pick:item];
      [gHangar refresh];
      [gHangar reveal:item];
    }
    return;
  }
  if (!TsubasaTheFlights()) return;
  gHangar = [[TsubasaHangar alloc] init];
  gHangar.host = host;
  [gHangar openIn:root pick:item];
}
void TsubasaHideDownloads(void) {
  [gHangar close];
}
int TsubasaDownloadsKey(NSEvent* event) {
  // Its own window's keys only (a private window has its own).
  return gHangar.view && (!event.window || event.window == gHangar.view.window) ? [gHangar key:event] : 0;
}
BOOL TsubasaDownloadsContains(NSView* view) {
  return view && gHangar.view && [view isDescendantOf:gHangar.view];
}
void TsubasaAddDownloads(id<TsubasaViewsHost> host, NSView* root, NSString* text) {
  TsubasaShowDownloads(host, root, 0);
  [gHangar add:text];
}
void TsubasaPageFiles(id<TsubasaViewsHost> host, NSView* root, TsubasaTab tab) {
  __weak id<TsubasaViewsHost> weak = host;
  __weak NSView* weakRoot = root;
  TsubasaFilesOnPage(tab, ^(NSArray<NSDictionary<NSString*, id>*>* files) {
    if (!weak || !weakRoot) return;
    TsubasaShowDownloads(weak, weakRoot, 0);
    [gHangar files:files tab:tab];
  });
}
NSString* TsubasaDownloadsTest(NSString* act) {
  NSArray<NSString*>* a = [act componentsSeparatedByString:@" "];
  // "set most 8"; "fetch http://… name=x.zip wings=4 paused=1"; "list".
  if ([a.firstObject isEqualToString:@"set"] && a.count == 3) {
    TsubasaSetDownloadsSetting(a[1], [a[2] hasPrefix:@"/"] ? (id)a[2] : @(a[2].doubleValue));
    return [TsubasaDownloadsSetting(a[1]) description];
  }
  if ([a.firstObject isEqualToString:@"fetch"] && a.count > 1) {
    NSMutableDictionary* f = TsubasaDownloadFrom(a[1], 0);
    for (NSUInteger i = 2; i < a.count; ++i) {
      const NSRange eq = [a[i] rangeOfString:@"="];
      if (eq.location == NSNotFound) continue;
      NSString *key = [a[i] substringToIndex:eq.location], *value = [a[i] substringFromIndex:NSMaxRange(eq)];
      f[key] = [@[ @"name", @"page", @"title" ] containsObject:key] ? (id)[value stringByReplacingOccurrencesOfString:@"_" withString:@" "] : @(value.doubleValue);
    }
    return [[TsubasaTheFlights() add:@[ f ]] componentsJoinedByString:@" "];
  }
  if ([a.firstObject isEqualToString:@"many"] && a.count == 3) {
    // So many of an address, paused; and how long the view takes over them all.
    NSMutableArray* all = [NSMutableArray array];
    for (int i = 0; i < a[1].intValue; ++i) [all addObject:@{@"url" : [NSString stringWithFormat:@"%@/%d.zip", a[2], i], @"paused" : @YES}];
    [TsubasaTheFlights() add:all];
    return @(TsubasaDownloadItems().count).stringValue;
  }
  if ([a.firstObject isEqualToString:@"time"]) {
    const double from = CACurrentMediaTime();
    for (int i = 0; i < 10; ++i) [gHangar refresh];
    return [NSString stringWithFormat:@"%.2f ms a refresh of %lu", (CACurrentMediaTime() - from) * 100, (unsigned long)TsubasaDownloadItems().count];
  }
  if ([a.firstObject isEqualToString:@"then"] && a.count == 2) {
    TsubasaSetDownloadsWhenDone(a[1].intValue);  // once all has landed: 1 sleep, 2 quit
    return a[1];
  }
  if ([a.firstObject isEqualToString:@"sure"]) {
    // Those whose files could be thrown away.
    NSMutableArray* all = [NSMutableArray array];
    for (NSDictionary* f in TsubasaDownloadItems()) {
      if (TsubasaDownloadSure(f)) [all addObject:f[@"name"]];
    }
    return [NSString stringWithFormat:@"sure of %@", [all componentsJoinedByString:@", "]];
  }
  if ([a.firstObject isEqualToString:@"list"]) {
    NSMutableString* s = [NSMutableString string];
    for (NSDictionary* f in TsubasaDownloadItems()) [s appendFormat:@"[%@ %d %.0f%% \"%@\" %@]", f[@"id"], State(f), Done(f) * 100, f[@"name"], TsubasaDownloadDetail(f)];
    return s;
  }
  if ([a.firstObject isEqualToString:@"theirs"] && a.count == 2) {
    // The browser's own, as if it had said so: a JSON list of what setDownloads: gets.
    NSData* json = [NSData dataWithContentsOfFile:a[1]];
    NSArray* all = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    TsubasaBrowserDownloads(TsubasaDownloadsHost(), all);
    return @(all.count).stringValue;
  }
  if ([a.firstObject isEqualToString:@"folder"] && a.count == 3) return TsubasaFolderForDownload(@{@"url" : a[1], @"name" : a[2]}) ?: @"the browser's own";
  if ([a.firstObject isEqualToString:@"link"] && a.count == 3) return TsubasaDownloadLink(TsubasaDownloadsHost(), a[1], 0, a[2].boolValue) ? @"yes" : @"no";
  if ([a.firstObject isEqualToString:@"menu"] && a.count == 3) {
    // A right click on what a selector finds on the page in front, and a row of the menu (its spaces as _).
    // It's chosen and the menu let go before it shows.
    NSString* row = [a[2] stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    __block id seen = [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification* n) {
      NSMenu* menu = n.object;
      [NSNotificationCenter.defaultCenter removeObserver:seen];
      NSMutableArray* rows = [NSMutableArray array];
      for (NSMenuItem* i in menu.itemArray) if (!i.separatorItem && !i.hidden) [rows addObject:i.title];
      fprintf(stderr, "tsubasa: page menu: %s\n", [rows componentsJoinedByString:@" | "].UTF8String);
      const NSInteger at = [menu indexOfItemWithTitle:row];
      [menu cancelTrackingWithoutAnimation];
      if (at >= 0) [menu performActionForItemAtIndex:at];
    }];
    TsubasaPageClick(a[1]);
    return row;
  }
  if ([a.firstObject isEqualToString:@"to"] && a.count == 3) {
    // Something done to one of them, by its name.
    for (NSDictionary* f in TsubasaDownloadItems()) {
      if (![Text(f[@"name"]) isEqualToString:a[2]]) continue;
      TsubasaDownloadsDo(a[1], @[ f[@"id"] ]);
      return a[1];
    }
    return @"none";
  }
  if (!gHangar.view) return @"closed";
  return [gHangar test:act];
}
NSString* TsubasaDroppedLinks(NSPasteboard* board) {
  NSString* text = Dropped(board);
  return Links(text).count ? text : nil;
}
