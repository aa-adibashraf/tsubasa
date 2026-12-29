// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The downloads' sky (tsubasa_sky.h). A bird is three pictures: its body, and a wing drawn once per
// change of the file and shown twice. Flapping only turns the wing about the shoulder, so a sky full
// of them costs a few transforms a frame. Nothing runs while it can't be seen, or with Reduce Motion.

#import "tsubasa_sky.h"

#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cmath>
#include <vector>

#import "tsubasa_flights.h"
#import "tsubasa_views.h"

namespace {

NSColor* Rgb(uint32_t hex, CGFloat a = 1) {
  return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:a];
}
NSColor* Between(NSColor* a, NSColor* b, CGFloat t) {
  return [a blendedColorWithFraction:t ofColor:b] ?: a;
}
BOOL Calm() {
  return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}
double Clock() {
  return CACurrentMediaTime();
}
// The same for a flight every time: its own bob, its own pace.
double Roll(long long seed, int n) {
  uint64_t x = static_cast<uint64_t>(seed) * 0x9E3779B97F4A7C15ull + static_cast<uint64_t>(n) * 0xBF58476D1CE4E5B9ull;
  x ^= x >> 31;
  x *= 0x94D049BB133111EBull;
  x ^= x >> 29;
  return (x >> 11) / static_cast<double>(1ull << 53);
}

// --- The hour's sky ---

struct Hour {
  double at;
  uint32_t high, low;  // the sky, above and at the horizon
  double paint;        // how much of the painted clouds shows
  uint32_t veil;       // over them
  double veiled;
  double stars;
  uint32_t light;      // the sun or the moon
};
constexpr Hour kDay[] = {
    {0, 0x070B24, 0x1E2C5E, 0.34, 0x0B1238, 0.62, 1, 0xE9EEFF},      {4.5, 0x0C1236, 0x3A3F78, 0.36, 0x141A48, 0.55, 0.8, 0xE9EEFF},
    {6, 0x4C64B4, 0xFFB59A, 0.62, 0xE07A7A, 0.26, 0, 0xFFE3C2},      {8.5, 0x2F78D6, 0xBFE0FF, 0.95, 0x9CC8FF, 0.05, 0, 0xFFF6DC},
    {13, 0x1E63C8, 0xA9D4FF, 1, 0x9CC8FF, 0, 0, 0xFFFBEA},           {16.5, 0x2A66C4, 0xF3D9B8, 0.92, 0xFFC98A, 0.10, 0, 0xFFEFC4},
    {18.2, 0x3B3E96, 0xFF9B78, 0.62, 0xD8608A, 0.30, 0, 0xFFC890},   {20, 0x121A4A, 0x4A4C8C, 0.40, 0x1A1F5A, 0.52, 0.7, 0xE9EEFF},
    {24, 0x070B24, 0x1E2C5E, 0.34, 0x0B1238, 0.62, 1, 0xE9EEFF},
};
double TheHour() {
  if (const char* t = getenv("TSUBASA_TEST_HOUR")) return atof(t);
  NSDateComponents* c = [NSCalendar.currentCalendar components:NSCalendarUnitHour | NSCalendarUnitMinute fromDate:NSDate.date];
  return c.hour + c.minute / 60.0;
}

// --- Pictures ---

CGImageRef Drawn(CGFloat w, CGFloat h, CGFloat scale, void (^draw)(CGContextRef c)) CF_RETURNS_RETAINED {
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(nullptr, static_cast<size_t>(std::ceil(w * scale)), static_cast<size_t>(std::ceil(h * scale)), 8, 0, rgb,
                                         static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Host));
  CGColorSpaceRelease(rgb);
  if (!c) return nullptr;
  // From the top left, as the views are.
  CGContextTranslateCTM(c, 0, h * scale);
  CGContextScaleCTM(c, scale, -scale);
  draw(c);
  CGImageRef image = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  return image;
}
void Glow(CGContextRef c, CGPoint at, CGFloat radius, NSColor* color) {
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  NSArray* colors = @[ (id)color.CGColor, (id)[color colorWithAlphaComponent:color.alphaComponent * 0.42].CGColor, (id)[color colorWithAlphaComponent:0].CGColor ];
  const CGFloat stops[] = {0, 0.5, 1};
  CGGradientRef g = CGGradientCreateWithColors(rgb, (__bridge CFArrayRef)colors, stops);
  CGContextDrawRadialGradient(c, g, at, 0, at, radius, 0);
  CGGradientRelease(g);
  CGColorSpaceRelease(rgb);
}
// A soft cloud: puffs along a flat bottom.
CGImageRef Cloud(long long seed, CGFloat w, CGFloat h) CF_RETURNS_RETAINED {
  return Drawn(w, h, 1, ^(CGContextRef c) {
    for (int i = 0; i < 34; ++i) {
      const double x = Roll(seed, i * 3), hump = std::sin(x * M_PI);
      const double r = h * (0.13 + 0.25 * hump * (0.5 + 0.5 * Roll(seed, i * 3 + 1)));
      const double y = h * 0.74 - hump * h * 0.36 * Roll(seed, i * 3 + 2);
      Glow(c, CGPointMake(r + x * (w - 2 * r), y), r, [NSColor colorWithWhite:1 alpha:0.34]);
    }
  });
}

// --- A bird ---

constexpr CGFloat kWingW = 104, kWingH = 78, kShoulderX = 70, kShoulderY = 74;
constexpr CGFloat kBodyW = 92, kBodyH = 48, kBodyShoulderX = 50, kBodyShoulderY = 17;

// A feather: a leaf from its root, `length` along x.
CGPathRef Leaf(CGFloat length, CGFloat width) CF_RETURNS_RETAINED {
  CGMutablePathRef p = CGPathCreateMutable();
  CGPathMoveToPoint(p, nullptr, 0, 0);
  CGPathAddCurveToPoint(p, nullptr, length * 0.2, -width * 0.72, length * 0.78, -width * 0.62, length, width * 0.08);
  CGPathAddCurveToPoint(p, nullptr, length * 0.8, width * 0.52, length * 0.25, width * 0.5, 0, 0);
  CGPathCloseSubpath(p);
  return p;
}

