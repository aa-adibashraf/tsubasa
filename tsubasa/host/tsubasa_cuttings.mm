// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Cuttings: pieces cut out of pages (bus times, a chart, a score), kept on their space's board. The
// board is on the space's wallpaper, before its first page: there only once the space has a cutting,
// and seen only when it's gone to. A cutting is a picture. Looking at the board brings the ones older
// than a minute up to date: each one's page is loaded out of sight, with the space's logins, the
// piece found in it and pictured, and the page let go (chrome/browser/tsubasa/cuttings.mm).
//
// Kept in the profile, in Tsubasa Cuttings/: cuttings.json and a picture each, for this account only.
// The page's side is cuttings/cuttings.js. Settings › Layout › Cuttings turns all of it off (what's
// there is kept).

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <sys/stat.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <unordered_map>
#include <vector>

#import "tsubasa_style.h"
#import "tsubasa_views.h"
#import "tsubasa_window.h"

namespace {

NSString* const kOff = @"TsubasaCuttingsOff";

constexpr double kFresh = 60;        // seconds a picture is as good as new
constexpr double kAgainWhile = 300;  // and while the board stays on the screen
constexpr int kAtOnce = 2;           // pages loaded at a time
constexpr CGFloat kCaption = 28;
constexpr CGFloat kRoom = 16;        // around what was cut tight
constexpr CGFloat kTop = 52;         // under the board's name

NSString* Library() {
  static NSString* text;
  if (text) return text;
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&Library), &info) || !info.dli_fbase) return nil;
  unsigned long size = 0;
  const uint8_t* bytes = getsectiondata(static_cast<const struct mach_header_64*>(info.dli_fbase), "__TSUBASA", "__cuttings", &size);
  return bytes && size ? text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] : nil;
}

NSString* Json(id v) {
  NSData* data = v ? [NSJSONSerialization dataWithJSONObject:v options:NSJSONWritingFragmentsAllowed error:nil] : nil;
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"null";
}
NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : @"";
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}
double Now() {
  return NSDate.date.timeIntervalSince1970;
}
NSString* Ago(double at) {
  const double s = Now() - at;
  if (s < 60) return @"just now";
  if (s < 3600) return [NSString stringWithFormat:@"%d min ago", static_cast<int>(s / 60)];
  if (s < 86400) return [NSString stringWithFormat:@"%d h ago", static_cast<int>(s / 3600)];
  return TsubasaMemoryWhen(at);
}
NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

NSData* Heic(NSImage* image) {
  CGImageRef cg = [image CGImageForProposedRect:nullptr context:nil hints:nil];
  if (!cg) return nil;
  NSMutableData* data = [NSMutableData data];
  CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.heic"), 1, nullptr);
  if (!to) return nil;
  CGImageDestinationAddImage(to, cg, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageDestinationLossyCompressionQuality : @0.8});
  const BOOL ok = CGImageDestinationFinalize(to);
  CFRelease(to);
  return ok ? data : nil;
}

// For white words on a wallpaper.
NSShadow* Shade() {
  NSShadow* s = [[NSShadow alloc] init];
  s.shadowColor = [NSColor colorWithWhite:0 alpha:0.6];
  s.shadowBlurRadius = 7;
  return s;
}

// How a picture's edges are: the colour that's most of them, and how far in from each side something
// else begins (points, up to 24). So what was cut tight gets some of its page's own colour around
// it, and what has room already, or runs to its edges (a photo), gets none (nil).
NSDictionary* EdgesOf(NSImage* image) {
  CGImageRef cg = [image CGImageForProposedRect:nullptr context:nil hints:nil];
  const int w = static_cast<int>(image.size.width), h = static_cast<int>(image.size.height);
  if (!cg || w < 40 || h < 24 || w > 4000 || h > 4000) return nil;
  std::vector<uint8_t> px(static_cast<size_t>(w) * h * 4);
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(px.data(), w, h, 8, w * 4, rgb, static_cast<uint32_t>(kCGImageAlphaPremultipliedLast));
  CGColorSpaceRelease(rgb);
  if (!c) return nil;
  CGContextDrawImage(c, CGRectMake(0, 0, w, h), cg);
  CGContextRelease(c);
  auto at = [&](int x, int y) { return &px[(static_cast<size_t>(y) * w + x) * 4]; };
  // The commonest colour of the ring `d` points in, and its share of it.
  auto ring = [&](int d, int out[3]) {
    std::unordered_map<int, std::array<long, 4>> seen;
    long n = 0;
    auto add = [&](int x, int y) {
      const uint8_t* p = at(x, y);
      auto& s = seen[(p[0] >> 4) << 8 | (p[1] >> 4) << 4 | p[2] >> 4];
      s[0] += p[0], s[1] += p[1], s[2] += p[2], ++s[3], ++n;
    };
    for (int x = d; x < w - d; ++x) add(x, d), add(x, h - 1 - d);
    for (int y = d + 1; y < h - 1 - d; ++y) add(d, y), add(w - 1 - d, y);
    const std::array<long, 4>* most = nullptr;
    for (const auto& [k, s] : seen) {
      if (!most || s[3] > (*most)[3]) most = &s;
    }
    if (!most || !n) return 0.0;
    for (int i = 0; i < 3; ++i) out[i] = static_cast<int>((*most)[i] / (*most)[3]);
    return static_cast<double>((*most)[3]) / n;
  };
  auto apart = [](const int a[3], const int b[3]) { return std::abs(a[0] - b[0]) + std::abs(a[1] - b[1]) + std::abs(a[2] - b[2]); };
  int bg[3] = {}, in[3] = {};
  double share = ring(0, bg);
  int from = 0;
  // A line around it: what counts is inside that.
  if (const double inner = ring(5, in); share > 0.8 && inner > 0.5 && apart(bg, in) > 14) {
    std::copy(in, in + 3, bg);
    share = inner;
    from = 5;
  }
  if (share < 0.45) return nil;
  auto line = [&](BOOL across, int k) {  // how much of a line isn't the colour
    const int n = across ? w : h;
    int other = 0;
    for (int i = from; i < n - from; ++i) {
      const uint8_t* p = across ? at(i, k) : at(k, i);
      const int q[3] = {p[0], p[1], p[2]};
      if (apart(q, bg) > 40) ++other;
    }
    return static_cast<double>(other) / std::max(1, n - 2 * from);
  };
  auto room = [&](BOOL across, BOOL far) {
    const int n = across ? h : w;
    for (int k = from; k < std::min(24, n / 2); ++k) {
      const double o = line(across, far ? n - 1 - k : k);
      if (o > 0.9 && k < from + 3) return -1;  // runs to the edge all along it
      if (o > 0.004) return k;
    }
    return 24;
  };
  const int t = room(YES, NO), b = room(YES, YES), l = room(NO, NO), r = room(NO, YES);
  if (t < 0 || b < 0 || l < 0 || r < 0) return nil;
  return @{@"bg" : @[ @(bg[0]), @(bg[1]), @(bg[2]) ], @"t" : @(t), @"b" : @(b), @"x" : @(std::min(l, r))};
}

// A card's picture for its width: where it goes (from the card's top left), and how tall that makes
// the card above its caption.
CGFloat Layout(NSDictionary* c, CGFloat width, NSRect* picture) {
  const CGFloat w = std::max(1.0, Number(c[@"w"])), h = std::max(1.0, Number(c[@"h"]));
  NSDictionary* e = [c[@"edge"] isKindOfClass:NSDictionary.class] ? c[@"edge"] : nil;
  const CGFloat x = e ? std::max<CGFloat>(0, kRoom - Number(e[@"x"]) * width / w) : 0, k = (width - 2 * x) / w;
  const CGFloat t = e ? std::max<CGFloat>(0, kRoom - Number(e[@"t"]) * k) : 0, b = e ? std::max<CGFloat>(0, kRoom - 2 - Number(e[@"b"]) * k) : 0;
  if (picture) *picture = NSMakeRect(x, t, width - 2 * x, h * k);
  return round(t + h * k + b);
}

