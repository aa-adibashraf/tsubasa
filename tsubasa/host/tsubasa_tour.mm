// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The tour: the first minute in Tsubasa, and again whenever asked for (⌘T, "tour"; Settings › About).
//
// A day told by the sky, over the whole screen, with nothing in it that looks like a window. Each hour
// has one thing to do, with the keys that really do it: before dawn, take off; in the morning, ⌘T; at
// midday, along the strip; in the evening and at night, from space to space, each with its own sky;
// at night the other shortcuts are stars, and pressing one lights it. In the next dawn, what was in the
// old browser can come along. ↩ always goes on, esc goes to the end, and a click does what a key does.
//
// Everything moves by springs stepped in -step:, one clock for all of it, so a test can go to any moment
// and take its picture without a screen (TsubasaTourTest).

#import "tsubasa_tour.h"

#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>

#include <algorithm>
#include <cmath>
#include <vector>

#import "tsubasa_sky.h"
#import "tsubasa_tour_sky.h"
#import "tsubasa_views.h"
#import "tsubasa_window.h"

namespace {

bool g_calm = false;  // Reduce Motion: things fade where they'd move

struct Spring {
  double x = 0, v = 0, to = 0, k = 190, c = 25;
  bool fades = false;  // an opacity: it still takes its time with Reduce Motion
  void set(double a) { x = to = a, v = 0; }
  void step(double dt) {
    if (g_calm && !fades) {
      x = to, v = 0;
      return;
    }
    const int n = std::max(1, static_cast<int>(std::ceil(dt / 0.004)));
    for (int i = 0; i < n; ++i) {
      v += ((to - x) * k - v * c) * dt / n;
      x += v * dt / n;
    }
    if (std::fabs(to - x) < 1e-4 && std::fabs(v) < 1e-3) x = to, v = 0;
  }
};
Spring Fade(double at = 0, double k = 120) {
  Spring s;
  s.k = k, s.c = 2 * std::sqrt(k), s.fades = true;
  s.set(at);
  return s;
}
// From here to there in a set time, easing at both ends.
struct Glide {
  double from = 0, to = 0, t = 1, takes = 1;
  double x() const {
    const double e = std::clamp(t / takes, 0.0, 1.0);
    return from + (to - from) * (e < 0.5 ? 4 * e * e * e : 1 - std::pow(-2 * e + 2, 3) / 2);
  }
  void go(double where, double seconds) { from = x(), to = where, t = 0, takes = std::max(0.01, seconds); }
  void set(double where) { from = to = where, t = takes = 1; }
};

NSColor* White(CGFloat a = 1) { return [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:a]; }
NSColor* Ink(CGFloat a = 1) { return [NSColor colorWithSRGBRed:0.09 green:0.10 blue:0.25 alpha:a]; }
NSFont* Serif(CGFloat size, NSFontWeight weight = NSFontWeightRegular, BOOL italic = NO) {
  NSFontDescriptor* d = [[NSFont systemFontOfSize:size weight:weight].fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignSerif];
  if (italic) d = [d fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitItalic];
  return [NSFont fontWithDescriptor:d size:size] ?: [NSFont systemFontOfSize:size weight:weight];
}
NSAttributedString* Said(NSString* text, NSFont* font, NSColor* colour, CGFloat kern = 0) {
  return [[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : colour, NSKernAttributeName : @(kern)}];
}
CGImageRef Drawn(CGSize size, CGFloat scale, void (^draw)(CGContextRef c)) CF_RETURNS_RETAINED {
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(nullptr, static_cast<size_t>(std::ceil(size.width * scale)), static_cast<size_t>(std::ceil(size.height * scale)), 8, 0, rgb,
                                         static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Host));
  CGColorSpaceRelease(rgb);
  if (!c) return nullptr;
  CGContextScaleCTM(c, scale, scale);
  draw(c);
  CGImageRef image = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  return image;
}
// One line of words as a layer, the size of its words with `pad` round them for their shadow.
constexpr CGFloat kPad = 26;
CALayer* LineLayer(NSAttributedString* text, CGFloat scale, CGFloat shadow, NSSize* size) {
  CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
  CGFloat up, down, lead;
  const CGFloat w = static_cast<CGFloat>(CTLineGetTypographicBounds(line, &up, &down, &lead)), h = std::ceil(up + down);
  CALayer* l = [CALayer layer];
  l.contentsScale = scale;
  l.contents = CFBridgingRelease(Drawn(CGSizeMake(w + 2 * kPad, h + 2 * kPad), scale, ^(CGContextRef c) {
    if (shadow > 0) CGContextSetShadowWithColor(c, CGSizeMake(0, -1 * scale), 16 * scale, [Ink(shadow) CGColor]);
    CGContextSetTextPosition(c, kPad, kPad + down);
    CTLineDraw(line, c);
  }));
  CFRelease(line);
  l.bounds = CGRectMake(0, 0, w + 2 * kPad, h + 2 * kPad);
  if (size) *size = NSMakeSize(w, h);
  return l;
}
void Still(CALayer* l) {
  l.actions = @{@"position" : NSNull.null, @"bounds" : NSNull.null, @"opacity" : NSNull.null, @"transform" : NSNull.null, @"contents" : NSNull.null, @"hidden" : NSNull.null,
                @"sublayers" : NSNull.null, @"shadowPath" : NSNull.null, @"path" : NSNull.null, @"strokeEnd" : NSNull.null, @"onOrderIn" : NSNull.null, @"onOrderOut" : NSNull.null,
                @"backgroundColor" : NSNull.null, @"borderColor" : NSNull.null, @"cornerRadius" : NSNull.null};
}
CALayer* Plain() {
  CALayer* l = [CALayer layer];
  Still(l);
  return l;
}

}  // namespace

// --- Words: they come up one after another, and go together ---

@interface TourWords : NSObject {
 @public
  CALayer* layer;
  NSSize size;
  NSString* text;
  BOOL leaving;
}
@end
@implementation TourWords {
  struct Word {
    CALayer* layer;
    CGPoint home;
    Spring in;
    double wait;
  };
  std::vector<Word> _words;
  Spring _out;
}
- (instancetype)initWith:(NSAttributedString*)said width:(CGFloat)width centred:(BOOL)centred scale:(CGFloat)scale after:(double)after pace:(double)pace shadow:(CGFloat)shadow {
  if (!(self = [super init])) return nil;
  text = said.string;
  layer = Plain();
  _out = Fade(1, 160);
  CTTypesetterRef setter = CTTypesetterCreateWithAttributedString((__bridge CFAttributedStringRef)said);
  const CFIndex end = static_cast<CFIndex>(said.length);
  auto lines = [&](double w) {
    int n = 0;
    for (CFIndex at = 0; at < end && n < 12; ++n) at += std::max<CFIndex>(1, CTTypesetterSuggestLineBreak(setter, at, w));
    return n;
  };
  // As even as they can be, in as many lines as it takes.
  const int most = lines(width);
  if (most > 1) {
    double lo = width * 0.4, hi = width;
    for (int i = 0; i < 9; ++i) {
      const double mid = (lo + hi) / 2;
      (lines(mid) <= most ? hi : lo) = mid;
    }
    width = static_cast<CGFloat>(hi) + 1;
  }
  CGFloat y = 0, widest = 0;
  int n = 0;
  NSCharacterSet* space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
  std::vector<std::pair<size_t, CGFloat>> rows;  // where each line's words begin, and its width
  for (CFIndex at = 0; at < end;) {
    const CFIndex count = std::max<CFIndex>(1, CTTypesetterSuggestLineBreak(setter, at, width));
    CTLineRef line = CTTypesetterCreateLine(setter, CFRangeMake(at, count));
    CGFloat up, down, lead;
    const CGFloat w = static_cast<CGFloat>(CTLineGetTypographicBounds(line, &up, &down, &lead) - CTLineGetTrailingWhitespaceWidth(line));
    rows.push_back({_words.size(), w});
    widest = std::max(widest, w);
    for (CFIndex i = at; i < at + count;) {
      while (i < at + count && [space characterIsMember:[said.string characterAtIndex:static_cast<NSUInteger>(i)]]) ++i;
      CFIndex j = i;
      while (j < at + count && ![space characterIsMember:[said.string characterAtIndex:static_cast<NSUInteger>(j)]]) ++j;
      if (j > i) {
        CALayer* l = LineLayer([said attributedSubstringFromRange:NSMakeRange(static_cast<NSUInteger>(i), static_cast<NSUInteger>(j - i))], scale, shadow, nullptr);
        Still(l);
        l.anchorPoint = CGPointZero;
        l.opacity = 0;
        [layer addSublayer:l];
        Word word;
        word.layer = l;
        word.home = CGPointMake(CTLineGetOffsetForStringIndex(line, i, nullptr) - kPad, y - kPad);
        word.in = Fade(0, 90);
        word.wait = after + pace * n++;
        _words.push_back(word);
      }
      i = j;
    }
    y += std::ceil((up + down) * 1.03);
    CFRelease(line);
    at += count;
  }
  CFRelease(setter);
  if (centred) {
    for (size_t r = 0; r < rows.size(); ++r) {
      const size_t to = r + 1 < rows.size() ? rows[r + 1].first : _words.size();
      for (size_t i = rows[r].first; i < to; ++i) _words[i].home.x += (widest - rows[r].second) / 2;
    }
  }
  size = NSMakeSize(widest, y);
  layer.bounds = CGRectMake(0, 0, widest, y);
  layer.anchorPoint = CGPointZero;
  return self;
}
- (void)leave {
  leaving = YES;
  _out.to = 0;
}
- (BOOL)step:(double)dt {
  _out.step(dt);
  for (Word& w : _words) {
    if ((w.wait -= dt) <= 0) w.in.to = 1;
    w.in.step(dt);
    const double p = w.in.x;
    w.layer.position = CGPointMake(w.home.x, w.home.y + (g_calm ? 0 : (1 - p) * size.height * 0.10 + (1 - p) * 8 - (1 - _out.x) * 14));
    w.layer.opacity = static_cast<float>(std::clamp(p * _out.x, 0.0, 1.0));
  }
  return !(leaving && _out.x < 0.01);
}
@end

// --- Things to press or click ---

@interface TourItem : NSObject {
 @public
  CALayer* layer;
  NSRect frame;  // where it is now, from the top left
  NSString* label;
  void (^act)(void);
  Spring x, y, show, over;
  BOOL leaving, on;
}
- (void)step:(double)dt;
@end
@implementation TourItem
- (instancetype)init {
  if (!(self = [super init])) return nil;
  layer = Plain();
  layer.anchorPoint = CGPointZero;
  show = Fade(0, 110);
  over = Fade(0, 260);
  x.k = y.k = 150;
  x.c = y.c = 21;
  return self;
}
- (void)step:(double)dt {
  x.step(dt);
  y.step(dt);
  show.step(dt);
  over.step(dt);
  if (std::isnan(x.x)) {  // gone before it was ever placed
    layer.opacity = 0;
    return;
  }
  frame.origin = NSMakePoint(x.x, y.x);
  layer.position = CGPointMake(x.x, y.x + (g_calm ? 0 : (1 - show.x) * 16));
  layer.opacity = static_cast<float>(std::clamp(show.x, 0.0, 1.0));
}
@end

@interface TourKey : NSObject {
 @public
  CALayer *layer, *bright, *pale, *dark;
  NSString* name;
  CGFloat width;
  Spring down;
  double until;  // lit till then by a press or a click
  BOOL held;
}
@end
@implementation TourKey
@end