// The wing, up: its feathers fan from along its arm, the first at the body and the last at the tip.
CGImageRef Wing(NSArray<NSNumber*>* slices, NSColor* tint, CGFloat scale) CF_RETURNS_RETAINED {
  return Drawn(kWingW, kWingH, scale, ^(CGContextRef c) {
    const NSInteger n = static_cast<NSInteger>(slices.count);
    for (NSInteger i = 0; i < n; ++i) {
      const double t = n > 1 ? i / static_cast<double>(n - 1) : 1;
      // Along the arm: from the shoulder up and forward to the wrist.
      const CGFloat x = kShoulderX - 6 + 16 * t, y = kShoulderY - 4 - 22 * t;
      const CGFloat angle = static_cast<CGFloat>(-M_PI + 0.12 + 1.32 * std::pow(t, 1.15));  // back … up
      const CGFloat length = 30 + 26 * std::sin(0.35 + 1.35 * t), width = std::max(8.0, 15.5 - n * 0.42);
      CGContextSaveGState(c);
      CGContextTranslateCTM(c, x, y);
      CGContextRotateCTM(c, angle);
      CGPathRef leaf = Leaf(length, width);
      CGContextAddPath(c, leaf);
      CGContextSetFillColorWithColor(c, Rgb(0xDCE8FB, 0.36).CGColor);
      CGContextFillPath(c);
      const CGFloat got = std::clamp(Number(slices[static_cast<NSUInteger>(i)]), 0.0, 1.0);
      if (got > 0) {
        CGContextSaveGState(c);
        CGContextAddPath(c, leaf);
        CGContextClip(c);
        CGContextClipToRect(c, CGRectMake(-1, -width, 1 + got * length, 2 * width));
        CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        NSArray* colors = @[ (id)NSColor.whiteColor.CGColor, (id)NSColor.whiteColor.CGColor, (id)tint.CGColor ];
        const CGFloat stops[] = {0, 0.62, 1};
        CGGradientRef g = CGGradientCreateWithColors(rgb, (__bridge CFArrayRef)colors, stops);
        CGContextDrawLinearGradient(c, g, CGPointZero, CGPointMake(length, 0), 0);
        CGGradientRelease(g);
        CGColorSpaceRelease(rgb);
        CGContextRestoreGState(c);
      }
      CGContextAddPath(c, leaf);
      CGContextSetStrokeColorWithColor(c, Rgb(0x35518C, 0.30).CGColor);
      CGContextSetLineWidth(c, 0.6);
      CGContextStrokePath(c);
      CGPathRelease(leaf);
      CGContextRestoreGState(c);
    }
    // The arm over their roots.
    CGMutablePathRef arm = CGPathCreateMutable();
    CGPathMoveToPoint(arm, nullptr, kShoulderX - 10, kShoulderY + 1);
    CGPathAddCurveToPoint(arm, nullptr, kShoulderX - 6, kShoulderY - 14, kShoulderX + 4, kShoulderY - 24, kShoulderX + 13, kShoulderY - 29);
    CGPathAddCurveToPoint(arm, nullptr, kShoulderX + 16, kShoulderY - 18, kShoulderX + 13, kShoulderY - 6, kShoulderX + 6, kShoulderY + 2);
    CGPathCloseSubpath(arm);
    CGContextAddPath(c, arm);
    CGContextSetFillColorWithColor(c, NSColor.whiteColor.CGColor);
    CGContextFillPath(c);
    CGPathRelease(arm);
  });
}

enum Pose { kFlies, kSits, kSleeps, kSad };

CGImageRef Body(Pose pose, NSColor* tint, NSArray<NSNumber*>* slices, CGFloat scale) CF_RETURNS_RETAINED {
  return Drawn(kBodyW, kBodyH, scale, ^(CGContextRef c) {
    const CGFloat head = pose == kSleeps || pose == kSad ? 4 : 0;  // lower
    // Tail.
    for (int i = 0; i < 3; ++i) {
      CGContextSaveGState(c);
      CGContextTranslateCTM(c, 24, 23);
      CGContextRotateCTM(c, M_PI - 0.18 + i * 0.17);
      CGPathRef leaf = Leaf(24 - i * 2, 7);
      CGContextAddPath(c, leaf);
      CGContextSetFillColorWithColor(c, Between(Rgb(0xF4F8FF), tint, 0.18 + 0.2 * i).CGColor);
      CGContextFillPath(c);
      CGPathRelease(leaf);
      CGContextRestoreGState(c);
    }
    if (pose != kFlies) {
      // Feet on the wire.
      CGContextSetStrokeColorWithColor(c, Rgb(0xE08F35).CGColor);
      CGContextSetLineWidth(c, 1.8);
      CGContextSetLineCap(c, kCGLineCapRound);
      for (CGFloat x : {45.0, 52.0}) {
        CGContextMoveToPoint(c, x, 33);
        CGContextAddLineToPoint(c, x + 0.6, 39.6);
        CGContextAddLineToPoint(c, x + 4, 40);
        CGContextStrokePath(c);
      }
    }
    // Body and head in one line.
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, nullptr, 14, 21);
    CGPathAddCurveToPoint(p, nullptr, 30, 13, 48, 11, 58, 12 + head * 0.5);
    CGPathAddCurveToPoint(p, nullptr, 62, 5 + head, 76, 4 + head, 80, 14 + head);
    CGPathAddCurveToPoint(p, nullptr, 81, 22 + head, 73, 27 + head * 0.4, 66, 32);
    CGPathAddCurveToPoint(p, nullptr, 52, 41, 28, 34, 14, 21);
    CGPathCloseSubpath(p);
    CGContextSaveGState(c);
    CGContextAddPath(c, p);
    CGContextClip(c);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSArray* colors = @[ (id)NSColor.whiteColor.CGColor, (id)Rgb(0xF2F7FF).CGColor, (id)Rgb(0xB9CBE8).CGColor ];
    const CGFloat stops[] = {0, 0.5, 1};
    CGGradientRef g = CGGradientCreateWithColors(rgb, (__bridge CFArrayRef)colors, stops);
    CGContextDrawLinearGradient(c, g, CGPointMake(0, 6), CGPointMake(0, 40), kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    CGColorSpaceRelease(rgb);
    CGContextRestoreGState(c);
    CGPathRelease(p);
    // Beak.
    CGMutablePathRef beak = CGPathCreateMutable();
    CGPathMoveToPoint(beak, nullptr, 79, 12 + head);
    CGPathAddLineToPoint(beak, nullptr, 90, 16 + head + (pose == kSad ? 3 : 0));
    CGPathAddLineToPoint(beak, nullptr, 79.5, 19 + head);
    CGPathCloseSubpath(beak);
    CGContextAddPath(c, beak);
    CGContextSetFillColorWithColor(c, Rgb(0xF6A640).CGColor);
    CGContextFillPath(c);
    CGPathRelease(beak);
    // Eye: shut when it sleeps.
    CGContextSetFillColorWithColor(c, Rgb(0x1B2440).CGColor);
    CGContextSetStrokeColorWithColor(c, Rgb(0x1B2440).CGColor);
    if (pose == kSleeps || pose == kSad) {
      CGContextSetLineWidth(c, 1.3);
      CGContextSetLineCap(c, kCGLineCapRound);
      CGContextMoveToPoint(c, 69.5, 13 + head);
      CGContextAddQuadCurveToPoint(c, 72, 13 + head + (pose == kSad ? -2 : 2.4), 74.5, 13 + head);
      CGContextStrokePath(c);
    } else {
      CGContextFillEllipseInRect(c, CGRectMake(70, 10 + head, 4.4, 4.4));
      CGContextSetFillColorWithColor(c, NSColor.whiteColor.CGColor);
      CGContextFillEllipseInRect(c, CGRectMake(72, 10.6 + head, 1.4, 1.4));
    }
    if (pose == kFlies) return;
    // Its wing, folded along its back; the feathers still show how far it got.
    const NSInteger n = static_cast<NSInteger>(slices.count);
    for (NSInteger i = 0; i < n; ++i) {
      const double t = n > 1 ? i / static_cast<double>(n - 1) : 0;
      CGContextSaveGState(c);
      CGContextTranslateCTM(c, 58 - 8 * t, 18 + 9 * t);
      CGContextRotateCTM(c, M_PI - 0.16 + 0.10 * t);
      const CGFloat length = 40 - 13 * t, got = std::clamp(Number(slices[static_cast<NSUInteger>(i)]), 0.0, 1.0);
      CGPathRef leaf = Leaf(length, 8.5);
      CGContextAddPath(c, leaf);
      CGContextSetFillColorWithColor(c, Rgb(0xC3D2EA).CGColor);
      CGContextFillPath(c);
      CGContextSaveGState(c);
      CGContextAddPath(c, leaf);
      CGContextClip(c);
      CGContextClipToRect(c, CGRectMake(-1, -10, 1 + got * length, 20));
      CGContextSetFillColorWithColor(c, Between(NSColor.whiteColor, tint, 0.25 + 0.4 * t).CGColor);
      CGContextFillRect(c, CGRectMake(-1, -10, length + 2, 20));
      CGContextRestoreGState(c);
      CGContextAddPath(c, leaf);
      CGContextSetStrokeColorWithColor(c, Rgb(0x35518C, 0.35).CGColor);
      CGContextSetLineWidth(c, 0.6);
      CGContextStrokePath(c);
      CGPathRelease(leaf);
      CGContextRestoreGState(c);
    }
  });
}