BOOL Calm() {
  return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

}  // namespace

@class TsubasaCuttings;

// --- A cutting on the board ---

@interface TsubasaCuttingCard : TsubasaControl <TsubasaCursorView>
@property(copy) NSString* cutting;
@property(weak) TsubasaCuttings* owner;
- (void)setPicture:(NSImage*)image of:(NSDictionary*)c animated:(BOOL)animated;
- (void)setIcon:(nullable NSImage*)icon letter:(NSString*)letter title:(NSString*)title when:(NSString*)when lost:(BOOL)lost busy:(BOOL)busy look:(const TsubasaLook&)look;
- (void)fit;  // its parts to its size
@end

@interface TsubasaCuttings : NSObject
@property(weak) id<TsubasaViewsHost> host;
@property(weak) id<TsubasaWindowDelegate> browser;
- (void)moved:(TsubasaCuttingCard*)card to:(NSRect)frame done:(BOOL)done snap:(BOOL)snap;
- (void)openCutting:(NSString*)cutting;
- (nullable NSMenu*)menuFor:(NSString*)cutting;
@end

@implementation TsubasaCuttingCard {
  NSView* _paper;
  CALayer* _picture;
  TsubasaFavicon* _icon;
  NSTextField *_title, *_when;
  CALayer* _foot;  // under the caption
  NSDictionary* _c;
  NSPoint _down;
  NSRect _was;
  int _drag;  // 0 no, 1 moving, 2 resizing
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.pressScale = 1;
    self.layer.masksToBounds = NO;
    _paper = [[NSView alloc] initWithFrame:NSZeroRect];
    _paper.wantsLayer = YES;
    _paper.layer.cornerRadius = 12;
    _paper.layer.cornerCurve = kCACornerCurveContinuous;
    _paper.layer.masksToBounds = YES;
    // Under the picture, its own words: on a dark strip, to be read over any wallpaper.
    _paper.layer.backgroundColor = [NSColor colorWithWhite:0.12 alpha:0.94].CGColor;
    _paper.layer.borderWidth = 0.5;
    _paper.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.22].CGColor;
    _picture = [CALayer layer];
    _picture.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"contents" : NSNull.null};
    _picture.contentsGravity = kCAGravityResizeAspectFill;
    _picture.masksToBounds = YES;
    [_paper.layer addSublayer:_picture];
    _foot = [CALayer layer];
    _foot.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
    _foot.backgroundColor = [NSColor colorWithWhite:0.12 alpha:0.96].CGColor;
    [_paper.layer addSublayer:_foot];
    [self addSubview:_paper];
    self.layer.shadowColor = NSColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.32;
    self.layer.shadowRadius = 16;
    self.layer.shadowOffset = CGSizeMake(0, -6);
    _icon = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(2, 0, 14, 14)];
    _title = TsubasaLabel(@"", TsubasaFont(11.5, NSFontWeightSemibold), NSColor.whiteColor);
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    _when = TsubasaLabel(@"", TsubasaFont(11, NSFontWeightRegular), NSColor.whiteColor);
    for (NSView* v in @[ _icon, _title, _when ]) [_paper addSubview:v];
  }
  return self;
}
- (void)fit {
  const NSSize s = self.bounds.size;
  _paper.frame = self.bounds;
  // (The paper isn't flipped: its top is its height.)
  const BOOL down = _paper.layer.contentsAreFlipped;
  NSRect p = NSMakeRect(0, 0, s.width, s.height - kCaption);
  if (_c) Layout(_c, s.width, &p);
  _picture.frame = CGRectMake(p.origin.x, down ? p.origin.y : s.height - NSMaxY(p), p.size.width, p.size.height);
  _foot.frame = CGRectMake(0, down ? s.height - kCaption : 0, s.width, kCaption);
  CGPathRef path = CGPathCreateWithRoundedRect(_paper.frame, std::min<CGFloat>(12, s.width / 2), std::min<CGFloat>(12, std::max<CGFloat>(1, _paper.frame.size.height / 2)), nullptr);
  self.layer.shadowPath = path;
  CGPathRelease(path);
  const CGFloat ww = std::min<CGFloat>(TsubasaTextWidth(_when) + 2, s.width * 0.62);
  _icon.frame = NSMakeRect(12, 7, 14, 14);
  _title.frame = NSMakeRect(32, 6, std::max<CGFloat>(0, s.width - 32 - ww - 20), 16);
  _when.frame = NSMakeRect(s.width - ww - 12, 6, ww, 16);
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  if (_paper) [self fit];
}
- (void)setPicture:(NSImage*)image of:(NSDictionary*)c animated:(BOOL)animated {
  if (!image || image.size.width < 1) return;
  _c = c;
  NSArray* bg = [c[@"edge"] isKindOfClass:NSDictionary.class] ? c[@"edge"][@"bg"] : nil;
  _paper.layer.backgroundColor = (bg.count == 3 ? [NSColor colorWithSRGBRed:Number(bg[0]) / 255 green:Number(bg[1]) / 255 blue:Number(bg[2]) / 255 alpha:1] : [NSColor colorWithWhite:0.12 alpha:0.94]).CGColor;
  [self fit];
  if (animated && !Calm()) {
    CATransition* t = [CATransition animation];
    t.type = kCATransitionFade;
    t.duration = 0.35;
    [_picture addAnimation:t forKey:@"new"];
  }
  _picture.contents = (__bridge id)[image CGImageForProposedRect:nullptr context:nil hints:nil];
}
- (void)setIcon:(NSImage*)icon letter:(NSString*)letter title:(NSString*)title when:(NSString*)when lost:(BOOL)lost busy:(BOOL)busy look:(const TsubasaLook&)look {
  [_icon setImage:icon letter:letter rgb:TsubasaRgb{0.45f, 0.47f, 0.55f}];
  _title.stringValue = title;
  _title.textColor = [NSColor colorWithWhite:1 alpha:0.94];
  _when.stringValue = when;
  _when.textColor = lost ? [NSColor colorWithSRGBRed:1 green:0.72 blue:0.3 alpha:1] : [NSColor colorWithWhite:1 alpha:0.6];
  _picture.opacity = lost ? 0.45 : 1;
  if (busy && ![_when.layer animationForKey:@"busy"] && !Calm()) {
    _when.wantsLayer = YES;
    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"opacity"];
    a.fromValue = @1;
    a.toValue = @0.35;
    a.duration = 0.7;
    a.autoreverses = YES;
    a.repeatCount = HUGE_VALF;
    [_when.layer addAnimation:a forKey:@"busy"];
  } else if (!busy) {
    [_when.layer removeAnimationForKey:@"busy"];
  }
  self.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", title, when];
  [self fit];
}
- (BOOL)corner:(NSPoint)p {
  return p.x > self.bounds.size.width - 20 && p.y > self.bounds.size.height - 20;
}
- (NSCursor*)tsubasaCursor {
  const NSPoint p = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
  if (![self corner:p]) return NSCursor.pointingHandCursor;
  if (@available(macOS 15.0, *)) return [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionBottomRight inDirections:NSCursorFrameResizeDirectionsAll];
  return NSCursor.crosshairCursor;
}
- (void)mouseDown:(NSEvent*)event {
  if (event.modifierFlags & NSEventModifierFlagControl) return [self rightMouseDown:event];
  _down = event.locationInWindow;
  _was = self.frame;
  _drag = 0;
}
- (void)mouseDragged:(NSEvent*)event {
  const NSPoint p = event.locationInWindow;
  const CGFloat dx = p.x - _down.x, dy = _down.y - p.y;
  if (!_drag) {
    if (std::hypot(dx, dy) < 4) return;
    _drag = [self corner:[self convertPoint:_down fromView:nil]] ? 2 : 1;
    [self.superview addSubview:self];
    if (_drag == 1) [self lift:YES];
  }
  NSRect f = _was;
  if (_drag == 1) {
    f.origin.x += dx;
    f.origin.y += dy;
  } else {
    // Its own shape, by whichever way it's pulled further.
    const CGFloat shape = std::max<CGFloat>(0.1, (_was.size.height - kCaption) / std::max<CGFloat>(1, _was.size.width));
    f.size.width = std::max<CGFloat>(120, _was.size.width + std::max(dx, dy / shape));
    f.size.height = (_c ? Layout(_c, f.size.width, nullptr) : round(f.size.width * shape)) + kCaption;
  }
  [self.owner moved:self to:f done:NO snap:NO];
}
- (void)mouseUp:(NSEvent*)event {
  if (_drag) {
    [self lift:NO];
    const BOOL snap = _drag == 1;
    _drag = 0;
    [self.owner moved:self to:self.frame done:YES snap:snap];
  } else if (NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds) && self.action) {
    self.action(self);
  }
}
- (void)lift:(BOOL)up {
  [CATransaction begin];
  [CATransaction setAnimationDuration:0.18];
  self.layer.shadowOpacity = up ? 0.5 : 0.32;
  self.layer.shadowRadius = up ? 28 : 16;
  [CATransaction commit];
}
@end