// Keys that go together, and what they do in words after them.
@interface TourKeys : TourItem {
 @public
  NSArray<TourKey*>* keys;
  CGFloat tall;
  BOOL beckons;  // the keys to press now: they breathe
  double age;
}
@end
@implementation TourKeys {
  CALayer* _tail;
}
+ (TourKey*)key:(NSString*)spec tall:(CGFloat)tall scale:(CGFloat)scale {
  static NSDictionary<NSString*, NSArray<NSString*>*>* known;
  if (!known) {
    known = @{
      @"cmd" : @[ @"⌘", @"command" ], @"opt" : @[ @"⌥", @"option" ], @"ctrl" : @[ @"⌃", @"control" ], @"shift" : @[ @"⇧", @"shift" ],
      @"return" : @[ @"↩", @"return" ], @"esc" : @[ @"esc", @"" ], @"space" : @[ @"", @"space" ], @"tab" : @[ @"⇥", @"tab" ],
      @"left" : @[ @"←", @"" ], @"right" : @[ @"→", @"" ], @"up" : @[ @"↑", @"" ], @"down" : @[ @"↓", @"" ], @"-" : @[ @"−", @"" ]
    };
  }
  NSArray<NSString*>* parts = [spec componentsSeparatedByString:@"|"];
  TourKey* k = [[TourKey alloc] init];
  k->name = parts[0];
  NSString* glyph = known[k->name] ? known[k->name][0] : k->name.uppercaseString;
  NSString* word = parts.count > 1 ? parts[1] : known[k->name] ? known[k->name][1] : @"";
  const BOOL small = tall < 40;
  if (small) word = @"";
  if (small && !glyph.length) glyph = @"space";
  k->width = [k->name isEqualToString:@"space"] ? tall * 2.3 : [k->name isEqualToString:@"return"] && !small ? tall * 1.42 : [k->name isEqualToString:@"esc"] ? tall * 1.35 : parts.count > 1 ? tall * 1.24 : tall;
  k->down = Spring();
  k->down.k = 520;
  k->down.c = 30;
  const CGSize size = CGSizeMake(k->width, tall);
  k->layer = Plain();
  k->layer.bounds = CGRectMake(0, 0, size.width, size.height);
  const CGFloat r = tall * 0.24;
  k->layer.shadowOpacity = 0.22f;
  k->layer.shadowRadius = tall * 0.14;
  k->layer.shadowOffset = CGSizeMake(0, tall * 0.07);
  k->layer.shadowColor = Ink().CGColor;
  CGPathRef outline = CGPathCreateWithRoundedRect(k->layer.bounds, r, r, nullptr);
  k->layer.shadowPath = outline;
  CGImageRef (^face)(BOOL) = ^CGImageRef(BOOL lit) {
    return Drawn(size, scale, ^(CGContextRef c) {
      CGPathRef p = CGPathCreateWithRoundedRect(CGRectInset(CGRectMake(0, 0, size.width, size.height), 0.5, 0.5), r - 0.5, r - 0.5, nullptr);
      CGContextAddPath(c, p);
      CGContextClip(c);
      CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
      NSArray* colours = lit ? @[ (id)White().CGColor, (id)[NSColor colorWithSRGBRed:0.90 green:0.93 blue:1 alpha:1].CGColor ] : @[ (id)White(0.30).CGColor, (id)White(0.17).CGColor ];
      CGGradientRef g = CGGradientCreateWithColors(rgb, (__bridge CFArrayRef)colours, nullptr);
      CGContextDrawLinearGradient(c, g, CGPointMake(0, size.height), CGPointZero, 0);
      CGGradientRelease(g);
      CGColorSpaceRelease(rgb);
      CGContextAddPath(c, p);
      CGContextSetStrokeColorWithColor(c, White(lit ? 1 : 0.50).CGColor);
      CGContextSetLineWidth(c, 1.6);
      CGContextStrokePath(c);
      CGPathRelease(p);
    });
  };
  CGImageRef (^print)(NSColor*) = ^CGImageRef(NSColor* ink) {
    return Drawn(size, scale, ^(CGContextRef c) {
      auto put = [&](NSString* t, NSFont* font, CGFloat centre) {
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)Said(t, font, ink));
        const CGRect b = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseOpticalBounds | kCTLineBoundsUseGlyphPathBounds);
        CGContextSetTextPosition(c, (size.width - b.size.width) / 2 - b.origin.x, centre - CGRectGetMidY(b));
        CTLineDraw(line, c);
        CFRelease(line);
      };
      if (glyph.length) put(glyph, [NSFont systemFontOfSize:tall * (glyph.length > 1 ? (small ? 0.40 : 0.28) : word.length ? 0.36 : small ? 0.50 : 0.42) weight:NSFontWeightMedium], tall * (word.length ? 0.60 : 0.50));
      if (word.length) put(word, [NSFont systemFontOfSize:tall * 0.155 weight:NSFontWeightMedium], tall * (glyph.length ? 0.22 : 0.28));
    });
  };
  k->layer.contents = CFBridgingRelease(face(NO));
  k->bright = Plain();
  k->pale = Plain();
  k->dark = Plain();
  k->bright.contents = CFBridgingRelease(face(YES));
  k->pale.contents = CFBridgingRelease(print(White(0.98)));
  k->dark.contents = CFBridgingRelease(print(Ink(0.92)));
  for (CALayer* l in @[ k->bright, k->pale, k->dark ]) {
    l.frame = k->layer.bounds;
    [k->layer addSublayer:l];
  }
  CGPathRelease(outline);
  return k;
}
- (instancetype)initWith:(NSArray<NSString*>*)specs tall:(CGFloat)height tail:(NSString*)tail scale:(CGFloat)scale {
  if (!(self = [super init])) return nil;
  tall = height;
  const CGFloat gap = tall * 0.16;
  NSMutableArray* all = [NSMutableArray array];
  CGFloat at = 0;
  for (NSString* spec in specs) {
    TourKey* k = [TourKeys key:spec tall:tall scale:scale];
    k->layer.position = CGPointMake(at + k->width / 2, tall / 2);
    [layer addSublayer:k->layer];
    [all addObject:k];
    at += k->width + gap;
  }
  keys = all;
  at -= gap;
  if (tail.length) {
    NSSize size;
    _tail = LineLayer(Said(tail, [NSFont systemFontOfSize:tall < 40 ? tall * 0.50 : tall * 0.29 weight:NSFontWeightSemibold], White(0.98)), scale, 0.35, &size);
    Still(_tail);
    _tail.anchorPoint = CGPointZero;
    _tail.position = CGPointMake(at + tall * 0.24 - kPad, (tall - size.height) / 2 - kPad);
    [layer addSublayer:_tail];
    at += tall * 0.24 + size.width;
  }
  frame.size = NSMakeSize(at, tall);
  layer.bounds = CGRectMake(0, 0, at, tall);
  return self;
}
- (void)press:(double)till {
  for (TourKey* k in keys) k->until = till;
}
- (void)step:(double)dt now:(double)now {
  [super step:dt];
  age += dt;
  int i = 0;
  for (TourKey* k in keys) {
    k->down.to = k->held || now < k->until ? 1 : 0;
    k->down.step(dt);
    const double d = std::clamp(k->down.x, -0.2, 1.2);
    // They breathe, one after another, until they're pressed.
    const double breath = beckons && !g_calm ? std::pow(std::max(0.0, std::sin(age * 2.1 - 0.45 * i)), 6) * 0.30 * std::min(1.0, age * 0.5) : 0;
    k->bright.opacity = static_cast<float>(std::clamp(d + breath * (1 - d) + over.x * 0.16, 0.0, 1.0));
    k->dark.opacity = static_cast<float>(std::clamp(d, 0.0, 1.0));
    k->pale.opacity = static_cast<float>(std::clamp(1 - d, 0.0, 1.0));
    const double s = g_calm ? 1 : 1 - 0.07 * d + over.x * 0.02;
    k->layer.transform = CATransform3DConcat(CATransform3DMakeScale(s, s, 1), CATransform3DMakeTranslation(0, g_calm ? 0 : d * tall * 0.05, 0));
    ++i;
  }
}
@end

// Words that can be clicked: a place to go, a yes or no.
@interface TourChoice : TourItem {
 @public
  CALayer *line, *mark, *ticked;
}
@end
@implementation TourChoice
- (instancetype)initWith:(NSAttributedString*)text mark:(CGFloat)circle scale:(CGFloat)scale {
  if (!(self = [super init])) return nil;
  NSSize size;
  CALayer* words = LineLayer(text, scale, 0.35, &size);
  Still(words);
  words.anchorPoint = CGPointZero;
  const CGFloat lead = circle > 0 ? circle * 1.5 : 0;
  words.position = CGPointMake(lead - kPad, -kPad);
  [layer addSublayer:words];
  frame.size = NSMakeSize(size.width + lead, size.height);
  layer.bounds = CGRectMake(0, 0, frame.size.width, size.height);
  if (circle > 0) {
    for (int i = 0; i < 2; ++i) {
      CALayer* l = Plain();
      l.frame = CGRectMake(0, (size.height - circle) / 2, circle, circle);
      l.contents = CFBridgingRelease(Drawn(CGSizeMake(circle, circle), scale, ^(CGContextRef c) {
        const CGRect r = CGRectMake(1, 1, circle - 2, circle - 2);
        CGContextSetFillColorWithColor(c, White(i ? 1 : 0.18).CGColor);
        CGContextFillEllipseInRect(c, r);
        CGContextSetStrokeColorWithColor(c, White(i ? 1 : 0.75).CGColor);
        CGContextSetLineWidth(c, 1.5);
        CGContextStrokeEllipseInRect(c, r);
        if (!i) return;
        CGContextSetStrokeColorWithColor(c, Ink().CGColor);
        CGContextSetLineWidth(c, circle * 0.10);
        CGContextSetLineCap(c, kCGLineCapRound);
        CGContextSetLineJoin(c, kCGLineJoinRound);
        CGContextMoveToPoint(c, circle * 0.29, circle * 0.49);
        CGContextAddLineToPoint(c, circle * 0.44, circle * 0.34);
        CGContextAddLineToPoint(c, circle * 0.71, circle * 0.66);
        CGContextStrokePath(c);
      }));
      [layer addSublayer:l];
      (i ? ticked : mark) = l;
    }
    ticked.opacity = 0;
  }
  line = Plain();
  line.backgroundColor = White(0.9).CGColor;
  line.frame = CGRectMake(lead, size.height + 1, size.width, 1.5);
  line.opacity = 0;
  [layer addSublayer:line];
  return self;
}
- (void)step:(double)dt {
  [super step:dt];
  line.opacity = static_cast<float>(over.x);
  ticked.opacity = on ? 1 : 0;
}
@end

// A browser that's on this Mac, to bring things from.
@interface TourBrowser : TourItem {
 @public
  CALayer *icon, *turning;
  int state;  // 0 there, 1 on its way, 2 brought
  double age, bob;
  CGFloat side;
  Spring hop;
}
@end
@implementation TourBrowser
- (void)step:(double)dt {
  [super step:dt];
  age += dt;
  hop.step(dt);
  const double lift = g_calm ? 0 : 5 * std::sin(age * 1.1 + bob) + 8 * over.x + 26 * hop.x;
  const double s = 1 + 0.05 * over.x;
  icon.transform = CATransform3DConcat(CATransform3DMakeScale(s, s, 1), CATransform3DMakeTranslation(0, -lift, 0));
  turning.opacity = state == 1 ? 1 : 0;
  turning.transform = CATransform3DMakeRotation(age * 4, 0, 0, 1);
}
@end

// --- Pages ---

@interface TourPage : NSObject {
 @public
  CALayer *layer, *clip, *art, *ring, *tag;
  Spring x, w, show, focus;
  int kind, wide;
  double wait;
  NSString* title;
}
@end
@implementation TourPage
@end

// --- Stars ---

namespace {

struct Star {
  double x, y;                  // in the wing's square, from its top left
  const char *keys, *name, *line;
  // What to press: modifiers (1 ⇧, 2 ⌃, 4 ⌥, 8 ⌘) and the key.
  unsigned mods;
  const char* key;
};
// 翼: from the shoulder down the arm, then the feathers from the body out to the tip.
constexpr Star kStars[] = {
    {0.86, 0.05, "cmd l", "This page’s address", "And everything you can do with the page.", 8, "l"},
    {0.70, 0.15, "ctrl tab", "The page before", "Hold control and tap tab to go further back.", 2, "tab"},
    {0.55, 0.29, "opt cmd o", "All of it at once", "Step back until every page in the space is in view.", 12, "o"},
    {0.41, 0.44, "shift cmd t", "Bring it back", "The page you just closed, right where it was.", 9, "t"},
    {0.97, 0.45, "opt shift space", "From any app", "Search from wherever you are on your Mac.", 5, "space"},
    {0.87, 0.67, "cmd f", "Find", "The words you’re after, on the page.", 8, "f"},
    {0.70, 0.83, "cmd y", "History", "Everywhere you’ve been, day by day.", 8, "y"},
    {0.49, 0.93, "opt cmd r", "Reader", "Only the article, set like a book.", 12, "r"},
    {0.27, 0.94, "opt cmd l", "Downloads", "Every file is a bird. You’ll see.", 12, "l"},
    {0.04, 0.82, "shift cmd n", "A private window", "It forgets everything once it’s closed.", 9, "n"},
};
constexpr int kStarCount = static_cast<int>(std::size(kStars));
constexpr int kLines[][2] = {{0, 1}, {1, 2}, {2, 3}, {0, 4}, {1, 5}, {2, 6}, {3, 7}, {3, 8}, {3, 9}};

enum Scene { kDark, kStart, kStrip, kSpaces, kStarlight, kDawn, kGone };

struct Later {
  double at;
  void (^what)(void);
};

NSArray<NSString*>* Places() {
  return @[ @"wikipedia.org", @"youtube.com", @"github.com", @"google.com", @"reddit.com", @"nytimes.com", @"apple.com", @"openstreetmap.org", @"bbc.com", @"spotify.com", @"netflix.com",
            @"amazon.com", @"maps.google.com", @"mail.google.com", @"news.ycombinator.com", @"tsubasa.download", @"x.com", @"instagram.com", @"figma.com", @"notion.so", @"linear.app", @"claude.ai" ];
}

}  // namespace

@interface TsubasaTour : NSObject {
 @public
  CALayer *_under, *_over;
  TsubasaTourSky* _sky;
}
@property(copy, nullable) void (^bring)(NSDictionary* source, void (^done)(NSString* summary));
@property(copy, nullable) BOOL (^isDefault)(void);
@property(copy, nullable) void (^makeDefault)(void (^done)(void));
@property(copy, nullable) void (^wantsText)(BOOL wants);  // the typed line is there, or gone
@property(copy, nullable) void (^says)(NSString* words);  // for VoiceOver
@property(copy, nullable) void (^itemsChanged)(void);
@property(copy, nullable) void (^finished)(void);
@end

@implementation TsubasaTour {
  NSSize _size;
  CGFloat _u, _scale;
  double _time;
  std::vector<Later> _later;
  Scene _scene;
  int _beat;
  BOOL _done;      // what the hour asks for has been done
  int _climb;

  Glide _hour, _rise;
  Spring _cameraX, _cameraY, _leanX, _leanY;

  NSMutableArray<TourWords*>* _leaving;
  TourWords *_when, *_head, *_body, *_name, *_line;
  NSMutableArray<TourItem*>* _items;
  NSMutableArray<TourKeys*>* _row;  // the keys in the middle, side by side
  TourKeys *_goOn, *_skip;
  TourItem *_hovered, *_focused;
  CAShapeLayer* _halo;  // round the item the keyboard is on
  NSEventModifierFlags _mods;

  // ⌘T's line.
  BOOL _asking;
  NSString* _typed;
  CALayer *_typedLayer, *_ghostLayer, *_caret;
  NSString *_typedDrawn;
  Spring _lineShow;
  CGFloat _typedWidth, _ghostWidth, _lineTall;
  Spring _caretX;
  double _typedAt;

  // The strip.
  CALayer* _strip;
  NSMutableArray<NSMutableArray<TourPage*>*>* _spaces;
  int _space, _at[3];
  Spring _along, _down, _zoom, _pages;
  BOOL _overview;
  double _pan, _pannedAt;
  int _moves;
  unsigned _seen;  // the spaces been to

  // The stars.
  CALayer* _wing;
  NSMutableArray<CALayer*>*_stars, *_flares, *_names;
  CAShapeLayer* _faint;
  NSMutableArray<CAShapeLayer*>* _threads;
  std::vector<Spring> _glow, _thread;
  Spring _night;
  unsigned _lit;
  int _star;
  double _flown;  // when the whole wing was lit

  // The bird.
  TsubasaBirdLayer* _bird;
  CALayer* _z;
  CAShapeLayer* _wire;
  Spring _birdX, _birdY, _birdSize, _birdFace, _wireShow;
  double _phase;
  BOOL _perched, _sleepy;

  // What can come along.
  NSArray<NSDictionary*>* _found;
  TourChoice* _default;
  CALayer* _black;
  Spring _dark;
}

- (instancetype)initWithSize:(NSSize)size scale:(CGFloat)scale {
  if (!(self = [super init])) return nil;
  _scale = scale;
  _sky = [[TsubasaTourSky alloc] init];
  _under = Plain();
  _over = Plain();
  _under.geometryFlipped = _over.geometryFlipped = YES;
  _leaving = [NSMutableArray array];
  _items = [NSMutableArray array];
  _row = [NSMutableArray array];
  _hour.set(5);
  _rise.set(0);
  _cameraX.k = 3.2, _cameraX.c = 3.6;
  _cameraY.k = 5, _cameraY.c = 4.5;
  _leanX.k = _leanY.k = 14, _leanX.c = _leanY.c = 7.5;

  _strip = Plain();
  [_under addSublayer:_strip];
  _spaces = [NSMutableArray arrayWithObjects:[NSMutableArray array], [NSMutableArray array], [NSMutableArray array], nil];
  _along.k = 120, _along.c = 20;
  _down.k = 34, _down.c = 11;
  _zoom.k = 110, _zoom.c = 20;
  _zoom.set(1);
  _pages.k = 60, _pages.c = 14;

  _wire = [CAShapeLayer layer];
  Still(_wire);
  _wire.fillColor = nil;
  _wire.strokeColor = White(0.42).CGColor;
  _wire.lineWidth = 1.6;
  [_over addSublayer:_wire];
  _wireShow = Fade(1, 30);

  _wing = Plain();
  [_over addSublayer:_wing];
  _night = Fade(0, 14);
  _star = -1;
  [self makeStars];

  _typedLayer = Plain();
  _ghostLayer = Plain();
  _caret = Plain();
  _caret.backgroundColor = White().CGColor;
  for (CALayer* l in @[ _typedLayer, _ghostLayer, _caret ]) {
    l.anchorPoint = CGPointZero;
    [_over addSublayer:l];
  }
  _lineShow = Fade(0, 120);
  _caretX.k = 700, _caretX.c = 46;
  _typed = @"";

  _bird = [[TsubasaBirdLayer alloc] initWithScale:scale * 2];
  _bird.shadowOpacity = 0.26f;
  _bird.shadowRadius = 7;
  _bird.shadowOffset = CGSizeMake(0, 6);
  [_over addSublayer:_bird];
  _z = Plain();
  [_over addSublayer:_z];
  _birdX.k = _birdY.k = 15;
  _birdX.c = 6.6;
  _birdY.c = 6.9;
  _birdSize.k = 40, _birdSize.c = 12;
  _birdSize.set(1);
  _birdFace.k = 60, _birdFace.c = 14;
  _birdFace.set(1);
  _perched = YES;
  _sleepy = YES;

  _halo = [CAShapeLayer layer];
  Still(_halo);
  _halo.fillColor = nil;
  _halo.strokeColor = White().CGColor;
  _halo.lineWidth = 2.5;
  _halo.hidden = YES;
  [_over addSublayer:_halo];

  _black = Plain();
  _black.backgroundColor = NSColor.blackColor.CGColor;
  [_over addSublayer:_black];
  _dark = Fade(1, 3.4);
  _dark.to = 0;
  [self resize:size];
  _birdX.set(self.wirePerch.x);
  _birdY.set(self.wirePerch.y);
  [self enter:kDark];
  return self;
}