// The wings about the shoulder, `angle` up (0: level): seen from the side, up and down is their height;
// down, they're drawn back. The far one is a little behind the near one.
void LayWings(CALayer* near, CALayer* far, double angle) {
  CATransform3D w = CATransform3DIdentity;
  w.m22 = std::cos(angle);
  w.m21 = 0.42 * std::sin(angle) * (angle > 0 ? 1 : -1);
  near.transform = w;
  CATransform3D v = w;
  v.m22 = std::cos(angle - 0.22) * 0.94;
  v.m21 = w.m21 - 0.16;
  far.transform = v;
  near.position = CGPointMake(0, 1);
  far.position = CGPointMake(7, -1);
}
double WingAngle(double wave, double effort) {
  return 0.86 - 0.98 * wave * effort - (1 - effort) * 0.25;
}

}  // namespace

@implementation TsubasaBirdLayer {
  CALayer *_body, *_near, *_far;
  CGFloat _scale;
}
- (instancetype)initWithScale:(CGFloat)scale {
  if (!(self = [super init])) return nil;
  _scale = scale;
  _pose = -1;
  _body = [CALayer layer];
  _near = [CALayer layer];
  _far = [CALayer layer];
  NSMutableArray* whole = [NSMutableArray array];
  for (int i = 0; i < 9; ++i) [whole addObject:@1];
  id wing = CFBridgingRelease(Wing(whole, TsubasaKindColor(@"paper"), scale));
  for (CALayer* w in @[ _far, _near ]) {
    w.anchorPoint = CGPointMake(kShoulderX / kWingW, kShoulderY / kWingH);
    w.bounds = CGRectMake(0, 0, kWingW, kWingH);
    w.contents = wing;
  }
  _far.opacity = 0.62f;
  _body.bounds = CGRectMake(0, 0, kBodyW, kBodyH);
  _body.anchorPoint = CGPointMake(kBodyShoulderX / kBodyW, kBodyShoulderY / kBodyH);
  for (CALayer* l in @[ _far, _body, _near ]) [self addSublayer:l];
  self.pose = 0;
  return self;
}
- (instancetype)initWithLayer:(id)layer {
  return [super initWithLayer:layer];
}
- (id<CAAction>)actionForKey:(NSString*)event {
  return nil;
}
- (void)setPose:(int)pose {
  if (pose == _pose) return;
  _pose = pose;
  NSMutableArray* whole = [NSMutableArray array];
  for (int i = 0; i < 9; ++i) [whole addObject:@1];
  _body.contents = CFBridgingRelease(Body(pose == 2 ? kSleeps : pose == 1 ? kSits : kFlies, TsubasaKindColor(@"paper"), whole, _scale));
  _near.hidden = _far.hidden = pose != 0;
}
- (void)flap:(double)phase effort:(double)effort {
  LayWings(_near, _far, WingAngle(std::sin(phase), effort));
}
@end

NSColor* TsubasaKindColor(NSString* kind) {
  static NSDictionary<NSString*, NSColor*>* colors;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    colors = @{@"picture" : Rgb(0xFF8FB1), @"film" : Rgb(0xA98BFF), @"music" : Rgb(0xFFC659), @"paper" : Rgb(0x6FB6FF), @"archive" : Rgb(0x4FD1B5), @"app" : Rgb(0xFF9A5C)};
  });
  return colors[kind ?: @""] ?: Rgb(0xA9BAD6);
}
NSString* TsubasaKindSymbol(NSString* kind) {
  return @{@"picture" : @"photo", @"film" : @"film", @"music" : @"music.note", @"paper" : @"doc.text", @"archive" : @"archivebox", @"app" : @"shippingbox"}[kind ?: @""] ?: @"doc";
}

NSArray<NSNumber*>* TsubasaSlices(NSArray* parts, NSUInteger slices, double whole) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSUInteger i = 0; i < slices; ++i) {
    if (!parts.count) {
      [out addObject:@(std::clamp(whole, 0.0, 1.0))];
      continue;
    }
    const double from = i / static_cast<double>(slices), to = (i + 1) / static_cast<double>(slices);
    double here = 0;
    for (NSArray* p in parts) {
      if (![p isKindOfClass:NSArray.class] || p.count < 3) continue;
      const double a = Number(p[0]), b = a + (Number(p[1]) - a) * Number(p[2]);
      here += std::max(0.0, std::min(b, to) - std::max(a, from));
    }
    [out addObject:@(std::clamp(here / (to - from), 0.0, 1.0))];
  }
  return out;
}

@interface TsubasaBird : NSObject {
 @public
  long long fid;
  CALayer *layer, *body, *near, *far, *trail, *dot;
  CATextLayer *name, *line;
  CATextLayer* zed;
  NSString* drawn;
  Pose pose;
  double x, y, vx, vy;  // where it is, and where to
  double toX, toY;
  double scale, beat, phase, tilt;
  double left;  // when it began to come down (0: it hasn't)
  int lane;     // -1: none yet
  float words;  // how much of its label shows (they hide when it's crowded)
  BOOL crowded;
  NSDictionary* perch;  // on its way to the wire: what to be once there
  Pose perched;
  BOOL placed, stays;
}
@end
@implementation TsubasaBird
@end