// --- The board ---

@interface TsubasaBoardView : TsubasaPassView
@end
@implementation TsubasaBoardView
@end

static TsubasaCuttings* gCuttings;

@implementation TsubasaCuttings {
  NSString* _folder;
  NSView* _root;
  NSView* _above;  // the wallpaper: the board is right over it
  NSMutableArray<NSMutableDictionary*>* _all;
  TsubasaBoardView* _board;
  NSTextField* _name;
  TsubasaControl* _undo;
  NSMutableDictionary<NSString*, TsubasaCuttingCard*>* _cards;
  NSMutableDictionary<NSString*, NSImage*>* _pictures;
  NSMutableSet<NSString*>* _busy;      // being brought up to date
  NSMutableArray<NSString*>* _queue;   // waiting to be
  NSMutableDictionary<NSString*, NSNumber*>* _tried;
  uint64_t _space;     // whose cards are up
  BOOL _at;            // the strip is at the board
  NSTimer* _timer;
  NSDictionary* _removed;  // the last one, for Undo
  NSUInteger _undoEpoch;
  BOOL _saving;
  NSString* _landing;  // flying in: its card waits
}

- (void)startIn:(NSString*)folder root:(NSView*)root above:(NSView*)wallpaper {
  _folder = [folder stringByAppendingPathComponent:@"Tsubasa Cuttings"];
  _root = root;
  _above = wallpaper;
  _all = [NSMutableArray array];
  _cards = [NSMutableDictionary dictionary];
  _pictures = [NSMutableDictionary dictionary];
  _busy = [NSMutableSet set];
  _queue = [NSMutableArray array];
  _tried = [NSMutableDictionary dictionary];
  NSData* data = [NSData dataWithContentsOfFile:[_folder stringByAppendingPathComponent:@"cuttings.json"]];
  NSArray* list = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
  if ([list isKindOfClass:NSArray.class]) {
    for (id c in list) {
      if ([c isKindOfClass:NSMutableDictionary.class] && Text(c[@"id"]).length && Text(c[@"url"]).length && [c[@"find"] isKindOfClass:NSDictionary.class]) [_all addObject:c];
    }
  }
  [self boards];
}

// Which spaces have a board.
- (void)boards {
  TsubasaCore* core = self.host.core;
  NSMutableSet* with = [NSMutableSet set];
  if (TsubasaCuttingsOn()) {
    for (NSDictionary* c in _all) [with addObject:c[@"space"] ?: @0];
    // The last one just went: the board stays for its Undo.
    if (_removed) [with addObject:_removed[@"space"] ?: @0];
  }
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 64);
  for (uint32_t i = 0; i < n; ++i) {
    const uint64_t id = tsubasa_core_space_partition(core, i);
    tsubasa_core_set_board(core, id, [with containsObject:@(id)]);
  }
  [self.host relist];
}

- (void)save {
  if (_saving) return;
  _saving = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self saveNow]; });
}
- (void)saveNow {
  if (!_saving) return;
  _saving = NO;
  [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions : @0700} error:nil];
  NSString* path = [_folder stringByAppendingPathComponent:@"cuttings.json"];
  [[NSJSONSerialization dataWithJSONObject:_all options:NSJSONWritingPrettyPrinted error:nil] writeToFile:path atomically:YES];
  chmod(path.fileSystemRepresentation, 0600);
}
- (NSString*)picturePath:(NSString*)cutting {
  return [_folder stringByAppendingPathComponent:[cutting stringByAppendingString:@".heic"]];
}
- (NSMutableDictionary*)cutting:(NSString*)cutting {
  for (NSMutableDictionary* c in _all) {
    if ([c[@"id"] isEqual:cutting]) return c;
  }
  return nil;
}
- (NSImage*)pictureOf:(NSString*)cutting {
  NSImage* p = _pictures[cutting];
  if (!p && (p = [[NSImage alloc] initWithContentsOfFile:[self picturePath:cutting]])) _pictures[cutting] = p;
  return p;
}
- (void)keepPicture:(NSImage*)image of:(NSString*)cutting {
  _pictures[cutting] = image;
  [self cutting:cutting][@"edge"] = EdgesOf(image) ?: @0;
  NSString *path = [self picturePath:cutting], *folder = _folder;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions : @0700} error:nil];
    [Heic(image) writeToFile:path atomically:YES];
    chmod(path.fileSystemRepresentation, 0600);
  });
}

// --- Each frame ---

- (void)placeHidden:(BOOL)hidden {
  TsubasaRect r;
  uint32_t at = 0;
  TsubasaCore* core = self.host.core;
  const BOOL has = !hidden && tsubasa_core_board(core, &r, &at) != 0;
  const CGFloat W = _root.bounds.size.width;
  const BOOL seen = has && r.x + r.w > 0 && r.x < W;
  if (!seen) {
    if (_board && !_board.hidden) _board.hidden = YES;
    [self at:NO];
    return;
  }
  if (!_board) [self build];
  if (_board.hidden) _board.hidden = NO;
  const NSRect f = NSMakeRect(round(r.x), r.y, r.w, r.h);
  const BOOL sized = !NSEqualSizes(_board.frame.size, f.size);
  if (!NSEqualRects(_board.frame, f)) _board.frame = f;
  if (sized) [self layout];
  [self at:at != 0];
}

- (void)at:(BOOL)at {
  if (at == _at) return;
  _at = at;
  if (at) {
    [self bringUpToDate:getenv("TSUBASA_TEST_CUTTINGS_FRESH") ? atof(getenv("TSUBASA_TEST_CUTTINGS_FRESH")) : kFresh];
    __weak TsubasaCuttings* weak = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:15 repeats:YES block:^(NSTimer*) {
      TsubasaCuttings* me = weak;
      if (!me) return;
      [me bringUpToDate:kAgainWhile];
      [me caption];
    }];
    _timer.tolerance = 3;
  } else {
    [_timer invalidate];
    _timer = nil;
    [_queue removeAllObjects];  // not looked at: those loading finish, the rest wait
  }
}