- (void)after:(double)seconds do:(void (^)(void))what {
  _later.push_back({_time + seconds, [what copy]});
}

// --- Where things are ---

- (void)resize:(NSSize)size {
  _size = size;
  _u = std::clamp(std::min(size.width / 1440, size.height / 900), 0.66, 1.8);
  _under.frame = _over.frame = CGRectMake(0, 0, size.width, size.height);
  _black.frame = CGRectMake(-200, -200, size.width + 400, size.height + 400);
  [_sky setSize:size];
  CGMutablePathRef wire = CGPathCreateMutable();
  const CGFloat y = size.height * 0.70;
  CGPathMoveToPoint(wire, nullptr, -10, y - 16);
  CGPathAddQuadCurveToPoint(wire, nullptr, size.width / 2, y + 40, size.width + 10, y - 30);
  _wire.path = wire;
  CGPathRelease(wire);
  for (NSMutableArray<TourPage*>* pages in _spaces) {
    for (TourPage* p in pages) [self paint:p];
  }
  [self layStars];
  _typedDrawn = nil;
}
- (CGPoint)wirePerch {
  // On the curve, right of its middle.
  const double t = 0.63, y = _size.height * 0.70, W = _size.width;
  return CGPointMake((1 - t) * (1 - t) * -10 + 2 * (1 - t) * t * W / 2 + t * t * (W + 10), (1 - t) * (1 - t) * (y - 16) + 2 * (1 - t) * t * (y + 40) + t * t * (y - 30));
}
- (BOOL)besidePages {
  return _scene == kStrip || _scene == kSpaces || (_scene == kStart && _beat == 2);
}
- (CGFloat)pageTall {
  return std::round(_size.height * 0.50);
}
- (CGFloat)pageTop {
  return std::round(_size.height * 0.392);
}

// --- Saying things ---

- (TourWords*)words:(NSAttributedString*)text width:(CGFloat)width centred:(BOOL)centred after:(double)after pace:(double)pace shadow:(CGFloat)shadow {
  TourWords* w = [[TourWords alloc] initWith:text width:width centred:centred scale:_scale after:after pace:pace shadow:shadow];
  [_over insertSublayer:w->layer below:_halo];
  return w;
}
- (void)drop:(TourWords* __strong*)words {
  if (!*words) return;
  [*words leave];
  [_leaving addObject:*words];
  *words = nil;
}
- (void)when:(NSString*)when head:(NSString*)head body:(NSString*)body after:(double)after {
  const BOOL left = _scene == kStarlight, pages = self.besidePages;
  const CGFloat width = left ? _size.width * 0.33 : std::min<CGFloat>(_size.width * 0.86, 980 * _u);
  if (![when isEqualToString:_when ? _when->text : @""]) {
    [self drop:&_when];
    _when = [self words:Said(when, Serif(23 * _u, NSFontWeightRegular, YES), White(0.95)) width:width centred:!left after:after pace:0.03 shadow:0.40];
  }
  [self drop:&_head];
  [self drop:&_body];
  [self drop:&_name];
  [self drop:&_line];
  const CGFloat size = _u * (pages ? 58 : left ? 60 : 84);
  _head = [self words:Said(head, Serif(size, NSFontWeightRegular), White(), -size * 0.022) width:width centred:!left after:after + 0.10 pace:0.07 shadow:0.30];
  _body = [self words:Said(body, [NSFont systemFontOfSize:18 * _u weight:NSFontWeightMedium], White(0.96)) width:std::min<CGFloat>(width, 600 * _u) centred:!left after:after + 0.35 pace:0.016 shadow:0.50];
  if (self.says) self.says([NSString stringWithFormat:@"%@. %@ %@", when, head, body]);
}
- (CGFloat)wordsTop {
  switch (_scene) {
    case kStarlight: return _size.height * 0.17;
    case kDawn: return _size.height * 0.10;
    default: return self.besidePages ? _size.height * 0.052 : _size.height * (_scene == kStart ? 0.20 : 0.17);
  }
}
// Under the words; the keys go there.
- (CGFloat)wordsFoot {
  CGFloat y = self.wordsTop;
  if (_when) y += _when->size.height + 6 * _u;
  if (_head) y += _head->size.height + 10 * _u;
  if (_body) y += _body->size.height;
  return y;
}
- (void)placeWords {
  CGFloat y = self.wordsTop;
  const BOOL left = _scene == kStarlight;
  auto put = [&](TourWords* w, CGFloat gap) {
    if (!w) return;
    w->layer.position = CGPointMake(std::round(left ? _size.width * 0.075 : (_size.width - w->size.width) / 2), std::round(y));
    y += w->size.height + gap;
  };
  put(_when, 6 * _u);
  put(_head, 10 * _u);
  put(_body, 0);
  if (_name) {
    y += 34 * _u + 60 * _u + 20 * _u;
    put(_name, 6 * _u);
    put(_line, 0);
  }
}

// --- Keys and choices ---

- (void)addItem:(TourItem*)item {
  [_items addObject:item];
  [_over insertSublayer:item->layer below:_halo];
  if (self.itemsChanged) self.itemsChanged();
}
- (void)removeItem:(TourItem*)item {
  if (!item || item->leaving) return;
  item->leaving = YES;
  item->act = nil;
  item->show.to = 0;
  if (_hovered == item) _hovered = nil;
  if (_focused == item) _focused = nil;
  [_row removeObject:static_cast<TourKeys*>(item)];
  if (item == _goOn) _goOn = nil;
  if (item == _default) _default = nil;
  if (self.itemsChanged) self.itemsChanged();
}
- (void)clearItems {
  for (TourItem* i in [_items copy]) {
    if (i != _skip) [self removeItem:i];
  }
}
- (TourKeys*)keys:(NSArray<NSString*>*)specs tail:(NSString*)tail label:(NSString*)label after:(double)after act:(void (^)(void))act {
  TourKeys* k = [[TourKeys alloc] initWith:specs tall:std::round(62 * _u) tail:tail scale:_scale];
  k->label = label;
  __weak TourKeys* weakKeys = k;
  __weak TsubasaTour* weak = self;
  k->act = ^{
    TsubasaTour* me = weak;
    if (!me) return;
    [weakKeys press:me->_time + 0.22];
    act();
  };
  [_row addObject:k];
  [self addItem:k];
  k->x.set(NAN);  // it takes its place in the row when that's laid out
  [self after:after do:^{ k->show.to = k->leaving ? 0 : 1; }];
  return k;
}
- (void)offerToGoOn:(NSString*)words after:(double)after {
  if (_goOn) return;
  __weak TsubasaTour* weak = self;
  _goOn = [self keys:@[ @"return" ] tail:words label:words after:after act:^{ [weak goOn]; }];
  _goOn->beckons = YES;
}
- (void)placeItems {
  // The row: in the middle under the words, or at their left.
  const CGFloat gap = 30 * _u;
  CGFloat wide = -gap;
  for (TourKeys* k in _row) wide += k->frame.size.width + gap;
  const CGFloat foot = self.wordsFoot;
  CGFloat x = _scene == kStarlight ? _size.width * 0.075 : (_size.width - wide) / 2;
  CGFloat y = foot + (self.besidePages ? 18 : _scene == kStarlight ? 34 : _scene == kStart ? 72 : 38) * _u;
  if (_scene == kDawn) y = _size.height * (_found.count ? 0.745 : 0.54);
  for (TourKeys* k in _row) {
    const BOOL lower = _scene == kStarlight && k == _goOn;
    const CGFloat ky = lower ? _size.height * 0.655 : y, kx = lower ? _size.width * 0.075 : x;
    if (std::isnan(k->x.x)) {
      k->x.set(kx);
      k->y.set(ky);
    }
    k->x.to = kx;
    k->y.to = ky;
    if (!lower) x += k->frame.size.width + gap;
  }
  if (_skip) {
    _skip->x.set(_size.width - _skip->frame.size.width - 34 * _u);
    _skip->y.set(30 * _u);
  }
  // Places to go, under the typed line.
  NSMutableArray<TourChoice*>* places = [NSMutableArray array];
  NSMutableArray<TourBrowser*>* browsers = [NSMutableArray array];
  for (TourItem* i in _items) {
    if (i->leaving) continue;
    if ([i isKindOfClass:TourBrowser.class]) [browsers addObject:static_cast<TourBrowser*>(i)];
    else if ([i isKindOfClass:TourChoice.class] && i != _default) [places addObject:static_cast<TourChoice*>(i)];
  }
  wide = -44 * _u;
  for (TourItem* p in places) wide += p->frame.size.width + 44 * _u;
  x = (_size.width - wide) / 2;
  for (TourItem* p in places) {
    p->x.set(x);
    p->y.set(foot + 150 * _u);
    x += p->frame.size.width + 44 * _u;
  }
  const CGFloat step = browsers.count ? std::min<CGFloat>(172 * _u, _size.width * 0.9 / browsers.count) : 0;
  x = (_size.width - step * browsers.count) / 2;
  for (TourBrowser* b in browsers) {
    b->x.set(x + (step - b->frame.size.width) / 2);
    b->y.set(foot + 48 * _u);
    x += step;
  }
  if (_default) {
    _default->x.set((_size.width - _default->frame.size.width) / 2);
    _default->y.set(_size.height * (_found.count ? 0.625 : 0.42));
  }
}

// --- The hours ---

- (void)climbTo:(double)hour {
  __weak TsubasaTour* weak = self;
  if (g_calm) {
    _hour.go(hour, 0.9);
    return;
  }
  // Up through the clouds, and out into another hour (unless they've gone on to the next already).
  _rise.go(1, 1.05);
  _cameraX.to += 0.9;
  const int climb = ++_climb;
  const double was = _hour.to;
  [self after:0.95 do:^{
    TsubasaTour* me = weak;
    if (!me || me->_climb != climb) return;
    if (me->_hour.to == was) me->_hour.go(hour, 0.35);
    [me after:0.12 do:^{
      TsubasaTour* me2 = weak;
      if (me2 && me2->_climb == climb && me2->_scene != kGone) me2->_rise.go(0, 1.25);
    }];
  }];
}

- (void)enter:(Scene)scene {
  _scene = scene;
  _beat = 0;
  _done = NO;
  [self clearItems];
  __weak TsubasaTour* weak = self;
  switch (scene) {
    case kDark: {
      [self when:@"つばさ tsubasa, Japanese for wing" head:@"Give the web wings." body:@"A minute in the air and you’ll know your way around." after:1.5];
      [self offerToGoOn:@"Take off" after:3.1];
      break;
    }
    case kStart: {
      _wireShow.to = 0;
      _sleepy = NO;
      [self climbTo:8.2];
      const double t = g_calm ? 0.4 : 1.55;
      [self when:@"8:10 in the morning" head:@"Start anywhere." body:@"Everything in Tsubasa begins with these two keys. Go on, press them." after:t];
      [self keys:@[ @"cmd", @"t" ] tail:nil label:@"Command T: where to?" after:t + 0.7 act:^{ [weak ask]; }]->beckons = YES;
      if (!_skip) {
        _skip = [[TourKeys alloc] initWith:@[ @"esc" ] tall:std::round(24 * _u) tail:@"Skip" scale:_scale];
        _skip->label = @"Skip the tour";
        _skip->act = ^{ [weak skip]; };
        [self addItem:_skip];
        [self after:t + 1.2 do:^{
          TsubasaTour* me = weak;
          if (me && me->_skip && !me->_skip->leaving) me->_skip->show.to = 1;
        }];
      }
      break;
    }
    case kStrip: {
      [self closeLine];
      if (![_spaces[0] count]) [self openPages:nil];
      _pages.to = 1;
      _hour.go(12.7, 2.6);
      _cameraX.to += 0.5;
      _moves = 0;
      [self when:@"12:40 over lunch" head:@"Pages stand side by side." body:@"Walk along them. Two fingers on the trackpad will do it too." after:0.35];
      [self keys:@[ @"opt", @"cmd", @"left" ] tail:nil label:@"Option Command Left: the page before" after:0.8 act:^{ [weak walk:-1]; }];
      [self keys:@[ @"opt", @"cmd", @"right" ] tail:nil label:@"Option Command Right: the next page" after:0.9 act:^{ [weak walk:1]; }]->beckons = YES;
      break;
    }
    case kSpaces: {
      _overview = NO;
      _pages.to = 1;
      _seen = 1;
      _hour.go(16.4, 2.2);
      _cameraX.to += 0.4;
      [self when:@"Later the same day" head:@"Now change the sky." body:@"Each space keeps its own pages, its own look, and its own logins if you like." after:0.3];
      NSArray* names = @[ @"1|Work", @"2|Home", @"3|Reading" ];
      for (int i = 0; i < 3; ++i) {
        TourKeys* k = [self keys:i ? @[ names[static_cast<NSUInteger>(i)] ] : @[ @"ctrl", names[0] ]
                            tail:nil
                           label:[NSString stringWithFormat:@"Control %d: %@", i + 1, [names[static_cast<NSUInteger>(i)] substringFromIndex:2]]
                           after:0.8 + 0.08 * i
                             act:^{ [weak goToSpace:i]; }];
        k->beckons = i == 1;
      }
      break;
    }
    case kStarlight: {
      _pages.to = 0;
      _overview = NO;
      _cameraY.to = 0;
      _hour.go(22.75, _hour.x() > 22 ? 0.3 : 2.4);
      _cameraX.to += 0.35;
      _night.to = 1;
      _sleepy = NO;
      [self when:@"10:45 at night" head:@"The rest is written up here." body:@"Ten more shortcuts, ten stars. Press any of them, or point at one, and it lights." after:0.7];
      [self offerToGoOn:@"Sleep on it" after:3.0];
      _goOn->beckons = NO;
      break;
    }
    case kDawn: {
      [self closeLine];
      _pages.to = 0;
      _overview = NO;
      _night.to = 0;
      _wireShow.to = 0;
      _sleepy = NO;
      [self climbTo:30.2];
      if (_skip) [self removeItem:_skip], _skip = nil;
      const double t = g_calm ? 0.4 : 1.6;
      const BOOL some = _found.count > 0;
      [self when:@"6:12 the next morning"
            head:some ? @"Bring your things along." : @"You know your way around."
            body:some ? @"Click a browser you’ve been using, and its bookmarks and history come over." : @"⌘T is where everything starts. The tour is in there too, any time: type “tour”."
           after:t];
      double at = t + 0.6;
      for (NSDictionary* s in _found) {
        [self addBrowser:s after:at];
        at += 0.09;
      }
      [self offerDefault:at + 0.1];
      [self offerToGoOn:@"Start browsing" after:at + 0.4];
      break;
    }
    case kGone: break;
  }
}