@implementation TsubasaSkyView {
  BOOL _small, _hover;
  NSMutableArray<TsubasaBird*>* _birds;
  NSArray<NSDictionary*>* _flights;
  double _speed, _wind, _last;
  CAGradientLayer *_air, *_veil;
  CALayer *_paint, *_stars, *_light, *_far, *_front, *_sky;
  CAShapeLayer* _wire;
  NSMutableArray<CALayer*>* _clouds;
  CADisplayLink* _link;
  double _hour;
  NSPoint _pointer;
  long long _over;
}

- (instancetype)initSmall:(BOOL)small {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 340, 100)])) return nil;
  _small = small;
  _birds = [NSMutableArray array];
  _clouds = [NSMutableArray array];
  _flights = @[];
  _hour = -1;
  self.wantsLayer = YES;
  self.layer.masksToBounds = YES;
  _air = [CAGradientLayer layer];
  _air.startPoint = CGPointMake(0.5, 0);
  _air.endPoint = CGPointMake(0.5, 1);
  _paint = [CALayer layer];
  _paint.contentsGravity = kCAGravityResizeAspectFill;
  _paint.masksToBounds = YES;
  // One for every sky that's open, and gone with the last.
  static __weak id kept;
  id painting = kept;
  if (!painting) {
    NSData* data = TsubasaBuiltinWallpaper(@"tsubasa:sky");
    // No larger than it's shown: the wallpaper is made for whole screens.
    CGImageSourceRef source = data ? CGImageSourceCreateWithData((__bridge CFDataRef)data, nullptr) : nullptr;
    if (source) {
      NSDictionary* o = @{(id)kCGImageSourceCreateThumbnailFromImageAlways : @YES, (id)kCGImageSourceThumbnailMaxPixelSize : @2400, (id)kCGImageSourceShouldCacheImmediately : @YES};
      kept = painting = CFBridgingRelease(CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)o));
      CFRelease(source);
    }
  }
  _paint.contents = painting;
  _veil = [CAGradientLayer layer];
  _veil.startPoint = CGPointMake(0.5, 0);
  _veil.endPoint = CGPointMake(0.5, 1);
  _stars = [CALayer layer];
  _light = [CALayer layer];
  _far = [CALayer layer];
  _sky = [CALayer layer];
  _front = [CALayer layer];
  _wire = [CAShapeLayer layer];
  _wire.fillColor = nil;
  _wire.lineWidth = 1.5;
  for (CALayer* l in @[ _air, _paint, _veil, _stars, _light, _far, _wire, _sky, _front ]) [self.layer addSublayer:l];
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityImageRole;
  self.accessibilityLabel = @"The downloads in the air";
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (CGFloat)wire {
  return self.bounds.size.height - _ground - (_small ? 16 : 34);
}
- (void)setGround:(CGFloat)ground {
  if (ground == _ground) return;
  _ground = ground;
  [self moved];
}
// The wire is somewhere else: those on it go with it, and before anyone has flown, everybody does.
- (void)moved {
  [self paint];
  [self setFlights:_flights speed:_speed];
  for (TsubasaBird* b in _birds) {
    if (b->left || (_last && b->pose == kFlies)) continue;
    b->x = b->toX;
    b->y = b->toY;
  }
}
- (CGFloat)wireAt:(CGFloat)x {
  // It sags a little between its ends.
  const double t = x / std::max<CGFloat>(1, self.bounds.size.width);
  return self.wire - (_small ? 5 : 14) * (1 - 4 * t * (1 - t));
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [_link invalidate];
  _link = nil;
  if (!self.window) return;
  [self paint];
  if (!Calm()) {
    _last = 0;
    _link = [self displayLinkWithTarget:self selector:@selector(frame:)];
    _link.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  }
  [self setFlights:_flights speed:_speed];
}

- (void)setFrameSize:(NSSize)size {
  const BOOL changed = !NSEqualSizes(size, self.frame.size);
  [super setFrameSize:size];
  if (changed) [self moved];
}