- (void)build {
  _board = [[TsubasaBoardView alloc] initWithFrame:NSZeroRect];
  _board.wantsLayer = YES;
  [_root addSubview:_board positioned:NSWindowAbove relativeTo:_above];
  _name = TsubasaLabel(@"Cuttings", TsubasaFont(20, NSFontWeightBold), NSColor.whiteColor);
  // Over a wallpaper of any kind.
  _name.shadow = Shade();
  _name.frame = NSMakeRect(18, 14, 200, 26);
  [_board addSubview:_name];
}

// The current space's cards, made or let go as they come and go (the lists changed).
- (void)rebuild {
  if (!_all) return;
  uint64_t space = 0;
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(self.host.core, spaces, 64);
  for (uint32_t i = 0; i < n; ++i) {
    if (spaces[i].current) space = tsubasa_core_space_partition(self.host.core, i);
  }
  if (space != _space) {
    _space = space;
    for (TsubasaCuttingCard* c in _cards.allValues) [c removeFromSuperview];
    [_cards removeAllObjects];
    [self at:NO];
  }
  if (!TsubasaCuttingsOn()) return;
  NSMutableSet* here = [NSMutableSet set];
  for (NSDictionary* c in _all) {
    if ([c[@"space"] unsignedLongLongValue] != space) continue;
    if (!_board) [self build];
    NSString* cid = c[@"id"];
    [here addObject:cid];
    if (_cards[cid]) continue;
    TsubasaCuttingCard* card = [[TsubasaCuttingCard alloc] initWithFrame:NSZeroRect];
    card.cutting = cid;
    card.owner = self;
    __weak TsubasaCuttings* weak = self;
    card.action = ^(TsubasaControl*) { [weak openCutting:cid]; };
    card.menuProvider = ^NSMenu* { return [weak menuFor:cid]; };
    // One from before edges were looked at.
    if (NSMutableDictionary* one = [self cutting:cid]; !one[@"edge"]) {
      if (NSImage* p = [self pictureOf:cid]) one[@"edge"] = EdgesOf(p) ?: @0;
    }
    [card setPicture:[self pictureOf:cid] of:c animated:NO];
    card.hidden = [cid isEqualToString:_landing];
    _cards[cid] = card;
    [_board addSubview:card];
  }
  for (NSString* cid in _cards.allKeys) {
    if ([here containsObject:cid]) continue;
    [_cards[cid] removeFromSuperview];
    [_cards removeObjectForKey:cid];
  }
  [self caption];
  [self layout];
}

// The board's size, or what it will be before there is one.
- (NSSize)room {
  TsubasaRect r;
  uint32_t at = 0;
  if (tsubasa_core_board(self.host.core, &r, &at) && r.w > 100) return NSMakeSize(r.w, r.h);
  return NSMakeSize(_root.bounds.size.width * 0.66, _root.bounds.size.height - 60);
}

- (NSRect)frameOf:(NSDictionary*)c {
  const NSSize b = [self room];
  CGFloat w = std::clamp<CGFloat>(Number(c[@"size"]), 120, std::max<CGFloat>(120, b.width - 24));
  // Never taller than the board has room for.
  const CGFloat most = std::max<CGFloat>(60, b.height - kTop - kCaption - 12);
  for (int i = 0; i < 8 && w > 120 && Layout(c, w, nullptr) > most; ++i) w = std::max<CGFloat>(120, w * std::min<CGFloat>(0.99, most / Layout(c, w, nullptr)));
  const CGFloat h = Layout(c, w, nullptr) + kCaption;
  const CGFloat x = std::clamp<CGFloat>(Number(c[@"x"]), 12, std::max<CGFloat>(12, b.width - 12 - w));
  const CGFloat y = std::clamp<CGFloat>(Number(c[@"y"]), kTop, std::max<CGFloat>(kTop, b.height - 8 - h));
  return NSMakeRect(round(x), round(y), round(w), h);
}

- (void)layout {
  for (NSString* cid in _cards) {
    NSDictionary* c = [self cutting:cid];
    const NSRect f = [self frameOf:c];
    if (!NSEqualRects(_cards[cid].frame, f)) _cards[cid].frame = f;
  }
  _undo.frameOrigin = NSMakePoint(NSMaxX(_name.frame) - 90, 13);
}

- (void)caption {
  TsubasaLook look;
  tsubasa_core_look(self.host.core, &look);
  id<TsubasaViewsHost> host = self.host;
  __weak TsubasaCuttings* weak = self;
  for (NSString* cid in _cards) {
    NSDictionary* c = [self cutting:cid];
    NSString *url = Text(c[@"url"]), *site = HostOf(url), *state = Text(c[@"state"]);
    const BOOL busy = [_busy containsObject:cid], lost = [state isEqualToString:@"lost"];
    NSImage* icon = [host iconForSite:url done:^(NSImage*) { [weak caption]; }];
    NSString* when = busy ? @"updating…" : lost ? @"not on the page any more" : [state isEqualToString:@"load"] ? [@"couldn’t update · " stringByAppendingString:Ago(Number(c[@"at"]))] : Ago(Number(c[@"at"]));
    NSString* by = Text(c[@"by"]);
    _cards[cid].toolTip = [by.length ? [NSString stringWithFormat:@"%@ put this here. ", by] : @"" stringByAppendingString:@"Click for its page. Drag to move it, its corner to resize it. Right-click for more."];
    [_cards[cid] setIcon:icon letter:site.length ? [site substringToIndex:1].uppercaseString : @"" title:Text(c[@"title"]).length ? c[@"title"] : site when:when lost:lost busy:busy look:look];
  }
}

- (void)moved:(TsubasaCuttingCard*)card to:(NSRect)frame done:(BOOL)done snap:(BOOL)snap {
  NSMutableDictionary* c = [self cutting:card.cutting];
  if (!c) return;
  c[@"x"] = @(snap ? round(frame.origin.x / 8) * 8 : frame.origin.x);
  c[@"y"] = @(snap ? round(frame.origin.y / 8) * 8 : frame.origin.y);
  c[@"size"] = @(frame.size.width);
  const NSRect f = [self frameOf:c];
  if (!done) {
    card.frame = f;
    return;
  }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.16;
    card.animator.frame = f;
  }];
  [self save];
}

// Room for a new one: the first place free, from the top left.
- (void)findPlaceFor:(NSMutableDictionary*)c {
  const NSSize b = [self room];
  std::vector<NSRect> taken;
  for (NSDictionary* o in _all) {
    if (o != c && [o[@"space"] isEqual:c[@"space"]]) taken.push_back(NSInsetRect([self frameOf:o], -14, -10));
  }
  // A little smaller if that's what it takes, rather than on top of another.
  const CGFloat full = Number(c[@"size"]);
  for (const CGFloat part : {1.0, 0.88, 0.76, 0.64}) {
    c[@"size"] = @(std::max<CGFloat>(160, round(full * part)));
    for (CGFloat y = kTop; y < b.height - 80; y += 16) {
      for (CGFloat x = 16; x < b.width - 80; x += 16) {
        c[@"x"] = @(x);
        c[@"y"] = @(y);
        const NSRect f = [self frameOf:c];
        if (f.origin.x != x || f.origin.y != y) continue;
        if (std::none_of(taken.begin(), taken.end(), [&](NSRect t) { return NSIntersectsRect(t, f); })) return;
      }
    }
  }
  c[@"size"] = @(full);
  // Full: over the others, a little lower than the last.
  c[@"x"] = @(24 + (taken.size() % 6) * 28);
  c[@"y"] = @(kTop + 12 + (taken.size() % 6) * 28);
}