// ↩: on to the next hour, done or not.
- (void)goOn {
  if (_asking) {
    [self go:_typed.length ? [self completed] : @"wikipedia.org"];
    return;
  }
  switch (_scene) {
    case kDark: [self enter:kStart]; break;
    case kStart: _beat == 2 ? (void)0 : [self enter:kStrip]; break;
    case kStrip: [self enter:kSpaces]; break;
    case kSpaces: [self enter:kStarlight]; break;
    case kStarlight: [self enter:kDawn]; break;
    case kDawn: [self finish]; break;
    case kGone: break;
  }
}
- (void)skip {
  if (_scene == kGone) return;
  if (_scene == kDawn) [self finish];
  else [self enter:kDawn];
}
- (void)finish {
  if (_scene == kGone) return;
  _scene = kGone;
  [self clearItems];
  [self drop:&_when];
  [self drop:&_head];
  [self drop:&_body];
  if (!g_calm) _rise.go(1, 1.1);
  __weak TsubasaTour* weak = self;
  [self after:g_calm ? 0.35 : 0.95 do:^{
    TsubasaTour* me = weak;
    if (me.finished) me.finished();
  }];
}

// --- Morning: ⌘T ---

- (void)ask {
  if (_scene != kStart || _beat) return;
  _beat = 1;
  _asking = YES;
  [self clearItems];
  [self when:@"8:10 in the morning" head:@"Where to?" body:@"Type a place, or anything you’re wondering about, and press return." after:0.05];
  _lineShow.to = 1;
  _typedAt = _time;
  __weak TsubasaTour* weak = self;
  double at = 0.5;
  for (NSString* place in @[ @"wikipedia.org", @"youtube.com", @"github.com" ]) {
    TourChoice* c = [[TourChoice alloc] initWith:Said(place, Serif(19 * _u, NSFontWeightRegular, YES), White(0.95)) mark:0 scale:_scale];
    c->label = place;
    c->act = ^{ [weak go:place]; };
    [self addItem:c];
    [self after:at do:^{ c->show.to = c->leaving ? 0 : 1; }];
    at += 0.08;
  }
  if (self.wantsText) self.wantsText(YES);
}
- (NSString*)ending {
  if (!_typed.length || [_typed containsString:@" "]) return @"";
  NSString* low = _typed.lowercaseString;
  for (NSString* p in Places()) {
    if ([p hasPrefix:low] && p.length > low.length) return [p substringFromIndex:low.length];
  }
  return @"";
}
- (NSString*)completed {
  return [_typed stringByAppendingString:self.ending];
}
- (void)type:(NSString*)text {
  if (!_asking || [text isEqualToString:_typed]) return;
  _typed = [text copy];
  _typedAt = _time;
}
- (void)closeLine {
  if (!_asking) return;
  _asking = NO;
  _lineShow.to = 0;
  if (self.wantsText) self.wantsText(NO);
}
- (void)go:(NSString*)place {
  if (_scene != kStart || _beat == 2) return;
  _typed = place;
  [self closeLine];
  [self clearItems];
  NSString* name = [place stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  for (NSString* front in @[ @"https://", @"http://", @"www." ]) {
    if ([name.lowercaseString hasPrefix:front]) name = [name substringFromIndex:front.length];
  }
  const NSUInteger slash = [name rangeOfString:@"/"].location;
  if (slash != NSNotFound && slash > 0) name = [name substringToIndex:slash];
  if (!name.length) name = @"wikipedia.org";
  if (name.length > 30) name = [[name substringToIndex:29] stringByAppendingString:@"…"];
  _beat = 2;
  [self openPages:name];
  [self when:@"8:10 in the morning" head:@"There it is." body:@"The next one opens beside it, and the one after that." after:0.15];
  __weak TsubasaTour* weak = self;
  [self after:g_calm ? 2.4 : 3.3 do:^{
    TsubasaTour* me = weak;
    if (me && me->_scene == kStart) [me enter:kStrip];
  }];
}
- (void)drawTyped {
  NSString* end = self.ending;
  NSString* key = [NSString stringWithFormat:@"%@|%@", _typed, end];
  if ([key isEqualToString:_typedDrawn]) return;
  _typedDrawn = key;
  NSSize size = NSZeroSize;
  CGFloat points = 56 * _u;
  // A long one gets smaller, to fit.
  const CGFloat full = Said([_typed stringByAppendingString:end], Serif(points), White(), -points * 0.015).size.width;
  points *= std::min<CGFloat>(1, _size.width * 0.82 / std::max<CGFloat>(1, full));
  auto show = [&](CALayer* l, NSString* text, CGFloat alpha, CGFloat* width) {
    if (!text.length) {
      l.contents = nil;
      *width = 0;
      return;
    }
    CALayer* made = LineLayer(Said(text, Serif(points), White(alpha), -points * 0.015), _scale, 0.30, &size);
    l.contents = made.contents;
    l.bounds = made.bounds;
    *width = Said(text, Serif(points), White(), -points * 0.015).size.width;
    self->_lineTall = size.height;
  };
  show(_typedLayer, _typed, 1, &_typedWidth);
  show(_ghostLayer, _typed.length ? end : @"Anywhere at all", _typed.length ? 0.55 : 0.50, &_ghostWidth);
}

// --- Midday: the strip ---

- (void)paint:(TourPage*)p {
  const CGFloat tall = self.pageTall, most = std::round(tall * 1.50);
  p->art.contents = CFBridgingRelease(TsubasaTourPage(p->kind, p->title, NSMakeSize(most, tall), _scale));
  p->art.frame = CGRectMake(0, 0, most, tall);
  p->w.to = [self widthOf:p];
  [p->tag removeFromSuperlayer];
  NSString* name = p->kind < 0 ? p->title : TsubasaTourPageTitle(p->kind);
  NSSize size;
  CALayer* words = LineLayer(Said(name, [NSFont systemFontOfSize:12.5 * _u weight:NSFontWeightSemibold], White(0.97)), _scale, 0.45, &size);
  Still(words);
  words.anchorPoint = CGPointZero;
  p->tag = Plain();
  p->tag.anchorPoint = CGPointZero;
  p->tag.position = CGPointMake(4 * _u, -size.height - 9 * _u);
  CALayer* dot = Plain();
  const CGFloat d = 9 * _u;
  dot.frame = CGRectMake(0, (size.height - d) / 2, d, d);
  dot.cornerRadius = d / 2;
  dot.backgroundColor = TsubasaTourPageColour(p->kind).CGColor;
  dot.borderColor = White(0.9).CGColor;
  dot.borderWidth = 1.2;
  words.position = CGPointMake(d + 7 * _u - kPad, -kPad);
  [p->tag addSublayer:dot];
  [p->tag addSublayer:words];
  [p->layer addSublayer:p->tag];
}
- (double)widthOf:(TourPage*)p {
  const double steps[] = {0.79, 1.06, 1.46};
  return std::round(self.pageTall * steps[p->wide]);
}
- (void)add:(int)kind title:(NSString*)title to:(int)space after:(double)after {
  TourPage* p = [[TourPage alloc] init];
  p->kind = kind;
  p->title = title ?: @"";
  p->wide = kind == 0 && space == 0 ? 1 : kind == 6 ? 1 : 0;
  p->wait = after;
  p->layer = Plain();
  p->layer.anchorPoint = CGPointZero;
  p->layer.shadowOpacity = 0.30f;
  p->layer.shadowRadius = 26 * _u;
  p->layer.shadowOffset = CGSizeMake(0, 14 * _u);
  p->layer.shadowColor = Ink().CGColor;
  p->ring = Plain();
  p->ring.borderColor = White(0.95).CGColor;
  p->ring.borderWidth = 3 * _u;
  p->clip = Plain();
  p->clip.anchorPoint = CGPointZero;
  p->clip.masksToBounds = YES;
  p->clip.cornerCurve = p->ring.cornerCurve = kCACornerCurveContinuous;
  p->clip.cornerRadius = 16 * _u;
  p->ring.cornerRadius = 22 * _u;
  p->art = Plain();
  p->art.anchorPoint = CGPointZero;
  [p->clip addSublayer:p->art];
  [p->layer addSublayer:p->clip];
  [p->layer addSublayer:p->ring];
  [_strip addSublayer:p->layer];
  p->show.k = 46, p->show.c = 12;
  p->x.k = 120, p->x.c = 20;
  p->w.k = 150, p->w.c = 22;
  p->focus = Fade(0, 150);
  [_spaces[static_cast<NSUInteger>(space)] addObject:p];
  [self paint:p];
  p->w.set(p->w.to);
  p->x.set(NAN);
}
// The first page is where the person said (or, clicked past, one of ours); the morning's others land
// beside it, and what the other spaces have is there already.
- (void)openPages:(NSString*)place {
  if ([_spaces[0] count]) return;
  const double t = place && !g_calm ? 1 : 0;
  [self add:-1 title:place ?: @"wikipedia.org" to:0 after:0.05];
  int i = 0;
  for (NSNumber* n in @[ @0, @1, @2, @4, @3 ]) [self add:n.intValue title:nil to:0 after:0.1 + t * (1.15 + 0.22 * i++)];
  for (NSNumber* n in @[ @6, @5, @7, @4 ]) [self add:n.intValue title:nil to:1 after:0];
  for (NSNumber* n in @[ @8, @9, @10 ]) [self add:n.intValue title:nil to:2 after:0];
  _at[0] = 0;
  _at[1] = 1;
  _at[2] = 1;
  _pages.to = 1;
}
- (NSMutableArray<TourPage*>*)here {
  return _spaces[static_cast<NSUInteger>(_space)];
}
- (void)walk:(int)by {
  if ((_scene != kStrip && _scene != kSpaces) || !self.here.count) return;
  const int to = std::clamp(_at[_space] + by, 0, static_cast<int>(self.here.count) - 1);
  if (to == _at[_space]) {
    _along.v += by * 420 * _u;  // the end: it gives a little
    return;
  }
  _at[_space] = to;
  _pan = 0;
  _cameraX.to += by * 0.10;
  [self walked];
}
- (void)walked {
  if (_scene != kStrip) return;
  if (++_moves == 3 && !_done) {
    _done = YES;
    __weak TsubasaTour* weak = self;
    [self after:0.7 do:^{
      TsubasaTour* me = weak;
      if (!me || me->_scene != kStrip || me->_beat) return;
      me->_beat = 1;
      [me clearItems];
      [me when:@"12:40 over lunch" head:@"Give one more room." body:@"As wide as it needs to be. Or step back, and see them all." after:0.05];
      [me keys:@[ @"opt", @"cmd", @"-|narrower" ] tail:nil label:@"Option Command Minus: narrower" after:0.3 act:^{ [weak widen:-1]; }];
      [me keys:@[ @"=|wider" ] tail:nil label:@"Option Command Equals: wider" after:0.36 act:^{ [weak widen:1]; }]->beckons = YES;
      [me keys:@[ @"o|all of them" ] tail:nil label:@"Option Command O: all of them at once" after:0.42 act:^{ [weak look]; }];
      [me offerToGoOn:@"Go on" after:0.8];
      me->_goOn->beckons = NO;
    }];
  }
}
- (void)widen:(int)by {
  if (!self.here.count || (_scene != kStrip && _scene != kSpaces)) return;
  TourPage* p = self.here[static_cast<NSUInteger>(_at[_space])];
  const int to = std::clamp(p->wide + by, 0, 2);
  if (to == p->wide) p->w.v += by * 500 * _u;
  p->wide = to;
  p->w.to = [self widthOf:p];
  _overview = NO;
  if (_goOn) _goOn->beckons = YES;
}
- (void)look {
  if (_scene != kStrip && _scene != kSpaces) return;
  _overview = !_overview;
  if (_goOn) _goOn->beckons = YES;
}

// --- Evening: the spaces ---

- (void)goToSpace:(int)space {
  if (_scene != kSpaces || space < 0 || space > 2) return;
  if (space == _space) {
    _down.v += space == 0 ? -0.7 : 0.7;
    if (_seen != 1) return;
  }
  const int by = space - _space;
  _space = space;
  _overview = NO;
  _seen |= 1u << space;
  _down.to = space;
  _cameraY.to = 0.055 * space;
  _cameraX.to += 0.12 * by;
  const double hours[] = {12.7, 18.5, 22.75};
  _hour.go(hours[space], g_calm ? 0.8 : 1.7);
  _sleepy = space == 2;
  NSString* when[] = {@"10:20 in the morning", @"6:30 in the evening", @"10:45 at night"};
  NSString* head[] = {@"Back at work.", @"And you’re home.", @"The quiet one."};
  NSString* body[] = {@"Everything where you left it.", @"Work slid away with everything in it. It’ll be there in the morning.", @"For whatever you’re reading before the light goes out."};
  [self when:when[space] head:head[space] body:body[space] after:0.25];
  // Next, the one that hasn't been seen.
  for (TourKeys* k in _row) k->beckons = NO;
  for (NSUInteger i = 0; i < 3 && i < _row.count; ++i) {
    if (!(_seen & (1u << i)) && _row[i] != _goOn) {
      _row[i]->beckons = YES;
      break;
    }
  }
  if (_seen == 7) [self offerToGoOn:@"Look up" after:1.0];
}

// --- Night: the stars ---

- (void)makeStars {
  _stars = [NSMutableArray array];
  _flares = [NSMutableArray array];
  _names = [NSMutableArray array];
  _threads = [NSMutableArray array];
  _faint = [CAShapeLayer layer];
  Still(_faint);
  _faint.fillColor = nil;
  _faint.strokeColor = White(0.20).CGColor;
  _faint.lineWidth = 1;
  _faint.lineDashPattern = @[ @1.5, @5 ];
  _faint.lineCap = kCALineCapRound;
  [_wing addSublayer:_faint];
  _glow.assign(static_cast<size_t>(kStarCount), Fade(0, 60));
  _thread.assign(std::size(kLines), Fade(0, 22));
  for (size_t i = 0; i < std::size(kLines); ++i) {
    CAShapeLayer* l = [CAShapeLayer layer];
    Still(l);
    l.fillColor = nil;
    l.strokeColor = [NSColor colorWithSRGBRed:0.86 green:0.91 blue:1 alpha:0.9].CGColor;
    l.lineWidth = 1.4;
    l.lineCap = kCALineCapRound;
    l.strokeEnd = 0;
    [_wing addSublayer:l];
    [_threads addObject:l];
  }
  const CGFloat r = 60;
  id dot = CFBridgingRelease(Drawn(CGSizeMake(2 * r, 2 * r), _scale, ^(CGContextRef c) {
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSArray* colours = @[ (id)White().CGColor, (id)[NSColor colorWithSRGBRed:0.82 green:0.88 blue:1 alpha:0.42].CGColor, (id)[NSColor colorWithSRGBRed:0.62 green:0.72 blue:1 alpha:0.10].CGColor, (id)[NSColor colorWithSRGBRed:0.5 green:0.6 blue:1 alpha:0].CGColor ];
    const CGFloat stops[] = {0.05, 0.12, 0.42, 1};
    CGGradientRef g = CGGradientCreateWithColors(rgb, (__bridge CFArrayRef)colours, stops);
    CGContextDrawRadialGradient(c, g, CGPointMake(r, r), 0, CGPointMake(r, r), r, 0);
    CGGradientRelease(g);
    CGColorSpaceRelease(rgb);
  }));
  // Four points of light.
  id flare = CFBridgingRelease(Drawn(CGSizeMake(2 * r, 2 * r), _scale, ^(CGContextRef c) {
    CGContextTranslateCTM(c, r, r);
    CGMutablePathRef p = CGPathCreateMutable();
    for (int k = 0; k < 4; ++k) {
      const double a = k * M_PI / 2, b = a + M_PI / 4, out = r * 0.94, in = r * 0.075;
      if (!k) CGPathMoveToPoint(p, nullptr, out * std::cos(a), out * std::sin(a));
      else CGPathAddLineToPoint(p, nullptr, out * std::cos(a), out * std::sin(a));
      CGPathAddLineToPoint(p, nullptr, in * std::cos(b), in * std::sin(b));
    }
    CGPathCloseSubpath(p);
    CGContextAddPath(c, p);
    CGContextSetFillColorWithColor(c, White(0.96).CGColor);
    CGContextFillPath(c);
    CGPathRelease(p);
  }));
  for (int i = 0; i < kStarCount; ++i) {
    CALayer *star = Plain(), *light = Plain();
    star.bounds = light.bounds = CGRectMake(0, 0, 2 * r, 2 * r);
    star.contents = dot;
    light.contents = flare;
    [_wing addSublayer:star];
    [_wing addSublayer:light];
    [_stars addObject:star];
    [_flares addObject:light];
    [_names addObject:Plain()];
    [_wing addSublayer:_names.lastObject];
  }
}
- (NSRect)wingFrame {
  const CGFloat h = _size.height * 0.60, w = std::min(_size.width * 0.44, h * 1.18);
  return NSMakeRect(_size.width * 0.92 - w, _size.height * 0.13, w, h);
}
- (CGPoint)star:(int)i {
  const NSRect f = self.wingFrame;
  return CGPointMake(NSMinX(f) + kStars[i].x * f.size.width, NSMinY(f) + kStars[i].y * f.size.height);
}
- (void)layStars {
  _wing.frame = CGRectMake(0, 0, _size.width, _size.height);
  CGMutablePathRef all = CGPathCreateMutable();
  size_t n = 0;
  for (auto& l : kLines) {
    const CGPoint a = [self star:l[0]], b = [self star:l[1]];
    CGPathMoveToPoint(all, nullptr, a.x, a.y);
    CGPathAddLineToPoint(all, nullptr, b.x, b.y);
    [self thread:n++ from:l[0] to:l[1]];
  }
  _faint.path = all;
  CGPathRelease(all);
  static NSDictionary* glyphs;
  if (!glyphs) glyphs = @{@"cmd" : @"⌘", @"opt" : @"⌥", @"ctrl" : @"⌃", @"shift" : @"⇧", @"tab" : @"⇥", @"space" : @"space"};
  for (int i = 0; i < kStarCount; ++i) {
    NSMutableArray* parts = [NSMutableArray array];
    for (NSString* k in [@(kStars[i].keys) componentsSeparatedByString:@" "]) [parts addObject:glyphs[k] ?: k.uppercaseString];
    NSSize size;
    CALayer* made = LineLayer(Said([parts componentsJoinedByString:@" "], [NSFont systemFontOfSize:14.5 * _u weight:NSFontWeightSemibold], White(0.95), 0.5), _scale, 0.6, &size);
    CALayer* name = _names[static_cast<NSUInteger>(i)];
    name.contents = made.contents;
    name.bounds = made.bounds;
    const CGPoint p = [self star:i];
    // Above the arm's stars, under the feathers' tips.
    name.position = CGPointMake(p.x - (i < 4 ? 16 : 0) * _u, p.y + (i < 4 ? -32 : 33) * _u);
  }
}
- (void)thread:(size_t)n from:(int)a to:(int)b {
  CGMutablePathRef p = CGPathCreateMutable();
  const CGPoint from = [self star:a], to = [self star:b];
  CGPathMoveToPoint(p, nullptr, from.x, from.y);
  CGPathAddLineToPoint(p, nullptr, to.x, to.y);
  _threads[n].path = p;
  CGPathRelease(p);
}
- (void)light:(int)i {
  if (_scene != kStarlight || i < 0 || i >= kStarCount) return;
  const BOOL fresh = !(_lit & (1u << i));
  _lit |= 1u << i;
  _glow[static_cast<size_t>(i)].v = 7;
  _star = i;
  const Star& s = kStars[i];
  // Its threads run out to the stars next to it.
  if (fresh) {
    for (size_t n = 0; n < std::size(kLines); ++n) {
      const int a = kLines[n][0], b = kLines[n][1];
      if ((a != i && b != i) || _thread[n].to > 0) continue;
      [self thread:n from:i to:a == i ? b : a];
      _thread[n].to = 1;
    }
  }
  for (TourKeys* k in [_row copy]) {
    if (k != _goOn) [self removeItem:k];
  }
  TourKeys* k = [self keys:[@(s.keys) componentsSeparatedByString:@" "] tail:nil label:@(s.name) after:0.02 act:^{}];
  [k press:_time + 0.35];
  [self drop:&_name];
  [self drop:&_line];
  const CGFloat width = _size.width * 0.33;
  const BOOL whole = _lit == (1u << kStarCount) - 1;
  _name = [self words:Said(@(s.name), Serif(30 * _u), White(), -0.4) width:width centred:NO after:0.05 pace:0.04 shadow:0.40];
  _line = [self words:Said(@(s.line), [NSFont systemFontOfSize:16 * _u weight:NSFontWeightMedium], White(0.94)) width:width centred:NO after:0.14 pace:0.012 shadow:0.55];
  if (self.says) self.says([NSString stringWithFormat:@"%s. %s", s.name, s.line]);
  if (_goOn && __builtin_popcount(_lit) >= 3) _goOn->beckons = YES;
  if (whole && !_flown) {
    // All ten: the wing beats, once.
    _flown = _time + 0.9;
    __weak TsubasaTour* weak = self;
    [self after:0.9 do:^{
      TsubasaTour* me = weak;
      if (!me || me->_scene != kStarlight) return;
      [me when:@"10:45 at night" head:@"That’s the wing." body:@"All ten. 翼, tsubasa: it was in the stars the whole time." after:0.1];
    }];
  }
}
- (int)starAt:(CGPoint)p {
  if (_scene != kStarlight || _night.x < 0.6) return -1;
  int best = -1;
  double near = 40 * _u;
  for (int i = 0; i < kStarCount; ++i) {
    const CGPoint s = [self star:i];
    const double d = std::hypot(p.x - s.x, p.y - s.y);
    if (d < near) near = d, best = i;
  }
  return best;
}

// --- Dawn: what comes along ---

- (void)found:(NSArray<NSDictionary*>*)sources {
  NSMutableArray* some = [NSMutableArray array];
  for (NSDictionary* s in sources) {
    if (([s[@"bookmarks"] boolValue] || [s[@"history"] boolValue] || s[@"arcSidebar"]) && some.count < 6) [some addObject:s];
  }
  _found = some;
}
+ (NSURL*)appOf:(NSString*)browser {
  NSDictionary* ids = @{@"Helium" : @"net.imput.helium", @"Google Chrome" : @"com.google.Chrome", @"Chrome" : @"com.google.Chrome", @"Arc" : @"company.thebrowser.Browser", @"Dia" : @"company.thebrowser.dia",
                        @"Brave" : @"com.brave.Browser", @"Microsoft Edge" : @"com.microsoft.edgemac", @"Edge" : @"com.microsoft.edgemac", @"Vivaldi" : @"com.vivaldi.Vivaldi", @"Opera" : @"com.operasoftware.Opera",
                        @"Chromium" : @"org.chromium.Chromium", @"Firefox" : @"org.mozilla.firefox", @"Zen" : @"app.zen-browser.zen", @"Safari" : @"com.apple.Safari"};
  return ids[browser] ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:ids[browser]] : nil;
}
+ (NSImage*)iconOf:(NSString*)browser {
  NSURL* app = [self appOf:browser];
  if (app) return [NSWorkspace.sharedWorkspace iconForFile:app.path];
  return [[NSImage imageWithSystemSymbolName:@"globe" accessibilityDescription:nil] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ White() ]]];
}
- (void)addBrowser:(NSDictionary*)source after:(double)after {
  TourBrowser* b = [[TourBrowser alloc] init];
  const CGFloat side = b->side = std::round(92 * _u);
  NSString* profile = source[@"profile"];
  NSString* name = [source[@"browser"] description] ?: @"";
  // Whose it is, when a browser has several.
  NSUInteger same = 0;
  for (NSDictionary* s in _found) same += [s[@"browser"] isEqual:source[@"browser"]];
  if (same > 1 && profile.length) name = [NSString stringWithFormat:@"%@, %@", name, profile];
  b->label = [@"Bring bookmarks and history from " stringByAppendingString:name];
  b->bob = _items.count * 1.3;
  b->frame.size = NSMakeSize(side + 40 * _u, side + 34 * _u);
  b->layer.bounds = CGRectMake(0, 0, b->frame.size.width, b->frame.size.height);
  b->icon = Plain();
  b->icon.bounds = CGRectMake(0, 0, side, side);
  b->icon.position = CGPointMake(b->frame.size.width / 2, side / 2);
  b->icon.shadowOpacity = 0.30f;
  b->icon.shadowRadius = 14 * _u;
  b->icon.shadowOffset = CGSizeMake(0, 10 * _u);
  b->icon.shadowColor = Ink().CGColor;
  NSImage* image = [TsubasaTour iconOf:[source[@"browser"] description]];
  b->icon.contents = CFBridgingRelease(Drawn(CGSizeMake(side, side), _scale, ^(CGContextRef c) {
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    [image drawInRect:NSMakeRect(0, 0, side, side) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
    [NSGraphicsContext restoreGraphicsState];
  }));
  [b->layer addSublayer:b->icon];
  CAShapeLayer* turning = [CAShapeLayer layer];
  Still(turning);
  const CGFloat r = side * 0.62;
  CGMutablePathRef arc = CGPathCreateMutable();
  CGPathAddArc(arc, nullptr, 0, 0, r, 0, M_PI * 1.35, false);
  turning.path = arc;
  CGPathRelease(arc);
  turning.fillColor = nil;
  turning.strokeColor = White(0.95).CGColor;
  turning.lineWidth = 3 * _u;
  turning.lineCap = kCALineCapRound;
  turning.position = b->icon.position;
  turning.opacity = 0;
  [b->layer addSublayer:turning];
  b->turning = turning;
  [self caption:name under:b];
  __weak TsubasaTour* weak = self;
  __weak TourBrowser* weakB = b;
  b->act = ^{
    TsubasaTour* me = weak;
    TourBrowser* it = weakB;
    if (!me || !it || it->state) return;
    it->state = 1;
    it->hop.v = 9;
    [me->_items enumerateObjectsUsingBlock:^(TourItem* i, NSUInteger, BOOL*) { i->on = i == it; }];
    if (!me.bring) return;
    me.bring(source, ^(NSString* summary) {
      dispatch_async(dispatch_get_main_queue(), ^{ [weak brought:weakB said:summary]; });
    });
  };
  [self addItem:b];
  [self after:after do:^{ b->show.to = b->leaving ? 0 : 1; }];
}
- (void)caption:(NSString*)text under:(TourBrowser*)b {
  for (CALayer* l in [b->layer.sublayers copy]) {
    if ([l.name isEqualToString:@"caption"]) [l removeFromSuperlayer];
  }
  NSSize size;
  CALayer* words = LineLayer(Said(text, [NSFont systemFontOfSize:14 * _u weight:NSFontWeightSemibold], White(0.98)), _scale, 0.55, &size);
  Still(words);
  words.name = @"caption";
  words.anchorPoint = CGPointZero;
  words.position = CGPointMake((b->frame.size.width - size.width) / 2 - kPad, b->side + 13 * _u - kPad);
  [b->layer addSublayer:words];
}
- (void)brought:(TourBrowser*)b said:(NSString*)summary {
  if (!b || _scene != kDawn || b->leaving) return;
  b->state = 2;
  b->hop.v = 6;
  [self caption:@"✓ Here" under:b];
  [self drop:&_body];
  _body = [self words:Said([summary stringByAppendingString:@"."], [NSFont systemFontOfSize:18 * _u weight:NSFontWeightMedium], White(0.96)) width:600 * _u centred:YES after:0.05 pace:0.016 shadow:0.50];
  if (self.says) self.says(summary);
}
- (void)offerDefault:(double)after {
  if (!self.isDefault || !self.makeDefault || self.isDefault()) return;
  _default = [[TourChoice alloc] initWith:Said(@"Open links from other apps in Tsubasa", [NSFont systemFontOfSize:17 * _u weight:NSFontWeightSemibold], White(0.98)) mark:std::round(24 * _u) scale:_scale];
  _default->label = @"Make Tsubasa the default browser";
  __weak TsubasaTour* weak = self;
  _default->act = ^{
    TsubasaTour* me = weak;
    if (!me || !me->_default || me->_default->on) return;
    me.makeDefault(^{
      TsubasaTour* me2 = weak;
      if (me2 && me2->_default) me2->_default->on = me2.isDefault();
    });
  };
  TourChoice* c = _default;
  [self addItem:c];
  [self after:after do:^{ c->show.to = c->leaving ? 0 : 1; }];
}

// --- The keyboard ---

- (NSString*)nameOf:(NSEvent*)e {
  switch (e.keyCode) {
    case 36: case 76: return @"return";
    case 53: return @"esc";
    case 48: return @"tab";
    case 49: return @"space";
    case 123: return @"left";
    case 124: return @"right";
    case 125: return @"down";
    case 126: return @"up";
    case 51: return @"back";
  }
  if (e.keyCode >= 18 && e.keyCode <= 20 && (e.modifierFlags & NSEventModifierFlagControl)) return @[ @"1", @"2", @"3" ][e.keyCode - 18u];
  NSString* c = e.charactersIgnoringModifiers.lowercaseString ?: @"";
  // Another alphabet's keyboard: the letter ⌘ makes of it.
  if (c.length && [c characterAtIndex:0] > 127) c = [e charactersByApplyingModifiers:NSEventModifierFlagCommand].lowercaseString ?: c;
  return [c isEqualToString:@"+"] ? @"=" : [c isEqualToString:@"_"] ? @"-" : c;
}
- (void)held:(NSEventModifierFlags)mods {
  _mods = mods;
  for (TourKeys* row in _row) {
    for (TourKey* k in row->keys) {
      if ([k->name isEqualToString:@"cmd"]) k->held = (mods & NSEventModifierFlagCommand) != 0;
      if ([k->name isEqualToString:@"opt"]) k->held = (mods & NSEventModifierFlagOption) != 0;
      if ([k->name isEqualToString:@"ctrl"]) k->held = (mods & NSEventModifierFlagControl) != 0;
      if ([k->name isEqualToString:@"shift"]) k->held = (mods & NSEventModifierFlagShift) != 0;
    }
  }
}
// YES: taken. While the line's there, what's typed is its field's.
- (BOOL)key:(NSEvent*)e {
  NSString* name = [self nameOf:e];
  const NSEventModifierFlags all = e.modifierFlags;
  const unsigned m = ((all & NSEventModifierFlagShift) ? 1u : 0) | ((all & NSEventModifierFlagControl) ? 2u : 0) | ((all & NSEventModifierFlagOption) ? 4u : 0) | ((all & NSEventModifierFlagCommand) ? 8u : 0);
  // The app's own: quit, hide.
  if (m == 8 && [@[ @"q", @"h" ] containsObject:name]) return NO;
  [self held:all];
  for (TourKeys* row in _row) {
    for (TourKey* k in row->keys) {
      if ([k->name isEqualToString:name]) k->until = _time + 0.20;
    }
  }
  if ([name isEqualToString:@"esc"]) {
    if (_skip) [_skip press:_time + 0.2];
    if (!e.ARepeat) [self skip];
    return YES;
  }
  if ([name isEqualToString:@"return"] && !m) {
    if (_focused && !e.ARepeat && _focused->act && _focused != _goOn) _focused->act();
    else if (!e.ARepeat) [self goOn];
    return YES;
  }
  if ([name isEqualToString:@"tab"] && !(m & ~1u)) {
    [self focusNext:m & 1 ? -1 : 1];
    return YES;
  }
  if ([name isEqualToString:@"space"] && !m && !_asking) {
    if (_focused && _focused->act) _focused->act();
    return YES;
  }
  if (_asking) {
    // ⌘T again, a shortcut that isn't editing: nothing. Everything else is typing.
    if (m & 8) return ![@[ @"v", @"z", @"back" ] containsObject:name];
    return [@[ @"left", @"right", @"up", @"down" ] containsObject:name];
  }
  if (_scene == kStart && m == 8 && ([name isEqualToString:@"t"] || [name isEqualToString:@"l"])) [self ask];
  if (_scene == kStrip || _scene == kSpaces) {
    if (m == 12 || (!m && _scene == kStrip)) {
      if ([name isEqualToString:@"left"]) [self walk:-1];
      if ([name isEqualToString:@"right"]) [self walk:1];
    }
    if (m == 12 || m == 13) {
      if ([name isEqualToString:@"="]) [self widen:1];
      if ([name isEqualToString:@"-"]) [self widen:-1];
      if ([name isEqualToString:@"o"]) [self look];
    }
  }
  if (_scene == kSpaces) {
    if (m == 12 && [name isEqualToString:@"down"]) [self goToSpace:std::min(2, _space + 1)];
    if (m == 12 && [name isEqualToString:@"up"]) [self goToSpace:std::max(0, _space - 1)];
    if (m == 2 && name.length == 1 && [name characterAtIndex:0] >= '1' && [name characterAtIndex:0] <= '3') [self goToSpace:[name characterAtIndex:0] - '1'];
  }
  if (_scene == kStarlight) {
    for (int i = 0; i < kStarCount; ++i) {
      if (kStars[i].mods == m && [name isEqualToString:@(kStars[i].key)] && !e.ARepeat) [self light:i];
    }
  }
  return YES;
}
// ⌥⇧Space, which macOS gives to the browser wherever it's pressed.
- (void)fromAnywhere {
  [self light:4];
}
- (NSArray<TourItem*>*)live {
  NSMutableArray* all = [NSMutableArray array];
  for (TourItem* i in _items) {
    if (!i->leaving && i->act && i != _skip) [all addObject:i];
  }
  if (_skip && !_skip->leaving) [all addObject:_skip];
  return all;
}
- (void)focusNext:(int)by {
  NSArray<TourItem*>* all = self.live;
  if (!all.count) return;
  const NSInteger n = static_cast<NSInteger>(all.count);
  const NSUInteger was = _focused ? [all indexOfObjectIdenticalTo:_focused] : NSNotFound;
  const NSInteger at = was == NSNotFound ? (by > 0 ? 0 : n - 1) : (static_cast<NSInteger>(was) + by + n) % n;
  _focused = all[static_cast<NSUInteger>(at)];
  if (self.says) self.says(_focused->label);
}

// --- The pointer ---

- (TourItem*)itemAt:(CGPoint)p {
  for (TourItem* i in self.live) {
    if (i->show.x > 0.4 && NSPointInRect(p, NSInsetRect(i->frame, -12 * _u, -12 * _u))) return i;
  }
  return nil;
}
- (int)pageAt:(CGPoint)p {
  if (_scene != kStrip && _scene != kSpaces) return -1;
  int n = 0;
  for (TourPage* page in self.here) {
    if (CGRectContainsPoint(CGRectMake(page->layer.position.x, page->layer.position.y, page->w.x * _zoom.x, self.pageTall * _zoom.x), p)) return n;
    ++n;
  }
  return -1;
}
// YES: something's there to click.
- (BOOL)moved:(CGPoint)p {
  _leanX.to = p.x / _size.width - 0.5;
  _leanY.to = p.y / _size.height - 0.5;
  TourItem* was = _hovered;
  _hovered = [self itemAt:p];
  if (was != _hovered) {
    if (was) was->over.to = 0;
    if (_hovered) _hovered->over.to = 1;
  }
  const int star = [self starAt:p];
  if (star >= 0 && star != _star) [self light:star];
  return _hovered || star >= 0 || [self pageAt:p] >= 0 || std::hypot(p.x - _birdX.x, p.y - _birdY.x) < 50 * _u;
}
- (void)clicked:(CGPoint)p {
  _focused = nil;
  if (TourItem* i = [self itemAt:p]) {
    if (i->act) i->act();
    return;
  }
  const int star = [self starAt:p];
  if (star >= 0) return [self light:star];
  const int page = [self pageAt:p];
  if (page >= 0) {
    const BOOL same = page == _at[_space];
    _at[_space] = page;
    _overview = NO;
    if (!same) [self walked];
    return;
  }
  // The bird: it starts.
  if (std::hypot(p.x - _birdX.x, p.y - _birdY.x) < 60 * _u) {
    _perched = NO;
    _birdY.v = -620 * _u;
    _birdX.v = (p.x > _birdX.x ? -1 : 1) * 260 * _u;
    _bird.pose = 0;
  }
}
- (void)scrolled:(double)by {
  if ((_scene != kStrip && _scene != kSpaces) || !self.here.count) return;
  _pan += by;
  _pannedAt = _time;
  _cameraX.x += by / _size.width * 0.12;
  _cameraX.to += by / _size.width * 0.12;
}

// --- Every frame ---

- (void)layStrip:(double)dt {
  _along.step(dt);
  _down.step(dt);
  _zoom.to = _overview ? 0.52 : 1;
  _zoom.step(dt);
  _pages.step(dt);
  const CGFloat gap = 20 * _u, tall = self.pageTall, top = self.pageTop;
  for (int s = 0; s < 3; ++s) {
    double x = 0;
    int n = 0;
    NSArray<TourPage*>* pages = _spaces[static_cast<NSUInteger>(s)];
    for (TourPage* p in pages) {
      if (std::isnan(p->x.x)) p->x.set(x);
      p->x.to = x;
      p->x.step(dt);
      p->w.step(dt);
      if ((p->wait -= dt) <= 0) p->show.to = 1;
      p->show.step(dt);
      p->focus.to = n == _at[s] && s == _space && !_asking ? 1 : 0;
      p->focus.step(dt);
      x += p->w.to + gap;
      ++n;
    }
    if (s != _space || !pages.count) continue;
    // Two fingers: the page nearest the middle takes the focus as they go by.
    TourPage* at = pages[static_cast<NSUInteger>(_at[s])];
    if (_pan != 0) {
      const double middle = at->x.to + at->w.to / 2 + _pan;
      int near = _at[s], k = 0;
      double least = 1e9;
      for (TourPage* p in pages) {
        const double d = std::fabs(p->x.to + p->w.to / 2 - middle);
        if (d < least) least = d, near = k;
        ++k;
      }
      if (near != _at[s]) {
        TourPage* to = pages[static_cast<NSUInteger>(near)];
        _pan = middle - (to->x.to + to->w.to / 2);
        _at[s] = near;
        at = to;
        [self walked];
      }
      if (_time - _pannedAt > 0.16) _pan = 0;
      const double end = at->w.to * 0.42;
      _pan = std::clamp(_pan, -end, end);
    }
    _along.to = _overview ? (x - gap) / 2 : at->x.to + at->w.to / 2 + _pan;
  }
  for (int s = 0; s < 3; ++s) {
    const double off = (s - _down.x) * _size.height * 0.98;
    NSArray<TourPage*>* pages = _spaces[static_cast<NSUInteger>(s)];
    // The other spaces stand with their own page in the middle.
    double along = _along.x;
    if (s != _space && pages.count) {
      TourPage* at = pages[static_cast<NSUInteger>(_at[s])];
      along = at->x.x + at->w.x / 2;
    }
    if (s != _space && std::fabs(s - _down.x) < 0.5 && _down.v == 0) along = _along.x;
    for (TourPage* p in pages) {
      const double z = _zoom.x, sunk = (1 - _pages.x) * _size.height * 0.75 + (1 - p->show.x) * _size.height * 0.62;
      const double px = _size.width / 2 + (p->x.x - along) * z, py = top + off + (g_calm ? 0 : sunk) + (1 - z) * tall * 0.34;
      const BOOL out = px > _size.width + 60 || px + p->w.x * z < -60 || py > _size.height + 40 || py + tall * z < -80 || (g_calm && _pages.to < 0.5);
      p->layer.hidden = out;
      if (out) continue;
      p->layer.opacity = static_cast<float>(std::clamp(1 + off / (_size.height * 0.30), 0.0, 1.0));
      const double f = p->focus.x;
      p->layer.transform = CATransform3DMakeScale(z, z, 1);
      p->layer.position = CGPointMake(px, py - 6 * _u * f);
      p->layer.bounds = CGRectMake(0, 0, p->w.x, tall);
      p->clip.bounds = p->layer.bounds;
      CGPathRef shadow = CGPathCreateWithRoundedRect(p->layer.bounds, 16 * _u, 16 * _u, nullptr);
      p->layer.shadowPath = shadow;
      CGPathRelease(shadow);
      const CGFloat m = 7 * _u;
      p->ring.frame = CGRectInset(p->layer.bounds, -m, -m);
      p->ring.opacity = static_cast<float>(f * std::clamp(p->show.x * 2 - 1, 0.0, 1.0));
      p->tag.opacity = static_cast<float>((0.72 + 0.28 * f) * std::clamp(2.4 * z - 1.4, 0.0, 1.0) * std::clamp(p->show.x * 3 - 2, 0.0, 1.0) * (self.besidePages ? 1 : 0));
    }
  }
  if (_space < 3 && _spaces[static_cast<NSUInteger>(_space)].count && std::fabs(_down.x - _space) > 0.5) {
    // Just switched: the strip that's coming is where it was left.
    TourPage* at = self.here[static_cast<NSUInteger>(_at[_space])];
    _along.set(at->x.x + at->w.x / 2);
  }
}

- (void)layStarlight:(double)dt {
  _night.step(dt);
  _wing.hidden = _night.x < 0.01;
  if (_wing.hidden) return;
  _wing.opacity = static_cast<float>(std::clamp(_night.x, 0.0, 1.0));
  // The wing beats when it's whole.
  const double since = _flown ? _time - _flown : -1, beat = since > 0 && since < 2.6 && !g_calm ? std::sin(since * M_PI * 1.55) * std::exp(-since * 1.1) : 0;
  const NSRect f = self.wingFrame;
  const double cx = NSMinX(f) + f.size.width * 0.86 - _size.width / 2, cy = NSMinY(f) + f.size.height * 0.05 - _size.height / 2;
  CATransform3D t = CATransform3DMakeTranslation(-cx, -cy, 0);
  t = CATransform3DConcat(t, CATransform3DMakeScale(1 + 0.05 * beat, 1 - 0.26 * beat, 1));
  t = CATransform3DConcat(t, CATransform3DMakeRotation(0.10 * beat, 0, 0, 1));
  _wing.transform = CATransform3DConcat(t, CATransform3DMakeTranslation(cx - _leanX.x * 12 * _u, cy - _leanY.x * 8 * _u, 0));
  for (int i = 0; i < kStarCount; ++i) {
    const size_t k = static_cast<size_t>(i);
    const BOOL lit = _lit & (1u << i);
    _glow[k].to = lit ? (i == _star ? 1 : 0.72) : 0;
    _glow[k].step(dt);
    const double g = _glow[k].x, twinkle = g_calm ? 0 : 0.10 * std::sin(_time * (1.3 + 0.17 * i) + i * 2.1);
    const CGPoint p = [self star:i];
    const double come = std::clamp(_night.x * 2.2 - 0.11 * i, 0.0, 1.0);
    CALayer *star = _stars[k], *flare = _flares[k];
    star.position = flare.position = p;
    const double s = _u * (0.30 + 0.05 * twinkle * 4 + 0.62 * std::max(0.0, g)) * (0.6 + 0.4 * come);
    star.transform = CATransform3DMakeScale(s, s, 1);
    star.opacity = static_cast<float>(come * std::clamp(0.80 + twinkle + g * 0.4, 0.0, 1.0));
    const double r = _u * (0.10 + 0.52 * std::max(0.0, g)) * (1 + twinkle);
    flare.transform = CATransform3DConcat(CATransform3DMakeScale(r, r, 1), CATransform3DMakeRotation(g_calm ? 0 : 0.10 * std::sin(_time * 0.5 + i), 0, 0, 1));
    flare.opacity = static_cast<float>(std::clamp(g, 0.0, 1.0));
    _names[k].opacity = static_cast<float>(come * (0.80 + 0.20 * std::clamp(g, 0.0, 1.0)));
  }
  for (size_t n = 0; n < std::size(kLines); ++n) {
    _thread[n].step(dt);
    const bool both = (_lit & (1u << kLines[n][0])) && (_lit & (1u << kLines[n][1]));
    _threads[n].strokeEnd = std::clamp(_thread[n].x, 0.0, 1.0);
    _threads[n].opacity = both ? 0.95f : 0.45f;
  }
}

- (void)layBird:(double)dt {
  // Where it wants to be, and whether it can sit there.
  CGPoint to = CGPointMake(_size.width * 0.5, _size.height * 0.45);
  BOOL sit = NO;
  const CGFloat size = 1.18 * _u;
  switch (_scene) {
    case kDark:
      to = self.wirePerch;
      sit = YES;
      break;
    case kStart:
      if (_beat == 0 && _row.count) {
        TourKeys* k = _row.lastObject;
        to = CGPointMake(k->x.to + k->frame.size.width - k->tall * 0.45, k->y.to);
        sit = k->show.x > 0.5;
        if (!sit) to.y -= 60 * _u;
      } else if (_beat == 1) {
        // At the end of the line, following what's typed.
        to = CGPointMake(std::min<CGFloat>(_size.width * 0.93, (_size.width + _typedWidth + _ghostWidth) / 2 + 84 * _u), self.wordsFoot + 88 * _u);
      }
      if (_beat != 2) break;
      [[fallthrough]];
    case kStrip:
    case kSpaces: {
      if (!self.here.count) break;
      TourPage* p = self.here[static_cast<NSUInteger>(_at[_space])];
      const double z = _zoom.x;
      // On the page's top edge, at its right.
      to = CGPointMake(_size.width / 2 + (p->x.to + p->w.to - _along.to) * z - 52 * _u, self.pageTop + (1 - z) * self.pageTall * 0.34 - 13 * _u);
      sit = p->show.x > 0.9 && std::fabs(_down.x - _space) < 0.04 && std::fabs(_along.to - _along.x) < 30 * _u;
      if (!sit) to.y -= 46 * _u;
      break;
    }
    case kStarlight: {
      const CGPoint s = [self star:_star < 0 ? 3 : _star];
      to = CGPointMake(s.x - 84 * _u, s.y - (_star < 0 ? 60 : 34) * _u);
      if (_star == 9) to.x = s.x + 90 * _u;
      break;
    }
    case kDawn: {
      if (_goOn && _goOn->show.x > 0.6) {
        to = CGPointMake(_goOn->x.to + _goOn->tall * 1.42 * 0.62, _goOn->y.to);
        sit = YES;
      } else {
        to = CGPointMake(_size.width * 0.72, _size.height * 0.50);
      }
      for (TourItem* i in _items) {
        if ([i isKindOfClass:TourBrowser.class] && static_cast<TourBrowser*>(i)->state == 1) {
          // Round the browser it's bringing things from.
          to = CGPointMake(NSMidX(i->frame) + 86 * _u * std::cos(_time * 2.6), i->frame.origin.y + 40 * _u + 34 * _u * std::sin(_time * 2.6));
          sit = NO;
        }
      }
      break;
    }
    case kGone:
      to = CGPointMake(_size.width * 0.5, _size.height * 0.40);
      _birdSize.to = 2.1;
      break;
  }
  _birdSize.step(dt);
  const double scale = size * _birdSize.x;
  if (sit) to.y -= 22.5 * scale;
  const double dx = to.x - _birdX.x, dy = to.y - _birdY.x, away = std::hypot(dx, dy);
  if (_perched && (!sit || away > 26 * _u)) {
    _perched = NO;
    _birdY.v = std::min(_birdY.v, -210.0 * _u);
  }
  if (g_calm) {
    _birdX.set(to.x);
    _birdY.set(to.y);
    _perched = sit;
  }
  if (!_perched) {
    _birdX.to = to.x;
    // In an arc, over what's between.
    _birdY.to = to.y - std::min(110.0 * _u, away * 0.20);
    _birdX.step(dt);
    _birdY.step(dt);
    if (sit && away < 9 * _u && std::hypot(_birdX.v, _birdY.v) < 90 * _u) _perched = YES;
  } else {
    _birdX.v = _birdY.v = 0;
    _birdX.x += dx * std::min(1.0, dt * 16);
    _birdY.x += dy * std::min(1.0, dt * 16);
  }
  const double speed = std::hypot(_birdX.v, _birdY.v);
  const int pose = !_perched ? 0 : _sleepy ? 2 : 1;
  if (_bird.pose != pose) _bird.pose = pose;
  if (std::fabs(_birdX.v) > 40 * _u) _birdFace.to = _birdX.v > 0 ? 1 : -1;
  _birdFace.step(dt);
  const double effort = std::clamp(0.45 + speed / 500 - _birdY.v / 700, 0.25, 1.0);
  _phase += dt * 2 * M_PI * (1.5 + 1.5 * effort);
  [_bird flap:_phase effort:effort];
  const double bob = _perched || g_calm ? 0 : -5 * std::cos(_phase) * effort + 5 * std::sin(_time * 0.9);
  // A hop, now and then.
  const double beat = std::fmod(_time, 7.0), hop = _perched && !_sleepy && !g_calm && beat < 0.36 ? -7 * std::sin(beat / 0.36 * M_PI) : 0;
  const double face = std::fabs(_birdFace.x) < 0.25 ? (_birdFace.x < 0 ? -0.25 : 0.25) : _birdFace.x;
  const double tilt = _perched ? 0 : std::clamp(_birdY.v * 0.0011, -0.42, 0.42) * (face < 0 ? -1 : 1);
  _bird.position = CGPointMake(_birdX.x, _birdY.x + (bob + hop) * _u);
  _bird.transform = CATransform3DConcat(CATransform3DMakeScale(face * scale, scale, 1), CATransform3DMakeRotation(tilt, 0, 0, 1));
  // Asleep.
  if (pose == 2) {
    if (!_z.contents) {
      CALayer* made = LineLayer(Said(@"z", Serif(20 * _u, NSFontWeightMedium, YES), White(0.95)), _scale, 0.3, nullptr);
      _z.contents = made.contents;
      _z.bounds = made.bounds;
    }
    const double t = g_calm ? 0.4 : std::fmod(_time * 0.42, 1);
    _z.position = CGPointMake(_birdX.x + (34 + 13 * t) * scale, _birdY.x - (12 + 26 * t) * scale);
    _z.opacity = static_cast<float>(std::sin(t * M_PI));
    _z.transform = CATransform3DMakeScale(0.7 + 0.5 * t, 0.7 + 0.5 * t, 1);
  } else {
    _z.opacity = 0;
  }
}

- (void)layLine:(double)dt {
  _lineShow.step(dt);
  const double a = std::clamp(_lineShow.x, 0.0, 1.0);
  _typedLayer.opacity = _ghostLayer.opacity = static_cast<float>(a);
  if (a < 0.01) {
    _caret.opacity = 0;
    return;
  }
  [self drawTyped];
  const CGFloat wide = _typedWidth + _ghostWidth, x = (_size.width - wide) / 2, y = self.wordsFoot + 52 * _u + (1 - a) * 14;
  _typedLayer.position = CGPointMake(x - kPad, y - kPad);
  _ghostLayer.position = CGPointMake(x + _typedWidth - kPad, y - kPad);
  if (_caretX.x == 0) _caretX.set(x);
  _caretX.to = x + _typedWidth;
  _caretX.step(dt);
  const double since = _time - _typedAt;
  _caret.bounds = CGRectMake(0, 0, 3 * _u, _lineTall * 0.86);
  _caret.cornerRadius = 1.5 * _u;
  _caret.position = CGPointMake(_caretX.x - 2 * _u, y + _lineTall * 0.07);
  _caret.opacity = static_cast<float>(a * (since < 0.5 ? 1 : 0.5 + 0.5 * std::cos((since - 0.5) * 4.6)));
}

- (void)step:(double)dt {
  _time += dt;
  for (size_t i = 0; i < _later.size();) {
    if (_later[i].at <= _time) {
      void (^what)(void) = _later[i].what;
      _later.erase(_later.begin() + static_cast<std::ptrdiff_t>(i));
      what();
      i = 0;
    } else {
      ++i;
    }
  }
  [CATransaction begin];
  CATransaction.disableActions = YES;
  _hour.t += dt;
  _rise.t += dt;
  _cameraX.step(dt);
  _cameraY.step(dt);
  _leanX.step(dt);
  _leanY.step(dt);
  _dark.step(dt);
  _black.opacity = static_cast<float>(std::clamp(_dark.x, 0.0, 1.0));
  _black.hidden = _dark.x < 0.002;
  _sky.hour = _hour.x();
  _sky.rise = _rise.x();
  _sky.camera = CGPointMake(_cameraX.x + _leanX.x * 0.05, _cameraY.x - _leanY.x * 0.018);
  [self placeWords];
  [self placeItems];
  for (TourWords* w in @[ _when ?: NSNull.null, _head ?: NSNull.null, _body ?: NSNull.null, _name ?: NSNull.null, _line ?: NSNull.null ]) {
    if ((id)w != NSNull.null) [w step:dt];
  }
  for (TourWords* w in [_leaving copy]) {
    if ([w step:dt]) continue;
    [w->layer removeFromSuperlayer];
    [_leaving removeObject:w];
  }
  for (TourItem* i in [_items copy]) {
    if ([i isKindOfClass:TourKeys.class]) [static_cast<TourKeys*>(i) step:dt now:_time];
    else [i step:dt];
    if (i->leaving && i->show.x < 0.01) {
      [i->layer removeFromSuperlayer];
      [_items removeObject:i];
    }
  }
  [self layStrip:dt];
  [self layStarlight:dt];
  [self layLine:dt];
  _wireShow.step(dt);
  _wire.opacity = static_cast<float>(std::clamp(_wireShow.x, 0.0, 1.0));
  [self layBird:dt];
  _halo.hidden = !_focused;
  if (_focused) {
    const CGFloat m = 9 * _u;
    CGPathRef p = CGPathCreateWithRoundedRect(NSRectToCGRect(NSInsetRect(_focused->frame, -m, -m)), 14 * _u, 14 * _u, nullptr);
    _halo.path = p;
    CGPathRelease(p);
  }
  [CATransaction commit];
}

- (void)draw {
  [_sky drawAt:_time];
}
// Where the typed line is, for the field under it (an input method's list opens there).
- (NSRect)lineFrame {
  return NSMakeRect(_size.width * 0.1, self.wordsFoot + 52 * _u, _size.width * 0.8, 70 * _u);
}
- (NSString*)words {
  NSMutableArray* all = [NSMutableArray array];
  for (TourWords* w in @[ _when ?: NSNull.null, _head ?: NSNull.null, _body ?: NSNull.null, _name ?: NSNull.null, _line ?: NSNull.null ]) {
    if ((id)w != NSNull.null) [all addObject:w->text];
  }
  return [all componentsJoinedByString:@". "];
}
- (NSString*)test {
  NSString* names[] = {@"dark", @"start", @"strip", @"spaces", @"stars", @"dawn", @"gone"};
  NSMutableArray* items = [NSMutableArray array];
  for (TourItem* i in self.live) [items addObject:i->label];
  return [NSString stringWithFormat:@"%@.%d hour %.1f space %d page %d of %lu wide %d lit %d%@%@ \"%@\" [%@] bird %@", names[_scene], _beat, _hour.x(), _space, _at[_space], (unsigned long)self.here.count,
                                    self.here.count ? self.here[static_cast<NSUInteger>(_at[_space])]->wide : -1, __builtin_popcount(_lit), _overview ? @" overview" : @"",
                                    _asking ? [NSString stringWithFormat:@" asking \"%@\"+\"%@\"", _typed, self.ending] : @"", _head ? _head->text : @"", [items componentsJoinedByString:@" | "],
                                    _bird.pose == 0 ? @"flies" : _bird.pose == 1 ? @"sits" : @"sleeps"];
}
- (CGImageRef)picture CF_RETURNS_RETAINED {
  // A layer's own flip only counts under another.
  CALayer *under = Plain(), *over = Plain();
  under.frame = over.frame = _under.frame;  // (TsubasaTourPicture puts them back)
  [under addSublayer:_under];
  [over addSublayer:_over];
  return Drawn(CGSizeMake(_size.width, _size.height), _scale, ^(CGContextRef c) {
    const CGRect all = CGRectMake(0, 0, self->_size.width, self->_size.height);
    CGContextSetInterpolationQuality(c, kCGInterpolationNone);
    CGImageRef back = [self->_sky pictureOfFront:NO at:self->_time], front = [self->_sky pictureOfFront:YES at:self->_time];
    if (back) CGContextDrawImage(c, all, back);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    [under renderInContext:c];
    CGContextSetInterpolationQuality(c, kCGInterpolationNone);
    if (front) CGContextDrawImage(c, all, front);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    [over renderInContext:c];
    CGImageRelease(back);
    CGImageRelease(front);
  });
}
@end

// --- On the screen ---

// What VoiceOver can press.
@interface TourElement : NSAccessibilityElement
@property(copy) void (^act)(void);
@end
@implementation TourElement
- (BOOL)accessibilityPerformPress {
  if (!self.act) return NO;
  self.act();
  return YES;
}
@end

@interface TourView : NSView <NSTextFieldDelegate>
@end
@implementation TourView {
 @public
  TsubasaTour* _tour;
  NSTextField* _field;
  CADisplayLink* _link;
  CFTimeInterval _last;
}
- (instancetype)initWithFrame:(NSRect)frame scale:(CGFloat)scale {
  if (!(self = [super initWithFrame:frame])) return nil;
  _tour = [[TsubasaTour alloc] initWithSize:frame.size scale:scale];
  self.layer = [CALayer layer];
  self.wantsLayer = YES;
  self.layer.backgroundColor = NSColor.blackColor.CGColor;
  for (CALayer* l in @[ _tour->_sky.back, _tour->_under, _tour->_sky.front, _tour->_over ]) [self.layer addSublayer:l];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
  // Typing goes through a field nobody sees, so any keyboard and input method works; the tour draws it.
  _field = [[NSTextField alloc] initWithFrame:NSZeroRect];
  _field.bezeled = NO;
  _field.drawsBackground = NO;
  _field.focusRingType = NSFocusRingTypeNone;
  _field.usesSingleLineMode = YES;
  _field.font = Serif(56);
  _field.alignment = NSTextAlignmentCenter;
  _field.delegate = self;
  _field.alphaValue = 0;
  _field.accessibilityLabel = @"Where to?";
  _field.hidden = YES;
  [self addSubview:_field];
  __weak TourView* weak = self;
  _tour.wantsText = ^(BOOL wants) {
    TourView* me = weak;
    if (!me) return;
    me->_field.hidden = !wants;
    me->_field.stringValue = @"";
    [me placeField];
    [me.window makeFirstResponder:wants ? me->_field : me];
  };
  _tour.says = ^(NSString* words) {
    TourView* me = weak;
    if (me.window) NSAccessibilityPostNotificationWithUserInfo(me.window, NSAccessibilityAnnouncementRequestedNotification, @{NSAccessibilityAnnouncementKey : words, NSAccessibilityPriorityKey : @(NSAccessibilityPriorityHigh)});
  };
  _tour.itemsChanged = ^{
    TourView* me = weak;
    if (me) NSAccessibilityPostNotification(me, NSAccessibilityLayoutChangedNotification);
  };
  return self;
}
- (void)placeField {
  const NSRect r = _tour.lineFrame;
  _field.frame = NSMakeRect(r.origin.x, NSHeight(self.bounds) - NSMaxY(r), r.size.width, r.size.height);
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  if (size.width > 0 && size.height > 0) [_tour resize:size];
  [self placeField];
}
- (BOOL)acceptsFirstResponder {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)e {
  return YES;
}
- (void)begin {
  _last = 0;
  _link = [self displayLinkWithTarget:self selector:@selector(tick:)];
  _link.preferredFrameRateRange = CAFrameRateRangeMake(48, 60, 60);
  [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)end {
  [_link invalidate];
  _link = nil;
}
- (void)tick:(CADisplayLink*)link {
  if (!(self.window.occlusionState & NSWindowOcclusionStateVisible) && _last) {
    _last = 0;  // nobody's looking: it waits
    return;
  }
  const CFTimeInterval now = link.targetTimestamp;
  const double dt = _last ? std::clamp(now - _last, 0.0, 0.05) : 1 / 60.0;
  _last = now;
  const CFTimeInterval began = CACurrentMediaTime();
  [_tour step:dt];
  [_tour draw];
  // TSUBASA_TOUR_GPU=1: what a frame takes here, and how many came late, every 2 seconds.
  static const bool timed = getenv("TSUBASA_TOUR_GPU") != nullptr;
  if (!timed) return;
  static double spent, most;
  static int frames, late;
  const double took = (CACurrentMediaTime() - began) * 1000;
  spent += took, most = std::max(most, took), ++frames, late += dt > 0.025;
  if (frames < 120) return;
  fprintf(stderr, "tsubasa: tour frames: %.1f ms each, %.1f at most, %d of %d late\n", spent / frames, most, late, frames);
  spent = most = 0, frames = late = 0;
}
- (CGPoint)at:(NSEvent*)e {
  const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  return CGPointMake(p.x, NSHeight(self.bounds) - p.y);
}
- (void)mouseMoved:(NSEvent*)e {
  [([_tour moved:[self at:e]] ? NSCursor.pointingHandCursor : NSCursor.arrowCursor) set];
}
- (void)mouseDragged:(NSEvent*)e {
  [_tour moved:[self at:e]];
}
- (void)cursorUpdate:(NSEvent*)e {
}
- (void)mouseDown:(NSEvent*)e {
  [_tour clicked:[self at:e]];
}
- (void)scrollWheel:(NSEvent*)e {
  if (std::fabs(e.scrollingDeltaX) >= std::fabs(e.scrollingDeltaY)) [_tour scrolled:-e.scrollingDeltaX * (e.hasPreciseScrollingDeltas ? 1 : 24)];
}
- (void)controlTextDidChange:(NSNotification*)note {
  [_tour type:_field.stringValue];
}
- (BOOL)key:(NSEvent*)e {
  if (e.type == NSEventTypeFlagsChanged) {
    [_tour held:e.modifierFlags];
    return YES;
  }
  // An input method still choosing its characters: the keys are its own.
  NSText* editor = _field.currentEditor;
  if ([editor isKindOfClass:NSTextView.class] && static_cast<NSTextView*>(editor).hasMarkedText) return NO;
  [NSCursor setHiddenUntilMouseMoves:YES];
  return [_tour key:e];
}
- (BOOL)isAccessibilityElement {
  return YES;
}
- (NSAccessibilityRole)accessibilityRole {
  return NSAccessibilityGroupRole;
}
- (NSString*)accessibilityLabel {
  return @"Tour of Tsubasa";
}
- (NSArray*)accessibilityChildren {
  NSMutableArray* all = [NSMutableArray array];
  auto add = [&](NSString* label, NSRect r, NSAccessibilityRole role, void (^act)(void)) {
    TourElement* e = [[TourElement alloc] init];
    e.accessibilityParent = self;
    e.accessibilityRole = role;
    if (act) e.accessibilityLabel = label;
    else e.accessibilityValue = label;
    e.accessibilityFrameInParentSpace = NSMakeRect(r.origin.x, NSHeight(self.bounds) - NSMaxY(r), r.size.width, r.size.height);
    e.act = act;
    [all addObject:e];
  };
  add(_tour.words, NSMakeRect(NSWidth(self.bounds) * 0.1, NSHeight(self.bounds) * 0.05, NSWidth(self.bounds) * 0.8, NSHeight(self.bounds) * 0.3), NSAccessibilityStaticTextRole, nil);
  for (TourItem* i in _tour.live) {
    void (^act)(void) = i->act;
    add(i->label, i->frame, NSAccessibilityButtonRole, act);
  }
  if (!_field.hidden) [all addObject:_field];
  return all;
}
@end

@interface TourWindow : NSWindow
@end
@implementation TourWindow
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (BOOL)canBecomeMainWindow {
  return YES;
}
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen*)screen {
  return frame;  // under the menu bar and the notch too
}
@end

static TourWindow* g_window;
static TourView* g_view;
static id g_keys, g_screens;
static BOOL g_hidBars;

BOOL TsubasaTourShown() {
  return g_window != nil;
}
void TsubasaTourAnywhere() {
  if (g_view) [g_view->_tour fromAnywhere];
}
BOOL TsubasaTourPicture(NSString* path) {
  if (!g_view) return NO;
  CGImageRef image = [g_view->_tour picture];
  CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, nullptr);
  if (to && image) CGImageDestinationAddImage(to, image, nullptr);
  const BOOL ok = to && image && CGImageDestinationFinalize(to);
  if (to) CFRelease(to);
  CGImageRelease(image);
  // Its layers are the view's again.
  CALayer* root = g_view.layer;
  TsubasaTour* t = g_view->_tour;
  for (CALayer* l in @[ t->_sky.back, t->_under, t->_sky.front, t->_over ]) [root addSublayer:l];
  return ok;
}