// The sky behind them: the hour's, over the painted one the built-in wallpaper has.
- (void)paint {
  const NSSize s = self.bounds.size;
  if (s.width < 1 || s.height < 1) return;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  for (CALayer* l in @[ _air, _veil, _stars, _far, _wire, _sky, _front ]) l.frame = CGRectMake(0, 0, s.width, s.height);
  // Wider than it's shown: it drifts.
  _paint.frame = CGRectMake(-40, -30, s.width + 80, s.height * 1.35 + 60);
  const double h = TheHour();
  size_t i = 0;
  while (i + 2 < std::size(kDay) && kDay[i + 1].at <= h) ++i;
  const Hour &a = kDay[i], &b = kDay[i + 1];
  const double t = std::clamp((h - a.at) / (b.at - a.at), 0.0, 1.0);
  auto mix = [&](double x, double y) { return x + (y - x) * t; };
  _air.colors = @[ (id)Between(Rgb(a.high), Rgb(b.high), t).CGColor, (id)Between(Rgb(a.low), Rgb(b.low), t).CGColor ];
  _paint.opacity = static_cast<float>(mix(a.paint, b.paint));
  NSColor* veil = Between(Rgb(a.veil), Rgb(b.veil), t);
  const double veiled = mix(a.veiled, b.veiled);
  _veil.colors = @[ (id)[veil colorWithAlphaComponent:veiled].CGColor, (id)[veil colorWithAlphaComponent:veiled * 0.55].CGColor ];
  const double stars = mix(a.stars, b.stars);
  _stars.sublayers = nil;
  if (stars > 0.05) {
    for (int k = 0; k < 2; ++k) {
      CALayer* some = [CALayer layer];
      some.frame = _stars.bounds;
      CGImageRef image = Drawn(s.width, s.height, 2, ^(CGContextRef c) {
        for (int n = 0; n < (self->_small ? 26 : 90); ++n) {
          const double r = 0.5 + 1.0 * std::pow(Roll(k + 3, n * 3 + 2), 3);
          CGContextSetFillColorWithColor(c, [NSColor colorWithWhite:1 alpha:0.35 + 0.6 * Roll(k + 9, n)].CGColor);
          CGContextFillEllipseInRect(c, CGRectMake(Roll(k + 3, n * 3) * s.width, std::pow(Roll(k + 3, n * 3 + 1), 1.3) * s.height * 0.8, 2 * r, 2 * r));
        }
      });
      some.contents = CFBridgingRelease(image);
      some.opacity = static_cast<float>(stars);
      if (!Calm()) {
        CABasicAnimation* twinkle = [CABasicAnimation animationWithKeyPath:@"opacity"];
        twinkle.fromValue = @(stars);
        twinkle.toValue = @(stars * 0.45);
        twinkle.duration = 2.6 + 1.7 * k;
        twinkle.autoreverses = YES;
        twinkle.repeatCount = HUGE_VALF;
        [some addAnimation:twinkle forKey:@"twinkle"];
      }
      [_stars addSublayer:some];
    }
  }
  // The sun over the day, the moon over the night, each from left to right.
  const BOOL night = h < 5.4 || h >= 19;
  const double across = night ? std::fmod(h - 19 + 24, 24) / 10.4 : (h - 5.4) / 13.6;
  const CGFloat r = _small ? 60 : 150;
  _light.bounds = CGRectMake(0, 0, 2 * r, 2 * r);
  const CGFloat high = s.height - _ground;
  _light.position = CGPointMake(s.width * (0.12 + 0.76 * across), high * (0.62 - 0.46 * std::sin(std::clamp(across, 0.0, 1.0) * M_PI)));
  NSColor* light = Between(Rgb(a.light), Rgb(b.light), t);
  CGImageRef disc = Drawn(2 * r, 2 * r, 2, ^(CGContextRef c) {
    Glow(c, CGPointMake(r, r), r, [light colorWithAlphaComponent:night ? 0.24 : 0.5]);
    const CGFloat d = self->_small ? 9 : 19;
    // The moon's on its own first, so the bite that makes it a crescent isn't one out of its glow.
    CGContextBeginTransparencyLayer(c, nullptr);
    CGContextSetFillColorWithColor(c, light.CGColor);
    CGContextFillEllipseInRect(c, CGRectMake(r - d, r - d, 2 * d, 2 * d));
    if (night) {
      CGContextSetBlendMode(c, kCGBlendModeDestinationOut);
      CGContextFillEllipseInRect(c, CGRectMake(r - d * 1.62, r - d * 1.18, 2 * d, 2 * d));
    }
    CGContextEndTransparencyLayer(c);
  });
  _light.contents = CFBridgingRelease(disc);
  _hour = h;
  // Clouds of its own that go by, two behind the birds and one before them.
  static NSArray* pictures;
  if (!pictures) {
    NSMutableArray* made = [NSMutableArray array];
    for (int k = 0; k < 3; ++k) {
      if (CGImageRef image = Cloud(k + 5, 420, 150)) [made addObject:CFBridgingRelease(image)];
    }
    pictures = made;
  }
  const float cloudy = static_cast<float>(night ? 0.12 : 0.42);
  while (_clouds.count < 4 && pictures.count) {
    CALayer* c = [CALayer layer];
    const NSUInteger k = _clouds.count;
    c.contents = pictures[k % pictures.count];
    const CGFloat w = (_small ? 0.42 : 1) * (k == 3 ? 520 : 300 + 60 * k);
    c.bounds = CGRectMake(0, 0, w, w * 0.36);
    c.position = CGPointMake(s.width * (0.1 + 0.3 * k), 0);
    [(k == 3 ? _front : _far) addSublayer:c];
    [_clouds addObject:c];
  }
  for (NSUInteger k = 0; k < _clouds.count; ++k) {
    _clouds[k].position = CGPointMake(_clouds[k].position.x, high * (k == 3 ? 0.80 : 0.24 + 0.17 * k));
    _clouds[k].opacity = cloudy * (k == 3 ? 0.7f : 1);
  }
  CGMutablePathRef wire = CGPathCreateMutable();
  CGPathMoveToPoint(wire, nullptr, -4, [self wireAt:-4]);
  for (CGFloat x = 0; x <= s.width + 16; x += 16) CGPathAddLineToPoint(wire, nullptr, x, [self wireAt:x]);
  _wire.path = wire;
  CGPathRelease(wire);
  _wire.strokeColor = [NSColor colorWithWhite:night ? 0.9 : 0.12 alpha:night ? 0.35 : 0.42].CGColor;
  [CATransaction commit];
}

// --- The birds ---

- (CATextLayer*)words:(CGFloat)size weight:(NSFontWeight)weight {
  CATextLayer* t = [CATextLayer layer];
  t.font = (__bridge CFTypeRef)TsubasaFont(size, weight);
  t.fontSize = size;
  t.alignmentMode = kCAAlignmentCenter;
  t.truncationMode = kCATruncationMiddle;
  t.foregroundColor = NSColor.whiteColor.CGColor;
  t.shadowOpacity = 0.55f;
  t.shadowRadius = 3;
  t.shadowOffset = CGSizeMake(0, 1);
  t.contentsScale = self.window.backingScaleFactor ?: 2;
  // New words at once: not one number fading through another.
  t.actions = @{@"contents" : NSNull.null, @"string" : NSNull.null, @"bounds" : NSNull.null, @"position" : NSNull.null};
  return t;
}

- (TsubasaBird*)birdFor:(long long)fid {
  for (TsubasaBird* b in _birds) {
    if (b->fid == fid) return b;
  }
  return nil;
}

- (TsubasaBird*)hatch:(long long)fid {
  TsubasaBird* b = [[TsubasaBird alloc] init];
  b->fid = fid;
  b->layer = [CALayer layer];
  b->trail = [CALayer layer];
  CAGradientLayer* streak = [CAGradientLayer layer];
  streak.startPoint = CGPointMake(0, 0.5);
  streak.endPoint = CGPointMake(1, 0.5);
  streak.colors = @[ (id)[NSColor colorWithWhite:1 alpha:0].CGColor, (id)[NSColor colorWithWhite:1 alpha:0.6].CGColor ];
  streak.cornerRadius = 1;
  b->trail = streak;
  b->far = [CALayer layer];
  b->body = [CALayer layer];
  b->near = [CALayer layer];
  for (CALayer* w in @[ b->far, b->near ]) {
    w.anchorPoint = CGPointMake(kShoulderX / kWingW, kShoulderY / kWingH);
    w.bounds = CGRectMake(0, 0, kWingW, kWingH);
    w.edgeAntialiasingMask = 0;
  }
  b->far.opacity = 0.62f;
  b->body.bounds = CGRectMake(0, 0, kBodyW, kBodyH);
  b->body.anchorPoint = CGPointMake(kBodyShoulderX / kBodyW, kBodyShoulderY / kBodyH);
  b->layer.shadowOpacity = 0.28f;
  b->layer.shadowRadius = 5;
  b->layer.shadowOffset = CGSizeMake(0, 4);
  for (CALayer* l in @[ b->far, b->body, b->near ]) [b->layer addSublayer:l];
  [_sky addSublayer:b->trail];
  [_sky addSublayer:b->layer];
  if (!_small) {
    b->name = [self words:11.5 weight:NSFontWeightSemibold];
    b->line = [self words:10.5 weight:NSFontWeightMedium];
    [_sky addSublayer:b->name];
    [_sky addSublayer:b->line];
  }
  b->phase = Roll(fid, 1) * 6;
  b->lane = -1;
  b->words = 1;
  [_birds addObject:b];
  return b;
}

- (void)drop:(TsubasaBird*)b {
  for (CALayer* l in @[ b->layer, b->trail ]) [l removeFromSuperlayer];
  [b->name removeFromSuperlayer];
  [b->line removeFromSuperlayer];
  [b->zed removeFromSuperlayer];
  [_birds removeObjectIdenticalTo:b];
}