// --- Up to date ---

- (void)bringUpToDate:(double)older {
  for (NSDictionary* c in _all) {
    NSString* cid = c[@"id"];
    if ([c[@"space"] unsignedLongLongValue] != _space || [_busy containsObject:cid] || [_queue containsObject:cid]) continue;
    // One that failed waits its turn like the rest, rather than being asked for again and again.
    if (Now() - std::max(Number(c[@"at"]), Number(_tried[cid])) < older) continue;
    [_queue addObject:cid];
  }
  [self next];
}

- (void)next {
  while (_queue.count && _busy.count < kAtOnce) {
    NSString* cid = _queue.firstObject;
    [_queue removeObjectAtIndex:0];
    [self update:cid];
  }
}

// The space's logins as they are now: its own, or everyone's (0).
- (uint64_t)loginsOf:(uint64_t)space {
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(self.host.core, spaces, 64);
  for (uint32_t i = 0; i < n; ++i) {
    if (tsubasa_core_space_partition(self.host.core, i) == space) return spaces[i].isolated ? space : 0;
  }
  return 0;
}

// Its picture as its page is now: the page loaded out of sight, with the logins it was cut with (the
// space's, or those of the page an agent cut it from).
- (void)pictureNow:(NSDictionary*)c done:(void (^)(NSString* error, NSImage* image))done {
  const CGFloat wide = std::clamp<CGFloat>(Number(c[@"pageW"]), 320, 2400);
  NSString* find = [NSString stringWithFormat:@"%@\n;globalThis.__tsubasaCut.take(%@, %.1f)", Library(), Json(c[@"find"]), wide];
  [self.browser tsubasaPieceOf:Text(c[@"url"])
                     partition:[self loginsOf:[(c[@"logins"] ?: c[@"space"]) unsignedLongLongValue]]
                          size:NSMakeSize(wide, std::clamp<CGFloat>(Number(c[@"pageH"]), 400, 1400))
                          find:find
                          done:^(NSString* error, NSImage* image) {
                            // Drawn at 2x.
                            if (NSImageRep* rep = image.representations.firstObject) image.size = NSMakeSize(rep.pixelsWide / 2.0, rep.pixelsHigh / 2.0);
                            done(error, image);
                          }];
}
- (BOOL)canPicture {
  return [self.browser respondsToSelector:@selector(tsubasaPieceOf:partition:size:find:done:)];
}

- (void)update:(NSString*)cid {
  NSDictionary* c = [self cutting:cid];
  if (!c || [_busy containsObject:cid] || ![self canPicture]) return;
  [_busy addObject:cid];
  _tried[cid] = @(Now());
  [self caption];
  __weak TsubasaCuttings* weak = self;
  [self pictureNow:c done:^(NSString* error, NSImage* image) {
                       TsubasaCuttings* me = weak;
                       if (!me) return;
                       [me->_busy removeObject:cid];
                       NSMutableDictionary* now = [me cutting:cid];
                       if (now) {
                         if (image) {
                           now[@"state"] = @"";
                           now[@"at"] = @(Now());
                           now[@"w"] = @(image.size.width);
                           now[@"h"] = @(image.size.height);
                           [me keepPicture:image of:cid];
                           [me->_cards[cid] setPicture:image of:now animated:YES];
                         } else {
                           now[@"state"] = error.length ? error : @"load";
                         }
                         [me save];
                         [me caption];
                         [me layout];
                       }
                       if (me->_at) [me next];
                     }];
}

// --- Cutting ---

- (void)run:(NSString*)script in:(TsubasaTab)tab done:(void (^)(id))done {
  id<TsubasaWindowDelegate> d = self.browser;
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) return done(nil);
  [d tsubasaRunScript:script inTab:tab done:done];
}

// `again`: the one it's for (Find It Again…), or nil for a new one. `css`: tests pick with it.
- (void)cut:(TsubasaTab)tab again:(NSString*)again css:(NSString*)css {
  id<TsubasaViewsHost> host = self.host;
  tsubasa_core_focus(host.core, tab);
  [host wake];
  [host focusPageBeforeKey];
  __weak TsubasaCuttings* weak = self;
  NSString* pick = [Library() stringByAppendingString:@"\n;globalThis.__tsubasaCut.pick()"];
  if (css) pick = [pick stringByAppendingFormat:@"; globalThis.__tsubasaCut.keep(document.querySelector(%@)); 'picking'", Json(css)];
  [self run:pick in:tab done:^(id v) {
    if (![v isEqual:@"picking"]) {
      if (![v isEqual:@"already"]) [weak.host boostToast:@"This page can’t be cut from" symbol:@"scissors" tab:tab];
      return;
    }
    [weak wait:tab again:again tries:0];
  }];
}

- (void)wait:(TsubasaTab)tab again:(NSString*)again tries:(int)tries {
  __weak TsubasaCuttings* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [weak run:@"globalThis.__tsubasaCut?.state" in:tab done:^(id s) {
      TsubasaCuttings* me = weak;
      // The page went, or esc: nothing.
      if (!me || ![s isKindOfClass:NSDictionary.class]) return;
      if (![s[@"done"] boolValue]) {
        if (tries < 4000) [me wait:tab again:again tries:tries + 1];  // ten minutes at most
        else [me run:@"globalThis.__tsubasaCut?.stopPicking?.()" in:tab done:^(id){}];
        return;
      }
      if ([s[@"find"] isKindOfClass:NSDictionary.class]) [me picked:s in:tab again:again];
    }];
  });
}

- (void)picked:(NSDictionary*)s in:(TsubasaTab)tab again:(NSString*)again {
  NSView* column = [self.host columnOf:tab];
  NSView* page = column.subviews.firstObject;
  NSArray* r = [s[@"rect"] isKindOfClass:NSArray.class] ? s[@"rect"] : nil;
  if (!page || r.count != 4) return;
  const NSSize view = page.bounds.size;
  const CGFloat k = view.width / std::max(1.0, Number(s[@"wide"]));  // the page's zoom
  NSRect piece = NSIntersectionRect(NSMakeRect(Number(r[0]) * k, Number(r[1]) * k, Number(r[2]) * k, Number(r[3]) * k), NSMakeRect(0, 0, view.width, view.height));
  if (piece.size.width < 8 || piece.size.height < 8) return;
  __weak TsubasaCuttings* weak = self;
  // The page as it's shown now, and the piece out of that.
  [self.browser tsubasaSnapshotTab:tab size:view done:^(NSImage* whole) {
    TsubasaCuttings* me = weak;
    CGImageRef cg = [whole CGImageForProposedRect:nullptr context:nil hints:nil];
    if (!me || !cg) return;
    const CGFloat px = CGImageGetWidth(cg) / view.width;
    CGImageRef cut = CGImageCreateWithImageInRect(cg, CGRectMake(piece.origin.x * px, piece.origin.y * px, piece.size.width * px, piece.size.height * px));
    if (!cut) return;
    NSImage* image = [[NSImage alloc] initWithCGImage:cut size:piece.size];
    CGImageRelease(cut);
    [me keep:s picture:image from:[page convertRect:page.isFlipped ? piece : NSMakeRect(piece.origin.x, view.height - NSMaxY(piece), piece.size.width, piece.size.height) toView:me->_root]
          tab:tab view:view again:again whole:piece.size.height >= Number(r[3]) * k - 2];
  }];
}