// The clouds draw together into the browser's window, and clear.
static void Leave(NSWindow* browser, void (^done)(void)) {
  TourWindow* window = g_window;
  TourView* view = g_view;
  if (!window) return;
  g_window = nil;
  if (g_keys) [NSEvent removeMonitor:g_keys];
  if (g_screens) [NSNotificationCenter.defaultCenter removeObserver:g_screens];
  g_keys = g_screens = nil;
  window.opaque = NO;
  window.backgroundColor = NSColor.clearColor;
  window.ignoresMouseEvents = YES;
  view.layer.backgroundColor = nil;
  const BOOL into = !g_calm && browser.isVisible && browser.screen == window.screen;
  const double takes = into ? 0.62 : 0;
  if (into) {
    const NSRect full = view.bounds, small = [view convertRect:[window convertRectFromScreen:browser.frame] fromView:nil];
    CALayer* mask = [CALayer layer];
    mask.backgroundColor = NSColor.blackColor.CGColor;
    mask.cornerCurve = kCACornerCurveContinuous;
    mask.frame = small;
    mask.cornerRadius = 16;
    view.layer.mask = mask;
    CAMediaTimingFunction* ease = [CAMediaTimingFunction functionWithControlPoints:0.70:0:0.16:1];
    for (NSArray* a in @[ @[ @"bounds", [NSValue valueWithRect:NSMakeRect(0, 0, full.size.width, full.size.height)] ], @[ @"position", [NSValue valueWithPoint:NSMakePoint(NSMidX(full), NSMidY(full))] ], @[ @"cornerRadius", @0 ] ]) {
      CABasicAnimation* move = [CABasicAnimation animationWithKeyPath:a[0]];
      move.fromValue = a[1];
      move.duration = takes;
      move.timingFunction = ease;
      [mask addAnimation:move forKey:a[0]];
    }
  }
  if (g_hidBars) NSApp.presentationOptions = NSApplicationPresentationDefault;
  g_hidBars = NO;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(takes * 0.86 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* c) {
      c.duration = 0.45;
      window.animator.alphaValue = 0;
    } completionHandler:^{
      [view end];
      [window orderOut:nil];
      if (g_view == view) g_view = nil;
    }];
    if (done) done();
  });
}