- (void)setFlights:(NSArray<NSDictionary*>*)flights speed:(double)speed {
  _flights = [flights copy];
  _speed = speed;
  const NSSize s = self.bounds.size;
  if (s.width < 40 || s.height < 40 || !self.window) return;
  [CATransaction begin];
  CATransaction.disableActions = YES;
  // Lanes for those in the air, the oldest lowest; places on the wire for the rest.
  NSMutableArray<NSDictionary*>*flying = [NSMutableArray array], *sitting = [NSMutableArray array];
  for (NSDictionary* f in flights.reverseObjectEnumerator) {
    const int state = [f[@"state"] intValue];
    if (state == TsubasaFlightFlying) [flying addObject:f];
    else if (state != TsubasaFlightLanded) [sitting addObject:f];
  }
  const NSUInteger mostFlying = _small ? 6 : 14, mostSitting = _small ? 5 : 12;
  if (flying.count > mostFlying) [flying removeObjectsInRange:NSMakeRange(mostFlying, flying.count - mostFlying)];
  if (sitting.count > mostSitting) [sitting removeObjectsInRange:NSMakeRange(mostSitting, sitting.count - mostSitting)];
  NSMutableSet<NSNumber*>* seen = [NSMutableSet set];
  const CGFloat crowd = _small ? 0.42 : std::clamp(1.12 - 0.07 * flying.count, 0.52, 1.0);
  const CGFloat top = _small ? 28 : 98, bottom = self.wire - (_small ? 26 : sitting.count ? 104 : 74);
  const int lanes = 1 + std::max(0, static_cast<int>((bottom - top) / (_small ? 15 : 62)));
  NSMutableArray<TsubasaBird*>* placed = [NSMutableArray array];
  for (NSDictionary* f in flying) {
    const long long fid = [f[@"id"] longLongValue];
    [seen addObject:@(fid)];
    TsubasaBird* b = [self birdFor:fid] ?: [self hatch:fid];
    b->left = 0;
    const double size = Number(f[@"size"]), got = Number(f[@"got"]), done = size > 0 ? std::clamp(got / size, 0.0, 1.0) : 0.5;
    const double large = size > 0 ? std::clamp((std::log10(size) - 6) / 4, 0.0, 1.0) : 0.4;  // 1 MB … 10 GB
    b->scale = crowd * (0.78 + 0.42 * large);
    const double sp = Number(f[@"speed"]);
    b->beat = sp > 0 ? 1.1 + 0.75 * std::clamp(std::log10(sp / 1e5), 0.0, 3.2) : 0.8;
    const CGFloat margin = (_small ? 34 : 86);
    b->toX = margin + (s.width - 2 * margin) * done;
    // The lane with the most room round it there. It keeps the one it has while that will do.
    auto close = [&](int lane) {
      const CGFloat y = bottom - (bottom - top) * (lanes > 1 ? lane / (lanes - 1.0) : 0.45);
      double c = 0;
      for (TsubasaBird* o in placed) {
        const double dx = std::abs(o->toX - b->toX);
        const int apart = std::abs(o->lane - lane);
        if (!apart) c += std::max(0.0, (_small ? 46 : 176) - dx);
        if (apart == 1) c += 0.9 * std::max(0.0, (_small ? 26 : 112) - dx);
      }
      const CGFloat wing = y - (_small ? 20 : 58) * b->scale;
      if (b->toX - 50 < _topLeft.width && wing < _topLeft.height) c += 300;
      if (b->toX + 50 > s.width - _topRight.width && wing < _topRight.height) c += 300;
      return c + 2 * std::abs(lane - (lanes - 1) / 2.0);  // else the middle of the sky
    };
    int lane = std::min(b->lane, lanes - 1);
    double least = lane < 0 ? 1e9 : close(lane) - 36;
    for (int l = 0; l < lanes; ++l) {
      if (const double c = close(l); c < least) {
        least = c;
        lane = l;
      }
    }
    b->lane = lane;
    b->crowded = close(lane) > 90;
    b->perch = nil;
    b->toY = bottom - (bottom - top) * (lanes > 1 ? lane / (lanes - 1.0) : 0.45);
    [placed addObject:b];
    [self draw:b flight:f pose:kFlies done:done];
    if (!b->placed) {
      b->placed = YES;
      // Up from below the left edge, or (just opened) where it is already.
      b->x = _last && !Calm() ? -60 : b->toX;
      b->y = _last && !Calm() ? b->toY + 50 : b->toY;
    }
    if (b->name) {
      b->name.string = [f[@"name"] description] ?: @"";
      NSString* note = [f[@"note"] description];
      b->line.string = note.length ? note : got <= 0 ? @"Taking off" : size > 0 ? [NSString stringWithFormat:@"%d%%  ·  %@", static_cast<int>(done * 100), TsubasaSpeed(sp)] : [NSString stringWithFormat:@"%@  ·  %@", TsubasaBytes(got), TsubasaSpeed(sp)];
    }
  }
  const CGFloat step = std::min<CGFloat>(_small ? 46 : 104, (s.width - (_small ? 60 : 160)) / std::max<NSUInteger>(1, sitting.count));
  NSUInteger at = 0;
  for (NSDictionary* f in sitting) {
    const long long fid = [f[@"id"] longLongValue];
    [seen addObject:@(fid)];
    TsubasaBird* b = [self birdFor:fid] ?: [self hatch:fid];
    b->left = 0;
    const int state = [f[@"state"] intValue];
    const double size = Number(f[@"size"]), got = Number(f[@"got"]), done = size > 0 ? std::clamp(got / size, 0.0, 1.0) : 0;
    b->scale = _small ? 0.42 : 0.66;
    b->beat = 0;
    b->toX = (_small ? 40 : 92) + step * at++;
    b->toY = [self wireAt:b->toX] - 23 * b->scale;
    const Pose pose = state == TsubasaFlightFailed ? kSad : state == TsubasaFlightPaused ? kSits : kSleeps;
    b->lane = -1;
    if (!b->placed) {
      b->placed = YES;
      b->x = b->toX;
      b->y = b->toY;
    }
    if (_link && !Calm() && b->pose == kFlies && std::hypot(b->toX - b->x, b->toY - b->y) > 12) {
      // Back to the wire on its own wings.
      b->perch = f;
      b->perched = pose;
      b->beat = 2.2;
      [self draw:b flight:f pose:kFlies done:done];
    } else {
      b->perch = nil;
      [self draw:b flight:f pose:pose done:done];
    }
    b->name.string = @"";
    b->line.string = @"";
  }
  // Nobody about: one sits there anyway.
  if (!flights.count) {
    [seen addObject:@(-1)];
    TsubasaBird* b = [self birdFor:-1] ?: [self hatch:-1];
    if (!b->left) {
      b->scale = _small ? 0.44 : 0.74;
      b->toX = s.width * 0.72;
      b->toY = [self wireAt:b->toX] - 23 * b->scale;
      [self draw:b flight:@{@"kind" : @"paper"} pose:TheHour() < 5.4 || TheHour() > 22 ? kSleeps : kSits done:1];
      if (!b->placed) {
        b->placed = YES;
        b->x = b->toX;
        b->y = b->toY;
      }
    }
  }
  for (TsubasaBird* b in [_birds copy]) {
    if ([seen containsObject:@(b->fid)] || b->left) continue;
    // Gone from the list, or landed: down it comes.
    if (Calm() || !_link) {
      [self drop:b];
      continue;
    }
    b->left = Clock();
    b->name.string = b->line.string = @"";
    if (b->pose == kFlies && b->fid > 0) [self feathersFrom:b];
  }
  [self lay:0];
  [CATransaction commit];
}