- (void)keep:(NSDictionary*)s picture:(NSImage*)image from:(NSRect)from tab:(TsubasaTab)tab view:(NSSize)view again:(NSString*)again whole:(BOOL)whole {
  TsubasaCore* core = self.host.core;
  NSMutableDictionary* c = again ? [self cutting:again] : [NSMutableDictionary dictionary];
  if (!c) return;
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 64);
  uint64_t space = 0;
  for (uint32_t i = 0; i < n; ++i) {
    if (!spaces[i].current) continue;
    space = tsubasa_core_space_partition(core, i);
  }
  [c removeObjectForKey:@"logins"];  // the space's own
  c[@"url"] = Text(s[@"url"]);
  c[@"find"] = s[@"find"];
  if (!c[@"named"]) c[@"title"] = Text(s[@"title"]);
  c[@"pageW"] = @(view.width);
  c[@"pageH"] = @(view.height);
  c[@"w"] = @(image.size.width);
  c[@"h"] = @(image.size.height);
  // One taller than the window was is only partly in the picture: it's brought up to date at once.
  c[@"at"] = @(whole ? Now() : 0);
  c[@"state"] = @"";
  if (!again) {
    c[@"id"] = NSUUID.UUID.UUIDString;
    c[@"space"] = @(space);
    c[@"size"] = @(std::clamp<CGFloat>(image.size.width + 2 * kRoom, 160, 440));
    c[@"edge"] = EdgesOf(image) ?: @0;
    [self findPlaceFor:c];
    [_all addObject:c];
  }
  NSString* cid = c[@"id"];
  [_tried removeObjectForKey:cid];
  [self keepPicture:image of:cid];
  [self save];
  _landing = cid;
  [self boards];
  [self rebuild];
  [_cards[cid] setPicture:image of:c animated:NO];
  [self layout];
  [self fly:cid picture:image from:from];
}

// The piece lifts off the page and goes to its place, as the strip goes to the board.
- (void)fly:(NSString*)cid picture:(NSImage*)image from:(NSRect)from {
  TsubasaCuttingCard* card = _cards[cid];
  card.hidden = YES;
  NSView* v = [[TsubasaPassView alloc] initWithFrame:from];
  v.wantsLayer = YES;
  v.layer.contents = (__bridge id)[image CGImageForProposedRect:nullptr context:nil hints:nil];
  v.layer.contentsGravity = kCAGravityResize;
  v.layer.cornerRadius = 8;
  v.layer.cornerCurve = kCACornerCurveContinuous;
  v.layer.shadowOpacity = 0.45;
  v.layer.shadowRadius = 26;
  v.layer.shadowOffset = CGSizeMake(0, -10);
  [_root addSubview:v];
  const BOOL calm = Calm();
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    // Up first, so it's seen to come away.
    ctx.duration = calm ? 0 : 0.16;
    ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    v.animator.frame = NSInsetRect(from, -from.size.width * 0.02, -from.size.height * 0.02);
  } completionHandler:^{
    tsubasa_core_show_board(self.host.core);
    [self.host wake];
    TsubasaRect r;
    uint32_t at = 0;
    if (!tsubasa_core_board(self.host.core, &r, &at)) {
      [v removeFromSuperview];
      self->_landing = nil;
      return;
    }
    TsubasaLook look;
    tsubasa_core_look(self.host.core, &look);
    NSRect to = [self frameOf:[self cutting:cid]];
    NSRect in;
    Layout([self cutting:cid], to.size.width, &in);
    to = NSOffsetRect(in, to.origin.x + look.pad, to.origin.y + r.y);
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = calm ? 0 : 0.62;
      ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3 :0.9 :0.2 :1];
      v.animator.frame = to;
    } completionHandler:^{
      self->_landing = nil;
      TsubasaCuttingCard* landed = self->_cards[cid];
      landed.hidden = NO;
      [v removeFromSuperview];
      if (!Number([self cutting:cid][@"at"])) [self update:cid];
    }];
  }];
}

// --- What can be done with one ---

- (void)openCutting:(NSString*)cid {
  NSDictionary* c = [self cutting:cid];
  if (!c) return;
  [self openPageOf:c then:^(TsubasaTab tab) {
    [self run:[NSString stringWithFormat:@"%@\n;globalThis.__tsubasaCut.show(%@)", Library(), Json(c[@"find"])] in:tab done:^(id){}];
  }];
}

- (TsubasaTab)tabAt:(NSString*)url loaded:(BOOL)loaded {
  std::vector<TsubasaPageInfo> pages(512);
  pages.resize(tsubasa_core_pages(self.host.core, 0, pages.data(), 512));
  for (const TsubasaPageInfo& p : pages) {
    if (p.url && [@(p.url) isEqualToString:url] && !(p.flags & kTsubasaPageClosing) && (!loaded || (p.loading < 0 && !(p.flags & kTsubasaPageAsleep)))) return p.id;
  }
  return 0;
}

// Its page, in front: the one that's open at that address, or a new one.
- (void)openPageOf:(NSDictionary*)c then:(void (^)(TsubasaTab))then {
  NSString* url = Text(c[@"url"]);
  TsubasaCore* core = self.host.core;
  if (const TsubasaTab tab = [self tabAt:url loaded:NO]) tsubasa_core_go(core, tab); else tsubasa_core_open(core, url.UTF8String);
  [self.host wake];
  [self when:url tries:0 then:then];
}
- (void)when:(NSString*)url tries:(int)tries then:(void (^)(TsubasaTab))then {
  __weak TsubasaCuttings* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    TsubasaCuttings* me = weak;
    if (!me) return;
    if (const TsubasaTab tab = [me tabAt:url loaded:YES]) return then(tab);
    if (tries < 50) [me when:url tries:tries + 1 then:then];
  });
}

- (NSMenu*)menuFor:(NSString*)cid {
  NSDictionary* c = [self cutting:cid];
  if (!c) return nil;
  __weak TsubasaCuttings* weak = self;
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  auto add = ^(NSString* title, NSString* symbol, void (^act)(void)) { [menu addItem:TsubasaMenuItem(title, symbol, act)]; };
  add(@"Open Its Page", @"arrow.up.right.square", ^{ [weak openCutting:cid]; });
  add(@"Update Now", @"arrow.clockwise", ^{ [weak update:cid]; });
  add(@"Rename…", @"pencil", ^{ [weak rename:cid]; });
  add([Text(c[@"state"]) isEqualToString:@"lost"] ? @"Find It Again…" : @"Cut Out Another Piece Instead…", @"scissors", ^{
    TsubasaCuttings* me = weak;
    [me openPageOf:c then:^(TsubasaTab tab) { [weak cut:tab again:cid css:nil]; }];
  });
  [menu addItem:NSMenuItem.separatorItem];
  add(@"Remove", @"trash", ^{ [weak remove:cid]; });
  return menu;
}

- (void)rename:(NSString*)cid {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Name this piece";
  NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  field.stringValue = Text([self cutting:cid][@"title"]);
  alert.accessoryView = field;
  [alert addButtonWithTitle:@"Rename"];
  [alert addButtonWithTitle:@"Cancel"];
  alert.window.initialFirstResponder = field;
  [alert beginSheetModalForWindow:_root.window completionHandler:^(NSModalResponse r) {
    NSString* name = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableDictionary* c = [self cutting:cid];
    if (r != NSAlertFirstButtonReturn || !name.length || !c) return;
    c[@"title"] = name;
    c[@"named"] = @YES;
    [self save];
    [self caption];
  }];
}