void TsubasaShowTour(NSWindow* browser, BOOL aside, void (^sources)(void (^found)(NSArray<NSDictionary*>*)), void (^bring)(NSDictionary*, void (^)(NSString*)), BOOL (^isDefault)(void), void (^makeDefault)(void (^)(void)), void (^done)(void)) {
  if (g_window) {
    [g_window makeKeyAndOrderFront:nil];
    return;
  }
  g_calm = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  // A test's never lands on the person's own screen.
  NSScreen* screen = aside ? TsubasaBenchScreen() : browser.screen ?: NSScreen.mainScreen;
  if (!screen) return;
  TourWindow* window = [[TourWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
  window.releasedWhenClosed = NO;
  window.title = @"Tour of Tsubasa";
  window.backgroundColor = NSColor.blackColor;
  window.hasShadow = NO;
  window.animationBehavior = NSWindowAnimationBehaviorNone;
  window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorIgnoresCycle;
  window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  TourView* view = [[TourView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(screen.frame), NSHeight(screen.frame)) scale:screen.backingScaleFactor];
  window.contentView = view;
  g_window = window;
  g_view = view;
  TsubasaTour* tour = view->_tour;
  tour.bring = bring;
  tour.isDefault = isDefault;
  tour.makeDefault = makeDefault;
  __weak NSWindow* weakBrowser = browser;
  tour.finished = ^{ Leave(weakBrowser, done); };
  __weak TsubasaTour* weakTour = tour;
  if (sources) {
    sources(^(NSArray<NSDictionary*>* found) {
      // The ones still on this Mac (Settings has what others left behind).
      NSMutableArray* here = [NSMutableArray array];
      for (NSDictionary* s in found) {
        if ([TsubasaTour appOf:[s[@"browser"] description]]) [here addObject:s];
      }
      dispatch_async(dispatch_get_main_queue(), ^{ [weakTour found:here]; });
    });
  }
  // Every key goes to it first, before the browser's menus.
  __weak TourWindow* weakWindow = window;
  __weak TourView* weakView = view;
  g_keys = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskFlagsChanged
                                                 handler:^NSEvent*(NSEvent* e) {
                                                   if (!weakWindow || NSApp.keyWindow != weakWindow || (e.window && e.window != weakWindow)) return e;
                                                   return [weakView key:e] ? nil : e;
                                                 }];
  g_screens = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification
                                                              object:nil
                                                               queue:NSOperationQueue.mainQueue
                                                          usingBlock:^(NSNotification*) {
                                                            NSScreen* on = weakWindow.screen ?: NSScreen.mainScreen;
                                                            if (on) [weakWindow setFrame:on.frame display:YES];
                                                          }];
  if (aside) {
    [window orderFront:nil];  // a test's, on a display of its own
  } else {
    [NSApp activateIgnoringOtherApps:YES];
    // (Full screen has them out of the way already, and its options are macOS's.)
    g_hidBars = !(browser.styleMask & NSWindowStyleMaskFullScreen);
    if (g_hidBars) NSApp.presentationOptions = NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar;
    [window makeKeyAndOrderFront:nil];
  }
  [window makeFirstResponder:view];
  [view begin];
}