- (void)draw:(TsubasaBird*)b flight:(NSDictionary*)f pose:(Pose)pose done:(double)done {
  const NSUInteger n = _small ? 6 : 9;
  NSArray<NSNumber*>* slices = TsubasaSlices([f[@"feathers"] isKindOfClass:NSArray.class] ? f[@"feathers"] : nil, n, done);
  NSMutableString* key = [NSMutableString stringWithFormat:@"%d|%@|%.2f", pose, f[@"kind"], b->scale];
  for (NSNumber* s in slices) [key appendFormat:@"|%d", static_cast<int>(s.doubleValue * 30)];
  if ([key isEqualToString:b->drawn]) return;
  b->drawn = key;
  b->pose = pose;
  NSColor* tint = TsubasaKindColor([f[@"kind"] description]);
  if (pose == kSad) tint = Rgb(0x8A93A6);
  const CGFloat scale = (self.window.backingScaleFactor ?: 2) * std::max(0.6, b->scale);
  b->body.contents = CFBridgingRelease(Body(pose, tint, slices, scale));
  b->body.opacity = pose == kSad ? 0.72f : 1;
  const BOOL flies = pose == kFlies;
  b->near.hidden = b->far.hidden = !flies;
  if (flies) {
    id wing = CFBridgingRelease(Wing(slices, tint, scale));
    b->near.contents = wing;
    b->far.contents = wing;
  }
  b->trail.hidden = !flies;
  if (pose == kSleeps && !b->zed && !_small) {
    b->zed = [self words:12 weight:NSFontWeightBold];
    b->zed.string = @"z";
    [_sky addSublayer:b->zed];
  }
  b->zed.hidden = pose != kSleeps;
}

// A few feathers fall where one came in.
- (void)feathersFrom:(TsubasaBird*)b {
  for (int i = 0; i < (_small ? 3 : 7); ++i) {
    CAShapeLayer* f = [CAShapeLayer layer];
    CGPathRef leaf = Leaf(_small ? 8 : 15, _small ? 3 : 5);
    f.path = leaf;
    CGPathRelease(leaf);
    f.fillColor = [NSColor colorWithWhite:1 alpha:0.92].CGColor;
    f.position = CGPointMake(b->x, b->y);
    f.opacity = 0;
    [_front addSublayer:f];
    const double r = Roll(b->fid + i, 4), q = Roll(b->fid + i, 5);
    CAKeyframeAnimation* fall = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    CGMutablePathRef path = CGPathCreateMutable();
    double x = b->x + (r - 0.5) * 30, y = b->y;
    CGPathMoveToPoint(path, nullptr, x, y);
    for (int k = 1; k <= 4; ++k) {
      const double nx = x + ((k + i) % 2 ? 1 : -1) * (14 + 22 * q), ny = y + (_small ? 9 : 24) + 10 * r;
      CGPathAddQuadCurveToPoint(path, nullptr, nx, y, nx * 0.6 + x * 0.4, ny);
      x = nx * 0.6 + x * 0.4;
      y = ny;
    }
    fall.path = path;
    CGPathRelease(path);
    CAKeyframeAnimation* turn = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
    turn.values = @[ @(-0.7 + r), @(0.7 + q), @(-0.6), @(0.8), @(0.1) ];
    CAKeyframeAnimation* fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = @[ @0, @1, @0.9, @0 ];
    fade.keyTimes = @[ @0, @0.1, @0.65, @1 ];
    CAAnimationGroup* g = [CAAnimationGroup animation];
    g.animations = @[ fall, turn, fade ];
    g.duration = 1.9 + 0.9 * q;
    g.beginTime = CACurrentMediaTime() + 0.07 * i;
    g.fillMode = kCAFillModeBackwards;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [f removeFromSuperlayer]; }];
    [f addAnimation:g forKey:@"fall"];
    [CATransaction commit];
  }
}

- (void)frame:(CADisplayLink*)link {
  if (self.hiddenOrHasHiddenAncestor || !(self.window.occlusionState & NSWindowOcclusionStateVisible)) {
    // Off-screen tests draw all the same.
    if (!getenv("TSUBASA_TEST_OFFSCREEN")) return;
  }
  const double now = link.timestamp, dt = _last ? std::min(0.05, now - _last) : 1 / 60.0;
  _last = now;
  if (std::abs(TheHour() - _hour) > 0.1) [self paint];
  [CATransaction begin];
  CATransaction.disableActions = YES;
  // The wind: the faster everything comes down, the faster the clouds go by.
  const double wind = 6 + (_speed > 0 ? 26 * std::clamp(std::log10(_speed / 1e5) / 3, 0.0, 1.0) : 0);
  _wind += (wind - _wind) * std::min(1.0, dt * 0.8);
  const CGFloat W = self.bounds.size.width;
  NSUInteger k = 0;
  for (CALayer* c in _clouds) {
    CGPoint p = c.position;
    p.x -= _wind * dt * (0.35 + 0.35 * k++) * (_small ? 0.5 : 1);
    if (p.x < -c.bounds.size.width / 2) p.x = W + c.bounds.size.width / 2;
    c.position = p;
  }
  _paint.transform = CATransform3DMakeTranslation(18 * std::sin(now * 0.03), 8 * std::sin(now * 0.021), 0);
  [self lay:dt];
  [CATransaction commit];
}