- (void)remove:(NSString*)cid {
  NSMutableDictionary* c = [self cutting:cid];
  if (!c) return;
  [self forgetRemoved];
  _removed = @{@"cutting" : c, @"space" : c[@"space"] ?: @0};
  [_all removeObject:c];
  [_queue removeObject:cid];
  TsubasaCuttingCard* card = _cards[cid];
  [_cards removeObjectForKey:cid];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.2;
    card.animator.alphaValue = 0;
    card.animator.frame = NSInsetRect(card.frame, card.frame.size.width * 0.06, card.frame.size.height * 0.06);
  } completionHandler:^{ [card removeFromSuperview]; }];
  [self save];
  // Undo, for a while.
  NSTextField* l = TsubasaLabel(@"Undo Remove", TsubasaFont(12, NSFontWeightSemibold), NSColor.whiteColor);
  [_undo removeFromSuperview];
  _undo = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, TsubasaTextWidth(l) + 26, 28)];
  _undo.cornerRadius = 14;
  _undo.fill = [NSColor colorWithWhite:0.12 alpha:0.8];
  _undo.hoverFill = [NSColor colorWithWhite:0.24 alpha:0.9];
  l.frame = NSMakeRect(13, 6, TsubasaTextWidth(l) + 2, 16);
  [_undo addSubview:l];
  __weak TsubasaCuttings* weak = self;
  _undo.action = ^(TsubasaControl*) { [weak undo]; };
  [_board addSubview:_undo];
  [self layout];
  const NSUInteger epoch = ++_undoEpoch;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    TsubasaCuttings* me = weak;
    if (me && me->_undoEpoch == epoch) [me forgetRemoved];
  });
}
- (void)undo {
  NSDictionary* was = _removed;
  _removed = nil;
  [_undo removeFromSuperview];
  _undo = nil;
  if (was) [_all addObject:was[@"cutting"]];
  [self save];
  [self rebuild];
}
- (void)forgetRemoved {
  if (!_removed) return;
  NSString* cid = _removed[@"cutting"][@"id"];
  _removed = nil;
  [_undo removeFromSuperview];
  _undo = nil;
  [_pictures removeObjectForKey:cid];
  [NSFileManager.defaultManager removeItemAtPath:[self picturePath:cid] error:nil];
  [self boards];
}

- (void)spaceGone:(uint64_t)space {
  for (NSMutableDictionary* c in [_all copy]) {
    if ([c[@"space"] unsignedLongLongValue] != space) continue;
    [_all removeObject:c];
    [_pictures removeObjectForKey:c[@"id"]];
    [NSFileManager.defaultManager removeItemAtPath:[self picturePath:c[@"id"]] error:nil];
  }
  [self save];
}

- (void)turned {
  if (!TsubasaCuttingsOn()) {
    [self forgetRemoved];
    [_queue removeAllObjects];
    for (TsubasaCuttingCard* c in _cards.allValues) [c removeFromSuperview];
    [_cards removeAllObjects];
  }
  [self boards];
  [self rebuild];
}

// --- Agents (`tsubasa cut …`) ---
//
// An agent's piece is kept only once it has been found again on a fresh load of its page, which is how
// it's brought up to date from then on. Nothing the person is looking at moves for it.

// Its short name for agents: c1, c2…
- (NSString*)nameOf:(NSMutableDictionary*)c {
  if (!c[@"n"]) {
    int most = 0;
    for (NSDictionary* o in _all) most = std::max(most, static_cast<int>(Number(o[@"n"])));
    c[@"n"] = @(most + 1);
    [self save];
  }
  return [NSString stringWithFormat:@"c%d", static_cast<int>(Number(c[@"n"]))];
}
- (NSMutableDictionary*)named:(NSString*)name {
  for (NSMutableDictionary* c in _all) {
    if ([[self nameOf:c] isEqualToString:name.lowercaseString]) return c;
  }
  return nil;
}
- (NSString*)spaceName:(uint64_t)space {
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(self.host.core, spaces, 64);
  for (uint32_t i = 0; i < n; ++i) {
    if (tsubasa_core_space_partition(self.host.core, i) == space) return spaces[i].name ? @(spaces[i].name) : @"";
  }
  return @"";
}

- (void)agent:(NSString*)agent cut:(NSString*)element what:(NSString*)what title:(NSString*)title space:(NSString*)to tab:(TsubasaTab)tab ok:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  TsubasaCore* core = self.host.core;
  if (![self canPicture]) return fail(@"this browser can't cut pieces");
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 64);
  uint64_t space = 0;
  for (uint32_t i = 0; i < n; ++i) {
    NSString* name = spaces[i].name ? @(spaces[i].name) : @"";
    if (to.length ? [name caseInsensitiveCompare:to] == NSOrderedSame : spaces[i].current != 0) {
      space = tsubasa_core_space_partition(core, i);
      break;
    }
  }
  if (!space) return fail([NSString stringWithFormat:@"no space called “%@”", to]);
  // The logins it's seen with are the page's, whichever board it goes on.
  uint64_t logins = 0;
  std::vector<TsubasaPageInfo> pages(512);
  pages.resize(tsubasa_core_pages(core, 1, pages.data(), 512));
  for (const TsubasaPageInfo& p : pages) {
    if (p.id == tab) logins = tsubasa_core_space_partition(core, p.space);
  }
  __weak TsubasaCuttings* weak = self;
  [self run:[NSString stringWithFormat:@"%@\n;globalThis.__tsubasaCut.of(%@, %@)", Library(), element ?: @"null", Json(what)] in:tab done:^(id s) {
    TsubasaCuttings* me = weak;
    if (!me || ![s isKindOfClass:NSDictionary.class]) return fail(@"the page didn't answer (is it loaded?)");
    if (Text(s[@"error"]).length) return fail(s[@"error"]);
    NSString* url = Text(s[@"url"]);
    if (![url hasPrefix:@"http"]) return fail(@"only web pages can be cut from");
    // Asked for again: the one that's there, brought up to date.
    NSMutableDictionary* c = nil;
    for (NSMutableDictionary* o in me->_all) {
      if ([o[@"space"] unsignedLongLongValue] == space && [o[@"url"] isEqual:url] && [o[@"find"][@"css"] isEqual:s[@"find"][@"css"]]) c = o;
    }
    NSString* had = c[@"id"];
    const CGFloat k = std::max(0.25, Number(s[@"dpr"]) / (me->_root.window.backingScaleFactor ?: 2));  // the page's zoom
    if (!c) {
      c = [@{@"id" : NSUUID.UUID.UUIDString, @"space" : @(space), @"url" : url, @"by" : agent, @"x" : @16, @"y" : @(kTop), @"state" : @""} mutableCopy];
      if (logins != space) c[@"logins"] = @(logins);
      c[@"pageW"] = @(Number(s[@"wide"]) * k);
      c[@"pageH"] = @(Number(s[@"tall"]) * k);
      c[@"find"] = s[@"find"];
      c[@"title"] = title.length ? title : Text(s[@"title"]);
    }
    [me pictureNow:c done:^(NSString* error, NSImage* image) {
      TsubasaCuttings* now = weak;
      if (!now) return fail(@"Tsubasa is closing");
      if (!image) {
        return fail([error isEqualToString:@"lost"]
                        ? @"not kept: that piece isn't there on a fresh load of the page (it may need a click or a search first). Go to an address that shows it straight away, or name another part"
                        : @"not kept: the page didn't load a second time for its picture");
      }
      if (!TsubasaCuttingsOn()) return fail(@"the person turned Cuttings off");
      // (Taken away while its page loaded: put back would be wrong.)
      if (had && ![now cutting:had]) return fail(@"it was removed meanwhile");
      c[@"at"] = @(Now());
      c[@"state"] = @"";
      c[@"w"] = @(image.size.width);
      c[@"h"] = @(image.size.height);
      if (!had) {
        c[@"size"] = @(std::clamp<CGFloat>(image.size.width + 2 * kRoom, 160, 440));
        c[@"edge"] = EdgesOf(image) ?: @0;
        [now findPlaceFor:c];
        [now->_all addObject:c];
      } else if (title.length && Text(c[@"by"]).length) {
        c[@"title"] = title;
      }
      NSString* name = [now nameOf:c];
      [now keepPicture:image of:c[@"id"]];
      [now save];
      [now boards];
      [now rebuild];
      [now->_cards[c[@"id"]] setPicture:image of:c animated:had != nil];
      NSString* board = [now spaceName:space];
      if (!had) [now say:[NSString stringWithFormat:@"%@ put “%@” on %@’s board", agent, c[@"title"], board]];
      NSMutableString* out = [NSMutableString stringWithFormat:@"%@ “%@” %@ “%@”’s board, %.0f×%.0f", name, c[@"title"], had ? @"was already there: brought up to date on" : @"is on", board, image.size.width, image.size.height];
      if (Number(s[@"many"]) > 1) [out appendFormat:@"\nnote: %.0f things match; this is the first", Number(s[@"many"])];
      if (Text(s[@"says"]).length) [out appendFormat:@"\n<<page %@>>\n%@\n<</page %@>>", name, s[@"says"], name];
      ok(out);
    }];
  }];
}