// --- Without a screen ---

static TsubasaTour* g_test;
NSString* TsubasaTourTest(NSString* act) {
  if (g_view) g_test = g_view->_tour;
  NSArray<NSString*>* a = [act componentsSeparatedByString:@" "];
  NSString *op = a.firstObject, *rest = act.length > op.length ? [act substringFromIndex:op.length + 1] : @"";
  if ([op isEqualToString:@"open"]) {
    // "open 1512 982 2 calm bare"
    g_calm = [a containsObject:@"calm"];
    g_test = [[TsubasaTour alloc] initWithSize:NSMakeSize(a[1].doubleValue, a[2].doubleValue) scale:a.count > 3 ? a[3].doubleValue : 1];
    if (![a containsObject:@"bare"]) {
      [g_test found:@[ @{@"browser" : @"Safari", @"bookmarks" : @YES, @"history" : @YES}, @{@"browser" : @"Google Chrome", @"profile" : @"Default", @"bookmarks" : @YES}, @{@"browser" : @"Arc", @"history" : @YES}, @{@"browser" : @"Firefox"} ]];
    }
    __block BOOL ours = NO;
    g_test.isDefault = ^BOOL { return ours; };
    g_test.makeDefault = ^(void (^done)(void)) {
      ours = YES;
      done();
    };
    g_test.bring = ^(NSDictionary*, void (^)(NSString*)) {};
    g_test.finished = ^{ fprintf(stderr, "tsubasa: tour finished\n"); };
    return g_test.test;
  }
  if (!g_test) return @"no tour";
  if ([op isEqualToString:@"heard"]) {
    // What VoiceOver finds.
    NSMutableArray* all = [NSMutableArray array];
    for (id e in g_view.accessibilityChildren) [all addObject:[NSString stringWithFormat:@"%@ %@", [e accessibilityRole], [e accessibilityLabel] ?: [e accessibilityValue]]];
    return [all componentsJoinedByString:@" | "];
  }
  if ([op isEqualToString:@"step"]) {
    for (double left = rest.doubleValue; left > 1e-6; left -= 1 / 60.0) [g_test step:std::min(left, 1 / 60.0)];
  } else if ([op isEqualToString:@"key"] || [op isEqualToString:@"hold"] || [op isEqualToString:@"sent"]) {
    // "key cmd+t": pressed and let go. "hold cmd+opt": the modifiers are down. "sent g": as from the keyboard,
    // through the window and the field in it (only in one that's shown).
    NSEventModifierFlags m = 0;
    unsigned short code = 0;
    NSString* ch = @"";
    NSDictionary* codes = @{@"return" : @36, @"esc" : @53, @"tab" : @48, @"space" : @49, @"back" : @51, @"left" : @123, @"right" : @124, @"down" : @125, @"up" : @126};
    for (NSString* k in [rest componentsSeparatedByString:@"+"]) {
      if ([k isEqualToString:@"cmd"]) m |= NSEventModifierFlagCommand;
      else if ([k isEqualToString:@"opt"]) m |= NSEventModifierFlagOption;
      else if ([k isEqualToString:@"ctrl"]) m |= NSEventModifierFlagControl;
      else if ([k isEqualToString:@"shift"]) m |= NSEventModifierFlagShift;
      else if (codes[k]) code = [codes[k] unsignedShortValue];
      else ch = k, code = 0;
    }
    if ([op isEqualToString:@"hold"]) {
      [g_test held:m];
    } else if ([op isEqualToString:@"sent"]) {
      if (code == 51) ch = @"\x7f";
      NSEvent* e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:m timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:g_window.windowNumber context:nil characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:code];
      if (g_window && ![g_view key:e]) [g_window sendEvent:e];
      [g_test held:0];
    } else {
      const BOOL took = [g_test key:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:m timestamp:0 windowNumber:0 context:nil characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:code]];
      [g_test held:0];
      if (!took) return @"not taken";
    }
  } else if ([op isEqualToString:@"type"]) {
    [g_test type:rest];
  } else if ([op isEqualToString:@"move"] && a.count == 3) {
    [g_test moved:CGPointMake(a[1].doubleValue, a[2].doubleValue)];
  } else if ([op isEqualToString:@"click"] && a.count == 3) {
    [g_test clicked:CGPointMake(a[1].doubleValue, a[2].doubleValue)];
  } else if ([op isEqualToString:@"press"]) {
    // An item, by its label.
    for (TourItem* i in g_test.live) {
      if ([i->label isEqualToString:rest]) {
        i->act();
        return g_test.test;
      }
    }
    return @"nothing by that name";
  } else if ([op isEqualToString:@"brought"]) {
    for (TourItem* i in g_test.live) {
      if ([i isKindOfClass:TourBrowser.class] && static_cast<TourBrowser*>(i)->state == 1) [g_test brought:static_cast<TourBrowser*>(i) said:rest];
    }
  } else if ([op isEqualToString:@"scroll"]) {
    [g_test scrolled:rest.doubleValue];
  } else if ([op isEqualToString:@"size"]) {
    [g_test resize:NSMakeSize(a[1].doubleValue, a[2].doubleValue)];
  } else if ([op isEqualToString:@"anywhere"]) {
    [g_test fromAnywhere];
  } else if ([op isEqualToString:@"snap"]) {
    CGImageRef image = [g_test picture];
    CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:rest], CFSTR("public.png"), 1, nullptr);
    CGImageDestinationAddImage(to, image, nullptr);
    const bool ok = CGImageDestinationFinalize(to);
    CFRelease(to);
    CGImageRelease(image);
    return ok ? @"1" : @"0";
  }
  return g_test.test;
}