// Everybody a step on (dt 0: where they should be).
- (void)lay:(double)dt {
  const double now = Clock();
  const BOOL calm = !dt && (Calm() || !_link);
  for (TsubasaBird* b in [_birds copy]) {
    if (calm) {
      b->x = b->toX;
      b->y = b->toY;
    }
    double lift = 0, turn = 0, alpha = 1;
    const BOOL flies = b->pose == kFlies;
    if (b->left) {
      // Down in a long curve, past the bottom right.
      const double t = (now - b->left) / 1.5;
      if (t >= 1) {
        [self drop:b];
        continue;
      }
      b->x += dt * (b->fid < 0 ? 260 : 150);
      b->y += dt * (b->fid < 0 ? -130 : 40 + 210 * t);
      turn = b->fid < 0 ? -0.3 : 0.34 * std::min(1.0, t * 2);
      alpha = std::min(1.0, 2.4 * (1 - t));
    } else if (dt) {
      const double pull = 1 - std::exp(-dt * (flies ? 1.5 : 2.6));
      const double dx = (b->toX - b->x) * pull, dy = (b->toY - b->y) * pull;
      b->x += dx;
      b->y += dy;
      b->vy += (dy / dt - b->vy) * 0.1;
      if (b->perch && std::hypot(b->toX - b->x, b->toY - b->y) < 7) {
        const double size = Number(b->perch[@"size"]);
        b->beat = 0;
        [self draw:b flight:b->perch pose:b->perched done:size > 0 ? std::clamp(Number(b->perch[@"got"]) / size, 0.0, 1.0) : 0];
        b->perch = nil;
      }
      turn = std::clamp(b->vy * 0.004, -0.25, 0.25);
    }
    const double beat = b->left && b->fid > 0 ? 0.35 : b->fid < 0 && b->left ? 3.4 : b->beat;
    // A few beats, then a glide.
    const double cycle = std::fmod(now * 0.23 + Roll(b->fid, 2), 1), effort = b->beat > 2.4 ? 1 : std::clamp((0.72 - cycle) * 9, 0.12, 1.0);
    b->phase += dt * 2 * M_PI * beat * (0.4 + 0.6 * effort);
    const double wave = std::sin(b->phase);
    if (flies) lift = -4 * std::cos(b->phase) * effort + 5 * std::sin(now * 0.7 + Roll(b->fid, 3) * 6);
    if (b->pose == kSits && !calm && std::fmod(now + Roll(b->fid, 6) * 9, 9) < 0.4) lift = -3 * std::sin(std::fmod(now + Roll(b->fid, 6) * 9, 9) / 0.4 * M_PI);  // a hop
    const BOOL over = b->fid == _over && b->fid > 0, picked = b->fid == _picked && b->fid > 0;
    const double s = b->scale * (over || picked ? 1.12 : 1);
    const CGPoint at = CGPointMake(b->x, b->y + (calm ? 0 : lift));
    b->layer.position = at;
    // One on the wire looks the other way now and then.
    const BOOL back = !flies && !b->left && std::fmod(now * 0.11 + Roll(b->fid, 7), 1) > 0.7 && !calm;
    CATransform3D m = CATransform3DMakeScale(back ? -s : s, s, 1);
    b->layer.transform = CATransform3DConcat(m, CATransform3DMakeRotation(turn, 0, 0, 1));
    b->layer.opacity = static_cast<float>(alpha);
    LayWings(b->near, b->far, calm ? 0.35 : WingAngle(wave, effort));
    const CGFloat run = flies ? std::clamp(24 + 46 * (b->beat - 1), 10.0, 170.0) * b->scale : 0;
    b->trail.bounds = CGRectMake(0, 0, run, 2);
    b->trail.position = CGPointMake(at.x - 42 * s - run / 2, at.y + 5 * s);
    b->trail.opacity = static_cast<float>(alpha * (b->left ? 0 : 0.8));
    const CGFloat words = 190;
    const CGFloat wx = std::clamp(at.x, words / 2 + 8, std::max(words / 2 + 8, self.bounds.size.width - words / 2 - 8));
    b->name.frame = CGRectMake(wx - words / 2, b->y + 24 * s, words, 16);
    b->line.frame = CGRectMake(wx - words / 2 - 40, b->y + 24 * s + 15, words + 80, 15);
    // In a crowd only the one pointed at, or picked, says what it is.
    const float say = b->crowded && !over && !picked ? 0 : 1;
    b->words += (say - b->words) * static_cast<float>(dt ? std::min(1.0, dt * 7) : calm ? 1 : 0);
    b->name.opacity = b->line.opacity = b->words;
    if (b->zed) {
      const double t = calm ? 0.4 : std::fmod(now * 0.4 + Roll(b->fid, 8), 1);
      b->zed.bounds = CGRectMake(0, 0, 16, 16);
      b->zed.position = CGPointMake(at.x + 24 * s + 8 * t, at.y - 16 * s - 18 * t);
      b->zed.opacity = static_cast<float>(std::sin(t * M_PI) * 0.9);
    }
  }
}

// --- The pointer ---

- (long long)birdAt:(NSPoint)p {
  long long best = 0;
  double near = 1e9;
  for (TsubasaBird* b in _birds) {
    if (b->left) continue;
    const double d = std::hypot(p.x - b->x, (p.y - b->y) * 1.2);
    if (d < (_small ? 24 : 46) * std::max(0.7, b->scale) && d < near) {
      near = d;
      best = b->fid;
    }
  }
  return best;
}
- (void)setTsubasaHovered:(BOOL)hovered {
  if (!hovered) _over = 0;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* a in [self.trackingAreas copy]) [self removeTrackingArea:a];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseMoved:(NSEvent*)event {
  _over = [self birdAt:[self convertPoint:event.locationInWindow fromView:nil]];
  NSString* tip = nil;
  for (NSDictionary* f in _flights) {
    if ([f[@"id"] longLongValue] == _over) tip = [NSString stringWithFormat:@"%@%@", f[@"name"], f[@"note"] ? [@"\n" stringByAppendingString:[f[@"note"] description]] : @""];
  }
  if (tip != self.toolTip && ![tip isEqualToString:self.toolTip]) self.toolTip = tip;
}
- (void)mouseExited:(NSEvent*)event {
  _over = 0;
}
- (NSCursor*)tsubasaCursor {
  return _over ? NSCursor.pointingHandCursor : NSCursor.arrowCursor;
}
- (void)mouseDown:(NSEvent*)event {
  const long long fid = [self birdAt:[self convertPoint:event.locationInWindow fromView:nil]];
  if (fid > 0) {
    if (self.onPick) self.onPick(fid);
  } else if (fid < 0) {
    // The one with nothing to do: off it goes, and another comes in a while.
    TsubasaBird* b = [self birdFor:fid];
    if (Calm() || b->left) return;
    b->drawn = nil;
    [self draw:b flight:@{@"kind" : @"paper"} pose:kFlies done:1];
    b->beat = 3.4;
    b->left = Clock();
    __weak TsubasaSkyView* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      TsubasaSkyView* me = weak;
      if (me) [me setFlights:me->_flights speed:me->_speed];
    });
  } else if (self.onPick) {
    self.onPick(0);
  }
}
- (NSMenu*)menuForEvent:(NSEvent*)event {
  const long long fid = [self birdAt:[self convertPoint:event.locationInWindow fromView:nil]];
  return fid > 0 && self.menuFor ? self.menuFor(fid) : nil;
}

- (NSString*)test {
  NSMutableArray* all = [NSMutableArray array];
  for (TsubasaBird* b in _birds) [all addObject:[NSString stringWithFormat:@"%lld:%d@%.0f,%.0f", b->fid, b->pose, b->x, b->y]];
  return [NSString stringWithFormat:@"%lu birds %@", (unsigned long)_birds.count, [all componentsJoinedByString:@" "]];
}
@end