// A word to the person, on the page they're on.
- (void)say:(NSString*)text {
  std::vector<TsubasaPageInfo> pages(512);
  pages.resize(tsubasa_core_pages(self.host.core, 0, pages.data(), 512));
  for (const TsubasaPageInfo& p : pages) {
    if (p.flags & kTsubasaPageFocused) [self.host boostToast:text symbol:@"scissors" tab:p.id];
  }
}

// What's on the boards: agents' own pieces, and the person's too when agents may use all their pages.
- (NSString*)listForAgents:(BOOL)all {
  NSMutableArray* lines = [NSMutableArray array];
  int theirs = 0;
  for (NSMutableDictionary* c in _all) {
    const BOOL agents = Text(c[@"by"]).length > 0;
    if (!agents && !all) {
      ++theirs;
      continue;
    }
    NSString* state = Text(c[@"state"]);
    [lines addObject:[NSString stringWithFormat:@"%@ %@ · %@ · on “%@” · %@%@%@", [self nameOf:c], c[@"title"], c[@"url"], [self spaceName:[c[@"space"] unsignedLongLongValue]], Ago(Number(c[@"at"])),
                                                [state isEqualToString:@"lost"] ? @" · not on the page any more" : state.length ? @" · couldn't update" : @"", agents ? @"" : @" (the person's)"]];
  }
  if (theirs) [lines addObject:[NSString stringWithFormat:@"and %d of the person's own", theirs]];
  return lines.count ? [lines componentsJoinedByString:@"\n"] : @"nothing on the boards (tsubasa cut <ref | selector | words>)";
}

- (void)agentTakesAway:(NSString*)name ok:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  NSMutableDictionary* c = [self named:name];
  if (!c) return fail(@"no such piece (tsubasa cuttings)");
  if (!Text(c[@"by"]).length) return fail(@"that's the person's own: only they take it away");
  NSString *cid = c[@"id"], *title = c[@"title"];
  [_all removeObject:c];
  [_queue removeObject:cid];
  [_pictures removeObjectForKey:cid];
  [NSFileManager.defaultManager removeItemAtPath:[self picturePath:cid] error:nil];
  [self save];
  [self boards];
  [self rebuild];
  ok([NSString stringWithFormat:@"took “%@” off the board", title]);
}

- (NSString*)test {
  NSMutableArray* cards = [NSMutableArray array];
  for (NSDictionary* c in _all) {
    TsubasaCuttingCard* card = _cards[c[@"id"]];
    [cards addObject:[NSString stringWithFormat:@"%@ %.0fx%.0f at %@ %@%@%@", c[@"title"], Number(c[@"w"]), Number(c[@"h"]), card ? NSStringFromRect(card.frame) : @"(no card)",
                                                 Text(c[@"state"]).length ? c[@"state"] : @"ok", [_busy containsObject:c[@"id"]] ? @" busy" : @"", card.hidden ? @" hidden" : @""]];
  }
  return [NSString stringWithFormat:@"%s%lu: %@", _at ? "at the board, " : "", (unsigned long)_all.count, [cards componentsJoinedByString:@" | "]];
}
- (void)updateAll {
  [self bringUpToDate:0];
}
- (NSString*)first {
  return _all.firstObject[@"id"];
}
@end

// --- What the rest of Tsubasa uses ---

// TSUBASA_CUTTINGS=1 or 0: tests, instead of the person's setting.
BOOL TsubasaCuttingsOn(void) {
  if (const char* test = getenv("TSUBASA_CUTTINGS")) return atoi(test) != 0;
  return ![NSUserDefaults.standardUserDefaults boolForKey:kOff];
}
void TsubasaSetCuttingsOn(BOOL on) {
  [NSUserDefaults.standardUserDefaults setBool:!on forKey:kOff];
  [gCuttings turned];
}
void TsubasaStartCuttings(NSString* folder, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> browser, NSView* root, NSView* wallpaper) {
  if (gCuttings) return;
  gCuttings = [[TsubasaCuttings alloc] init];
  gCuttings.host = host;
  gCuttings.browser = browser;
  [gCuttings startIn:folder root:root above:wallpaper];
}
void TsubasaCuttingsPlace(id<TsubasaViewsHost> host, BOOL hidden) {
  if (gCuttings.host == host) [gCuttings placeHidden:hidden || !TsubasaCuttingsOn()];
}
void TsubasaCuttingsRebuild(id<TsubasaViewsHost> host) {
  if (gCuttings.host == host) [gCuttings rebuild];
}
BOOL TsubasaCanCut(id<TsubasaViewsHost> host, NSString* url) {
  return gCuttings && gCuttings.host == host && TsubasaCuttingsOn() && [url hasPrefix:@"http"];
}
void TsubasaCutOut(TsubasaTab tab, NSString* css) {
  [gCuttings cut:tab again:nil css:css];
}
void TsubasaAgentCut(NSString* agent, TsubasaTab tab, NSString* element, NSString* what, NSString* title, NSString* space, void (^ok)(NSString*), void (^fail)(NSString*)) {
  if (!gCuttings) return fail(@"not ready yet");
  if (!TsubasaCuttingsOn()) return fail(@"the person turned Cuttings off (Settings › Layout › Cuttings)");
  [gCuttings agent:agent cut:element what:what title:title space:space tab:tab ok:ok fail:fail];
}
void TsubasaAgentUncut(NSString* name, void (^ok)(NSString*), void (^fail)(NSString*)) {
  if (!gCuttings) return fail(@"not ready yet");
  [gCuttings agentTakesAway:name ok:ok fail:fail];
}
NSString* TsubasaAgentCuttings(BOOL all) {
  if (!TsubasaCuttingsOn()) return @"the person turned Cuttings off (Settings › Layout › Cuttings)";
  return [gCuttings listForAgents:all] ?: @"nothing on the boards";
}
void TsubasaCuttingsSpaceGone(uint64_t space) {
  [gCuttings spaceGone:space];
}
void TsubasaCuttingsSave(void) {
  [gCuttings saveNow];
}
NSString* TsubasaCuttingsTest(NSString* act) {
  if ([act isEqualToString:@"open"]) [gCuttings openCutting:[gCuttings first]];
  if ([act isEqualToString:@"remove"]) [gCuttings remove:[gCuttings first]];
  if ([act isEqualToString:@"undo"]) [gCuttings undo];
  if ([act isEqualToString:@"update"]) [gCuttings updateAll];
  return [gCuttings test];
}
