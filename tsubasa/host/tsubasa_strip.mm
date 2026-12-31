// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The strip. Bottom to top in the root: the wallpaper, folder boxes, each
// page's shadows, the page columns (Chrome's own views, clipped to the page's
// corners), the focus ring, and the grips (a glass pill at the top of each
// page that opens into the page's controls on hover).

#import "tsubasa_views.h"

#include <algorithm>
#include <cmath>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

NSString* WidthLabel(uint32_t w) {
  if (w >= 20000) return @"Fit";  // fitted to its site
  if (w >= 10000) return [NSString stringWithFormat:@"%u pt", w - 10000];  // dragged narrow: points
  if (w >= 1000) return [NSString stringWithFormat:@"%u%%", (w - 1000 + 5) / 10];  // dragged to its own
  switch (w) {
    case 0: return @"⅓";
    case 1: return @"½";
    case 2: return @"⅔";
    default: return @"Full";
  }
}

CGPathRef RoundedPath(CGRect r, CGFloat radius) {
  radius = std::min(radius, std::min(r.size.width, r.size.height) / 2);
  return CGPathCreateWithRoundedRect(r, std::max<CGFloat>(0, radius), std::max<CGFloat>(0, radius), nullptr);
}

}  // namespace

// A tab's column: clips the page's own view to the page's corners, with a
// faint rim.
@class TsubasaSleepCover;
@interface TsubasaColumnView : NSView
@property TsubasaTab tab;
@property(nullable) TsubasaSleepCover* cover;  // while asleep, above the page
@end

@implementation TsubasaColumnView
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
@end

// An asleep page's cover: its last picture, quieted (colour toned down, an even dim, and a soft
// round shade behind the words), with its title and address in the middle and a capsule saying how
// to wake it. It takes the clicks (the unloaded page under it gets none); a click focuses the page,
// and that wakes it.
@interface TsubasaSleepCover : NSView
- (void)updatePicture:(nullable NSImage*)picture title:(NSString*)title address:(NSString*)address;
@end

@implementation TsubasaSleepCover {
  CALayer* _picture;
  CALayer* _dim;
  CAGradientLayer* _shade;
  NSImage* _source;  // the picture last given, to tone it once
  NSTextField* _title;
  NSTextField* _address;
  NSView* _capsule;
  NSImageView* _moon;
  NSTextField* _hint;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.wantsLayer = YES;
  self.layer.backgroundColor = [NSColor colorWithWhite:0.09 alpha:1].CGColor;
  _picture = [CALayer layer];
  _picture.contentsGravity = kCAGravityResizeAspectFill;
  _picture.masksToBounds = YES;
  _dim = [CALayer layer];
  _dim.backgroundColor = [NSColor colorWithWhite:0.03 alpha:0.5].CGColor;
  // A little darker behind the words, easing out to the edges over the whole cover (no visible edge).
  _shade = [CAGradientLayer layer];
  _shade.type = kCAGradientLayerRadial;
  _shade.startPoint = CGPointMake(0.5, 0.5);
  _shade.endPoint = CGPointMake(1, 1);
  _shade.colors = @[
    (id)[NSColor colorWithWhite:0 alpha:0.36].CGColor, (id)[NSColor colorWithWhite:0 alpha:0.2].CGColor,
    (id)[NSColor colorWithWhite:0 alpha:0.06].CGColor
  ];
  _shade.locations = @[ @0, @0.5, @1 ];
  for (CALayer* l in @[ _picture, _dim, _shade ]) {
    l.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"contents" : NSNull.null};
    [self.layer addSublayer:l];
  }
  NSShadow* lift = [[NSShadow alloc] init];
  lift.shadowColor = [NSColor colorWithWhite:0 alpha:0.45];
  lift.shadowBlurRadius = 12;
  lift.shadowOffset = NSMakeSize(0, -1);
  _title = TsubasaLabel(@"", TsubasaFont(26, NSFontWeightSemibold), NSColor.whiteColor);
  _title.alignment = NSTextAlignmentCenter;
  _title.maximumNumberOfLines = 2;
  _title.lineBreakMode = NSLineBreakByWordWrapping;
  _title.cell.truncatesLastVisibleLine = YES;
  _title.cell.wraps = YES;
  _title.shadow = lift;
  _address = TsubasaLabel(@"", TsubasaFont(13, NSFontWeightMedium), [NSColor colorWithWhite:1 alpha:0.62]);
  _address.alignment = NSTextAlignmentCenter;
  _address.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _address.shadow = lift;
  // The capsule: a moon and how to wake the page.
  _capsule = [[NSView alloc] initWithFrame:NSZeroRect];
  _capsule.wantsLayer = YES;
  _capsule.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.1].CGColor;
  _capsule.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.14].CGColor;
  _capsule.layer.borderWidth = 0.5;
  _capsule.layer.cornerCurve = kCACornerCurveContinuous;
  _moon = TsubasaSymbolView(@"moon.zzz.fill", 11, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:0.78]);
  _hint = TsubasaLabel(@"Asleep · click or press ↵ to wake", TsubasaFont(12, NSFontWeightMedium), [NSColor colorWithWhite:1 alpha:0.78]);
  [_capsule addSubview:_moon];
  [_capsule addSubview:_hint];
  for (NSView* v in @[ _title, _address, _capsule ]) [self addSubview:v];
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)mouseDown:(NSEvent*)event {
  // The window's controller focuses the page (which wakes it); nothing under it.
}
// The picture with its colour toned down: the cover reads as asleep, not as the live page.
static CGImageRef TsubasaQuietPicture(NSImage* picture) CF_RETURNS_RETAINED {
  CGImageRef cg = [picture CGImageForProposedRect:nil context:nil hints:nil];
  if (!cg) return nullptr;
  CIImage* in = [CIImage imageWithCGImage:cg];
  CIFilter* tone = [CIFilter filterWithName:@"CIColorControls"];
  [tone setValue:in forKey:kCIInputImageKey];
  [tone setValue:@0.55 forKey:kCIInputSaturationKey];
  [tone setValue:@(-0.02) forKey:kCIInputBrightnessKey];
  CIImage* out = tone.outputImage;
  if (!out) return CGImageRetain(cg);
  static CIContext* context = [CIContext contextWithOptions:@{kCIContextCacheIntermediates : @NO}];
  CGImageRef made = [context createCGImage:out fromRect:in.extent];
  return made ?: CGImageRetain(cg);
}
- (void)updatePicture:(NSImage*)picture title:(NSString*)title address:(NSString*)address {
  if (picture != _source) {
    _source = picture;
    CGImageRef quiet = picture ? TsubasaQuietPicture(picture) : nullptr;
    _picture.contents = (__bridge id)quiet;
    if (quiet) CGImageRelease(quiet);
  }
  _picture.hidden = _picture.contents == nil;
  if (![_title.stringValue isEqualToString:title]) _title.stringValue = title;
  if (![_address.stringValue isEqualToString:address]) _address.stringValue = address;
  self.needsLayout = YES;
}
- (void)layout {
  [super layout];
  const NSRect b = self.bounds;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _picture.frame = b;
  _dim.frame = b;
  _shade.frame = b;
  [CATransaction commit];
  // The words fit the column; narrow columns drop the title's size.
  const CGFloat w = std::max<CGFloat>(0, std::min<CGFloat>(b.size.width - 56, 640));
  const CGFloat x = round((b.size.width - w) / 2);
  const CGFloat size = b.size.width < 360 ? 20 : 26;
  if (_title.font.pointSize != size) _title.font = TsubasaFont(size, NSFontWeightSemibold);
  _title.preferredMaxLayoutWidth = w;
  const CGFloat th = std::min<CGFloat>(ceil([_title.cell cellSizeForBounds:NSMakeRect(0, 0, w, 400)].height), size * 2.6);
  // The capsule's size: the moon, a gap, the words, padded.
  const CGFloat hw = std::min<CGFloat>(ceil(TsubasaTextWidth(_hint)) + 2, std::max<CGFloat>(0, w - 40));
  const CGFloat ch = 26, cw = 12 + 14 + 6 + hw + 13;
  const BOOL capsule = b.size.height >= th + 22 + ch + 120 && b.size.width >= cw + 24;
  const CGFloat total = th + 6 + 18 + (capsule ? 16 + ch : 0);
  CGFloat y = round((b.size.height - total) / 2);
  _title.frame = NSMakeRect(x, y, w, th);
  y += th + 6;
  _address.frame = NSMakeRect(x, y, w, 18);
  y += 18 + 16;
  _capsule.hidden = !capsule;
  _capsule.frame = NSMakeRect(round((b.size.width - cw) / 2), y, cw, ch);
  _capsule.layer.cornerRadius = ch / 2;
  _moon.frame = NSMakeRect(12, (ch - 14) / 2, 14, 14);
  const CGFloat lh = _hint.intrinsicContentSize.height;
  _hint.frame = NSMakeRect(12 + 14 + 6, round((ch - lh) / 2), hw, lh);
}
@end

// Draws a two-tone wallpaper's mask (an alpha-only image) into its layer's
// one-byte-a-pixel backing store, then lets the image go.
@interface TsubasaMaskDrawer : NSObject <CALayerDelegate>
@property(strong) id image;  // CGImageRef, an image mask (0 at ink)
@property CGRect crop;
@property BOOL nearest;
@end

@implementation TsubasaMaskDrawer
- (void)drawLayer:(CALayer*)layer inContext:(CGContextRef)ctx {
  CGImageRef image = (__bridge CGImageRef)self.image;
  if (!image) return;
  const CGRect b = layer.bounds;
  CGContextSetInterpolationQuality(ctx, self.nearest ? kCGInterpolationNone : kCGInterpolationHigh);
  // An image mask paints the fill colour where it's 0 (the ink): opaque there.
  CGContextSetGrayFillColor(ctx, 1, 1);
  // The image's top row at the layer's top, its crop filling the layer.
  const CGFloat w = b.size.width / std::max<CGFloat>(self.crop.size.width, 0.01);
  const CGFloat h = b.size.height / std::max<CGFloat>(self.crop.size.height, 0.01);
  // Its first row at the layer's top (checked against the full-colour render: identical).
  CGContextSaveGState(ctx);
  if (layer.contentsAreFlipped) {
    CGContextTranslateCTM(ctx, 0, b.size.height);
    CGContextScaleCTM(ctx, 1, -1);
  }
  CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
  CGContextRestoreGState(ctx);
}
- (id<CAAction>)actionForLayer:(CALayer*)layer forKey:(NSString*)event {
  return (id<CAAction>)NSNull.null;
}
@end

// A page's shadows: contact, deep, the focused page's extra depth and the
// accent glow. Never takes the pointer.
@interface TsubasaShadowView : NSView
@property(readonly) CALayer* contact;
@property(readonly) CALayer* deep;
@property(readonly) CALayer* focus;
@property(readonly) CALayer* glow;
@property BOOL focused;
@property CGSize pathSize;
@property CGFloat pathRadius;
@end

@implementation TsubasaShadowView
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.masksToBounds = NO;
    _contact = [CALayer layer];
    _deep = [CALayer layer];
    _focus = [CALayer layer];
    _glow = [CALayer layer];
    for (CALayer* l in @[ _deep, _focus, _glow, _contact ]) {
      l.shadowColor = NSColor.blackColor.CGColor;
      l.actions = @{@"shadowPath" : NSNull.null, @"bounds" : NSNull.null, @"position" : NSNull.null};
      [self.layer addSublayer:l];
    }
    // Downward: positive y in this (flipped) view.
    _contact.shadowOffset = CGSizeMake(0, 1.5);
    _contact.shadowRadius = 1.5;
    _contact.shadowOpacity = 0.13;
    _deep.shadowOffset = CGSizeMake(0, 16);
    _deep.shadowRadius = 16;
    _deep.shadowOpacity = 0.46;
    _focus.shadowOffset = CGSizeMake(0, 44);
    _focus.shadowRadius = 45;
    _focus.shadowOpacity = 0;
    _glow.shadowOffset = CGSizeMake(0, 14);
    _glow.shadowRadius = 18;
    _glow.shadowOpacity = 0;
  }
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)point {
  return nil;
}
- (void)updatePaths:(CGFloat)radius {
  const CGSize size = self.bounds.size;
  if (CGSizeEqualToSize(size, _pathSize) && radius == _pathRadius) return;
  _pathSize = size;
  _pathRadius = radius;
  const CGRect b = CGRectMake(0, 0, size.width, size.height);
  for (CALayer* l in @[ _contact, _deep, _focus, _glow ]) {
    l.frame = b;
  }
  CGPathRef full = RoundedPath(b, radius);
  CGPathRef inset = RoundedPath(CGRectInset(b, std::min<CGFloat>(13, size.width / 3), 13), radius);
  CGPathRef glow = RoundedPath(CGRectInset(b, std::min<CGFloat>(6, size.width / 3), 6), radius);
  _contact.shadowPath = full;
  _deep.shadowPath = inset;
  _focus.shadowPath = inset;
  _glow.shadowPath = glow;
  CGPathRelease(full);
  CGPathRelease(inset);
  CGPathRelease(glow);
}
@end

// A folder's corners: squircles, smaller than a page's plus the folder's padding (which read as
// a big round tab), never sharper than 8 pt.
static CGFloat TsubasaFoldRadius(const TsubasaLook& look) {
  return round(std::max<CGFloat>(8, look.radius * 0.6 + look.fold_pad * 0.25));
}

// A folder: a tinted box behind its pages, with a spine (or an outline only).
@interface TsubasaFoldView : NSView
@property TsubasaId folder;
@property(readonly) TsubasaControl* spine;
@property(readonly) TsubasaControl* deck;
@property(readonly) NSImageView* chevron;
@property(readonly) NSTextField* name;
@property(readonly) NSTextField* count;
@property(readonly) NSMutableArray<TsubasaFavicon*>* icons;
// Sleeps the folder's pages (on the spine, above the count, while it's open).
@property(readonly) TsubasaControl* sleep;
// The spine's tint: under the spine and on under the pages' corners, so the spine runs into the
// page beside it (an inverted corner) instead of ending in a rounded tab of its own.
@property(readonly) CALayer* spineFill;
@end

@implementation TsubasaFoldView
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 1;
    _spineFill = [CALayer layer];
    _spineFill.cornerCurve = kCACornerCurveContinuous;
    _spineFill.maskedCorners = kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner;
    [self.layer addSublayer:_spineFill];
    _spine = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    _spine.pressScale = 0.97;
    _chevron = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _name = TsubasaLabel(@"", TsubasaFont(13.5, NSFontWeightSemibold), NSColor.labelColor);
    _name.lineBreakMode = NSLineBreakByTruncatingTail;
    _count = TsubasaLabel(@"", TsubasaMono(10, NSFontWeightMedium), NSColor.secondaryLabelColor);
    _name.alignment = NSTextAlignmentRight;
    [_spine addSubview:_chevron];
    [_spine addSubview:_name];
    [_spine addSubview:_count];
    [self addSubview:_spine];
    _sleep = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    _sleep.pressScale = 0.9;
    _sleep.toolTip = @"Sleep this folder's pages";
    [self addSubview:_sleep];
    _deck = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    _deck.pressScale = 0.97;
    [self addSubview:_deck];
    _icons = [NSMutableArray array];
  }
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)point {
  NSView* v = [super hitTest:point];
  return v == self ? nil : v;
}
@end


// Puts a view in `parent` (on top, or `below` everything) or takes it out of the window.
static void TsubasaAttach(NSView* v, NSView* parent, BOOL on, BOOL below) {
  if (!v) return;
  if (on && v.superview != parent) {
    if (below) {
      [parent addSubview:v positioned:NSWindowBelow relativeTo:nil];
    } else {
      [parent addSubview:v];
    }
  } else if (!on && v.superview) {
    [v removeFromSuperview];
  }
}

// The link under the pointer, at the bottom left inside its page's frame (Chrome's status bubble
// sits at the corner of Chrome's window, by the tab bar, whichever page it's for). It lets clicks
// through, follows the page as it resizes, and lingers a moment so moving between links doesn't
// flicker.
@interface TsubasaLinkPreview : TsubasaPassView
- (void)showLink:(NSString*)url;
@end

// What a link reads as: https:// and a bare trailing slash dropped, escapes decoded.
static NSString* LinkText(NSString* url) {
  NSString* t = url.stringByRemovingPercentEncoding ?: url;
  if ([t hasPrefix:@"https://"]) t = [t substringFromIndex:8];
  const NSRange slash = [t rangeOfString:@"/"];
  if (slash.location != NSNotFound && slash.location == t.length - 1) t = [t substringToIndex:t.length - 1];
  return t;
}

@implementation TsubasaLinkPreview {
  NSTextField* _label;
  NSUInteger _token;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:0.1 alpha:0.86].CGColor;
    self.layer.cornerRadius = 6;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.14].CGColor;
    self.alphaValue = 0;
    self.hidden = YES;
    _label = TsubasaLabel(@"", TsubasaFont(11.5, NSFontWeightRegular), [NSColor colorWithWhite:1 alpha:0.92]);
    _label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self addSubview:_label];
    // Pinned to the frame's bottom left (the column is flipped: a flexible min-Y margin keeps it at
    // the bottom as the page's height changes).
    self.autoresizingMask = NSViewMaxXMargin | NSViewMinYMargin;
  }
  return self;
}
- (void)showLink:(NSString*)url {
  const NSUInteger token = ++_token;
  if (!url.length) {
    // A moment before going: the next link is often right there.
    __weak TsubasaLinkPreview* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaLinkPreview* me = weak;
      if (!me || me->_token != token) return;
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.12;
        me.animator.alphaValue = 0;
      }
          completionHandler:^{
            if (me->_token == token) me.hidden = YES;
          }];
    });
    return;
  }
  NSView* column = self.superview;
  if (!column) return;
  _label.stringValue = LinkText(url);
  const CGFloat W = column.bounds.size.width, H = column.bounds.size.height;
  const CGFloat padX = 7, padY = 3, inset = 6;
  const CGFloat most = std::max<CGFloat>(120, std::min(W - 2 * inset, std::max<CGFloat>(320, W * 0.6)));
  const CGFloat tw = std::min(most - 2 * padX, std::ceil(TsubasaTextWidth(_label)) + 2);
  const CGFloat th = std::ceil(_label.intrinsicContentSize.height);
  const CGFloat w = tw + 2 * padX, h = th + 2 * padY;
  self.frame = NSMakeRect(inset, H - h - inset, w, h);
  _label.frame = NSMakeRect(padX, padY, tw, th);
  if (self.hidden || self.alphaValue < 1) {
    self.hidden = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.1;
      self.animator.alphaValue = 1;
    }];
  }
}
@end

// An agent's pointer in its page: an arrow (violet, white edge) with the agent's name in a tag
// under it, gliding to where the agent points and rippling where it clicks, so the person can
// follow along. It fades once the agent has left the page.
@interface TsubasaAgentCursor : NSView
@property(copy) NSString* name;
@end

@implementation TsubasaAgentCursor
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)point {
  return nil;
}
- (NSDictionary*)tagAttributes {
  return @{NSFontAttributeName : [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold], NSForegroundColorAttributeName : NSColor.whiteColor};
}
- (NSSize)fit {
  const CGFloat tw = std::ceil([self.name ?: @"" sizeWithAttributes:[self tagAttributes]].width);
  return NSMakeSize(std::max<CGFloat>(30, 13 + tw + 18), 46);
}
- (void)drawRect:(NSRect)dirty {
  // The arrow: its tip at (4, 4).
  NSBezierPath* a = [NSBezierPath bezierPath];
  const CGFloat x = 4, y = 4;
  [a moveToPoint:NSMakePoint(x, y)];
  [a lineToPoint:NSMakePoint(x, y + 18)];
  [a lineToPoint:NSMakePoint(x + 4.6, y + 13.8)];
  [a lineToPoint:NSMakePoint(x + 7.6, y + 20.4)];
  [a lineToPoint:NSMakePoint(x + 10.6, y + 19.1)];
  [a lineToPoint:NSMakePoint(x + 7.7, y + 12.6)];
  [a lineToPoint:NSMakePoint(x + 13.6, y + 12.6)];
  [a closePath];
  a.lineJoinStyle = NSLineJoinStyleRound;
  a.lineWidth = 1.6;
  [[NSColor colorWithSRGBRed:0.5 green:0.32 blue:1 alpha:1] setFill];
  [a fill];
  [NSColor.whiteColor setStroke];
  [a stroke];
  // The name, in a tag under it.
  if (!self.name.length) return;
  NSDictionary* t = [self tagAttributes];
  const NSSize ts = [self.name sizeWithAttributes:t];
  const NSRect tag = NSMakeRect(x + 9, y + 21, std::ceil(ts.width) + 14, 19);
  NSBezierPath* pill = [NSBezierPath bezierPathWithRoundedRect:tag xRadius:9.5 yRadius:9.5];
  [[NSColor colorWithSRGBRed:0.5 green:0.32 blue:1 alpha:1] setFill];
  [pill fill];
  pill.lineWidth = 1;
  [[NSColor colorWithWhite:1 alpha:0.85] setStroke];
  [pill stroke];
  [self.name drawAtPoint:NSMakePoint(NSMinX(tag) + 7, NSMidY(tag) - ts.height / 2) withAttributes:t];
}
@end

@interface TsubasaAgentPointer : TsubasaPassView
- (void)moveTo:(NSPoint)p click:(BOOL)click name:(NSString*)name;
- (void)setAway:(BOOL)away;
@end

@implementation TsubasaAgentPointer {
  TsubasaAgentCursor* _cursor;
  BOOL _away;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.masksToBounds = NO;
    _cursor = [[TsubasaAgentCursor alloc] initWithFrame:NSMakeRect(0, 0, 40, 46)];
    _cursor.wantsLayer = YES;
    _cursor.layer.shadowColor = NSColor.blackColor.CGColor;
    _cursor.layer.shadowOpacity = 0.35;
    _cursor.layer.shadowRadius = 3;
    _cursor.layer.shadowOffset = CGSizeMake(0, -1.5);
    _cursor.alphaValue = 0;
    [self addSubview:_cursor];
  }
  return self;
}
- (void)moveTo:(NSPoint)p click:(BOOL)click name:(NSString*)name {
  if (![_cursor.name isEqualToString:name]) {
    _cursor.name = name;
    [_cursor setFrameSize:[_cursor fit]];
    [_cursor setNeedsDisplay:YES];
  }
  const BOOL first = _cursor.alphaValue == 0;
  _away = NO;
  const NSPoint origin = NSMakePoint(round(p.x - 4), round(p.y - 4));
  if (first) {
    [_cursor setFrameOrigin:origin];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.18;
      self->_cursor.animator.alphaValue = 1;
    }];
  } else {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.32;
      ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3 :0.9 :0.35 :1];
      ctx.allowsImplicitAnimation = YES;
      self->_cursor.animator.frameOrigin = origin;
      self->_cursor.animator.alphaValue = 1;
    }];
  }
  if (!click) return;
  CALayer* ring = [CALayer layer];
  ring.bounds = CGRectMake(0, 0, 16, 16);
  ring.position = p;
  ring.cornerRadius = 8;
  ring.borderWidth = 2.5;
  ring.borderColor = [NSColor colorWithSRGBRed:0.58 green:0.4 blue:1 alpha:1].CGColor;
  ring.backgroundColor = [NSColor colorWithSRGBRed:0.58 green:0.4 blue:1 alpha:0.18].CGColor;
  [self.layer insertSublayer:ring atIndex:0];
  CABasicAnimation* grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
  grow.fromValue = @0.6;
  grow.toValue = @3.4;
  CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @1;
  fade.toValue = @0;
  CAAnimationGroup* g = [CAAnimationGroup animation];
  g.animations = @[ grow, fade ];
  g.duration = 0.55;
  g.beginTime = CACurrentMediaTime() + (first ? 0.05 : 0.3);  // once it has arrived
  g.fillMode = kCAFillModeBackwards;
  ring.opacity = 0;
  [ring addAnimation:g forKey:@"ripple"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [ring removeFromSuperlayer];
  });
}
- (void)setAway:(BOOL)away {
  if (away == _away) return;
  _away = away;
  if (!away) return;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.4;
    self->_cursor.animator.alphaValue = 0;
  }];
}
@end

// The page an agent is on: an aurora inside its rim, calm rather than busy. A soft violet glow
// along every edge, breathing slowly; and from the top edge, three wide curtains of light in
// the aurora's own narrow band (teal, green, violet) hanging down into the page, each drifting
// sideways and brightening on its own long rhythm (20–30 s), so the light slowly wanders and
// shifts colour. Nothing flickers or swells.
@interface TsubasaAgentGlow : TsubasaPassView
@property(nonatomic) CGFloat radius;
@end

namespace {
struct AuroraCurtain {
  CGFloat at;      // where along the top (0–1)
  CGFloat length;  // how much of the width
  CGFloat depth;   // how far down it reaches (points)
  int colour;
  CGFloat drift;   // seconds for one sway
  CGFloat glow;    // seconds for one brightening
};
constexpr AuroraCurtain kCurtains[] = {
    {0.22, 0.62, 170, 0, 23, 11},
    {0.55, 0.70, 210, 1, 29, 14},
    {0.84, 0.58, 160, 2, 26, 12.5},
};
NSColor* AuroraColour(int i) {
  switch (i) {
    case 0: return [NSColor colorWithSRGBRed:0.20 green:0.82 blue:0.74 alpha:1];  // teal
    case 1: return [NSColor colorWithSRGBRed:0.36 green:0.88 blue:0.58 alpha:1];  // aurora green
    default: return [NSColor colorWithSRGBRed:0.56 green:0.44 blue:1 alpha:1];    // violet
  }
}
}  // namespace

@implementation TsubasaAgentGlow {
  NSMutableArray<CAGradientLayer*>* _curtains;
  NSMutableArray<CAGradientLayer*>* _rims;  // top, bottom, left, right
  NSSize _laidOut;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    _curtains = [NSMutableArray array];
    _rims = [NSMutableArray array];
    auto ease = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    // The rim: violet fading inwards from each edge.
    NSColor* rim = [NSColor colorWithSRGBRed:0.58 green:0.46 blue:1 alpha:1];
    const CGPoint starts[4][2] = {{{0.5, 0}, {0.5, 1}}, {{0.5, 1}, {0.5, 0}}, {{0, 0.5}, {1, 0.5}}, {{1, 0.5}, {0, 0.5}}};
    CALayer* rims = [CALayer layer];
    for (int e = 0; e < 4; ++e) {
      CAGradientLayer* g = [CAGradientLayer layer];
      g.startPoint = starts[e][0];
      g.endPoint = starts[e][1];
      g.colors = @[ (id)[rim colorWithAlphaComponent:0.30].CGColor, (id)[rim colorWithAlphaComponent:0.10].CGColor,
                    (id)[rim colorWithAlphaComponent:0].CGColor ];
      g.locations = @[ @0, @0.4, @1 ];
      g.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
      [rims addSublayer:g];
      [_rims addObject:g];
    }
    CABasicAnimation* breathe = [CABasicAnimation animationWithKeyPath:@"opacity"];
    breathe.fromValue = @0.55;
    breathe.toValue = @1;
    breathe.duration = 4.5;
    breathe.autoreverses = YES;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = ease;
    [rims addAnimation:breathe forKey:@"breathe"];
    [self.layer addSublayer:rims];
    // The curtains: an ellipse of light centred on the top edge (its upper half clipped away), so
    // it hangs down into the page and fades out.
    int i = 0;
    for (const AuroraCurtain& c : kCurtains) {
      NSColor* colour = AuroraColour(c.colour);
      CAGradientLayer* g = [CAGradientLayer layer];
      g.type = kCAGradientLayerRadial;
      g.startPoint = CGPointMake(0.5, 0.5);
      g.endPoint = CGPointMake(1, 1);
      g.colors = @[ (id)[colour colorWithAlphaComponent:0.42].CGColor, (id)[colour colorWithAlphaComponent:0.22].CGColor,
                    (id)[colour colorWithAlphaComponent:0.06].CGColor, (id)[colour colorWithAlphaComponent:0].CGColor ];
      g.locations = @[ @0, @0.38, @0.72, @1 ];
      g.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
      [self.layer addSublayer:g];
      [_curtains addObject:g];
      CABasicAnimation* sway = [CABasicAnimation animationWithKeyPath:@"position.x"];
      sway.additive = YES;
      sway.fromValue = @(-60 - 15 * i);
      sway.toValue = @(60 + 10 * i);
      sway.duration = c.drift / 2;
      sway.autoreverses = YES;
      sway.repeatCount = HUGE_VALF;
      sway.timeOffset = i * 4.1;
      sway.timingFunction = ease;
      [g addAnimation:sway forKey:@"sway"];
      CABasicAnimation* glow = [CABasicAnimation animationWithKeyPath:@"opacity"];
      glow.fromValue = @0.45;
      glow.toValue = @1;
      glow.duration = c.glow / 2;
      glow.autoreverses = YES;
      glow.repeatCount = HUGE_VALF;
      glow.timeOffset = i * 2.7;
      glow.timingFunction = ease;
      [g addAnimation:glow forKey:@"glow"];
      ++i;
    }
    [self layoutClouds];
    self.alphaValue = 0;
  }
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (void)layoutClouds {
  const NSSize size = self.bounds.size;
  if (NSEqualSizes(size, _laidOut)) return;
  _laidOut = size;
  const CGFloat W = size.width, H = size.height;
  // Smaller pages get shallower light.
  const CGFloat scale = std::clamp<CGFloat>(std::min(W, H) / 600, 0.5, 1);
  // Where the top edge is: y 0 when the layer renders flipped (its own flag or a parent's), else H.
  const CGFloat top = self.layer.contentsAreFlipped ? 0 : H;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  const CGFloat d = 34 * scale;
  _rims[0].frame = CGRectMake(0, top == 0 ? 0 : H - d, W, d);
  _rims[1].frame = CGRectMake(0, top == 0 ? H - d : 0, W, d);
  _rims[0].startPoint = CGPointMake(0.5, top == 0 ? 0 : 1);
  _rims[0].endPoint = CGPointMake(0.5, top == 0 ? 1 : 0);
  _rims[1].startPoint = CGPointMake(0.5, top == 0 ? 1 : 0);
  _rims[1].endPoint = CGPointMake(0.5, top == 0 ? 0 : 1);
  _rims[2].frame = CGRectMake(0, 0, d, H);
  _rims[3].frame = CGRectMake(W - d, 0, d, H);
  for (NSUInteger i = 0; i < _curtains.count; ++i) {
    const AuroraCurtain& c = kCurtains[i];
    CAGradientLayer* g = _curtains[i];
    const CGFloat depth = c.depth * scale;
    g.bounds = CGRectMake(0, 0, std::max<CGFloat>(220, c.length * W), depth * 2);
    g.position = CGPointMake(c.at * W, top);
  }
  [CATransaction commit];
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self layoutClouds];
}
// AppKit flips the layer (top at y 0) once the view is in its window: lay out again then.
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  _laidOut = NSZeroSize;
  [self layoutClouds];
}
- (void)setRadius:(CGFloat)radius {
  _radius = radius;
}
@end

// A site's permission request: a glass card that grows out of the page's grip, inside the page's
// column (so it goes where the page goes): the site, what it asks for, and the answers.
@interface TsubasaPromptCard : TsubasaPassView
@property(copy) void (^onAnswer)(uint32_t answer);
- (instancetype)initWithPrompt:(NSDictionary*)prompt ui:(CGFloat)ui favicon:(nullable NSImage*)favicon;
- (void)place;  // under its page's grip, in the middle
- (void)appear;
- (void)disappear;
@end

// Words in the card, on as many lines as they need (at most `lines`): how tall they are.
static CGFloat TsubasaWrap(NSTextField* t, CGFloat width, NSInteger lines) {
  t.usesSingleLineMode = NO;
  t.lineBreakMode = NSLineBreakByWordWrapping;
  t.cell.wraps = YES;
  t.cell.truncatesLastVisibleLine = YES;
  t.maximumNumberOfLines = lines;
  t.preferredMaxLayoutWidth = width;
  return ceil(t.intrinsicContentSize.height);
}

@implementation TsubasaPromptCard {
  CGFloat _ui;
}
- (instancetype)initWithPrompt:(NSDictionary*)prompt ui:(CGFloat)ui favicon:(NSImage*)favicon {
  const CGFloat W = round(320 * ui), pad = round(16 * ui);
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, W, 100)])) return nil;
  _ui = ui;
  self.wantsLayer = YES;
  NSView* glass = TsubasaMakeGlass(round(20 * ui), YES);
  TsubasaShadeGlass(glass, round(20 * ui));
  [self addSubview:glass];
  NSView* content = TsubasaGlassContent(glass);
  const TsubasaLook look = TsubasaGlassLook(TsubasaLook{});
  CGFloat y = pad;
  // The site.
  TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(pad, y, round(18 * ui), round(18 * ui))];
  NSString* site = [prompt[@"site"] isKindOfClass:NSString.class] ? prompt[@"site"] : @"This site";
  [fav setImage:favicon letter:site.length ? [site substringToIndex:1].uppercaseString : @"?" rgb:TsubasaRgb{0.35f, 0.4f, 0.55f}];
  [content addSubview:fav];
  NSMutableAttributedString* head = [[NSMutableAttributedString alloc]
      initWithString:site
          attributes:@{NSFontAttributeName : TsubasaFont(13.5 * ui, NSFontWeightSemibold), NSForegroundColorAttributeName : TsubasaFg(look, 0.95)}];
  // A card that isn't a site's permission (an agent's handoff) says its own words after the name.
  NSString* after = [prompt[@"after"] isKindOfClass:NSString.class] ? prompt[@"after"] : @" wants to";
  [head appendAttributedString:[[NSAttributedString alloc]
                                   initWithString:after
                                       attributes:@{NSFontAttributeName : TsubasaFont(13.5 * ui, NSFontWeightRegular),
                                                    NSForegroundColorAttributeName : TsubasaFg(look, 0.6)}]];
  NSTextField* title = [NSTextField labelWithAttributedString:head];
  // A long address goes on a line of its own.
  const CGFloat tw = W - 2 * pad - round(26 * ui) - round(24 * ui), titleH = std::max(round(18 * ui), TsubasaWrap(title, tw, 3));
  title.frame = NSMakeRect(pad + round(26 * ui), y, tw, titleH);
  [content addSubview:title];
  __weak TsubasaPromptCard* weak = self;
  TsubasaControl* close = [[TsubasaControl alloc] initWithFrame:NSMakeRect(W - pad - round(18 * ui), y - 1, round(20 * ui), round(20 * ui))];
  close.cornerRadius = round(10 * ui);
  close.hoverFill = TsubasaFg(look, 0.14);
  NSImageView* x = TsubasaSymbolView(@"xmark", 9 * ui, NSFontWeightBold, TsubasaFg(look, 0.6));
  x.frame = close.bounds;
  [close addSubview:x];
  close.toolTip = @"Not now";
  close.action = ^(TsubasaControl*) {
    TsubasaPromptCard* me = weak;
    if (me.onAnswer) me.onAnswer(3);
  };
  [content addSubview:close];
  y += titleH + round(12 * ui);
  // What it asks for.
  NSArray* items = [prompt[@"items"] isKindOfClass:NSArray.class] ? prompt[@"items"] : @[];
  for (NSDictionary* item in items) {
    NSView* well = [[NSView alloc] initWithFrame:NSMakeRect(pad, y, round(28 * ui), round(28 * ui))];
    well.wantsLayer = YES;
    well.layer.cornerRadius = round(8 * ui);
    well.layer.cornerCurve = kCACornerCurveContinuous;
    well.layer.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.28].CGColor;
    NSImageView* icon = TsubasaSymbolView(item[@"symbol"] ?: @"hand.raised.fill", 12 * ui, NSFontWeightSemibold, NSColor.whiteColor);
    icon.frame = well.bounds;
    [well addSubview:icon];
    [content addSubview:well];
    NSTextField* text = TsubasaLabel(item[@"text"] ?: @"", TsubasaFont(13 * ui, NSFontWeightMedium), TsubasaFg(look, 0.9));
    const CGFloat iw = W - 2 * pad - round(38 * ui), th = TsubasaWrap(text, iw, 6), ih = std::max(round(28 * ui), th);
    text.frame = NSMakeRect(pad + round(38 * ui), y + (ih - th) / 2, iw, th);
    [content addSubview:text];
    y += ih + round(6 * ui);
  }
  y += round(8 * ui);
  // The answers, right to left: Allow (the accent), Allow This Time (when it can), Block.
  const BOOL once = [prompt[@"once"] boolValue];
  NSMutableArray* buttons = [NSMutableArray array];
  struct Answer {
    NSString* label;
    uint32_t answer;
    BOOL primary;
  };
  std::vector<Answer> answers;
  if ([prompt[@"answers"] isKindOfClass:NSArray.class]) {
    // Its own answers: @[label, answer number, primary], left to right.
    for (NSArray* a in prompt[@"answers"]) answers.push_back({a[0], [a[1] unsignedIntValue], [a[2] boolValue]});
  } else {
    answers.push_back({@"Block", 0, NO});
    if (once) answers.push_back({@"This Time", 2, NO});
    answers.push_back({@"Allow", 1, YES});
  }
  const CGFloat gap = round(8 * ui), bh = round(30 * ui);
  const CGFloat bw = (W - 2 * pad - gap * (answers.size() - 1)) / answers.size();
  CGFloat bx = pad;
  for (const Answer& a : answers) {
    TsubasaControl* b = [[TsubasaControl alloc] initWithFrame:NSMakeRect(bx, y, bw, bh)];
    b.cornerRadius = bh / 2;
    b.fill = a.primary ? NSColor.controlAccentColor : TsubasaFg(look, 0.12);
    b.hoverFill = a.primary ? [NSColor.controlAccentColor blendedColorWithFraction:0.15 ofColor:NSColor.whiteColor]
                            : TsubasaFg(look, 0.2);
    b.pressScale = 0.95;
    NSTextField* l = TsubasaLabel(a.label, TsubasaFont(12.5 * ui, NSFontWeightSemibold), a.primary ? NSColor.whiteColor : TsubasaFg(look, 0.9));
    l.alignment = NSTextAlignmentCenter;
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(0, (bh - lh) / 2, bw, lh);
    [b addSubview:l];
    const uint32_t answer = a.answer;
    b.action = ^(TsubasaControl*) {
      TsubasaPromptCard* me = weak;
      if (me.onAnswer) me.onAnswer(answer);
    };
    if (answer == 2 && ![prompt[@"answers"] isKindOfClass:NSArray.class]) b.toolTip = @"Allow until you leave the site";
    [content addSubview:b];
    [buttons addObject:b];
    bx += bw + gap;
  }
  y += bh + pad;
  self.frameSize = NSMakeSize(W, y);
  glass.frame = self.bounds;
  // A soft shadow under it: it floats over the page.
  self.layer.shadowColor = NSColor.blackColor.CGColor;
  self.layer.shadowOpacity = 0.35;
  self.layer.shadowRadius = round(18 * ui);
  self.layer.shadowOffset = CGSizeMake(0, -round(6 * ui));
  self.layer.masksToBounds = NO;
  return self;
}

// Under the grip (7 pt from the top, 20 pt tall), centred. Its page may have no size yet (one opened by an
// agent, in a space not shown since), so it's placed again each time the page gets one: margins that
// stretch would keep it as far off the middle as it began.
- (void)place {
  const CGFloat W = self.superview.bounds.size.width;
  self.frameOrigin = NSMakePoint(round(std::max<CGFloat>(0, (W - self.frame.size.width) / 2)), round(37 * _ui));
}
- (void)resizeWithOldSuperviewSize:(NSSize)old {
  [self place];
}

// Grows out of the grip above it: from a pill's size at the top centre, on a spring.
- (void)appear {
  CALayer* l = self.layer;
  const CGSize size = l.bounds.size;
  const CGFloat sx = std::min<CGFloat>(1, 40 * _ui / std::max<CGFloat>(size.width, 1));
  const CGFloat sy = std::min<CGFloat>(1, 20 * _ui / std::max<CGFloat>(size.height, 1));
  CATransform3D from = CATransform3DMakeTranslation(size.width / 2, -round(24 * _ui), 0);
  from = CATransform3DScale(from, sx, sy, 1);
  from = CATransform3DTranslate(from, -size.width / 2, 0, 0);
  CASpringAnimation* grow = [CASpringAnimation animationWithKeyPath:@"transform"];
  grow.fromValue = [NSValue valueWithCATransform3D:from];
  grow.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  grow.mass = 1;
  grow.stiffness = 320;
  grow.damping = 24;
  grow.duration = grow.settlingDuration;
  CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @0;
  fade.toValue = @1;
  fade.duration = 0.18;
  l.transform = CATransform3DIdentity;
  l.opacity = 1;
  [l addAnimation:grow forKey:@"grow"];
  [l addAnimation:fade forKey:@"fade"];
}

// Back into the grip, then gone.
- (void)disappear {
  CALayer* l = self.layer;
  const CGSize size = l.bounds.size;
  CATransform3D to = CATransform3DMakeTranslation(size.width / 2, -round(24 * _ui), 0);
  to = CATransform3DScale(to, 0.2, 0.15, 1);
  to = CATransform3DTranslate(to, -size.width / 2, 0, 0);
  [CATransaction begin];
  [CATransaction setCompletionBlock:^{
    [self removeFromSuperview];
  }];
  CABasicAnimation* shrink = [CABasicAnimation animationWithKeyPath:@"transform"];
  shrink.fromValue = [NSValue valueWithCATransform3D:l.presentationLayer ? l.presentationLayer.transform : l.transform];
  shrink.toValue = [NSValue valueWithCATransform3D:to];
  shrink.duration = 0.2;
  shrink.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
  CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @1;
  fade.toValue = @0;
  fade.duration = 0.18;
  l.transform = to;
  l.opacity = 0;
  [l addAnimation:shrink forKey:@"grow"];
  [l addAnimation:fade forKey:@"fade"];
  [CATransaction commit];
}
@end


// A page's right edge: drag it to make the page any width (at least 320 pt, at most the strip);
// a double-click puts it back to the nearest of ⅓, ½, ⅔ and full. A pill shows on hover.
@interface TsubasaEdgeHandle : NSView <TsubasaHoverable, TsubasaCursorView>
@property TsubasaTab tab;
@property(weak) id<TsubasaViewsHost> host;
@property CGFloat pageWidth;  // the page's width now (points)
@property CGFloat stripWidth;  // the strip's room for pages
// On a developer drawer's far edge instead: dragging sets the drawer's width (pageWidth is its
// width now); a double-click puts the default back.
@property BOOL devtools;
// The same on an extension's side panel.
@property BOOL side;
@end

@implementation TsubasaEdgeHandle {
  CALayer* _pill;
  CGFloat _downX, _downW;
  CGFloat _lastX;   // the pointer now (superview)
  CGFloat _dragW;   // the width dragged to
  CGFloat _extra;   // width added by scrolling the strip at the window's edge
  NSTimer* _edgeScroll;
  CFTimeInterval _edgeTick;
  BOOL _dragging, _hovered;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.wantsLayer = YES;
  _pill = [CALayer layer];
  _pill.backgroundColor = [NSColor colorWithWhite:1 alpha:0.85].CGColor;
  _pill.cornerRadius = 2.5;
  _pill.shadowColor = NSColor.blackColor.CGColor;
  _pill.shadowOpacity = 0.4;
  _pill.shadowRadius = 3;
  _pill.shadowOffset = CGSizeZero;
  _pill.opacity = 0;
  [self.layer addSublayer:_pill];
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (NSCursor*)tsubasaCursor {
  return NSCursor.resizeLeftRightCursor;
}
- (void)resetCursorRects {
  [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor];
}
- (void)layout {
  [super layout];
  [self placePill];
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self placePill];
}
- (void)placePill {
  const NSSize b = self.bounds.size;
  const CGFloat h = std::min<CGFloat>(56, b.height * 0.3);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _pill.frame = CGRectMake(round((b.width - 5) / 2), round((b.height - h) / 2), 5, h);
  [CATransaction commit];
}
- (void)showPill:(BOOL)on {
  TsubasaAnimate(_pill, @"opacity", @(on ? 1.0f : 0.0f), on ? 0.12 : 0.3);
}
- (void)setTsubasaHovered:(BOOL)hovered {
  _hovered = hovered;
  if (!_dragging) [self showPill:hovered];
}
- (void)mouseDown:(NSEvent*)event {
  if (_side && event.clickCount == 2) {
    tsubasa_core_tab_side(_host.core, _tab, -1);
    [_host sideWidthChosen:-1];
    [_host wake];
    return;
  }
  if (_devtools && event.clickCount == 2) {
    tsubasa_core_tab_devtools(_host.core, _tab, -1);
    [_host devToolsWidthChosen:-1];
    [_host wake];
    return;
  }
  if (event.clickCount == 2) {
    // As wide as its site is built for; a page with nothing to measure (asleep, a new tab page)
    // goes back to the nearest preset width.
    const CGFloat f = _stripWidth > 0 ? _pageWidth / _stripWidth : 0.5;
    const TsubasaTab tab = _tab;
    __weak id<TsubasaViewsHost> host = _host;
    [_host fitTab:tab
             done:^(BOOL fitted) {
               if (fitted || !host) return;
               const CGFloat presets[] = {1.0 / 3, 0.5, 2.0 / 3, 1.0};
               uint32_t best = 1;
               for (uint32_t i = 0; i < 4; ++i) {
                 if (std::abs(presets[i] - f) < std::abs(presets[best] - f)) best = i;
               }
               tsubasa_core_page_width(host.core, tab, best);
               [host wake];
             }];
    return;
  }
  _downX = [self.superview convertPoint:event.locationInWindow fromView:nil].x;
  _lastX = _downX;
  _extra = 0;
  _downW = _dragW = _pageWidth;
  _dragging = YES;
  // A page's edge focuses its page; a drawer's doesn't (focusing scrolls to show the page and its
  // drawer, which would move the strip out from under the pointer).
  if (!_devtools && !_side) tsubasa_core_focus(_host.core, _tab);
  [_host wake];
  [self showPill:YES];
}
- (void)applyWidth {
  const float w = static_cast<float>(_downW + (_lastX - _downX) + _extra);
  _dragW = std::clamp<CGFloat>(w, 300, 900);  // the core's limits for a drawer
  if (_side) {
    tsubasa_core_tab_side_drag(_host.core, _tab, w);
  } else if (_devtools) {
    tsubasa_core_tab_devtools_drag(_host.core, _tab, w);
  } else {
    tsubasa_core_page_drag_width(_host.core, _tab, w);
  }
  [_host wake];
}
- (void)mouseDragged:(NSEvent*)event {
  if (!_dragging) return;
  _lastX = [self.superview convertPoint:event.locationInWindow fromView:nil].x;
  [self applyWidth];
  // Near the window's edge (or past it) the strip keeps scrolling, slowly, and the page keeps
  // growing (or shrinking) with it, like dragging a file to the edge of a list.
  if ([self edgeSpeed] != 0 && !_edgeScroll) {
    _edgeTick = CACurrentMediaTime();
    __weak TsubasaEdgeHandle* weak = self;
    _edgeScroll = [NSTimer timerWithTimeInterval:1.0 / 120 repeats:YES block:^(NSTimer*) {
      [weak edgeScrollStep];
    }];
    [NSRunLoop.currentRunLoop addTimer:_edgeScroll forMode:NSRunLoopCommonModes];
  }
}
// Points a second: + to the right edge, − to the left; 0 away from both.
- (CGFloat)edgeSpeed {
  const CGFloat W = self.superview.bounds.size.width, zone = 56;
  CGFloat depth = 0;
  if (_lastX > W - zone) depth = (_lastX - (W - zone)) / zone;
  else if (_lastX < zone) depth = -(zone - _lastX) / zone;
  // Not until the pointer has moved (a drag that starts near an edge doesn't run off at once).
  if (depth == 0 || std::abs(_lastX - _downX) < 12) return 0;
  const CGFloat d = std::min<CGFloat>(std::abs(depth), 1.6);
  return std::copysign(90 + 330 * d * d, depth);
}
- (void)edgeScrollStep {
  const CFTimeInterval now = CACurrentMediaTime();
  const CGFloat dt = std::min<CGFloat>(now - _edgeTick, 0.05);
  _edgeTick = now;
  const CGFloat v = _dragging ? [self edgeSpeed] : 0;
  // Done: away from the edges, or the page can't grow (shrink) any further.
  const BOOL stuck = _devtools || _side ? NO : (v > 0 ? _pageWidth >= _stripWidth - 0.5 : _pageWidth <= 320.5);
  if (v == 0 || stuck) {
    [_edgeScroll invalidate];
    _edgeScroll = nil;
    return;
  }
  const CGFloat step = v * dt;
  _extra += step;
  [self applyWidth];
  tsubasa_core_wheel(_host.core, static_cast<float>(step));
  [_host wake];
}
- (void)mouseUp:(NSEvent*)event {
  // As dragged, not as last drawn (a frame or more behind the pointer).
  if (_devtools && _dragging) [_host devToolsWidthChosen:_dragW];
  if (_side && _dragging) [_host sideWidthChosen:_dragW];
  _dragging = NO;
  [_edgeScroll invalidate];
  _edgeScroll = nil;
  [self showPill:_hovered];
}
@end

// A page's grip: a small glass pill 7 pt below the page's top. On hover it
// widens into the page's controls; it closes ~0.25 s after the pointer leaves.
// A page's developer tools: a drawer a little shorter than its page, sliding out from behind the
// page's right edge as the strip makes room (the room's spring drives it), and back behind it when
// DevTools closes. Its left `kDevTuck` points stay under the page (square corners there, rounded
// ones on the far side); the clip keeps it from showing past the page's left edge while it's tucked
// away. A header strip runs along its top: </> and the site, the console's errors, chips for what's
// being emulated, and Console, Inspect, the Developer menu and close; DevTools' own view below.
static const CGFloat kDevTuck = 18;
// Clear of the focus ring and its halo (about 6 points out from the page).
static const CGFloat kDevRing = 6;

@interface TsubasaDevCard : NSView
@end
@implementation TsubasaDevCard
- (BOOL)isFlipped {
  return YES;
}
@end

// What a drawer beside a page is to the strip (placeDrawer:): DevTools' or a side panel's.
@protocol TsubasaDrawer
@property(nonatomic, nullable) NSView* frontend;  // what it shows; nil once it closed
@property CGFloat full;  // the room it last opened to (it slides back from there)
@property CGFloat room;  // the room it has this frame
- (void)placeCard:(NSRect)cardFrame radius:(CGFloat)radius;
@end

@interface TsubasaDevPane : NSView <TsubasaDrawer>
@property(readonly) NSView* card;
@property(nonatomic, nullable) NSView* frontend;  // DevTools' view; nil once it closed
@property CGFloat full;  // the room it last opened to (it slides back from there)
@property CGFloat room;
@property TsubasaTab tab;
@property(weak) id<TsubasaViewsHost> host;
- (void)placeCard:(NSRect)cardFrame radius:(CGFloat)radius;
// What the header shows: the site, and the browser's developer state (setTab:developer:'s keys).
- (void)updateDomain:(NSString*)domain state:(nullable NSDictionary*)state ui:(CGFloat)ui;
// Inspecting an element: the Inspect button lit (accent fill and icon) until it's picked.
@property(nonatomic) BOOL inspecting;
@end

@implementation TsubasaDevPane {
  NSView* _header;
  CALayer* _rule;  // the header's bottom hairline
  NSImageView* _mark;
  NSTextField* _domain;
  NSTextField* _errors;
  NSMutableArray<NSTextField*>* _chips;
  NSArray<TsubasaControl*>* _buttons;
  NSString* _key;
  CGFloat _ui;
}

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _ui = 1;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    _card = [[TsubasaDevCard alloc] initWithFrame:NSZeroRect];
    _card.wantsLayer = YES;
    _card.layer.masksToBounds = YES;
    _card.layer.cornerCurve = kCACornerCurveContinuous;
    // Rounded on the far side only: the near side is under the page.
    _card.layer.maskedCorners = kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner;
    _card.layer.backgroundColor = [NSColor colorWithSRGBRed:0.110 green:0.114 blue:0.133 alpha:1].CGColor;
    _card.layer.borderWidth = 0.5;
    _card.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.14].CGColor;
    [self addSubview:_card];

    _header = [[NSView alloc] initWithFrame:NSZeroRect];
    _header.wantsLayer = YES;
    _header.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.045].CGColor;
    _rule = [CALayer layer];
    _rule.backgroundColor = [NSColor colorWithWhite:1 alpha:0.09].CGColor;
    _rule.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
    [_header.layer addSublayer:_rule];
    [_card addSubview:_header];

    _mark = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _mark.contentTintColor = TsubasaDeveloperColor();
    [_header addSubview:_mark];
    _domain = TsubasaLabel(@"", TsubasaFont(12, NSFontWeightSemibold), [NSColor colorWithWhite:1 alpha:0.92]);
    _domain.lineBreakMode = NSLineBreakByTruncatingTail;
    [_header addSubview:_domain];
    _errors = [self pill:[NSColor colorWithSRGBRed:1 green:0.27 blue:0.23 alpha:0.40]
                    text:[NSColor colorWithSRGBRed:1 green:0.80 blue:0.77 alpha:1]];
    _errors.layer.borderWidth = 0.5;
    _errors.layer.borderColor = [NSColor colorWithSRGBRed:1 green:0.45 blue:0.40 alpha:0.65].CGColor;
    _chips = [NSMutableArray array];

    __weak TsubasaDevPane* weak = self;
    auto button = ^TsubasaControl*(NSString* symbol, NSString* tip, void (^act)(TsubasaDevPane* pane, TsubasaControl* c)) {
      TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
      c.cornerRadius = 7;
      c.hoverFill = [NSColor colorWithWhite:1 alpha:0.10];
      c.toolTip = tip;
      c.info = symbol;
      c.action = ^(TsubasaControl* control) {
        if (TsubasaDevPane* pane = weak) act(pane, control);
      };
      [self->_header addSubview:c];
      return c;
    };
    _buttons = @[
      button(@"terminal", @"Console (⌥⌘J)", ^(TsubasaDevPane* pane, TsubasaControl*) { [pane.host developer:pane.tab action:1]; }),
      button(@"cursorarrow.rays", @"Inspect an element (⌥⌘C)", ^(TsubasaDevPane* pane, TsubasaControl*) { [pane.host developer:pane.tab action:2]; }),
      button(@"ellipsis", @"Developer: cache, network, appearance, widths…", ^(TsubasaDevPane* pane, TsubasaControl* c) {
        id<TsubasaViewsHost> host = pane.host;
        if (!host) return;
        [TsubasaDeveloperMenu(host, pane.tab) popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(c.bounds) + 4) inView:c];
      }),
      button(@"xmark", @"Close DevTools (⌥⌘I)", ^(TsubasaDevPane* pane, TsubasaControl*) { [pane.host developer:pane.tab action:3]; }),
    ];
    [self restyle];
  }
  return self;
}

- (NSTextField*)pill:(NSColor*)fill text:(NSColor*)text {
  NSTextField* f = TsubasaLabel(@"", TsubasaFont(10.5, NSFontWeightSemibold), text);
  f.alignment = NSTextAlignmentCenter;
  f.wantsLayer = YES;
  f.layer.backgroundColor = fill.CGColor;
  f.layer.cornerCurve = kCACornerCurveContinuous;
  f.hidden = YES;
  [_header addSubview:f];
  return f;
}

- (void)setInspecting:(BOOL)inspecting {
  if (inspecting == _inspecting) return;
  _inspecting = inspecting;
  [self restyle];
}

// Symbols and fonts at the chrome's scale.
- (void)restyle {
  const CGFloat ui = _ui;
  _mark.image = TsubasaSymbol(@"chevron.left.forwardslash.chevron.right", 11 * ui, NSFontWeightBold);
  _domain.font = TsubasaFont(12 * ui, NSFontWeightSemibold);
  _errors.font = [NSFont monospacedDigitSystemFontOfSize:round(10.5 * ui) weight:NSFontWeightSemibold];
  for (NSTextField* c in _chips) c.font = TsubasaFont(10.5 * ui, NSFontWeightMedium);
  NSColor* ink = [NSColor colorWithWhite:1 alpha:0.72];
  for (TsubasaControl* b in _buttons) {
    [b.subviews.firstObject removeFromSuperview];
    const BOOL lit = _inspecting && [b.info isEqual:@"cursorarrow.rays"];
    NSImageView* icon = TsubasaSymbolView(b.info, 11.5 * ui, NSFontWeightSemibold, lit ? NSColor.whiteColor : ink);
    icon.frame = b.bounds;
    [b addSubview:icon];
    b.fill = lit ? [NSColor.controlAccentColor colorWithAlphaComponent:0.85] : nil;
    if ([b.info isEqual:@"cursorarrow.rays"]) {
      b.toolTip = lit ? @"Inspecting: click an element on the page (esc or click here to stop)" : @"Inspect an element (⌥⌘C)";
    }
  }
}

- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}

- (void)setFrontend:(NSView*)frontend {
  if (frontend == _frontend) return;
  if (_frontend.superview == _card) [_frontend removeFromSuperview];
  _frontend = frontend;
  if (frontend) {
    [frontend removeFromSuperview];
    frontend.autoresizingMask = NSViewNotSizable;
    frontend.hidden = NO;
    [_card addSubview:frontend positioned:NSWindowBelow relativeTo:_header];
  }
}

- (void)updateDomain:(NSString*)domain state:(NSDictionary*)state ui:(CGFloat)ui {
  const int errors = [state[@"errors"] intValue];
  NSMutableArray<NSString*>* chips = [NSMutableArray array];
  NSArray* nets = @[ @"", @"Fast 4G", @"Slow 4G", @"3G", @"Offline" ];
  const NSInteger net = [state[@"network"] integerValue];
  if (net > 0 && net < (NSInteger)nets.count) [chips addObject:nets[net]];
  const NSInteger scheme = [state[@"scheme"] integerValue];
  if (scheme == 1) [chips addObject:@"Light"];
  if (scheme == 2) [chips addObject:@"Dark"];
  if ([state[@"reduceMotion"] boolValue]) [chips addObject:@"Reduced motion"];
  if ([state[@"cacheOff"] boolValue]) [chips addObject:@"No cache"];
  NSString* key = [NSString stringWithFormat:@"%@|%d|%@|%.2f", domain, errors, [chips componentsJoinedByString:@","], ui];
  if ([key isEqualToString:_key]) return;
  _key = key;
  if (ui > 0 && ui != _ui) {
    _ui = ui;
    [self restyle];
  }
  _domain.stringValue = domain.length ? domain : @"New page";
  _errors.hidden = errors <= 0;
  _errors.stringValue = errors > 99 ? @"99+" : [NSString stringWithFormat:@"%d", errors];
  _errors.toolTip = [NSString stringWithFormat:@"%d console error%@ since the page loaded", errors, errors == 1 ? @"" : @"s"];
  while (_chips.count < chips.count) [_chips addObject:[self pill:[NSColor colorWithWhite:1 alpha:0.10] text:[NSColor colorWithWhite:1 alpha:0.85]]];
  for (NSUInteger i = 0; i < _chips.count; ++i) {
    _chips[i].hidden = i >= chips.count;
    if (i < chips.count) {
      _chips[i].stringValue = chips[i];
      _chips[i].font = TsubasaFont(10.5 * _ui, NSFontWeightMedium);
    }
  }
  [self layoutHeader];
}

// The header, left to right: </> site [errors] [chips…] ··· console inspect menu close.
- (void)layoutHeader {
  const NSRect hb = _header.bounds;
  const CGFloat ui = _ui, h = hb.size.height, b = round(24 * ui);
  CGFloat right = hb.size.width - 6;
  for (TsubasaControl* c in _buttons.reverseObjectEnumerator) {
    right -= b;
    c.frame = NSMakeRect(right, (h - b) / 2, b, b);
    c.subviews.firstObject.frame = c.bounds;
  }
  right -= 6;
  CGFloat x = 12;
  const CGFloat mark = round(15 * ui);
  _mark.frame = NSMakeRect(x, (h - mark) / 2, mark, mark);
  x += mark + 7;
  const CGFloat ph = round(17 * ui);
  NSMutableArray<NSTextField*>* pills = [NSMutableArray array];
  if (!_errors.hidden) [pills addObject:_errors];
  for (NSTextField* c in _chips) {
    if (!c.hidden) [pills addObject:c];
  }
  CGFloat pillsW = 0;
  for (NSTextField* p in pills) pillsW += std::max<CGFloat>(ph, TsubasaTextWidth(p) + 12) + 5;
  const CGFloat lh = _domain.intrinsicContentSize.height;
  const CGFloat dw = std::max<CGFloat>(0, std::min(TsubasaTextWidth(_domain) + 2, right - x - pillsW - 4));
  _domain.frame = NSMakeRect(x, (h - lh) / 2, dw, lh);
  x += dw + 8;
  for (NSTextField* p in pills) {
    const CGFloat w = std::max<CGFloat>(ph, TsubasaTextWidth(p) + 12);
    const BOOL fits = x + w <= right;
    p.alphaValue = fits ? 1 : 0;
    const CGFloat th = p.intrinsicContentSize.height;
    // A label centres its text vertically itself only by its own height: pad it into the capsule.
    p.frame = NSMakeRect(x, (h - ph) / 2 + (ph - th) / 2, w, th);
    p.layer.cornerRadius = th / 2;
    x += w + 5;
  }
  _rule.frame = CGRectMake(0, h - 0.5, hb.size.width, 0.5);
}

- (void)placeCard:(NSRect)cardFrame radius:(CGFloat)radius {
  if (!NSEqualRects(_card.frame, cardFrame)) _card.frame = cardFrame;
  if (_card.layer.cornerRadius != radius) _card.layer.cornerRadius = radius;
  const CGFloat left = kDevTuck + kDevRing, hh = round(34 * _ui);
  const NSRect header = NSMakeRect(left, 0, std::max<CGFloat>(0, cardFrame.size.width - left), hh);
  if (!NSEqualRects(_header.frame, header)) {
    _header.frame = header;
    [self layoutHeader];
  }
  const NSRect f = NSMakeRect(left, hh, header.size.width, std::max<CGFloat>(0, cardFrame.size.height - hh));
  if (_frontend && !NSEqualRects(_frontend.frame, f)) _frontend.frame = f;
}
@end

// An extension's side panel (chrome.sidePanel): a drawer like DevTools', out from behind the page (or
// behind its DevTools). Its header has the extension's icon and name, and closes it.
@interface TsubasaSidePane : NSView <TsubasaDrawer>
@property(readonly) NSView* card;
@property(nonatomic, nullable) NSView* frontend;
@property CGFloat full;
@property CGFloat room;
- (void)setName:(NSString*)name icon:(nullable NSImage*)icon ui:(CGFloat)ui;
@property(copy) void (^onClose)(void);
@end

@implementation TsubasaSidePane {
  NSView* _header;
  CALayer* _rule;
  NSImageView* _icon;
  NSTextField* _name;
  TsubasaControl* _close;
  CGFloat _ui;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  _ui = 1;
  self.wantsLayer = YES;
  self.layer.masksToBounds = YES;
  _card = [[TsubasaDevCard alloc] initWithFrame:NSZeroRect];
  _card.wantsLayer = YES;
  _card.layer.masksToBounds = YES;
  _card.layer.cornerCurve = kCACornerCurveContinuous;
  _card.layer.maskedCorners = kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner;
  _card.layer.backgroundColor = [NSColor colorWithSRGBRed:0.110 green:0.114 blue:0.133 alpha:1].CGColor;
  _card.layer.borderWidth = 0.5;
  _card.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.14].CGColor;
  [self addSubview:_card];
  _header = [[NSView alloc] initWithFrame:NSZeroRect];
  _header.wantsLayer = YES;
  _header.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.045].CGColor;
  _rule = [CALayer layer];
  _rule.backgroundColor = [NSColor colorWithWhite:1 alpha:0.09].CGColor;
  _rule.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
  [_header.layer addSublayer:_rule];
  [_card addSubview:_header];
  _icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
  _icon.imageScaling = NSImageScaleProportionallyUpOrDown;
  _icon.contentTintColor = [NSColor colorWithWhite:1 alpha:0.72];
  [_header addSubview:_icon];
  _name = TsubasaLabel(@"", TsubasaFont(12, NSFontWeightSemibold), [NSColor colorWithWhite:1 alpha:0.92]);
  _name.lineBreakMode = NSLineBreakByTruncatingTail;
  [_header addSubview:_name];
  _close = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  _close.cornerRadius = 7;
  _close.hoverFill = [NSColor colorWithWhite:1 alpha:0.10];
  _close.toolTip = @"Close side panel";
  __weak TsubasaSidePane* weak = self;
  _close.action = ^(TsubasaControl*) {
    if (TsubasaSidePane* me = weak; me && me.onClose) me.onClose();
  };
  [_header addSubview:_close];
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)setFrontend:(NSView*)frontend {
  if (frontend == _frontend) return;
  if (_frontend.superview == _card) [_frontend removeFromSuperview];
  _frontend = frontend;
  if (!frontend) return;
  [frontend removeFromSuperview];
  frontend.autoresizingMask = NSViewNotSizable;
  frontend.hidden = NO;
  [_card addSubview:frontend positioned:NSWindowBelow relativeTo:_header];
}
- (void)setName:(NSString*)name icon:(NSImage*)icon ui:(CGFloat)ui {
  if (ui > 0) _ui = ui;
  _name.stringValue = name ?: @"";
  _name.font = TsubasaFont(12 * _ui, NSFontWeightSemibold);
  _icon.image = icon ?: TsubasaSymbol(@"puzzlepiece.extension", 11 * _ui, NSFontWeightSemibold);
  [_close.subviews.firstObject removeFromSuperview];
  [_close addSubview:TsubasaSymbolView(@"xmark", 11.5 * _ui, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:0.72])];
  [self layoutHeader];
}
- (void)layoutHeader {
  const NSRect hb = _header.bounds;
  const CGFloat h = hb.size.height, b = round(24 * _ui), i = round(16 * _ui);
  _close.frame = NSMakeRect(hb.size.width - 6 - b, (h - b) / 2, b, b);
  _close.subviews.firstObject.frame = _close.bounds;
  _icon.frame = NSMakeRect(12, (h - i) / 2, i, i);
  const CGFloat lh = _name.intrinsicContentSize.height, x = 12 + i + 8;
  _name.frame = NSMakeRect(x, (h - lh) / 2, std::max<CGFloat>(0, NSMinX(_close.frame) - 6 - x), lh);
  _rule.frame = CGRectMake(0, h - 0.5, hb.size.width, 0.5);
}
- (void)placeCard:(NSRect)cardFrame radius:(CGFloat)radius {
  if (!NSEqualRects(_card.frame, cardFrame)) _card.frame = cardFrame;
  if (_card.layer.cornerRadius != radius) _card.layer.cornerRadius = radius;
  const CGFloat left = kDevTuck + kDevRing, hh = round(34 * _ui);
  const NSRect header = NSMakeRect(left, 0, std::max<CGFloat>(0, cardFrame.size.width - left), hh);
  if (!NSEqualRects(_header.frame, header)) {
    _header.frame = header;
    [self layoutHeader];
  }
  const NSRect f = NSMakeRect(left, hh, header.size.width, std::max<CGFloat>(0, cardFrame.size.height - hh));
  if (_frontend && !NSEqualRects(_frontend.frame, f)) _frontend.frame = f;
}
@end

// In an open grip, before the site: six dots to drag the page by (the grip takes the events).
@interface TsubasaGripHandle : NSView <TsubasaCursorView>
@property(nonatomic) NSColor* ink;
@end
@implementation TsubasaGripHandle
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (NSCursor*)tsubasaCursor {
  return NSCursor.openHandCursor;
}
- (void)setInk:(NSColor*)ink {
  _ink = ink;
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
  const NSSize b = self.bounds.size;
  const CGFloat u = b.height / 22, d = 2.4 * u, step = 4.6 * u;
  [(_ink ?: NSColor.secondaryLabelColor) setFill];
  for (int c = 0; c < 2; ++c) {
    for (int r = 0; r < 3; ++r) {
      const NSRect dot = NSMakeRect(b.width / 2 - step / 2 + c * step - d / 2, b.height / 2 + (r - 1) * step - d / 2, d, d);
      [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }
  }
}
@end

@interface TsubasaGrip : NSView <TsubasaHoverable, NSTextFieldDelegate>
@property TsubasaTab tab;
@property(weak) id<TsubasaViewsHost> host;
@property(readonly) BOOL open;
// Find in page: the grip opens into a find bar (a field, "3 of 12", ↑ ↓, ×) and stays open.
@property(readonly) BOOL finding;
@property(readonly) NSTextField* findField;
- (void)beginFind:(NSString*)text;
- (void)endFind;
- (void)setFindOrdinal:(int)ordinal count:(int)count;
- (void)updateDomain:(NSString*)domain
             favicon:(nullable NSImage*)favicon
              letter:(NSString*)letter
                 rgb:(TsubasaRgb)rgb
               width:(uint32_t)width
              pinned:(BOOL)pinned
                look:(const TsubasaLook&)look;
- (CGFloat)openWidth;
// Developer tools open on the page: a </> mark in the closed pill (with the console's errors).
- (void)setDeveloper:(BOOL)on errors:(int)errors;
// The shield on the page: requests it blocked there, and whether it's on for the site.
- (void)setShieldOn:(BOOL)on blocked:(int)blocked;
// Picture in picture (the host's pipStateForTab:): 0 no button, 1 on, 2 off.
- (void)setPip:(int)state;
// The boosts on the page (TsubasaBoostsTabState; nil: none): a wand, red when one broke.
- (void)setBoosts:(nullable NSDictionary*)state;
// How much on the page is new since it was last read (Memory): a spark with the count, and a warm
// dot on the closed pill.
- (void)setNews:(int)count;
// The page loading (0–1; < 0: not): a small ring beside the pill spins and fills, then fades.
- (void)setLoading:(float)progress;
// A word from Tsubasa about the page (⌘⇧C's "Copied without trackers"): the pill widens into a
// toast with a symbol and the text, and settles back after a moment.
- (void)toast:(NSString*)text symbol:(NSString*)symbol seconds:(double)seconds action:(nullable dispatch_block_t)action;
@end

// Beside a grip while its page loads: a faint track, an arc that fills with the progress, the whole
// turning.
@interface TsubasaLoadRing : NSView
- (void)setProgress:(float)progress;
@end

@implementation TsubasaLoadRing {
  CAShapeLayer* _track;
  CAShapeLayer* _arc;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.wantsLayer = YES;
  _track = [CAShapeLayer layer];
  _arc = [CAShapeLayer layer];
  for (CAShapeLayer* l in @[ _track, _arc ]) {
    l.fillColor = nil;
    l.lineWidth = 1.6;
    l.lineCap = kCALineCapRound;
    [self.layer addSublayer:l];
  }
  _track.strokeColor = [NSColor colorWithWhite:1 alpha:0.18].CGColor;
  _arc.strokeColor = [NSColor colorWithWhite:1 alpha:0.95].CGColor;
  _arc.shadowColor = NSColor.blackColor.CGColor;
  _arc.shadowOpacity = 0.35;
  _arc.shadowRadius = 1.5;
  _arc.shadowOffset = CGSizeZero;
  _arc.strokeEnd = 0.1;
  self.alphaValue = 0;
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)point {
  return nil;
}
- (void)layout {
  [super layout];
  const CGRect b = CGRectInset(self.bounds, 1, 1);
  CGPathRef path = CGPathCreateWithEllipseInRect(b, nullptr);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (CAShapeLayer* l in @[ _track, _arc ]) {
    l.frame = self.bounds;
    l.path = path;
  }
  [CATransaction commit];
  CGPathRelease(path);
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  self.needsLayout = YES;
}
- (void)setProgress:(float)progress {
  const BOOL on = progress >= 0;
  if (on) {
    if (![_arc animationForKey:@"spin"]) {
      // The arc turns about its own centre (a sublayer as big as the ring).
      CABasicAnimation* spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
      spin.fromValue = @0;
      spin.toValue = @(2 * M_PI);
      spin.duration = 0.9;
      spin.repeatCount = HUGE_VALF;
      [_arc addAnimation:spin forKey:@"spin"];
    }
    // At least a sliver, so it reads as working before the first progress.
    TsubasaAnimate(_arc, @"strokeEnd", @(std::max(0.12f, std::min(progress, 1.0f))), 0.25);
  }
  // Whether it shows is the grip's to say (it hides while the grip is open).
  if (!on) {
    TsubasaAnimate(_arc, @"strokeEnd", @1, 0.2);
    [_arc removeAnimationForKey:@"spin"];
  }
}
@end

@implementation TsubasaGrip {
  TsubasaLoadRing* _loadRing;  // in the closed pill, after the dots, while the page loads
  BOOL _loading;
  NSUInteger _loadingEpoch;
  NSImageView* _devMark;
  NSView* _errBadge;         // a tinted capsule…
  CATextLayer* _errText;     // …with the count centred in it
  TsubasaControl* _devButton;
  TsubasaControl* _shield;
  TsubasaControl* _pip;  // while the page plays video: picture in picture on or off for it
  TsubasaControl* _pinButton;  // pin or unpin the page
  BOOL _pinnedNow;
  int _pipState;
  TsubasaControl* _boost;
  TsubasaControl* _news;
  NSTextField* _newsLabel;
  CALayer* _newsDot;
  int _newsCount;
  int _boostCount;
  BOOL _boostBroken, _boostPeek;
  NSTextField* _shieldCount;
  BOOL _shieldOn;
  int _blocked;
  BOOL _developer;
  int _errors;
  NSView* _pill;
  TsubasaPassView* _dots;
  NSMutableArray<CALayer*>* _dotLayers;
  NSImageView* _pin;
  TsubasaPassView* _controls;
  TsubasaFavicon* _fav;
  TsubasaGripHandle* _handle;
  NSPoint _downAt;  // where the button went down (window); a drag from there moves the page
  BOOL _pressed, _moving;
  TsubasaControl* _address;
  TsubasaControl* _site;  // the site card: pop out, copy link, zoom, notifications and the rest
  NSTextField* _domain;
  TsubasaControl* _back;
  TsubasaControl* _forward;
  TsubasaControl* _reload;
  TsubasaControl* _width;
  NSTextField* _widthLabel;
  TsubasaControl* _close;
  BOOL _pinned;
  uint32_t _widthValue;
  NSUInteger _hoverToken;
  TsubasaPassView* _find;
  NSImageView* _findGlass;
  NSTextField* _findField;
  NSTextField* _findCount;
  TsubasaControl* _findUp;
  TsubasaControl* _findDown;
  TsubasaControl* _findClose;
  CGFloat _findWidth;
  int _findTotal;
  TsubasaLook _lookForFind;
  NSString* _key;
  CGFloat _openWidth;
  CGFloat _ui;
  TsubasaPassView* _toast;
  NSImageView* _toastIcon;
  NSTextField* _toastText;
  BOOL _toasting;
  CGFloat _toastWidth;
  NSUInteger _toastEpoch;
  dispatch_block_t _toastAction;  // what a click on it does
  CGFloat _pillDuration;  // a slower change than the default (the toast); 0: the default
}

// Sizes at the chrome's scale (look.ui).
#define kGripClosedW (40 * _ui)
#define kGripClosedH (20 * _ui)
#define kGripOpenH (28 * _ui)

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    _ui = 1;
    _pill = TsubasaMakeGlass(kGripClosedH / 2, NO);
    TsubasaShadeGlass(_pill, kGripClosedH / 2);
    [self addSubview:_pill];
    _dots = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _dots.wantsLayer = YES;
    _dotLayers = [NSMutableArray array];
    for (int i = 0; i < 3; ++i) {
      CALayer* d = [CALayer layer];
      d.cornerRadius = 1.75;
      [_dots.layer addSublayer:d];
      [_dotLayers addObject:d];
    }
    _pin = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _pin.image = TsubasaSymbol(@"pin.fill", 10, NSFontWeightSemibold);
    _pin.imageScaling = NSImageScaleNone;
    _pin.imageAlignment = NSImageAlignCenter;
    [_dots addSubview:_pin];
    [self addSubview:_dots];

    _controls = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _controls.wantsLayer = YES;
    _controls.alphaValue = 0;
    [self addSubview:_controls];
    _handle = [[TsubasaGripHandle alloc] initWithFrame:NSZeroRect];
    _handle.toolTip = @"Drag to move the page along the strip";
    [_controls addSubview:_handle];
    __weak TsubasaGrip* weak = self;
    _address = [self control:^(TsubasaGrip* g) {
      TsubasaCore* core = g.host.core;
      tsubasa_core_focus(core, g.tab);
      tsubasa_core_panel_open(core, 1);
      [g.host wake];
    }];
    _fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(0, 0, 14, 14)];
    _domain = TsubasaLabel(@"", TsubasaFont(11.5, NSFontWeightMedium), NSColor.labelColor);
    [_address addSubview:_fav];
    [_address addSubview:_domain];
    _site = [self control:^(TsubasaGrip* g) {
      tsubasa_core_focus(g.host.core, g.tab);
      [g.host wake];
      TsubasaShowSiteCard(g.host, g.tab, g->_site);
    }];
    _site.toolTip = @"Site: pop out, copy link, zoom, notifications and more";
    _back = [self control:^(TsubasaGrip* g) { [g page:0]; }];
    _forward = [self control:^(TsubasaGrip* g) { [g page:1]; }];
    _reload = [self control:^(TsubasaGrip* g) { [g page:2]; }];
    _width = [self control:^(TsubasaGrip* g) { [g stepWidth]; }];
    _width.toolTip = @"Width: ⌥⌘= wider, ⌥⌘− narrower (or drag the page's right edge)";
    _width.accessibilityLabel = @"Page width";
    _site.accessibilityLabel = @"Site";
    _address.accessibilityLabel = @"Address";
    _back.toolTip = @"Back (⌘[)";
    _forward.toolTip = @"Forward (⌘])";
    _reload.toolTip = @"Reload (⌘R)";
    _close = [self control:^(TsubasaGrip* g) { [g page:3]; }];
    _close.toolTip = @"Close (⌘W)";
    _shield = [self control:^(TsubasaGrip* g) {
      [g.host toggleShieldForTab:g.tab];
    }];
    _shieldOn = YES;
    _shieldCount = TsubasaLabel(@"", TsubasaMono(9.5, NSFontWeightSemibold), NSColor.labelColor);
    _shieldCount.alignment = NSTextAlignmentLeft;
    [_shield addSubview:_shieldCount];
    _pip = [self control:^(TsubasaGrip* g) { [g.host togglePipForTab:g.tab]; }];
    _boost = [self control:^(TsubasaGrip* g) { [g showBoostMenu]; }];
    _boost.hidden = YES;
    _news = [self control:^(TsubasaGrip* g) { TsubasaMemoryNext(g.tab); }];
    _news.hidden = YES;
    _newsLabel = TsubasaLabel(@"", TsubasaMono(9.5, NSFontWeightSemibold), NSColor.labelColor);
    [_news addSubview:_newsLabel];
    _newsDot = [CALayer layer];
    _newsDot.backgroundColor = [NSColor colorWithSRGBRed:1.0 green:0.78 blue:0.3 alpha:1].CGColor;
    _newsDot.shadowColor = _newsDot.backgroundColor;
    _newsDot.shadowOpacity = 0.9;
    _newsDot.shadowRadius = 4;
    _newsDot.shadowOffset = CGSizeZero;
    _newsDot.opacity = 0;
    _pinButton = [self control:^(TsubasaGrip* g) {
      tsubasa_core_page_do(g.host.core, g.tab, 0);  // pin or unpin (the tab bar moves it)
      [g.host wake];
    }];
    _pip.hidden = YES;
    _devButton = [self control:^(TsubasaGrip* g) { [g showDeveloperMenu]; }];
    _devButton.toolTip = @"Developer (⌥⌘I DevTools, ⌥⌘J Console, ⌥⌘C Inspect)";
    _devMark = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _devMark.image = TsubasaSymbol(@"chevron.left.forwardslash.chevron.right", 9, NSFontWeightBold);
    _devMark.contentTintColor = TsubasaDeveloperColor();
    _devMark.hidden = YES;
    [_dots addSubview:_devMark];
    _errBadge = [[NSView alloc] initWithFrame:NSZeroRect];
    _errBadge.wantsLayer = YES;
    _errBadge.layer.backgroundColor = [NSColor colorWithSRGBRed:1 green:0.27 blue:0.23 alpha:0.40].CGColor;
    _errBadge.layer.borderWidth = 0.5;
    _errBadge.layer.borderColor = [NSColor colorWithSRGBRed:1 green:0.45 blue:0.40 alpha:0.65].CGColor;
    _errBadge.layer.cornerCurve = kCACornerCurveContinuous;
    _errBadge.hidden = YES;
    _errText = [CATextLayer layer];
    _errText.alignmentMode = kCAAlignmentCenter;
    _errText.foregroundColor = [NSColor colorWithSRGBRed:1 green:0.80 blue:0.77 alpha:1].CGColor;
    _errText.contentsScale = 2;
    _errText.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"contents" : NSNull.null};
    [_errBadge.layer addSublayer:_errText];
    [_dots addSubview:_errBadge];
    _widthLabel = TsubasaLabel(@"", TsubasaMono(10.5, NSFontWeightSemibold), NSColor.labelColor);
    _widthLabel.alignment = NSTextAlignmentCenter;
    [_width addSubview:_widthLabel];

    _find = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _find.wantsLayer = YES;
    _find.alphaValue = 0;
    _find.hidden = YES;
    [self addSubview:_find];
    _findGlass = [[NSImageView alloc] initWithFrame:NSZeroRect];
    [_find addSubview:_findGlass];
    _findField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    _findField.bordered = NO;
    _findField.bezeled = NO;
    _findField.drawsBackground = NO;
    _findField.focusRingType = NSFocusRingTypeNone;
    _findField.usesSingleLineMode = YES;
    _findField.cell.scrollable = YES;
    _findField.delegate = self;
    [_find addSubview:_findField];
    _findCount = TsubasaLabel(@"", TsubasaFont(11, NSFontWeightMedium), NSColor.secondaryLabelColor);
    _findCount.alignment = NSTextAlignmentRight;
    [_find addSubview:_findCount];
    auto findControl = ^TsubasaControl*(void (^act)(TsubasaGrip*)) {
      TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
      c.cornerRadius = 7;
      c.action = ^(TsubasaControl*) {
        if (TsubasaGrip* g = weak) act(g);
      };
      [self->_find addSubview:c];
      return c;
    };
    _findUp = findControl(^(TsubasaGrip* g) { [g findStep:NO]; });
    _findDown = findControl(^(TsubasaGrip* g) { [g findStep:YES]; });
    _findClose = findControl(^(TsubasaGrip* g) { [g.host stopFinding]; });
    _findUp.toolTip = @"Previous (⇧⌘G)";
    _findDown.toolTip = @"Next (⌘G)";
    _findClose.toolTip = @"Done (esc)";
  }
  return self;
}

// --- Find in page ---

- (NSTextField*)findField {
  return _findField;
}

- (void)beginFind:(NSString*)text {
  if (!_finding) {
    _finding = YES;
    _findTotal = -1;
    _findCount.stringValue = @"";
    _findField.stringValue = text ?: @"";
    _find.hidden = NO;
    _open = YES;
    [self.superview addSubview:self];  // above its neighbours
    [self layoutPill:YES];
  }
  [self.window makeFirstResponder:_findField];
  [_findField selectText:nil];
}

- (void)endFind {
  if (!_finding) return;
  _finding = NO;
  _open = NO;
  [self layoutPill:YES];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (!self->_finding) self->_find.hidden = YES;
  });
}

- (void)setFindOrdinal:(int)ordinal count:(int)count {
  _findTotal = count;
  if (!_findField.stringValue.length) {
    _findCount.stringValue = @"";
  } else if (count <= 0) {
    _findCount.stringValue = @"No matches";
  } else {
    _findCount.stringValue = [NSString stringWithFormat:@"%d of %d", std::max(ordinal, 1), count];
  }
  _findCount.textColor = count == 0 && _findField.stringValue.length ? [NSColor systemRedColor] : TsubasaFg(TsubasaGlassLook(_lookForFind), 0.55);
  _findUp.enabled = _findDown.enabled = count > 0;
}

- (void)findStep:(BOOL)forward {
  if (_findField.stringValue.length) [self.host findInTab:self.tab text:_findField.stringValue forward:forward next:YES];
}

- (void)controlTextDidChange:(NSNotification*)note {
  if (!_findField.stringValue.length) [self setFindOrdinal:0 count:0];
  [self.host findInTab:self.tab text:_findField.stringValue forward:YES next:NO];
}

// ↵ next, ⇧↵ previous, ↑ ↓ too; esc closes.
- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)sel {
  if (sel == @selector(insertNewline:) || sel == @selector(insertNewlineIgnoringFieldEditor:)) {
    [self findStep:!(NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift)];
    return YES;
  }
  if (sel == @selector(moveUp:) || sel == @selector(moveDown:)) {
    [self findStep:sel == @selector(moveDown:)];
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    [self.host stopFinding];
    return YES;
  }
  return NO;
}

- (TsubasaControl*)control:(void (^)(TsubasaGrip*))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  c.cornerRadius = 7;
  __weak TsubasaGrip* weak = self;
  c.action = ^(TsubasaControl*) {
    if (TsubasaGrip* g = weak) act(g);
  };
  [_controls addSubview:c];
  return c;
}

- (void)page:(uint32_t)action {
  tsubasa_core_page(self.host.core, self.tab, action);
  [self.host wake];
}

- (void)showDeveloperMenu {
  id<TsubasaViewsHost> host = self.host;
  if (!host) return;
  tsubasa_core_focus(host.core, self.tab);
  [host wake];
  NSMenu* menu = TsubasaDeveloperMenu(host, self.tab);
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(_devButton.bounds) + 4) inView:_devButton];
}

- (void)showBoostMenu {
  id<TsubasaViewsHost> host = self.host;
  if (!host) return;
  NSMenu* menu = TsubasaBoostsMenu(host, self.tab, nil);
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(_boost.bounds) + 4) inView:_boost];
}

- (void)setLoading:(float)progress {
  const BOOL on = progress >= 0;
  if (!on && !_loadRing) return;
  if (!_loadRing) {
    _loadRing = [[TsubasaLoadRing alloc] initWithFrame:NSZeroRect];
    [self addSubview:_loadRing];
  }
  [_loadRing setProgress:progress];
  if (on && !_loading) {
    _loading = YES;
    _loadingEpoch++;
    [self layoutPill:YES];
  } else if (!on && _loading) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.3;
      self->_loadRing.animator.alphaValue = 0;
    }];
    // The pill gives the room back once the ring has faded.
    const NSUInteger epoch = ++_loadingEpoch;
    __weak TsubasaGrip* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaGrip* me = weak;
      if (!me || me->_loadingEpoch != epoch) return;
      me->_loading = NO;
      [me layoutPill:YES];
    });
  }
}
- (void)setShieldOn:(BOOL)on blocked:(int)blocked {
  if (on == _shieldOn && blocked == _blocked) return;
  const BOOL symbol = on != _shieldOn;
  _shieldOn = on;
  _blocked = blocked;
  _shield.toolTip = !on ? @"Shield off for this site: click to turn it back on"
                  : blocked > 0 ? [NSString stringWithFormat:@"Shield: %d ad%@ and tracker%@ blocked on this page. Click to turn it off for this site",
                                                               blocked, blocked == 1 ? @"" : @"s", blocked == 1 ? @"" : @"s"]
                                : @"Shield: blocks ads and trackers. Click to turn it off for this site";
  if (symbol) {
    // The symbol follows: the open layout makes it again.
    [_shield.subviews.firstObject removeFromSuperview];
  }
  _key = nil;
  [self layoutPill:NO];
}
- (void)setBoosts:(NSDictionary*)state {
  const int count = [state[@"count"] intValue];
  const BOOL broken = [state[@"broken"] boolValue], peek = [state[@"peek"] boolValue];
  if (count == _boostCount && broken == _boostBroken && peek == _boostPeek) return;
  _boostCount = count;
  _boostBroken = broken;
  _boostPeek = peek;
  // The symbol follows in place (the open layout only makes missing ones when the page changes).
  if (NSImageView* iv = _boost.subviews.firstObject) {
    iv.image = TsubasaSymbol(peek ? @"eye" : broken ? @"wand.and.rays" : @"wand.and.stars", 11 * _ui, NSFontWeightSemibold);
    if (broken) iv.contentTintColor = NSColor.systemRedColor;
  }
  _boost.toolTip = broken ? @"A boost on this page stopped working: click to repair it"
                 : peek   ? @"Showing the page without its boosts: click to show them again"
                          : [NSString stringWithFormat:@"%d boost%@ on this page", count, count == 1 ? @"" : @"s"];
  _key = nil;
  [self layoutPill:NO];
}
- (void)setPip:(int)state {
  if (state == _pipState) return;
  const BOOL symbol = (state == 2) != (_pipState == 2);
  _pipState = state;
  _pip.toolTip = state == 2 ? @"Picture in picture off for this site: click to turn it on"
                            : @"Picture in picture: the video floats when you leave this page. Click to turn it off for this site";
  // The symbol follows in place (the open layout only makes missing ones when the page changes).
  NSImageView* iv = _pip.subviews.firstObject;
  if (symbol && iv) iv.image = TsubasaSymbol(state == 2 ? @"pip.remove" : @"pip.enter", 11 * _ui, NSFontWeightSemibold);
  _key = nil;
  [self layoutPill:NO];
}
- (void)setDeveloper:(BOOL)on errors:(int)errors {
  if (!on) errors = 0;
  if (on == _developer && errors == _errors) return;
  _developer = on;
  _errors = errors;
  _devMark.hidden = !on;
  _errBadge.hidden = errors <= 0;
  _errText.string = errors > 99 ? @"99+" : [NSString stringWithFormat:@"%d", errors];
  _devButton.toolTip = errors > 0 ? [NSString stringWithFormat:@"Developer · %d console error%@", errors, errors == 1 ? @"" : @"s"]
                                  : @"Developer (⌥⌘I DevTools, ⌥⌘J Console, ⌥⌘C Inspect)";
  NSImageView* iv = _devButton.subviews.firstObject;
  if (on && iv) iv.contentTintColor = TsubasaDeveloperColor();
  _key = nil;  // the open layout's tints follow
  [self layoutPill:NO];
}

- (void)stepWidth {
  TsubasaCore* core = self.host.core;
  tsubasa_core_focus(core, self.tab);
  if (_widthValue == 3) {
    for (int i = 0; i < 3; ++i) tsubasa_core_key(core, 8, 8 | 4, "-");
  } else {
    tsubasa_core_key(core, 8, 8 | 4, "=");
  }
  [self.host wake];
}

- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}

- (NSView*)hitTest:(NSPoint)point {
  if (self.hidden) return nil;
  const NSPoint p = [self convertPoint:point fromView:self.superview];
  if (!NSPointInRect(p, NSInsetRect(_pill.frame, -4, -4))) return nil;
  if (_finding) {
    NSView* v = [_find hitTest:[self convertPoint:p toView:_find.superview]];
    if (v) return v;
  } else if (_open) {
    NSView* v = [_controls hitTest:[self convertPoint:p toView:_controls.superview]];
    if (v) return v;
  }
  return self;
}

- (void)rightMouseDown:(NSEvent*)event {
  [NSMenu popUpContextMenu:TsubasaPageMenu(self.host, self.tab) withEvent:event forView:self];
}

// Dragged by its handle (or the closed pill), the page moves along the strip: the strip zooms out
// under the pointer, the others make room, and it zooms back in where the page is let go.
- (void)mouseDown:(NSEvent*)event {
  _downAt = event.locationInWindow;
  _pressed = !_finding && !_toasting;
}
- (void)mouseDragged:(NSEvent*)event {
  if (!_pressed) return;
  const NSPoint p = event.locationInWindow;
  if (!_moving) {
    if (std::hypot(p.x - _downAt.x, p.y - _downAt.y) < 4) return;
    _moving = YES;
    [self.host beginMovingTab:self.tab from:_downAt];
  }
  [NSCursor.closedHandCursor set];
  [self.host moveTabTo:p];
}
- (void)mouseUp:(NSEvent*)event {
  const BOOL moved = _moving;
  _pressed = _moving = NO;
  if (moved) {
    [NSCursor.arrowCursor set];
    [self.host endMovingTab:YES];
    [self setOpen:NO];
    return;
  }
  if (_finding) return;
  dispatch_block_t act = _toastAction;
  if (_toasting && act) {
    _toastAction = nil;
    act();
    return;
  }
  tsubasa_core_focus(self.host.core, self.tab);
  [self.host wake];
  [self setOpen:YES];
}

- (void)setTsubasaHovered:(BOOL)hovered {
  const NSUInteger token = ++_hoverToken;
  if (_finding) return;  // the find bar stays until it's closed
  if (hovered) {
    [self setOpen:YES];
    return;
  }
  [self closeAfterHover:token];
}

// The pointer left: the grip closes a moment later, unless it came back, or the site card is up
// from it (it stays open under the card, and closes once the card goes).
- (void)closeAfterHover:(NSUInteger)token {
  __weak TsubasaGrip* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    TsubasaGrip* me = weak;
    if (!me || token != me->_hoverToken || me->_finding) return;
    if (TsubasaSiteCardShownFor(me.tab)) {
      [me closeAfterHover:token];
      return;
    }
    [me setOpen:NO];
  });
}

- (CGFloat)openWidth {
  return _finding ? std::max(_openWidth, _findWidth) : _openWidth;
}

- (void)updateDomain:(NSString*)domain
             favicon:(NSImage*)favicon
              letter:(NSString*)letter
                 rgb:(TsubasaRgb)rgb
               width:(uint32_t)width
              pinned:(BOOL)pinned
                look:(const TsubasaLook&)themed {
  // Over the page (often white): dark glass, light contents.
  const TsubasaLook look = TsubasaGlassLook(themed);
  // Nothing it shows changed: nothing to do (this runs on every list change).
  NSString* key = [NSString stringWithFormat:@"%@|%p|%@|%.3f,%.3f,%.3f|%u|%d|%@", domain, favicon, letter, rgb.r, rgb.g,
                                             rgb.b, width, pinned, TsubasaLookKey(look)];
  if ([key isEqualToString:_key]) return;
  _key = key;
  TsubasaSetAppearance(self, look);
  _lookForFind = themed;
  const CGFloat ui = look.ui > 0 ? look.ui : 1;
  const BOOL rescaled = ui != _ui;
  _ui = ui;
  _pinned = pinned;
  _widthValue = width;
  _domain.stringValue = domain.length ? domain : @"New page";
  _domain.textColor = TsubasaFg(look, 0.9);
  _domain.font = TsubasaFont(11.5 * ui, NSFontWeightMedium);
  _widthLabel.font = TsubasaMono(10.5 * ui, NSFontWeightSemibold);
  _widthLabel.stringValue = WidthLabel(width);
  _widthLabel.textColor = TsubasaFg(look, 0.8);
  [_fav setImage:favicon letter:letter rgb:rgb];
  NSColor* ink = TsubasaFg(look, 0.75);
  for (CALayer* d in _dotLayers) d.backgroundColor = TsubasaFg(look, 0.7).CGColor;
  _pin.contentTintColor = ink;
  _pin.hidden = !pinned;
  if (pinned != _pinnedNow) {
    _pinnedNow = pinned;
    [_pinButton.subviews.firstObject removeFromSuperview];  // its symbol follows below
  }
  _pinButton.toolTip = pinned ? @"Unpin page" : @"Pin page";
  struct {
    TsubasaControl* c;
    NSString* symbol;
  } buttons[] = {{_back, @"chevron.left"}, {_forward, @"chevron.right"}, {_reload, @"arrow.clockwise"},
                 {_shield, _shieldOn ? @"shield.lefthalf.filled" : @"shield.slash"},
                 {_pip, _pipState == 2 ? @"pip.remove" : @"pip.enter"},
                 {_news, @"sparkle"},
                 {_boost, _boostPeek ? @"eye" : _boostBroken ? @"wand.and.rays" : @"wand.and.stars"},
                 {_pinButton, _pinnedNow ? @"pin.slash" : @"pin"},
                 {_devButton, @"chevron.left.forwardslash.chevron.right"}, {_close, @"xmark"},
                 {_site, @"slider.horizontal.3"}};
  for (auto& b : buttons) {
    NSImageView* iv = b.c.subviews.firstObject;
    if (iv && rescaled) {
      [iv removeFromSuperview];
      iv = nil;
    }
    if (!iv) {
      iv = TsubasaSymbolView(b.symbol, 11 * ui, NSFontWeightSemibold, ink);
      [b.c addSubview:iv];
    }
    iv.contentTintColor = b.c == _devButton && _developer ? TsubasaDeveloperColor() : b.c == _boost && _boostBroken ? NSColor.systemRedColor : ink;
  }
  for (TsubasaControl* c in @[ _address, _site, _back, _forward, _reload, _shield, _pip, _boost, _news, _pinButton, _width, _devButton, _close ]) {
    c.hoverFill = TsubasaFg(look, 0.10);
  }
  _shieldCount.font = TsubasaMono(9.5 * ui, NSFontWeightSemibold);
  _shieldCount.textColor = TsubasaFg(look, 0.7);
  // The open layout, left to right.
  const CGFloat h = kGripOpenH - 6, pad = 3, fs = round(14 * ui);
  _handle.ink = TsubasaFg(look, 0.55);
  _handle.frame = NSMakeRect(pad, 3, round(16 * ui), h);
  CGFloat x = NSMaxX(_handle.frame);
  const CGFloat dw = std::min<CGFloat>(180 * ui, TsubasaTextWidth(_domain));
  _address.frame = NSMakeRect(x, 3, 8 + fs + 6 + dw + 8, h);
  _fav.frame = NSMakeRect(8, (h - fs) / 2, fs, fs);
  const CGFloat lh = _domain.intrinsicContentSize.height;
  _domain.frame = NSMakeRect(14 + fs, (h - lh) / 2, dw, lh);
  x = NSMaxX(_address.frame);
  // The site card's button, right by the site's name.
  _site.frame = NSMakeRect(x, 3, h, h);
  x += h + 2;
  for (TsubasaControl* c in @[ _back, _forward, _reload ]) {
    c.frame = NSMakeRect(x, 3, h, h);
    x += h;
  }
  // The shield, with the count it blocked on this page beside it.
  // Only with Tsubasa's own ad blocking on (off by default: uBlock Origin is built in).
  const BOOL shieldShown = tsubasa_shield_ads() != 0;
  _shield.hidden = !shieldShown;
  _shieldCount.stringValue = shieldShown && _shieldOn && _blocked > 0 ? (_blocked > 999 ? @"999+" : [NSString stringWithFormat:@"%d", _blocked]) : @"";
  const CGFloat sw = _shieldCount.stringValue.length ? std::ceil(TsubasaTextWidth(_shieldCount)) + 6 : 0;
  _shield.frame = NSMakeRect(x, 3, shieldShown ? h + sw : 0, h);
  const CGFloat sh = _shieldCount.intrinsicContentSize.height;
  _shieldCount.frame = NSMakeRect(h - 4, (h - sh) / 2, sw, sh);
  if (shieldShown) x += h + sw;
  _pip.hidden = _pipState == 0;
  _pip.frame = NSMakeRect(x, 3, _pipState ? h : 0, h);
  if (_pipState) x += h;
  _boost.hidden = _boostCount == 0;
  _boost.frame = NSMakeRect(x, 3, _boostCount ? h : 0, h);
  if (_boostCount) x += h;
  _news.hidden = _newsCount == 0;
  _newsLabel.font = TsubasaMono(9.5 * ui, NSFontWeightSemibold);
  _newsLabel.textColor = TsubasaFg(look, 0.8);
  _newsLabel.stringValue = _newsCount ? [NSString stringWithFormat:@"%d", _newsCount] : @"";
  const CGFloat nw = _newsCount ? h + std::ceil(TsubasaTextWidth(_newsLabel)) + 4 : 0, nh = _newsLabel.intrinsicContentSize.height;
  _news.frame = NSMakeRect(x, 3, nw, h);
  _newsLabel.frame = NSMakeRect(h - 5, (h - nh) / 2, std::max<CGFloat>(0, nw - h + 4), nh);
  x += nw;
  x += 2;
  const CGFloat ww = round(34 * ui);
  _width.frame = NSMakeRect(x, 3, ww, h);
  const CGFloat wh = _widthLabel.intrinsicContentSize.height;
  _widthLabel.frame = NSMakeRect(0, (h - wh) / 2, ww, wh);
  x += ww;
  _pinButton.frame = NSMakeRect(x, 3, h, h);
  x += h;
  _devButton.frame = NSMakeRect(x, 3, h, h);
  x += h;
  _close.frame = NSMakeRect(x, 3, h, h);
  x += h + pad;
  for (TsubasaControl* c in @[ _site, _back, _forward, _reload, _shield, _pip, _boost, _news, _pinButton, _devButton, _close ]) {
    NSImageView* iv = c.subviews.firstObject;
    iv.frame = NSMakeRect(0, 0, h, h);
  }
  _openWidth = x;
  // The find bar: 🔍 field "3 of 12" ↑ ↓ ×.
  _findGlass.image = TsubasaSymbol(@"magnifyingglass", 11 * ui, NSFontWeightSemibold);
  _findGlass.contentTintColor = TsubasaFg(look, 0.6);
  _findField.font = TsubasaFont(12 * ui, NSFontWeightMedium);
  _findField.textColor = TsubasaFg(look, 0.95);
  _findField.placeholderAttributedString = [[NSAttributedString alloc]
      initWithString:@"Find in page"
          attributes:@{NSFontAttributeName : _findField.font, NSForegroundColorAttributeName : TsubasaFg(look, 0.4)}];
  _findCount.font = TsubasaFont(11 * ui, NSFontWeightMedium);
  if (_findTotal != 0 || !_findField.stringValue.length) _findCount.textColor = TsubasaFg(look, 0.55);
  struct {
    TsubasaControl* c;
    NSString* symbol;
  } findButtons[] = {{_findUp, @"chevron.up"}, {_findDown, @"chevron.down"}, {_findClose, @"xmark"}};
  for (auto& b : findButtons) {
    NSImageView* iv = b.c.subviews.firstObject;
    if (iv && rescaled) {
      [iv removeFromSuperview];
      iv = nil;
    }
    if (!iv) {
      iv = TsubasaSymbolView(b.symbol, 11 * ui, NSFontWeightSemibold, ink);
      [b.c addSubview:iv];
    }
    iv.contentTintColor = ink;
    iv.frame = NSMakeRect(0, 0, h, h);
    b.c.hoverFill = TsubasaFg(look, 0.10);
  }
  CGFloat fx = pad + 8;
  _findGlass.frame = NSMakeRect(fx, 3 + (h - fs) / 2, fs, fs);
  fx += fs + 6;
  const CGFloat fieldW = round(190 * ui), fh = _findField.intrinsicContentSize.height;
  _findField.frame = NSMakeRect(fx, 3 + (h - fh) / 2, fieldW, fh);
  fx += fieldW + 6;
  const CGFloat cw = round(72 * ui), ch = _findCount.intrinsicContentSize.height;
  _findCount.frame = NSMakeRect(fx, 3 + (h - ch) / 2, cw, ch);
  fx += cw + 6;
  for (TsubasaControl* c in @[ _findUp, _findDown, _findClose ]) {
    c.frame = NSMakeRect(fx, 3, h, h);
    fx += h;
  }
  _findWidth = fx + pad;
  [self layoutPill:NO];
}

- (void)setNews:(int)count {
  if (count == _newsCount) return;
  _newsCount = count;
  _news.toolTip = [NSString stringWithFormat:@"%d new since you were last here: click for the next", count];
  if (!_newsDot.superlayer) [self.layer addSublayer:_newsDot];
  _key = nil;  // laid out again with it
  [self.host relist];
  [self layoutPill:YES];
}

- (void)toast:(NSString*)text symbol:(NSString*)symbol seconds:(double)seconds action:(dispatch_block_t)action {
  _toastAction = [action copy];
  if (!_toast) {
    _toast = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _toast.wantsLayer = YES;
    _toast.alphaValue = 0;
    _toastIcon = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _toastText = TsubasaLabel(@"", TsubasaFont(round(11.5 * _ui), NSFontWeightSemibold), NSColor.whiteColor);
    [_toast addSubview:_toastIcon];
    [_toast addSubview:_toastText];
    [self addSubview:_toast];
  }
  _toastIcon.image = TsubasaSymbol(symbol, round(10.5 * _ui), NSFontWeightBold);
  _toastIcon.contentTintColor = NSColor.whiteColor;
  _toastText.font = TsubasaFont(round(11.5 * _ui), NSFontWeightSemibold);
  _toastText.stringValue = text;
  const CGFloat h = kGripOpenH, pad = round(12 * _ui), icon = round(13 * _ui);
  const CGFloat tw = TsubasaTextWidth(_toastText), th = _toastText.intrinsicContentSize.height;
  _toastIcon.frame = NSMakeRect(pad, (h - icon) / 2, icon, icon);
  _toastText.frame = NSMakeRect(pad + icon + round(6 * _ui), (h - th) / 2, tw, th);
  _toastWidth = NSMaxX(_toastText.frame) + pad;
  const BOOL again = _toasting;
  _toasting = YES;
  const NSUInteger epoch = ++_toastEpoch;
  [self.superview addSubview:self];  // above its neighbours
  // The pill grows (the dots fading) over a soft ease-out; the words fade in once there's room for
  // them, the tick with a small pop.
  _pillDuration = 0.42;
  [self layoutPill:YES];
  _pillDuration = 0;
  if (!again) _toast.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.22;
    ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [self->_toast.animator setAlphaValue:1];
  }];
  CASpringAnimation* pop = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
  pop.fromValue = @0.6;
  pop.toValue = @1;
  pop.stiffness = 300;
  pop.damping = 16;
  pop.beginTime = CACurrentMediaTime() + 0.08;
  pop.fillMode = kCAFillModeBackwards;
  pop.duration = pop.settlingDuration;
  [_toastIcon.layer addAnimation:pop forKey:@"pop"];
  __weak TsubasaGrip* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaGrip* me = weak;
    if (!me || me->_toastEpoch != epoch) return;
    me->_toastAction = nil;
    // The words go first, then the pill eases back to its dots.
    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext* ctx) {
          ctx.duration = 0.14;
          [me->_toast.animator setAlphaValue:0];
        }
        completionHandler:^{
          TsubasaGrip* g = weak;
          if (!g || g->_toastEpoch != epoch) return;
          g->_toasting = NO;
          g->_pillDuration = 0.34;
          [g layoutPill:YES];
          g->_pillDuration = 0;
        }];
  });
}

// To VoiceOver: a button named for the page, with its controls once it's open. What they do most is
// on it closed too, as actions, with the drag's moves.
- (BOOL)isAccessibilityElement {
  return YES;
}
- (NSAccessibilityRole)accessibilityRole {
  return _open ? NSAccessibilityGroupRole : NSAccessibilityButtonRole;
}
- (NSString*)accessibilityLabel {
  return [@"Page controls, " stringByAppendingString:_domain.stringValue ?: @""];
}
- (NSArray*)accessibilityChildren {
  return _open ? NSAccessibilityUnignoredChildren(_finding ? @[ _find ] : @[ _controls ]) : @[];
}
- (BOOL)accessibilityPerformPress {
  tsubasa_core_focus(self.host.core, self.tab);
  [self.host wake];
  [self setOpen:YES];
  return YES;
}
- (NSArray<NSAccessibilityCustomAction*>*)accessibilityCustomActions {
  __weak TsubasaGrip* weak = self;
  auto action = ^(NSString* name, void (^run)(TsubasaGrip*)) {
    return [[NSAccessibilityCustomAction alloc] initWithName:name handler:^BOOL {
      TsubasaGrip* g = weak;
      if (g) run(g);
      return g != nil;
    }];
  };
  return @[
    _open ? action(@"Hide controls", ^(TsubasaGrip* g) { [g setOpen:NO]; }) : action(@"Show controls", ^(TsubasaGrip* g) { [g setOpen:YES]; }),
    action(@"Back", ^(TsubasaGrip* g) { [g page:0]; }), action(@"Forward", ^(TsubasaGrip* g) { [g page:1]; }),
    action(@"Reload", ^(TsubasaGrip* g) { [g page:2]; }), action(@"Move left", ^(TsubasaGrip* g) { [g.host moveTab:g.tab by:-1]; }),
    action(@"Move right", ^(TsubasaGrip* g) { [g.host moveTab:g.tab by:1]; }), action(@"Close page", ^(TsubasaGrip* g) { [g page:3]; }),
  ];
}

- (void)setOpen:(BOOL)open {
  if (open == _open) return;
  _open = open;
  NSAccessibilityPostNotification(self, NSAccessibilityLayoutChangedNotification);
  if (open) [self.superview addSubview:self];  // above its neighbours
  [self layoutPill:YES];
}

- (void)setFrameSize:(NSSize)size {
  const BOOL changed = !NSEqualSizes(size, self.frame.size);
  [super setFrameSize:size];
  if (changed) [self layoutPill:NO];
}

- (void)layoutPill:(BOOL)animated {
  const CGFloat W = self.bounds.size.width;
  // Developer mode: the </> mark (and the error count) lead the closed pill's dots.
  // The count in tabular digits, a capsule around it.
  NSFont* errFont = [NSFont monospacedDigitSystemFontOfSize:round(9.5 * _ui) weight:NSFontWeightSemibold];
  NSString* errString = [_errText.string isKindOfClass:NSString.class] ? _errText.string : @"";
  const CGFloat errTextW = ceil([errString sizeWithAttributes:@{NSFontAttributeName : errFont}].width);
  const CGFloat errW = _errors > 0 ? std::max<CGFloat>(round(14 * _ui), errTextW + round(10 * _ui)) : 0;
  const CGFloat lead = _developer ? round(13 * _ui) + (errW > 0 ? errW + 4 : 0) + 6 : 0;
  // Loading: a ring in the pill's right end, concentric with its rounded cap; the pill grows only by
  // what the ring needs past the dots.
  const CGFloat ring = kGripClosedH - round(6 * _ui), trail = _loading ? ring - round(3 * _ui) : 0;
  // The find bar first, then a toast, then the open controls; else the closed pill.
  // A pinned page: a pin after the dots, at the dots' scale, a dot and a half clear of them (one
  // group, but its own mark).
  const CGFloat pinBox = round(12 * _ui), pinGap = round(3.5 * _ui * 1.6);
  const CGFloat pinExtra = _pinned ? pinGap + pinBox - round(1 * _ui) : 0;
  const BOOL toast = _toasting && !_finding;
  const CGFloat pw = _finding ? std::min(W, _findWidth)
                     : toast  ? std::min(W, _toastWidth)
                     : _open  ? std::min(W, _openWidth)
                              : kGripClosedW + pinExtra + lead + trail;
  const CGFloat ph = _open || toast ? kGripOpenH : kGripClosedH;
  _toast.frame = NSMakeRect(round((W - pw) / 2), 0, pw, kGripOpenH);
  const CGFloat toastAlpha = toast ? 1 : 0;
  const NSRect pill = NSMakeRect(round((W - pw) / 2), 0, pw, ph);
  const NSRect controls = NSMakeRect(round((W - _openWidth) / 2), 0, _openWidth, kGripOpenH);
  _find.frame = NSMakeRect(round((W - pw) / 2), 0, pw, kGripOpenH);
  const CGFloat controlsAlpha = _open && !_finding && !toast ? 1 : 0, findAlpha = _finding ? 1 : 0;
  const CGFloat dotsAlpha = _open || toast ? 0 : 1;
  // The three dots (and the pin) in the closed pill's middle.
  const CGFloat dot = 3.5 * _ui;
  const CGFloat dotsW = lead + 5 * dot + pinExtra;
  _dots.frame = NSMakeRect(round((W - dotsW) / 2 - trail / 2), 0, dotsW, kGripClosedH);
  const CGFloat mark = round(13 * _ui);
  _devMark.frame = NSMakeRect(0, (kGripClosedH - mark) / 2, mark, mark);
  if (errW > 0) {
    const CGFloat bh = round(14 * _ui);
    _errBadge.frame = NSMakeRect(mark + 4, round((kGripClosedH - bh) / 2), errW, bh);
    _errBadge.layer.cornerRadius = bh / 2;
    _errText.font = (__bridge CFTypeRef)errFont;
    _errText.fontSize = errFont.pointSize;
    // Centred on the capsule by the font's own line height (CATextLayer draws from the top).
    const CGFloat lh = ceil(errFont.ascender - errFont.descender);
    _errText.frame = CGRectMake(0, round((bh - lh) / 2), errW, lh);
    _errText.contentsScale = self.window.backingScaleFactor ?: 2;
  }
  for (NSUInteger i = 0; i < _dotLayers.count; ++i) {
    _dotLayers[i].frame = CGRectMake(lead + i * 2 * dot, (kGripClosedH - dot) / 2, dot, dot);
    _dotLayers[i].cornerRadius = dot / 2;
  }
  if (_pin.image.size.height != round(10 * _ui)) _pin.image = TsubasaSymbol(@"pin.fill", round(10 * _ui), NSFontWeightSemibold);
  _pin.frame = NSMakeRect(lead + 5 * dot + pinGap - round(1 * _ui), round((kGripClosedH - pinBox) / 2), pinBox, pinBox);
  const NSRect ringFrame = NSMakeRect(NSMaxX(pill) - kGripClosedH / 2 - ring / 2, (kGripClosedH - ring) / 2, ring, ring);
  const BOOL ringShown = _loading && !_open && !_finding && !toast;
  _controls.frame = controls;
  if (_newsDot.superlayer) {
    const CGFloat d = round(7 * _ui);
    _newsDot.frame = CGRectMake(kGripClosedW + pinExtra + lead + trail - d + round((W - (kGripClosedW + pinExtra + lead + trail)) / 2) + 2, -2, d, d);
    _newsDot.cornerRadius = d / 2;
    _newsDot.opacity = _newsCount && !_open && !_finding && !toast ? 1 : 0;
  }
  if (!animated) {
    _pill.frame = pill;
    if (_loadRing) {
      _loadRing.frame = ringFrame;
      _loadRing.hidden = !ringShown;
    }
    TsubasaSetGlassRadius(_pill, ph / 2);
    _controls.alphaValue = controlsAlpha;
    _find.alphaValue = findAlpha;
    _toast.alphaValue = toastAlpha;
    _dots.alphaValue = dotsAlpha;
    return;
  }
  const CGFloat duration = _pillDuration > 0 ? _pillDuration : self->_open ? 0.22 : 0.16;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = duration;
    // The toast's slower change eases out softly; the grip's own opening keeps its quick curve.
    ctx.timingFunction = self->_pillDuration > 0 ? [CAMediaTimingFunction functionWithControlPoints:0.3 :0.7 :0.25 :1]
                                                 : [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.25 :1];
    ctx.allowsImplicitAnimation = YES;
    self->_pill.animator.frame = pill;
    if (self->_loadRing) {
      self->_loadRing.hidden = NO;
      self->_loadRing.animator.frame = ringFrame;
      self->_loadRing.animator.alphaValue = ringShown ? 1 : 0;
    }
    self->_controls.animator.alphaValue = controlsAlpha;
    self->_find.animator.alphaValue = findAlpha;
    // The toast's words fade in on their own (toast:), after the pill has made room; they go
    // with anything else that takes the pill over (the find bar).
    if (!toast) self->_toast.animator.alphaValue = 0;
    self->_dots.animator.alphaValue = dotsAlpha;
  }];
  TsubasaSetGlassRadius(_pill, ph / 2);
}
@end

// Overview's catcher: over the zoomed-out pages (they get no pointer meanwhile),
// under the bar. Pages are found by their drawn rects (layer transforms don't
// move NSView hit-testing).
@interface TsubasaOverviewCatcher : NSView
@property(copy) TsubasaTab (^pageAt)(NSPoint rootPoint);
@property(copy) void (^onHover)(TsubasaTab tab);
@property(copy) void (^onClick)(TsubasaTab tab);  // 0: outside every page
@property(copy) NSMenu* (^menuFor)(TsubasaTab tab);
@end

@implementation TsubasaOverviewCatcher
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* a in [self.trackingAreas copy]) [self removeTrackingArea:a];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                                             NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (NSPoint)rootPoint:(NSEvent*)event {
  return [self.superview convertPoint:event.locationInWindow fromView:nil];
}
- (void)mouseMoved:(NSEvent*)event {
  if (self.onHover) self.onHover(self.pageAt ? self.pageAt([self rootPoint:event]) : 0);
}
- (void)mouseExited:(NSEvent*)event {
  if (self.onHover) self.onHover(0);
}
- (void)mouseDown:(NSEvent*)event {
  if (self.onClick) self.onClick(self.pageAt ? self.pageAt([self rootPoint:event]) : 0);
}
- (void)rightMouseDown:(NSEvent*)event {
  const TsubasaTab tab = self.pageAt ? self.pageAt([self rootPoint:event]) : 0;
  NSMenu* menu = tab && self.menuFor ? self.menuFor(tab) : nil;
  if (menu) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}
- (void)scrollWheel:(NSEvent*)event {
}
@end

// Moves a column to `frame` with `transform`, animating from where it shows now when asked.
// A page of the strip while one is moved by its grip: springs (critically damped, so they never
// overshoot) that keep their speed when where they're going changes.
struct TsubasaMoving {
  CGFloat x = 0, y = 0, s = 1;
  CGFloat vx = 0, vy = 0, vs = 0;
  static void step(CGFloat& at, CGFloat& v, CGFloat to, CFTimeInterval dt, CGFloat speed) {
    const CGFloat d = at - to, t = (v + speed * d) * dt, e = std::exp(-speed * dt);
    at = to + (d + t) * e;
    v = (v - speed * t) * e;
  }
  void toX(CGFloat to, CFTimeInterval dt, CGFloat speed) { step(x, vx, to, dt, speed); }
  void toY(CGFloat to, CFTimeInterval dt, CGFloat speed) { step(y, vy, to, dt, speed); }
  void toScale(CGFloat to, CFTimeInterval dt, CGFloat speed) { step(s, vs, to, dt, speed); }
  bool still(CGFloat scale) const { return std::abs(vx) < 2 && std::abs(vy) < 2 && std::abs(s - scale) < 0.0005; }
};

static void TsubasaMoveColumn(NSView* v, NSRect frame, CATransform3D transform, CFTimeInterval animate) {
  CALayer* l = v.layer;
  CALayer* shown = l.presentationLayer ?: l;
  const CGPoint fromPos = shown.position;
  const CATransform3D fromT = shown.transform;
  if (!NSEqualRects(v.frame, frame)) v.frame = frame;
  if (!CATransform3DEqualToTransform(l.transform, transform)) l.transform = transform;
  if (animate <= 0) return;
  CAMediaTimingFunction* ease = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.2 :1];
  if (!CGPointEqualToPoint(fromPos, l.position)) {
    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"position"];
    a.fromValue = [NSValue valueWithPoint:NSPointFromCGPoint(fromPos)];
    a.toValue = [NSValue valueWithPoint:NSPointFromCGPoint(l.position)];
    a.duration = animate;
    a.timingFunction = ease;
    [l addAnimation:a forKey:@"tsubasa-move"];
  }
  if (!CATransform3DEqualToTransform(fromT, transform)) {
    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"transform"];
    a.fromValue = [NSValue valueWithCATransform3D:fromT];
    a.toValue = [NSValue valueWithCATransform3D:transform];
    a.duration = animate;
    a.timingFunction = ease;
    [l addAnimation:a forKey:@"tsubasa-scale"];
  }
}

// --- The strip ---

@implementation TsubasaStrip {
  __weak NSView* _root;
  __weak id<TsubasaViewsHost> _host;
  TsubasaPassView* _wallpaper;
  TsubasaPassView* _foldsView;
  TsubasaPassView* _devView;  // developer panes: under the pages and their shadows
  NSMutableDictionary<NSNumber*, TsubasaDevPane*>* _devPanes;
  NSMutableDictionary<NSNumber*, TsubasaEdgeHandle*>* _devEdges;  // their far edges (drag to resize)
  NSMutableDictionary<NSNumber*, TsubasaSidePane*>* _sidePanes;   // extensions' side panels
  NSMutableDictionary<NSNumber*, TsubasaEdgeHandle*>* _sideEdges;
  TsubasaPassView* _shadowsView;
  TsubasaPassView* _columnsView;
  NSView* _ring;
  CALayer* _halo;
  CGFloat _ringWidth;  // the ring's line (styleRing:); it sits 1 pt off the page
  TsubasaPassView* _gripsView;
  NSMutableDictionary<NSNumber*, TsubasaColumnView*>* _columns;
  NSMutableDictionary<NSNumber*, TsubasaShadowView*>* _shadows;
  NSMutableDictionary<NSNumber*, TsubasaGrip*>* _grips;
  NSMutableDictionary<NSNumber*, TsubasaPromptCard*>* _prompts;  // permission requests, by tab
  NSMutableDictionary<NSNumber*, TsubasaEdgeHandle*>* _edges;  // pages' right edges (drag to resize)
  NSMutableDictionary<NSNumber*, TsubasaFoldView*>* _foldViews;
  TsubasaTab _focused;
  CALayer* _grainLayer;
  CALayer* _dimLayer;  // the space's darkness, over the wallpaper and its grain
  CALayer* _inkLayer;   // two-tone wallpapers: the ink, through the mask
  CALayer* _maskLayer;
  TsubasaMaskDrawer* _maskDrawer;
  float _grain;
  TsubasaTab _ringTab;  // the page the ring was last shown on
  uint32_t _ringStyle;
  TsubasaLook _look;
  // Overview.
  BOOL _overview;
  NSString* _spaceName;  // the current space's, from the last lists (Overview's label)
  uint32_t _spacePages;
  CFTimeInterval _ovUntil;     // an Overview change still animating until then
  CFTimeInterval _ovAnimate;   // the next placement animates for this long (0: no)
  TsubasaTab _ovHover;
  std::unordered_map<TsubasaTab, NSRect> _ovRects;  // where each page shows (root points)
  TsubasaOverviewCatcher* _catcher;
  NSView* _ovLabel;
  // A page being dragged by its grip: Overview's zoomed-out strip, closer in, under the pointer.
  // The pages out of sight, already out of the window: skipped each frame until they're back (with
  // hundreds of pages, looking them all up was most of a frame). _placeAll: look at every one again.
  std::unordered_set<TsubasaTab> _parked;
  BOOL _placeAll;
  uint64_t _placedKey;  // which pages the last frame placed
  TsubasaTab _moveTab;
  NSPoint _moveFrom, _movePointer;  // root points
  BOOL _moveStarted;                // its first placement is done (the values below are set)
  CGFloat _moveScale, _moveLeft, _moveGrabX;  // the rail's left edge; where across the page it's held
  CGFloat _moveTurn;  // the furthest the pointer got the way it's going (_moveWay: -1 left, 1 right, 0 not yet)
  int _moveWay;
  std::unordered_map<TsubasaTab, TsubasaMoving> _moveAt;  // where each page is now
  size_t _moveSlot, _moveHome;      // among the other pages: where it would go, where it was
  TsubasaTab _moveBefore;           // the page it would go before (0: the end)
  CFTimeInterval _moveTick, _moveBegan;
  TsubasaTab _landTab;
  BOOL _moveLanding;                // zooming back in after a drop
  BOOL _moveMoving;                 // while it's held: pages still on their way
  // A page in full screen: its column is out of the strip, filling the window (setFullscreen:in:).
  TsubasaTab _fullTab;
  __weak NSView* _fullFrom;  // where its column was (the strip, Peek or the mini window)
  NSRect _fullFrame;
  NSAutoresizingMaskOptions _fullColumnMask, _fullPageMask;
  CGFloat _fullRadius;
}

@synthesize overviewShown = _overview;

- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _root = root;
  _host = host;
  _columns = [NSMutableDictionary dictionary];
  _shadows = [NSMutableDictionary dictionary];
  _grips = [NSMutableDictionary dictionary];
  _prompts = [NSMutableDictionary dictionary];
  _edges = [NSMutableDictionary dictionary];
  _foldViews = [NSMutableDictionary dictionary];
  auto layer = ^TsubasaPassView*() {
    TsubasaPassView* v = [[TsubasaPassView alloc] initWithFrame:root.bounds];
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    v.wantsLayer = YES;
    [root addSubview:v];
    return v;
  };
  _wallpaper = layer();
  _wallpaper.layer.contentsGravity = kCAGravityResize;
  _wallpaper.layer.backgroundColor = [NSColor colorWithSRGBRed:0.42 green:0.45 blue:0.62 alpha:1].CGColor;
  _foldsView = layer();
  _devView = layer();
  _devPanes = [NSMutableDictionary dictionary];
  _devEdges = [NSMutableDictionary dictionary];
  _sidePanes = [NSMutableDictionary dictionary];
  _sideEdges = [NSMutableDictionary dictionary];
  _shadowsView = layer();
  _columnsView = layer();
  _ring = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _ring.wantsLayer = YES;
  _ring.layer.cornerCurve = kCACornerCurveContinuous;
  _ring.hidden = YES;
  _halo = [CALayer layer];
  _halo.cornerCurve = kCACornerCurveContinuous;
  _halo.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"cornerRadius" : NSNull.null};
  [_ring.layer addSublayer:_halo];
  // Under the pages: it sits 1 pt clear of its page, and grows out from under it into place.
  [root addSubview:_ring positioned:NSWindowBelow relativeTo:_columnsView];
  _gripsView = layer();
  return self;
}

- (NSView*)wallpaperView {
  return _wallpaper;
}
- (NSView*)topView {
  return _gripsView;
}

- (void)addTab:(TsubasaTab)tab view:(NSView*)view {
  TsubasaColumnView* column = _columns[@(tab)];
  if (!column) {
    column = [[TsubasaColumnView alloc] initWithFrame:NSZeroRect];
    column.tab = tab;
    column.wantsLayer = YES;
    column.layer.masksToBounds = YES;
    column.layer.borderWidth = 0.5;
    column.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.16].CGColor;
    column.layer.backgroundColor = NSColor.whiteColor.CGColor;
    column.hidden = YES;  // until the first frame places it
    _placeAll = YES;
    _columns[@(tab)] = column;
    [_columnsView addSubview:column];
  }
  for (NSView* old in [column.subviews copy]) {
    if (old != view && old != column.cover && ![old isKindOfClass:TsubasaLinkPreview.class] &&
        ![old isKindOfClass:TsubasaAgentPointer.class] && ![old isKindOfClass:TsubasaAgentGlow.class]) {
      [old removeFromSuperview];
    }
  }
  [view removeFromSuperview];
  view.frame = column.bounds;
  // Height follows the column; the width is the page's own (set each frame).
  view.autoresizingMask = NSViewHeightSizable;
  view.hidden = NO;
  // The page is the column's first subview; an asleep cover stays above it.
  [column addSubview:view positioned:NSWindowBelow relativeTo:nil];
}

- (void)sizeTab:(TsubasaTab)tab like:(TsubasaTab)other {
  NSView* to = _columns[@(tab)];
  NSView* from = _columns[@(other)];
  if (!to || !from) return;
  to.frame = from.frame;
  NSView* page = to.subviews.firstObject;
  NSView* model = from.subviews.firstObject;
  if (page && model) page.frame = model.frame;
  to.hidden = from.hidden;
}

- (void)setInspecting:(BOOL)on forTab:(TsubasaTab)tab {
  _devPanes[@(tab)].inspecting = on;
}

- (void)setDevTools:(NSView*)view forTab:(TsubasaTab)tab {
  TsubasaDevPane* pane = _devPanes[@(tab)];
  if (!view && !pane) return;
  if (!pane) {
    pane = [[TsubasaDevPane alloc] initWithFrame:NSZeroRect];
    pane.tab = tab;
    pane.host = _host;
    pane.hidden = YES;  // until the strip places it
    _devPanes[@(tab)] = pane;
    [_devView addSubview:pane];
  }
  // Closed: the card slides back behind the page empty, then goes (place:).
  pane.frontend = view;
}

- (void)setSide:(NSView*)view name:(NSString*)name icon:(NSImage*)icon forTab:(TsubasaTab)tab {
  TsubasaSidePane* pane = _sidePanes[@(tab)];
  if (!view && !pane) return;
  if (!pane) {
    pane = [[TsubasaSidePane alloc] initWithFrame:NSZeroRect];
    pane.hidden = YES;  // until the strip places it
    _sidePanes[@(tab)] = pane;
    // Behind DevTools' drawers: with both open it comes out from under that one.
    [_devView addSubview:pane positioned:NSWindowBelow relativeTo:nil];
    __weak id<TsubasaViewsHost> host = _host;
    pane.onClose = ^{
      [host closeSideOfTab:tab];
    };
  }
  if (view) [pane setName:name icon:icon ui:_look.ui > 0 ? _look.ui : 1];
  pane.frontend = view;
}

- (void)removeTab:(TsubasaTab)tab {
  if (tab == _moveTab) [self endMove:NO];
  [_sideEdges[@(tab)] removeFromSuperview];
  [_sideEdges removeObjectForKey:@(tab)];
  [_sidePanes[@(tab)] removeFromSuperview];
  [_sidePanes removeObjectForKey:@(tab)];
  if (tab == _fullTab) {
    _fullTab = 0;
    _fullFrom = nil;
  }
  [_devEdges[@(tab)] removeFromSuperview];
  [_devEdges removeObjectForKey:@(tab)];
  [_devPanes[@(tab)] removeFromSuperview];
  [_devPanes removeObjectForKey:@(tab)];
  _placeAll = YES;
  [_columns[@(tab)] removeFromSuperview];
  [_columns removeObjectForKey:@(tab)];
  [_shadows[@(tab)] removeFromSuperview];
  [_shadows removeObjectForKey:@(tab)];
  [_grips[@(tab)] removeFromSuperview];
  [_grips removeObjectForKey:@(tab)];
  [_edges[@(tab)] removeFromSuperview];
  [_edges removeObjectForKey:@(tab)];
  [_prompts removeObjectForKey:@(tab)];
}

- (NSView*)columnOf:(TsubasaTab)tab {
  return _columns[@(tab)];
}

- (void)setFullscreen:(TsubasaTab)tab in:(NSView*)container {
  if (tab == _fullTab) return;
  if (_fullTab) {
    // Back where it was (Peek and the mini window place theirs again; the strip on its next frame).
    TsubasaColumnView* c = _columns[@(_fullTab)];
    NSView* from = _fullFrom ?: _columnsView;
    if (c) {
      [c removeFromSuperview];
      c.autoresizingMask = _fullColumnMask;
      c.frame = _fullFrame;
      c.layer.cornerRadius = _fullRadius;
      NSView* page = c.subviews.firstObject;
      page.autoresizingMask = _fullPageMask;
      page.frame = c.bounds;
      [from addSubview:c];
    }
    _fullTab = 0;
    _fullFrom = nil;
  }
  TsubasaColumnView* c = tab && container ? _columns[@(tab)] : nil;
  if (!c) return;
  _fullTab = tab;
  _fullFrom = c.superview;
  _fullFrame = c.frame;
  _fullColumnMask = c.autoresizingMask;
  _fullRadius = c.layer.cornerRadius;
  NSView* page = c.subviews.firstObject;
  _fullPageMask = page.autoresizingMask;
  [c removeFromSuperview];
  c.hidden = NO;
  c.layer.opacity = 1;
  c.layer.transform = CATransform3DIdentity;
  c.layer.cornerRadius = 0;
  c.frame = container.bounds;
  c.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  page.frame = c.bounds;
  page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [container addSubview:c];
  _shadows[@(tab)].hidden = YES;
  _grips[@(tab)].hidden = YES;
  _edges[@(tab)].hidden = YES;
}

- (void)returnColumn:(TsubasaTab)tab {
  _placeAll = YES;
  TsubasaColumnView* c = _columns[@(tab)];
  if (c && c.superview != _columnsView) {
    [c removeFromSuperview];
    c.layer.transform = CATransform3DIdentity;
    [_columnsView addSubview:c];
  }
}

- (void)showLink:(NSString*)url forTab:(TsubasaTab)tab {
  TsubasaColumnView* column = _columns[@(tab)];
  if (!column) return;
  TsubasaLinkPreview* preview = nil;
  for (NSView* v in column.subviews) {
    if ([v isKindOfClass:TsubasaLinkPreview.class]) preview = (TsubasaLinkPreview*)v;
  }
  if (!preview) {
    if (!url.length) return;
    preview = [[TsubasaLinkPreview alloc] initWithFrame:NSZeroRect];
    [column addSubview:preview];
  } else if (column.subviews.lastObject != preview) {
    // Above whatever came since (the page's view, a prompt card).
    [preview removeFromSuperview];
    [column addSubview:preview];
  }
  [preview showLink:url];
}

- (void)agentPointer:(NSPoint)point forTab:(TsubasaTab)tab click:(BOOL)click {
  TsubasaColumnView* column = _columns[@(tab)];
  if (!column) return;
  TsubasaAgentPointer* pointer = nil;
  for (NSView* v in column.subviews) {
    if ([v isKindOfClass:TsubasaAgentPointer.class]) pointer = (TsubasaAgentPointer*)v;
  }
  if (!pointer) {
    pointer = [[TsubasaAgentPointer alloc] initWithFrame:column.bounds];
    pointer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
  if (column.subviews.lastObject != pointer) {
    [pointer removeFromSuperview];
    [column addSubview:pointer];
  }
  NSString* name = _host.agentState[@"name"];
  [pointer moveTo:point click:click name:name.length ? name : @"Agent"];
}

- (void)showHandoff:(NSString*)message site:(NSString*)site forTab:(TsubasaTab)tab ui:(CGFloat)ui done:(void (^)(uint32_t))done {
  [self showHandoff:message site:site forTab:tab ui:ui prompt:nil done:done];
}

- (void)showHandoff:(NSString*)message
               site:(NSString*)site
             forTab:(TsubasaTab)tab
                 ui:(CGFloat)ui
             prompt:(NSDictionary*)own
               done:(void (^)(uint32_t))done {
  [self closePromptForTab:tab];
  TsubasaColumnView* column = _columns[@(tab)];
  if (!column) return;
  NSDictionary* prompt = own ?: @{
    @"site" : @"Your agent",
    @"after" : [NSString stringWithFormat:@" needs you on %@", site.length ? site : @"this page"],
    @"items" : @[ @{@"symbol" : @"hand.raised.fill", @"text" : message.length ? message : @"Take over, then say when you're done"} ],
    @"answers" : @[ @[ @"Stop agent", @0, @NO ], @[ @"Done", @1, @YES ] ],
  };
  TsubasaPromptCard* card = [[TsubasaPromptCard alloc] initWithPrompt:prompt ui:ui favicon:[_host faviconForTab:tab]];
  __weak TsubasaStrip* weak = self;
  card.onAnswer = ^(uint32_t answer) {
    [weak closePromptForTab:tab];
    done(answer == 3 ? 0 : answer);  // the ×: as Stop
  };
  [column addSubview:card];
  [card place];
  _prompts[@(tab)] = card;
  [card appear];
}

- (void)showPrompt:(NSDictionary*)prompt forTab:(TsubasaTab)tab ui:(CGFloat)ui {
  [self closePromptForTab:tab];
  TsubasaColumnView* column = _columns[@(tab)];
  if (!column) return;
  TsubasaPromptCard* card = [[TsubasaPromptCard alloc] initWithPrompt:prompt ui:ui favicon:[_host faviconForTab:tab]];
  __weak id<TsubasaViewsHost> host = _host;
  card.onAnswer = ^(uint32_t answer) {
    [host permissionForTab:tab answer:answer];
  };
  [column addSubview:card];
  [card place];
  _prompts[@(tab)] = card;
  [card appear];
}

- (NSString*)promptSaid:(TsubasaTab)tab {
  TsubasaPromptCard* card = _prompts[@(tab)];
  if (!card) return @"none";
  NSMutableString* said = [NSMutableString string];
  NSMutableArray<NSView*>* left = [NSMutableArray arrayWithObject:card];
  while (left.count) {
    NSView* v = left.firstObject;
    [left removeObjectAtIndex:0];
    [left addObjectsFromArray:v.subviews];
    if (![v isKindOfClass:NSTextField.class]) continue;
    NSTextField* t = (NSTextField*)v;
    // Whether all of it shows, laid out in the room it has.
    NSMutableAttributedString* words = [t.attributedStringValue mutableCopy];
    [words removeAttribute:NSParagraphStyleAttributeName range:NSMakeRange(0, words.length)];
    const NSRect whole = [words boundingRectWithSize:NSMakeSize(t.bounds.size.width - 4, 10000) options:NSStringDrawingUsesLineFragmentOrigin];
    [said appendFormat:@" | %@%@", t.stringValue, whole.size.height > t.bounds.size.height + 1 ? @" (cut)" : @""];
  }
  const NSRect f = card.frame;
  return [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f of %.0f%@", f.origin.x, f.origin.y, f.size.width, f.size.height, card.superview.bounds.size.width, said];
}

- (void)closePromptForTab:(TsubasaTab)tab {
  TsubasaPromptCard* card = _prompts[@(tab)];
  if (!card) return;
  [_prompts removeObjectForKey:@(tab)];
  [card disappear];
}

- (BOOL)beginFindIn:(TsubasaTab)tab text:(NSString*)text {
  TsubasaGrip* g = _grips[@(tab)];
  if (!g || g.hidden) return NO;
  for (TsubasaGrip* other in _grips.allValues) {
    if (other != g) [other endFind];
  }
  [g beginFind:text];
  return YES;
}

- (void)endFindIn:(TsubasaTab)tab {
  [_grips[@(tab)] endFind];
}

- (void)setNews:(int)count forTab:(TsubasaTab)tab {
  [_grips[@(tab)] setNews:count];
}

- (nullable NSView*)gripOf:(TsubasaTab)tab {
  return _grips[@(tab)];
}

- (BOOL)toastIn:(TsubasaTab)tab text:(NSString*)text symbol:(NSString*)symbol {
  return [self toastIn:tab text:text symbol:symbol seconds:1.8 action:nil];
}

- (BOOL)toastIn:(TsubasaTab)tab text:(NSString*)text symbol:(NSString*)symbol seconds:(double)seconds action:(dispatch_block_t)action {
  TsubasaGrip* g = _grips[@(tab)];
  if (!g || g.hidden || !g.window) return NO;
  [g toast:text symbol:symbol seconds:seconds action:action];
  return YES;
}

- (void)setFindResultIn:(TsubasaTab)tab ordinal:(int)ordinal count:(int)count {
  [_grips[@(tab)] setFindOrdinal:ordinal count:count];
}

- (nullable NSString*)findTextIn:(TsubasaTab)tab {
  TsubasaGrip* g = _grips[@(tab)];
  return g.finding ? g.findField.stringValue : nil;
}

- (TsubasaTab)tabOwning:(NSView*)view {
  for (NSView* v = view; v && v != _root; v = v.superview) {
    if ([v isKindOfClass:TsubasaColumnView.class]) return static_cast<TsubasaColumnView*>(v).tab;
  }
  return 0;
}

- (void)setWallpaper:(const TsubasaWallpaper&)wp animated:(BOOL)animated {
  CALayer* layer = _wallpaper.layer;
  if (animated) {
    CATransition* t = [CATransition animation];
    t.type = kCATransitionFade;
    t.duration = 0.3;
    [layer addAnimation:t forKey:@"wallpaper"];
  }
  if (!_inkLayer) {
    _inkLayer = [CALayer layer];
    _maskLayer = [CALayer layer];
    _maskDrawer = [[TsubasaMaskDrawer alloc] init];
    _maskLayer.delegate = _maskDrawer;
    _maskLayer.contentsFormat = kCAContentsFormatGray8Uint;  // grey + alpha: 2 bytes a pixel
    _inkLayer.mask = _maskLayer;
    NSDictionary* none = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"contents" : NSNull.null,
                           @"backgroundColor" : NSNull.null, @"hidden" : NSNull.null};
    _inkLayer.actions = none;
    _maskLayer.actions = none;
    [layer insertSublayer:_inkLayer atIndex:0];
  }
  NSString* filter = wp.nearest ? kCAFilterNearest : kCAFilterLinear;
  if (wp.mask) {
    layer.contents = nil;
    layer.backgroundColor = wp.paper.CGColor;
    _inkLayer.hidden = NO;
    _inkLayer.backgroundColor = wp.ink.CGColor;
    _maskLayer.frame = layer.bounds;
    // One backing pixel a dither cell (the mask was rendered at that size), scaled up sharp.
    const CGFloat device = _wallpaper.window.backingScaleFactor ?: 2;
    const CGFloat divide = wp.nearest ? std::max<CGFloat>(1, round(device * layer.bounds.size.width * wp.crop.size.width /
                                                                   CGImageGetWidth((__bridge CGImageRef)wp.contents)))
                                      : 1;
    _maskLayer.contentsScale = device / divide;
    _maskLayer.magnificationFilter = filter;
    _maskDrawer.image = wp.contents;
    _maskDrawer.crop = wp.crop;
    _maskDrawer.nearest = wp.nearest;
    [_maskLayer setNeedsDisplay];
    [_maskLayer displayIfNeeded];
    _maskDrawer.image = nil;  // drawn: only the one-byte backing stays
  } else {
    _inkLayer.hidden = YES;
    _maskLayer.contents = nil;  // drops the mask's backing
    layer.contents = wp.contents;
    layer.contentsRect = wp.crop;
    layer.magnificationFilter = filter;
  }
  _grain = wp.grain;
  [self layoutGrain];
}

// A 256 × 256 pt tile of noise, shared by every tile layer (one image in memory):
// white or black by the noise, its alpha how far from the middle.
+ (CGImageRef)grainTile {
  static CGImageRef tile = [] {
    const int n = 512;
    std::vector<uint8_t> px(n * n * 4);
    uint32_t seed = 0x9e3779b9u;
    for (int i = 0; i < n * n; ++i) {
      seed ^= seed << 13;
      seed ^= seed >> 17;
      seed ^= seed << 5;
      const float v = (seed & 0xffff) / 65535.f - 0.5f;
      const uint8_t a = static_cast<uint8_t>(std::min(255.f, std::fabs(v) * 2 * 255));
      const uint8_t c = v > 0 ? a : 0;  // premultiplied white, or black
      px[i * 4 + 0] = px[i * 4 + 1] = px[i * 4 + 2] = c;
      px[i * 4 + 3] = a;
    }
    CGColorSpaceRef sp = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px.data(), n, n, 8, n * 4, sp, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(sp);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
  }();
  return tile;
}

- (void)layoutGrain {
  _inkLayer.frame = _wallpaper.layer.bounds;
  if (!_grainLayer) {
    _grainLayer = [CALayer layer];
    _grainLayer.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"opacity" : NSNull.null, @"sublayers" : NSNull.null};
    [_wallpaper.layer addSublayer:_grainLayer];
  }
  _grainLayer.hidden = _grain <= 0;
  if (_grain <= 0) return;
  // Additive like the core's grain: ±0.07 × grain at mid-grey.
  _grainLayer.opacity = std::min(1.f, _grain * 0.14f);
  const CGRect b = _wallpaper.layer.bounds;
  _grainLayer.frame = b;
  const CGFloat t = 256;
  const int cols = static_cast<int>(std::ceil(b.size.width / t)), rows = static_cast<int>(std::ceil(b.size.height / t));
  NSMutableArray<CALayer*>* tiles = [NSMutableArray arrayWithArray:_grainLayer.sublayers ?: @[]];
  while (static_cast<int>(tiles.count) < cols * rows) {
    CALayer* l = [CALayer layer];
    l.contents = (__bridge id)[TsubasaStrip grainTile];
    l.contentsScale = 2;
    l.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
    [_grainLayer addSublayer:l];
    [tiles addObject:l];
  }
  for (NSUInteger i = 0; i < tiles.count; ++i) {
    const int c = static_cast<int>(i) % cols, r = static_cast<int>(i) / cols;
    tiles[i].hidden = r >= rows;
    tiles[i].frame = CGRectMake(c * t, r * t, t, t);
  }
}

- (void)rebuild:(const TsubasaLists&)lists {
  _placeAll = YES;
  _look = lists.look;
  for (const TsubasaSpaceInfo& sp : lists.spaces) {
    if (!sp.current) continue;
    NSString* name = Str(sp.name);
    const BOOL changed = ![name isEqualToString:_spaceName ?: @""] || sp.pages != _spacePages;
    _spaceName = [name copy];
    _spacePages = sp.pages;
    if (changed && _overview) [self buildOverviewLabel:_look fade:NO];
  }
  id<TsubasaViewsHost> host = _host;
  NSMutableSet<NSNumber*>* live = [NSMutableSet set];
  TsubasaTab focused = 0;
  for (const TsubasaPageInfo& p : lists.pages) {
    NSNumber* key = @(p.id);
    [live addObject:key];
    if (p.flags & kTsubasaPageFocused) focused = p.id;
    if (!_columns[key]) continue;  // the browser hasn't given us its view (yet)
    [self coverColumn:_columns[key] page:p];
    if (!_shadows[key]) {
      TsubasaShadowView* s = [[TsubasaShadowView alloc] initWithFrame:NSZeroRect];
      s.hidden = YES;
      _shadows[key] = s;
      [_shadowsView addSubview:s];
    }
    if (!_edges[key]) {
      TsubasaEdgeHandle* e = [[TsubasaEdgeHandle alloc] initWithFrame:NSZeroRect];
      e.tab = p.id;
      e.host = host;
      e.hidden = YES;
      _edges[key] = e;
      [_gripsView addSubview:e positioned:NSWindowBelow relativeTo:nil];
    }
    TsubasaColumnView* column = _columns[key];
    if (column) {
      NSString* title = Str(p.title);
      column.accessibilityElement = YES;
      column.accessibilityRole = NSAccessibilityGroupRole;
      column.accessibilityLabel = title.length ? title : Str(p.domain);
    }
    TsubasaGrip* g = _grips[key];
    if (!g) {
      g = [[TsubasaGrip alloc] initWithFrame:NSZeroRect];
      g.tab = p.id;
      g.host = host;
      g.hidden = YES;
      _grips[key] = g;
      [_gripsView addSubview:g];
    }
    [g updateDomain:Str(p.domain)
            favicon:[host faviconForTab:p.id]
             letter:Str(p.fav_letter)
                rgb:p.fav_rgb
              width:p.width
             pinned:(p.flags & kTsubasaPagePinned) != 0
               look:lists.look];
    [g setDeveloper:(p.flags & kTsubasaPageDeveloper) != 0 errors:[[host developerStateForTab:p.id][@"errors"] intValue]];
    NSDictionary* shield = [host shieldStateForTab:p.id];
    [g setShieldOn:shield ? [shield[@"on"] boolValue] : YES blocked:[shield[@"blocked"] intValue]];
    [g setPip:[host pipStateForTab:p.id]];
    [g setBoosts:TsubasaBoostsTabState(p.id)];
    [g setLoading:(p.flags & kTsubasaPageAsleep) ? -1 : p.loading];
    [_devPanes[key] updateDomain:Str(p.domain) state:[host developerStateForTab:p.id] ui:lists.look.ui > 0 ? lists.look.ui : 1];
  }
  // Pages of other spaces keep their columns (hidden in place:), but not
  // their shadows or grips.
  for (NSNumber* key in [_grips.allKeys copy]) {
    if (![live containsObject:key]) {
      [_grips[key] removeFromSuperview];
      [_grips removeObjectForKey:key];
      [_edges[key] removeFromSuperview];
      [_edges removeObjectForKey:key];
      [_shadows[key] removeFromSuperview];
      [_shadows removeObjectForKey:key];
    }
  }
  [self setFocused:focused look:lists.look];
  [self dim:lists.look.dim];

  // Folders.
  NSMutableSet<NSNumber*>* folds = [NSMutableSet set];
  for (const TsubasaFoldInfo& f : lists.folds) {
    NSNumber* key = @(f.id);
    [folds addObject:key];
    TsubasaFoldView* v = _foldViews[key];
    if (!v) {
      v = [[TsubasaFoldView alloc] initWithFrame:NSZeroRect];
      v.folder = f.id;
      __weak id<TsubasaViewsHost> weakHost = host;
      const TsubasaId fid = f.id;
      v.spine.action = v.deck.action = ^(TsubasaControl*) {
        tsubasa_core_toggle_folder(weakHost.core, fid);
        [weakHost wake];
      };
      // Right-click: rename (by the spine), fold.
      __weak TsubasaControl* weakSpine = v.spine;
      v.spine.menuProvider = v.deck.menuProvider = ^NSMenu* {
        id<TsubasaViewsHost> h = weakHost;
        return h ? TsubasaFolderMenu(h, fid, weakSpine) : nil;
      };
      v.spine.toolTip = @"Click to fold · Right-click to rename";
      v.sleep.action = ^(TsubasaControl*) {
        id<TsubasaViewsHost> h = weakHost;
        if (!h) return;
        std::vector<TsubasaPageInfo> all(512);
        all.resize(tsubasa_core_pages(h.core, 0, all.data(), 512));
        for (const TsubasaPageInfo& p : all) {
          if (p.folder == fid && !(p.flags & kTsubasaPageAsleep)) tsubasa_core_sleep(h.core, p.id);
        }
        [h wake];
      };
      _foldViews[key] = v;
      [_foldsView addSubview:v];
    }
    const BOOL spine = lists.look.folders == 0;
    // Like the tab bar's folder capsule: a soft tint and a fine edge, not a hard frame; the spine a
    // little stronger, so the folder reads as a tab its pages hang from.
    v.layer.backgroundColor = TsubasaColor(f.rgb, spine ? 0.16 : 0.08).CGColor;
    v.layer.borderColor = TsubasaColor(f.rgb, spine ? 0.42 : 0.6).CGColor;
    v.layer.borderWidth = spine ? 1 : 1.5;
    v.spine.fill = nil;
    v.spine.hoverFill = nil;
    v.spineFill.hidden = !spine;
    v.spineFill.cornerRadius = TsubasaFoldRadius(lists.look);
    const TsubasaRgb rgb = f.rgb;
    __weak TsubasaFoldView* weakFold = v;
    v.spineFill.backgroundColor = TsubasaColor(rgb, 0.22).CGColor;
    v.spine.onHover = v.deck.onHover = ^(TsubasaControl*, BOOL on) {
      TsubasaAnimate(weakFold.spineFill, @"backgroundColor", (__bridge id)TsubasaColor(rgb, on ? 0.34 : 0.22).CGColor, on ? 0.08 : 0.18);
    };
    v.deck.hoverFill = nil;
    v.layer.cornerRadius = TsubasaFoldRadius(lists.look);
    v.spine.hidden = !spine;
    {
      // The spine's sleep button: dim until hovered; hidden with nothing awake to sleep.
      uint32_t awake = 0;
      for (const TsubasaPageInfo& p : lists.pages) awake += p.folder == f.id && !(p.flags & kTsubasaPageAsleep);
      v.sleep.hidden = !spine || f.collapsed || awake == 0;
      v.sleep.hoverFill = TsubasaColor(f.rgb, 0.3);
      v.sleep.cornerRadius = 7;
      [v.sleep.subviews.firstObject removeFromSuperview];
      NSImageView* moon = TsubasaSymbolView(@"moon.zzz.fill", 10, NSFontWeightSemibold, TsubasaColor(f.rgb, 0.85));
      [v.sleep addSubview:moon];
      v.sleep.toolTip = [NSString stringWithFormat:@"Sleep %u page%@ in %@", awake, awake == 1 ? @"" : @"s", Str(f.name)];
    }
    TsubasaSetAppearance(v, lists.look);
    v.chevron.image = TsubasaSymbol(f.collapsed ? @"chevron.right" : @"chevron.down", 9, NSFontWeightBold);
    v.chevron.contentTintColor = TsubasaColor(f.rgb, 1);
    v.name.stringValue = Str(f.name);
    v.name.textColor = TsubasaColor(f.rgb, 1);
    v.count.stringValue = [NSString stringWithFormat:@"%u", f.count];
    v.count.textColor = TsubasaColor(f.rgb, 0.8);
    // A collapsed folder shows its pages' favicons in a column.
    for (TsubasaFavicon* icon in v.icons) [icon removeFromSuperview];
    [v.icons removeAllObjects];
    v.deck.hidden = !f.collapsed;
    if (f.collapsed) {
      for (const TsubasaPageInfo& p : lists.pages) {
        // Pages above the strip (Peek, the mini window) and closing ones aren't the folder's to show.
        if (p.folder != f.id || v.icons.count >= 8 || (p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini))) continue;
        TsubasaFavicon* icon = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)];
        [icon setImage:[host faviconForTab:p.id] letter:Str(p.fav_letter) rgb:p.fav_rgb];
        [v.deck addSubview:icon];
        [v.icons addObject:icon];
      }
    }
  }
  for (NSNumber* key in [_foldViews.allKeys copy]) {
    if (![folds containsObject:key]) {
      [_foldViews[key] removeFromSuperview];
      [_foldViews removeObjectForKey:key];
    }
  }
  [self styleRing:lists.look];
}

// An asleep page shows its last picture under a cover; awake, the cover fades.
- (void)coverColumn:(TsubasaColumnView*)column page:(const TsubasaPageInfo&)p {
  const BOOL asleep = (p.flags & kTsubasaPageAsleep) != 0;
  TsubasaSleepCover* cover = column.cover;
  if (!asleep) {
    if (cover) {
      column.cover = nil;
      [NSAnimationContext
          runAnimationGroup:^(NSAnimationContext* ctx) {
            ctx.duration = 0.35;
            cover.animator.alphaValue = 0;
          }
          completionHandler:^{
            [cover removeFromSuperview];
          }];
    }
    return;
  }
  if (!cover) {
    cover = [[TsubasaSleepCover alloc] initWithFrame:column.bounds];
    cover.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    column.cover = cover;
    [column addSubview:cover];
  }
  NSString* url = Str(p.url);
  for (NSString* scheme in @[ @"https://", @"http://" ]) {
    if ([url hasPrefix:scheme]) url = [url substringFromIndex:scheme.length];
  }
  if ([url hasSuffix:@"/"]) url = [url substringToIndex:url.length - 1];
  NSString* title = Str(p.title).length ? Str(p.title) : url;
  [cover updatePicture:[_host sleepPictureForTab:p.id] title:title address:url];
}

// Overview's label: which space, how many pages, what to do. Built again when the space changes.
- (void)buildOverviewLabel:(const TsubasaLook&)look fade:(BOOL)fade {
  NSView* root = _root;
  // From the last lists (never ask the core here: a second tsubasa_core_spaces frees the names the
  // window's lists still point to while it rebuilds).
  NSString* name = _spaceName ?: @"";
  const uint32_t pages = _spacePages;
  const TsubasaLook gl = TsubasaGlassLook(look);
  NSView* glass = TsubasaMakeGlass(16, NO);
  TsubasaShadeGlass(glass, 16);
  glass.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  NSView* content = TsubasaGlassContent(glass);
  NSImageView* icon = TsubasaSymbolView(@"square.grid.2x2", 12, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:0.7]);
  NSTextField* n = TsubasaLabel(name, TsubasaFont(12.5, NSFontWeightSemibold), NSColor.whiteColor);
  NSTextField* d = TsubasaLabel([NSString stringWithFormat:@"· %u page%@ · click one to go there", pages, pages == 1 ? @"" : @"s"],
                             TsubasaFont(12.5, NSFontWeightRegular), [NSColor colorWithWhite:1 alpha:0.6]);
  NSView* esc = TsubasaKeycaps(@"esc", gl, 17);
  CGFloat x = 12;
  icon.frame = NSMakeRect(x, 8, 16, 16);
  x += 22;
  for (NSTextField* l in @[ n, d ]) {
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(x, (32 - lh) / 2, TsubasaTextWidth(l), lh);
    x = NSMaxX(l.frame) + 4;
  }
  esc.frameOrigin = NSMakePoint(x + 4, (32 - 17) / 2);
  x = NSMaxX(esc.frame) + 12;
  for (NSView* v in @[ icon, n, d, esc ]) [content addSubview:v];
  glass.frame = NSMakeRect(round((root.bounds.size.width - x) / 2), look.bar_top ? look.band + 14 : 14, x, 32);
  [_ovLabel removeFromSuperview];
  _ovLabel = glass;
  [_catcher addSubview:glass];
  if (!fade) return;
  glass.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.25;
    glass.animator.alphaValue = 1;
  }];
}

- (void)setOverview:(BOOL)on look:(const TsubasaLook&)look {
  if (on == _overview) return;
  _overview = on;
  _ovAnimate = 0.42;
  _ovUntil = CACurrentMediaTime() + 0.45;
  _ovHover = 0;
  id<TsubasaViewsHost> host = _host;
  NSView* root = _root;
  if (on) {
    if (!_catcher) {
      _catcher = [[TsubasaOverviewCatcher alloc] initWithFrame:root.bounds];
      _catcher.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      __weak TsubasaStrip* weak = self;
      _catcher.pageAt = ^TsubasaTab(NSPoint p) {
        TsubasaStrip* me = weak;
        if (!me) return 0;
        for (const auto& [tab, r] : me->_ovRects) {
          if (NSPointInRect(p, r)) return tab;
        }
        return 0;
      };
      _catcher.onHover = ^(TsubasaTab tab) {
        TsubasaStrip* me = weak;
        if (!me || tab == me->_ovHover) return;
        me->_ovHover = tab;
        me->_ovAnimate = 0.22;
        [me->_host wake];
      };
      _catcher.onClick = ^(TsubasaTab tab) {
        TsubasaStrip* me = weak;
        if (!me) return;
        if (tab) tsubasa_core_go(me->_host.core, tab);
        [me setOverview:NO look:me->_look];
      };
      _catcher.menuFor = ^NSMenu*(TsubasaTab tab) {
        TsubasaStrip* me = weak;
        return me ? TsubasaPageMenu(me->_host, tab) : nil;
      };
    }
    _catcher.frame = root.bounds;
    [_catcher removeFromSuperview];
    [root addSubview:_catcher positioned:NSWindowAbove relativeTo:_gripsView];
    if (!_moveTab) [self buildOverviewLabel:look fade:YES];
  } else {
    NSView* label = _ovLabel;
    _ovLabel = nil;
    TsubasaOverviewCatcher* catcher = _catcher;
    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext* ctx) {
          ctx.duration = 0.18;
          label.animator.alphaValue = 0;
        }
        completionHandler:^{
          [label removeFromSuperview];
          if (!self->_overview) [catcher removeFromSuperview];
        }];
    // The pages that go back off screen hide once they've slid back.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 470 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [host wake];
    });
  }
  [host wake];
}

- (void)pushSpace:(int)direction {
  // Spaces are stacked top to bottom, as in the Spaces list: the next one comes up from below,
  // the one before comes down from above. One transition on each layer of the strip (folders,
  // shadows, pages, grips), so they move together; the wallpaper cross-fades on its own and the
  // ring settles in after. In Overview the zoomed rail moves the same way and its label follows.
  if (_overview) _ovHover = 0;  // the label follows in `rebuild:`
  for (NSView* v in @[ _foldsView, _shadowsView, _columnsView, _gripsView ]) {
    CATransition* t = [CATransition animation];
    t.type = kCATransitionPush;
    // The strip's views are flipped, and the transition's sides with them: "from top" comes in
    // from the bottom of the screen.
    t.subtype = direction > 0 ? kCATransitionFromTop : kCATransitionFromBottom;
    t.duration = 0.42;
    t.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.2 :1];
    [v.layer addAnimation:t forKey:kCATransition];
  }
  // The ring comes back on the new space's focused page as the pages land.
  _ringTab = 0;
  _ring.alphaValue = 0;
  NSView* ring = _ring;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 340 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.18;
      ring.animator.alphaValue = 1;
    }];
  });
}

// The wallpaper darkened towards black (Settings' darkness): a layer over it, so
// sliding needs no new render.
- (void)dim:(float)darkness {
  if (!_dimLayer) {
    _dimLayer = [CALayer layer];
    _dimLayer.backgroundColor = NSColor.blackColor.CGColor;
    _dimLayer.opacity = 0;
  }
  CALayer* wall = _wallpaper.layer;
  if (_dimLayer.superlayer != wall || wall.sublayers.lastObject != _dimLayer) {
    [_dimLayer removeFromSuperlayer];
    [wall addSublayer:_dimLayer];
  }
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _dimLayer.frame = wall.bounds;
  _dimLayer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  [CATransaction commit];
  const float to = std::clamp(darkness, 0.0f, 1.0f) * 0.85f;
  if (_dimLayer.opacity != to) TsubasaAnimate(_dimLayer, @"opacity", @(to), 0.2);
}

- (void)setFocused:(TsubasaTab)focused look:(const TsubasaLook&)look {
  const BOOL glow = look.ring == 0 || look.ring == 2;
  const BOOL changed = focused != _focused || _ringStyle != look.ring;
  _focused = focused;
  _ringStyle = look.ring;
  for (NSNumber* key in _shadows) {
    TsubasaShadowView* s = _shadows[key];
    const BOOL f = key.unsignedLongLongValue == focused;
    s.glow.shadowColor = TsubasaColor(look.accent, 1).CGColor;
    if (!changed && s.focused == f) continue;
    s.focused = f;
    const CFTimeInterval d = s.hidden ? 0 : 0.28;
    TsubasaAnimate(s.focus, @"shadowOpacity", @(f ? 0.55f : 0.f), d);
    TsubasaAnimate(s.glow, @"shadowOpacity", @(f && glow ? 0.45f : 0.f), d);
  }
}

- (void)styleRing:(const TsubasaLook&)look {
  NSColor* accent = TsubasaColor(look.accent, 1);
  switch (look.ring) {
    case 0:  // glow
    case 2:  // gradient (the accent, with its glow under the page)
      _ringWidth = 2.5;
      _ring.layer.borderWidth = _ringWidth;
      _ring.layer.borderColor = accent.CGColor;
      _halo.borderWidth = 3;
      _halo.borderColor = TsubasaColor(look.accent, 0.2).CGColor;
      _halo.hidden = NO;
      break;
    case 1:  // hairline
      _ringWidth = 1.5;
      _ring.layer.borderWidth = _ringWidth;
      _ring.layer.borderColor = accent.CGColor;
      _halo.hidden = YES;
      break;
    default:  // lift only
      _ringWidth = 0;
      _ring.layer.borderWidth = 0;
      _halo.hidden = YES;
      break;
  }
}

- (void)place:(const TsubasaPageInfo*)pages
        count:(uint32_t)count
        folds:(const TsubasaFoldInfo*)folds
    foldCount:(uint32_t)foldCount
         ring:(const TsubasaRect*)ring
         look:(const TsubasaLook&)look {
  NSString* curve = look.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
  const CGFloat radius = look.radius;
  const TsubasaTab agentTab = [_host agentInUseTab];
  std::unordered_map<TsubasaTab, bool> placed;
  const CFTimeInterval animate = _ovAnimate;
  _ovAnimate = 0;
  if (_moveLanding && !_overview && [self landed:pages count:count]) _ovUntil = 0;
  const BOOL leaving = !_overview && CACurrentMediaTime() < _ovUntil;
  CFTimeInterval landed = 0;  // since the last frame, for the pages landing after a move
  if (_moveLanding) {
    const CFTimeInterval now = CACurrentMediaTime();
    landed = std::clamp<CFTimeInterval>(now - _moveTick, 0, 0.12);
    _moveTick = now;
    if (!leaving && !_overview) {
      _moveLanding = NO;
      _columns[@(_landTab)].layer.zPosition = 0;
    }
  }
  _foldsView.hidden = _overview;
  _devView.hidden = _overview;
  uint64_t key64 = count;
  for (uint32_t i = 0; i < count; ++i) key64 = (key64 ^ pages[i].id) * 1099511628211ull;
  if (_overview || leaving || animate > 0 || key64 != _placedKey) _placeAll = YES;
  _placedKey = key64;
  const BOOL everything = _placeAll;
  if (everything) _parked.clear();
  if (_overview && _moveTab) {
    [self placeMove:pages count:count look:look];
    return;
  }
  if (_overview) {
    [self placeOverview:pages count:count look:look animate:animate];
    return;
  }
  for (uint32_t i = 0; i < count; ++i) {
    const TsubasaPageInfo& p = pages[i];
    if (!everything && _parked.count(p.id)) {
      if (!(p.flags & (kTsubasaPageVisible | kTsubasaPagePeek | kTsubasaPageMini)) && p.id != _fullTab) continue;
      _parked.erase(p.id);
    }
    NSNumber* key = @(p.id);
    TsubasaColumnView* column = _columns[key];
    if (!column) continue;
    if (everything) placed[p.id] = true;
    if (p.id == _fullTab) {
      // Full screen: it fills the window (setFullscreen:in:), and its shadow, grip and edge wait.
      TsubasaAttach(_shadows[key], _shadowsView, NO, NO);
      TsubasaAttach(_grips[key], _gripsView, NO, NO);
      TsubasaAttach(_edges[key], _gripsView, NO, YES);
      continue;
    }
    if (p.flags & (kTsubasaPagePeek | kTsubasaPageMini)) {
      // Above the strip: the overlays place it. Handed back (closing), it stays hidden.
      _shadows[key].hidden = YES;
      _grips[key].hidden = YES;
      _edges[key].hidden = YES;
      if (column.superview == _columnsView && !column.hidden) column.hidden = YES;
      continue;
    }
    const BOOL visible = (p.flags & kTsubasaPageVisible) != 0 && p.rect.w > 1;
    const NSRect frame = NSMakeRect(p.rect.x, p.rect.y, p.rect.w, p.rect.h);
    if (animate > 0 || leaving) {
      // Back from Overview: every page slides to its place, then the ones off screen hide.
      const BOOL showing = (visible || leaving) && p.rect.w > 1 && !(p.flags & kTsubasaPageFolded);
      if (column.hidden != !showing) column.hidden = !showing;
      if (showing && !column.superview) [_columnsView addSubview:column];
      auto landing = _moveLanding ? _moveAt.find(p.id) : _moveAt.end();
      if (showing && landing != _moveAt.end()) {
        TsubasaMoving& m = landing->second;
        m.toX(p.rect.x, landed, 25);
        m.toY(p.rect.y, landed, 25);
        m.toScale(1, landed, 25);
        TsubasaMoveColumn(column, NSMakeRect(m.x, m.y, p.rect.w, p.rect.h), CATransform3DMakeScale(m.s, m.s, 1), 0);
      } else if (showing) {
        TsubasaMoveColumn(column, frame, CATransform3DIdentity, animate);
      }
      const BOOL dropped = _moveLanding && p.id == _landTab && look.ring != 3;
      column.layer.borderWidth = dropped ? 2.5 : 0.5;
      column.layer.borderColor = dropped ? TsubasaColor(look.accent, 1).CGColor : [NSColor colorWithWhite:1 alpha:0.16].CGColor;
      _shadows[key].hidden = YES;
      _grips[key].hidden = YES;
      _edges[key].hidden = YES;
      if (leaving) continue;
    }
    if (column.hidden != !visible) column.hidden = !visible;
    // Off screen, the column (and the page's view in it) leaves the window too, as Chrome keeps a
    // background tab's view out of its window: AppKit walks every attached view's tracking areas
    // and layout each frame. A float's column is the overlays' (not touched here).
    if (!column.superview || column.superview == _columnsView) TsubasaAttach(column, _columnsView, visible, NO);
    TsubasaShadowView* shadow = _shadows[key];
    TsubasaGrip* grip = _grips[key];
    TsubasaEdgeHandle* edge = _edges[key];
    // Off screen, a page's own views (its shadow, grip and edge) leave the window: hidden views
    // still cost every layout pass and commit, and with a hundred pages in a space that's most of
    // a frame. On screen again, they come back.
    TsubasaAttach(shadow, _shadowsView, visible, NO);
    TsubasaAttach(grip, _gripsView, visible, NO);
    TsubasaAttach(edge, _gripsView, visible, YES);
    shadow.hidden = !visible;
    grip.hidden = !visible || p.rect.w < 60 || (p.flags & kTsubasaPageClosing);
    edge.hidden = !visible || (p.flags & kTsubasaPageClosing) || p.rect.w < 60;
    if (!visible) {
      _parked.insert(p.id);
      continue;
    }
    if (edge) {
      // Over the page's right edge and the gap after it, clear of the grip and the corners.
      const NSRect ef = NSMakeRect(round(p.rect.x + p.rect.w - 5), p.rect.y + 44, 12, std::max<CGFloat>(0, p.rect.h - 88));
      if (!NSEqualRects(edge.frame, ef)) edge.frame = ef;
      edge.pageWidth = p.rect.w;
      edge.stripWidth = _root.bounds.size.width - 2 * look.pad;
    }
    if (!NSEqualRects(column.frame, frame)) column.frame = frame;
    // The page keeps its own width while its column animates around it.
    NSView* page = column.subviews.firstObject;
    const NSRect pageFrame = NSMakeRect(0, 0, std::max(p.content_w, p.rect.w), p.rect.h);
    if (page && !NSEqualRects(page.frame, pageFrame)) page.frame = pageFrame;
    if (column.layer.cornerRadius != radius) column.layer.cornerRadius = radius;
    // The page an agent is on: a strong violet ring and a glow inside its rim (and its pointer
    // stays). One agents may use: a thin violet rim. Else the usual hairline.
    const BOOL inUse = p.id == agentTab;
    const BOOL shared = inUse || [_host tabSharedWithAgents:p.id];
    const CGFloat rim = inUse ? 2.5 : shared ? 1.5 : 0.5;
    if (column.layer.borderWidth != rim) {
      column.layer.borderWidth = rim;
      column.layer.borderColor = inUse    ? [NSColor colorWithSRGBRed:0.66 green:0.52 blue:1 alpha:1].CGColor
                                 : shared ? [NSColor colorWithSRGBRed:0.62 green:0.45 blue:1 alpha:0.95].CGColor
                                          : [NSColor colorWithWhite:1 alpha:0.16].CGColor;
    }
    TsubasaAgentGlow* glow = nil;
    TsubasaAgentPointer* pointer = nil;
    for (NSView* v in column.subviews) {
      if ([v isKindOfClass:TsubasaAgentGlow.class]) glow = static_cast<TsubasaAgentGlow*>(v);
      if ([v isKindOfClass:TsubasaAgentPointer.class]) pointer = static_cast<TsubasaAgentPointer*>(v);
    }
    if (inUse && !glow) {
      glow = [[TsubasaAgentGlow alloc] initWithFrame:column.bounds];
      glow.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      NSView* page = column.subviews.firstObject;
      [column addSubview:glow positioned:NSWindowAbove relativeTo:page];
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.35;
        glow.animator.alphaValue = 1;
      }];
    } else if (!inUse && glow) {
      [glow removeFromSuperview];
      glow = nil;
    }
    if (glow) glow.radius = radius;
    [pointer setAway:!inUse];
    if (![column.layer.cornerCurve isEqualToString:curve]) column.layer.cornerCurve = curve;
    // Closing: as its column narrows to nothing, the page also shrinks about its centre and fades
    // (it's gone by the time the gap has closed). t: how much of its width is left.
    const BOOL closing = (p.flags & kTsubasaPageClosing) != 0;
    const CGFloat t = closing && p.content_w > 1 ? std::clamp<CGFloat>(p.rect.w / p.content_w, 0, 1) : 1;
    const CGFloat fade = t * t * (3 - 2 * t);  // smoothstep: holds a moment, then goes
    const CATransform3D shrink = closing ? TsubasaScaleAboutCentre(frame.size, 0.82 + 0.18 * t, 0) : CATransform3DIdentity;
    const float opacity = static_cast<float>(p.alpha * fade);
    if (column.layer.opacity != opacity) column.layer.opacity = opacity;
    if (!CATransform3DEqualToTransform(column.layer.transform, shrink)) column.layer.transform = shrink;
    if (shadow) {
      if (!NSEqualRects(shadow.frame, frame)) shadow.frame = frame;
      [shadow updatePaths:radius];
      shadow.layer.opacity = opacity;
      if (!CATransform3DEqualToTransform(shadow.layer.transform, shrink)) shadow.layer.transform = shrink;
    }
    if (grip) {
      const CGFloat gw = std::min<CGFloat>(p.rect.w - 16, std::max<CGFloat>(grip.openWidth, 60));
      const NSRect gf = NSMakeRect(round(p.rect.x + (p.rect.w - gw) / 2), p.rect.y + 7, gw, round(30 * look.ui));
      if (!NSEqualRects(grip.frame, gf)) grip.frame = gf;
    }
  }
  // The other spaces' pages.
  if (everything) {
    for (NSNumber* key in _columns) {
      if (!placed.count(key.unsignedLongLongValue)) {
        TsubasaColumnView* c = _columns[key];
        if (!c.hidden) c.hidden = YES;
      }
    }
  }
  _placeAll = leaving || animate > 0;
  [self placeDevPanes:pages count:count look:look];
  // Folders.
  for (uint32_t i = 0; i < foldCount; ++i) {
    const TsubasaFoldInfo& f = folds[i];
    TsubasaFoldView* v = _foldViews[@(f.id)];
    if (!v) continue;
    const NSRect frame = NSMakeRect(f.rect.x, f.rect.y, f.rect.w, f.rect.h);
    if (!NSEqualRects(v.frame, frame)) v.frame = frame;
    const BOOL folded = f.collapsed != 0;
    const CGFloat sw = folded ? frame.size.width : look.spine;
    const CGFloat H = frame.size.height;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Open: past the spine and the folder's padding, under the page's rounded corners (it runs into
    // the page). Closed: the whole folder, one filled column.
    const CGRect fill = CGRectMake(0, 0, folded ? frame.size.width : std::min<CGFloat>(frame.size.width, sw + 2 * look.fold_pad + look.radius), H);
    if (!CGRectEqualToRect(v.spineFill.frame, fill)) v.spineFill.frame = fill;
    const CACornerMask corners = folded ? (kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner)
                                        : (kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner);
    if (v.spineFill.maskedCorners != corners) v.spineFill.maskedCorners = corners;
    [CATransaction commit];
    const NSRect spineFrame = NSMakeRect(0, 0, sw, H);
    if (!NSEqualRects(v.spine.frame, spineFrame)) v.spine.frame = spineFrame;
    v.chevron.frame = NSMakeRect((sw - 10) / 2, 12, 10, 10);
    // The name runs up the column (read bottom to top), ending under the chevron; closed, its pages'
    // icons follow under it.
    const CGFloat textW = std::ceil(v.name.intrinsicContentSize.width) + 6;
    const CGFloat iconsH = folded ? v.icons.count * 24.0 + 8 : 0;
    const CGFloat nameW = std::max<CGFloat>(0, std::min<CGFloat>(folded ? textW : H - 68, H - 68 - iconsH));
    const CGFloat lineH = 18;
    v.name.frameCenterRotation = 0;
    v.name.frame = NSMakeRect(sw / 2 - nameW / 2, 30 + nameW / 2 - lineH / 2, nameW, lineH);
    v.name.frameCenterRotation = -90;
    v.count.frame = NSMakeRect(0, H - 24, sw, 14);
    v.count.alignment = NSTextAlignmentCenter;
    const CGFloat sb = std::min<CGFloat>(sw - 6, 22);
    v.sleep.frame = NSMakeRect(round((sw - sb) / 2), H - 30 - sb, sb, sb);
    v.sleep.subviews.firstObject.frame = v.sleep.bounds;
    // Closed: the deck (a click opens it) is the whole column, over the spine; the icons in it.
    v.deck.frame = folded ? NSMakeRect(0, 0, sw, H) : NSMakeRect(sw, 0, std::max<CGFloat>(0, frame.size.width - sw), H);
    CGFloat y = 30 + nameW + 12;
    for (TsubasaFavicon* icon in v.icons) {
      icon.frame = NSMakeRect(round((sw - 16) / 2), y, 16, 16);
      y += 24;
    }
  }
  // The ring: 1 pt clear of the page, its line outside that, a 3 pt halo outside the line. When
  // focus moves it grows out of the new page into its place, fading in.
  TsubasaTab ringTab = 0;
  for (uint32_t i = 0; i < count; ++i) {
    if (pages[i].flags & kTsubasaPageFocused) ringTab = pages[i].id;
  }
  // Landing after a move, the page wears it itself until it's in its place.
  const BOOL showRing = ring && look.ring != 3 && ring->w > 1 && !(_moveLanding && leaving);
  if (_ring.hidden != !showRing) _ring.hidden = !showRing;
  if (showRing) {
    const CGFloat out = 1 + _ringWidth;
    const NSRect rf = NSInsetRect(NSMakeRect(ring->x, ring->y, ring->w, ring->h), -out, -out);
    if (!NSEqualRects(_ring.frame, rf) || _ring.layer.cornerRadius != radius + out) {
      _ring.frame = rf;
      _ring.layer.cornerRadius = radius + out;
      _halo.frame = CGRectInset(_ring.layer.bounds, -3, -3);
      _halo.cornerRadius = radius + out + 3;
    }
    if (![_ring.layer.cornerCurve isEqualToString:curve]) {
      _ring.layer.cornerCurve = curve;
      _halo.cornerCurve = curve;
    }
    if (ringTab != _ringTab) {
      const BOOL first = _ringTab == 0;
      _ringTab = ringTab;
      if (!first) [self settleRingIn:rf.size];
    }
  }
}

// Developer panes: each a card a little shorter than its page, its left edge tucked under the
// page's right edge, as far out as the page's developer room has opened this frame.
- (void)placeDevPanes:(const TsubasaPageInfo*)pages count:(uint32_t)count look:(const TsubasaLook&)look {
  if (!_devPanes.count && !_sidePanes.count) return;
  std::unordered_map<TsubasaTab, const TsubasaPageInfo*> byTab;
  for (uint32_t i = 0; i < count; ++i) byTab[pages[i].id] = &pages[i];
  NSMutableSet<NSNumber*>* keys = [NSMutableSet setWithArray:_devPanes.allKeys];
  [keys addObjectsFromArray:_sidePanes.allKeys];
  for (NSNumber* key in keys) {
    auto it = byTab.find(key.unsignedLongLongValue);
    const TsubasaPageInfo* p = it == byTab.end() ? nullptr : it->second;
    TsubasaDevPane* dev = _devPanes[key];
    TsubasaSidePane* side = _sidePanes[key];
    // One spring opens the room for both: what's already out keeps its place, the other gets the rest.
    const CGFloat room = p ? p->dev : 0, sideTo = p ? p->side_w : 0, devTo = p ? p->dev_w - p->side_w : 0;
    CGFloat devRoom = 0, sideRoom = 0;
    if (!side) {
      devRoom = room;
    } else if (!dev) {
      sideRoom = room;
    } else if (devTo <= 0 || (sideTo > 0 && side.room > sideTo - 1 && dev.room < devTo - 1)) {
      sideRoom = std::min(room, sideTo);
      devRoom = room - sideRoom;
    } else {
      devRoom = std::min(room, devTo);
      sideRoom = room - devRoom;
    }
    if (dev && ![self placeDrawer:dev edges:_devEdges key:key page:p room:devRoom to:devTo from:0 look:look]) {
      [dev removeFromSuperview];
      [_devPanes removeObjectForKey:key];
    }
    if (side && ![self placeDrawer:side edges:_sideEdges key:key page:p room:sideRoom to:sideTo from:devRoom look:look]) {
      [side removeFromSuperview];
      [_sidePanes removeObjectForKey:key];
    }
  }
}

// One drawer, `from` points past its page's right edge, `room` points out of the `to` it opens to.
// NO once it has closed and slid all the way back.
- (BOOL)placeDrawer:(NSView<TsubasaDrawer>*)pane
              edges:(NSMutableDictionary<NSNumber*, TsubasaEdgeHandle*>*)edges
                key:(NSNumber*)key
               page:(const TsubasaPageInfo*)p
               room:(CGFloat)room
                 to:(CGFloat)to
               from:(CGFloat)from
               look:(const TsubasaLook&)look {
  if (to > 0) pane.full = to;
  pane.room = room;
  TsubasaEdgeHandle* edge = edges[key];
  if (!pane.frontend && room < 0.5 && to <= 0) {
    [edge removeFromSuperview];
    [edges removeObjectForKey:key];
    return NO;
  }
  if (!edge && pane.frontend) {
    const BOOL side = edges == _sideEdges;
    edge = [[TsubasaEdgeHandle alloc] initWithFrame:NSZeroRect];
    edge.tab = key.unsignedLongLongValue;
    edge.host = _host;
    edge.devtools = !side;
    edge.side = side;
    edge.toolTip = side ? @"Drag to resize the side panel · double-click for the default width"
                        : @"Drag to resize DevTools · double-click for the default width";
    edges[key] = edge;
    [_gripsView addSubview:edge positioned:NSWindowBelow relativeTo:nil];
  }
  // On screen by its own rect, not its page's: scrolled along, the page can be gone off the left
  // while its drawer still shows.
  const CGFloat stripW = _root.bounds.size.width;
  const BOOL onScreen = p && p->rect.x + p->rect.w + from + room > 0 && p->rect.x < stripW;
  const BOOL visible = p && onScreen && !(p->flags & (kTsubasaPageFolded | kTsubasaPagePeek | kTsubasaPageMini)) &&
                       p->rect.w > 1 && room > 0.5 && pane.full > 0;
  if (pane.hidden != !visible) pane.hidden = !visible;
  // The far edge drags only once the drawer is out (and while it's open).
  const BOOL draggable = visible && pane.frontend && to > 0 && room > to - 2;
  if (edge && edge.hidden != !draggable) edge.hidden = !draggable;
  if (!visible) return YES;
  const NSRect page = NSMakeRect(p->rect.x, p->rect.y, p->rect.w, p->rect.h);
  const CGFloat anchor = NSMaxX(page) + from;
  // "A bit smaller than the page": inset top and bottom.
  const CGFloat inset = round(std::max<CGFloat>(6, page.size.height * 0.012));
  const CGFloat cardW = pane.full + kDevTuck;
  const CGFloat cardX = anchor + room - cardW;
  // Clipped to start inside the page (behind it), so a card wider than its room never shows past
  // the page's left edge while it's tucked away.
  const CGFloat clipL = std::max(cardX, NSMinX(page) + look.radius);
  const NSRect clip = NSMakeRect(clipL, NSMinY(page) + inset, std::max<CGFloat>(0, anchor + room - clipL),
                                 std::max<CGFloat>(0, page.size.height - 2 * inset));
  if (!NSEqualRects(pane.frame, clip)) pane.frame = clip;
  const CGFloat r = std::max<CGFloat>(6, look.radius * 0.85);
  [pane placeCard:NSMakeRect(cardX - clipL, 0, cardW, clip.size.height) radius:r];
  if (edge && !edge.hidden) {
    // Over the drawer's far edge and the gap after it, clear of its header and corners.
    const NSRect ef = NSMakeRect(round(NSMaxX(clip) - 6), NSMinY(clip) + 44, 12, std::max<CGFloat>(0, clip.size.height - 88));
    if (!NSEqualRects(edge.frame, ef)) edge.frame = ef;
    edge.pageWidth = room;
  }
  // Its page closing: it fades with the page.
  const CGFloat t = (p->flags & kTsubasaPageClosing) && p->content_w > 1 ? std::clamp<CGFloat>(p->rect.w / p->content_w, 0, 1) : 1;
  const float opacity = static_cast<float>(p->alpha * t * t * (3 - 2 * t));
  if (pane.layer.opacity != opacity) pane.layer.opacity = opacity;
  return YES;
}

// --- Moving a page by its grip ---

// Every page that can be seen is in its place, or as good as.
- (BOOL)landed:(const TsubasaPageInfo*)pages count:(uint32_t)count {
  const CGFloat W = _root.bounds.size.width;
  for (uint32_t i = 0; i < count; ++i) {
    const TsubasaPageInfo& p = pages[i];
    const auto it = _moveAt.find(p.id);
    if (it == _moveAt.end() || (p.flags & (kTsubasaPagePeek | kTsubasaPageMini))) continue;
    const TsubasaMoving& m = it->second;
    if ((m.x > W && p.rect.x > W) || (m.x + p.rect.w * m.s < 0 && p.rect.x + p.rect.w < 0)) continue;
    if (std::abs(m.x - p.rect.x) > 0.4 || std::abs(m.y - p.rect.y) > 0.4 || std::abs(m.s - 1) > 0.0004) return NO;
  }
  return YES;
}

// Pages are on their way by springs of the strip's own: it needs the next frame too.
- (BOOL)springing {
  return _moveLanding || _moveMoving;
}

- (TsubasaTab)movingTab {
  return _moveTab;
}

- (void)beginMove:(TsubasaTab)tab from:(NSPoint)point {
  if (_overview || !_columns[@(tab)]) return;
  if (_landTab) _columns[@(_landTab)].layer.zPosition = 0;
  _moveTab = tab;
  _moveFrom = _movePointer = point;
  _moveStarted = NO;
  _moveLanding = NO;
  _moveBegan = CACurrentMediaTime();
  [self setOverview:YES look:_look];
}

- (void)moveTo:(NSPoint)point {
  if (!_moveTab) return;
  _movePointer = point;
  [_host wake];
}

- (void)endMove:(BOOL)drop {
  const TsubasaTab tab = _moveTab;
  if (!tab) return;
  _moveTab = 0;
  _moveMoving = NO;
  TsubasaColumnView* column = _columns[@(tab)];
  _grips[@(tab)].alphaValue = 1;
  _landTab = tab;  // stays above the others until it has landed
  _moveTick = CACurrentMediaTime();
  if (drop && _moveStarted && _moveSlot != _moveHome) tsubasa_core_page_place(_host.core, tab, _moveBefore);
  if (drop) tsubasa_core_go(_host.core, tab);
  // The pages spring from where they are straight to their places: were the core springing them
  // too, they'd chase a moving target, by way of the old order.
  tsubasa_core_arrive(_host.core);
  _moveLanding = YES;
  [self setOverview:NO look:_look];
  _ovUntil = _moveTick + 0.8;  // at most: it's over once they've landed
}

// The strip zoomed out around the pointer, the dragged page in the hand and a gap where it would go.
- (void)placeMove:(const TsubasaPageInfo*)pages count:(uint32_t)count look:(const TsubasaLook&)look {
  std::vector<const TsubasaPageInfo*> others;
  const TsubasaPageInfo* mine = nullptr;
  size_t home = 0, pins = 0;
  for (uint32_t i = 0; i < count; ++i) {
    const TsubasaPageInfo& p = pages[i];
    if ((p.flags & (kTsubasaPagePeek | kTsubasaPageMini | kTsubasaPageClosing | kTsubasaPageFolded)) || p.rect.w <= 1) continue;
    if (p.id == _moveTab) {
      mine = &p;
      home = others.size();
      continue;
    }
    if (p.flags & kTsubasaPagePinned) ++pins;
    others.push_back(&p);
  }
  if (!mine) {
    [self endMove:NO];
    return;
  }
  const CGFloat W = _root.bounds.size.width, gap = mine->rect.w + mine->dev + look.pad;
  const CFTimeInterval now = CACurrentMediaTime();
  const CGFloat x0 = std::min<CGFloat>(others.empty() ? CGFLOAT_MAX : others.front()->rect.x, mine->rect.x);
  // Where each of the others sits with the dragged page taken out (rail points, from the first page).
  auto base = [&](size_t i) { return others[i]->rect.x - x0 - (i >= home ? gap : 0); };
  CGFloat railW = gap;
  if (!others.empty()) railW += base(others.size() - 1) + others.back()->rect.w + others.back()->dev;
  if (!_moveStarted) {
    _moveStarted = YES;
    _moveHome = _moveSlot = home;
    // All of it when it's short, else close enough to tell the pages apart (it scrolls at the edges).
    _moveScale = std::clamp<CGFloat>((W - 80) / railW, 0.34, 0.7);
    _moveGrabX = std::clamp<CGFloat>(_moveFrom.x - mine->rect.x, 0, mine->rect.w);
    // Zoomed about the pointer: what's under it stays under it.
    _moveLeft = _moveFrom.x - (mine->rect.x - x0 + _moveGrabX) * _moveScale;
    _moveTick = now;
    _moveTurn = _moveFrom.x;
    _moveWay = 0;
    _moveAt.clear();
    for (uint32_t i = 0; i < count; ++i) _moveAt[pages[i].id] = TsubasaMoving{pages[i].rect.x, pages[i].rect.y, 1};
  }
  const CGFloat s = _moveScale, fit = W - 80 - railW * s;
  const CFTimeInterval dt = std::clamp<CFTimeInterval>(now - _moveTick, 0, 0.12);
  _moveTick = now;
  // Near the window's edges a longer strip scrolls along.
  const CGFloat zone = 110, px = _movePointer.x;
  if (fit < 0 && now - _moveBegan > 0.3) {
    const CGFloat depth = px > W - zone ? (px - (W - zone)) / zone : px < zone ? (px - zone) / zone : 0;
    if (depth != 0) {
      const CGFloat d = std::clamp<CGFloat>(depth, -1.3, 1.3);
      _moveLeft -= (180 + 900 * std::abs(d)) * d * dt;
    }
  }
  if (fit >= 0) _moveLeft = 40 + fit / 2;
  else _moveLeft = std::clamp<CGFloat>(_moveLeft, 40 + fit, 40);
  // In the middle of the pages' height, as Overview is.
  const CGFloat top = mine->rect.y + mine->rect.h * (1 - s) / 2;

  // The one held: under the pointer sideways, in line with the others, a little raised.
  TsubasaMoving& held = _moveAt[_moveTab];
  held.toScale(s * 1.03, dt, 18);
  const CGFloat nod = std::clamp<CGFloat>((_movePointer.y - _moveFrom.y) * 0.12, -20, 20);
  held.toY(mine->rect.y + mine->rect.h * (1 - s * 1.03) / 2 - 10 + nod, dt, 18);
  held.x = px - _moveGrabX * held.s;

  // The slot: where the held page's middle is, among the places its middle could have. It gives way
  // two fifths of the way to the next one, whichever way the page is going; turning back takes a
  // little travel, so a hand that wavers doesn't flip it.
  const CGFloat turn = std::max<CGFloat>(16, mine->rect.w * s * 0.1);
  if (_moveWay == 0 && std::abs(px - _moveTurn) > 4) _moveWay = px > _moveTurn ? 1 : -1;
  if ((px - _moveTurn) * _moveWay > 0) _moveTurn = px;  // the furthest it has got this way
  else if (std::abs(px - _moveTurn) > turn) _moveWay = -_moveWay, _moveTurn = px;
  const BOOL pinned = (mine->flags & kTsubasaPagePinned) != 0;
  const size_t lo = pinned ? 0 : pins, hi = pinned ? pins : others.size();
  size_t slot = std::clamp(_moveSlot, lo, hi);
  auto place = [&](size_t i) {
    const CGFloat start = i < others.size() ? base(i) : others.empty() ? 0 : base(i - 1) + others[i - 1]->rect.w + others[i - 1]->dev + look.pad;
    return self->_moveLeft + (start + mine->rect.w / 2) * s;
  };
  const CGFloat middle = px + (mine->rect.w / 2 - _moveGrabX) * s;
  const CGFloat give = _moveWay < 0 ? 0.6 : 0.4;
  auto border = [&](size_t i) { return place(i) + (place(i + 1) - place(i)) * give; };  // between slots i and i + 1
  while (slot < hi && middle > border(slot)) ++slot;
  while (slot > lo && middle < border(slot - 1)) --slot;
  if (slot != _moveSlot) {
    _moveSlot = slot;
    [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment
                                                      performanceTime:NSHapticFeedbackPerformanceTimeNow];
  }
  _moveBefore = slot < others.size() ? others[slot]->id : 0;
  _ovRects.clear();
  _ring.hidden = YES;
  for (uint32_t i = 0; i < count; ++i) {
    NSNumber* key = @(pages[i].id);
    _shadows[key].hidden = YES;
    // The one held stays, unseen: hidden, it would get no more of the drag.
    if (pages[i].id == _moveTab) _grips[key].alphaValue = 0;
    else _grips[key].hidden = YES;
    _edges[key].hidden = YES;
  }
  BOOL moving = !held.still(s * 1.03) || (fit < 0 && (px < zone || px > W - zone));
  for (size_t i = 0; i < others.size(); ++i) {
    TsubasaMoving& m = _moveAt[others[i]->id];
    const CGFloat x = _moveLeft + (base(i) + (i >= slot ? gap : 0)) * s;
    m.toX(x, dt, 18);
    m.toY(top, dt, 18);
    m.toScale(s, dt, 18);
    moving |= !m.still(s) || std::abs(m.x - x) > 0.25;
    [self showMoving:m page:*others[i] held:NO look:look];
  }
  [self showMoving:held page:*mine held:YES look:look];
  for (NSNumber* key in _columns) {
    if (_ovRects.count(key.unsignedLongLongValue)) continue;
    TsubasaColumnView* c = _columns[key];
    if (c.superview == _columnsView && !c.hidden) c.hidden = YES;
  }
  _moveMoving = moving;
}

// A page of the move where its springs have it: each frame sets it, so nothing restarts or catches up.
- (void)showMoving:(const TsubasaMoving&)m page:(const TsubasaPageInfo&)p held:(BOOL)held look:(const TsubasaLook&)look {
  TsubasaColumnView* column = _columns[@(p.id)];
  if (!column) return;
  const CGFloat W = _root.bounds.size.width;
  if (!held && (m.x > W + 40 || m.x + p.rect.w * m.s < -40)) {
    if (!column.hidden) column.hidden = YES;
    return;
  }
  if (!column.superview) [_columnsView addSubview:column];
  column.hidden = NO;
  column.layer.cornerRadius = look.radius;
  column.layer.cornerCurve = look.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
  NSView* page = column.subviews.firstObject;
  const NSRect pageFrame = NSMakeRect(0, 0, std::max(p.content_w, p.rect.w), p.rect.h);
  if (page && !NSEqualRects(page.frame, pageFrame)) page.frame = pageFrame;
  [column.layer removeAnimationForKey:@"tsubasa-move"];
  [column.layer removeAnimationForKey:@"tsubasa-scale"];
  TsubasaMoveColumn(column, NSMakeRect(m.x, m.y, p.rect.w, p.rect.h), CATransform3DMakeScale(m.s, m.s, 1), 0);
  column.layer.zPosition = held ? 1 : 0;
  column.layer.borderWidth = (held ? 2.5 : 0.5) / m.s;
  column.layer.borderColor = held ? TsubasaColor(look.accent, 1).CGColor : [NSColor colorWithWhite:1 alpha:0.16].CGColor;
  _ovRects[p.id] = NSMakeRect(m.x, m.y, p.rect.w * m.s, p.rect.h * m.s);
}

// Overview: the whole strip scaled to fit the width (at most 0.82) and centred; each column keeps
// its size and is scaled about its top-left, so pages don't lay out again.
- (void)placeOverview:(const TsubasaPageInfo*)pages count:(uint32_t)count look:(const TsubasaLook&)look animate:(CFTimeInterval)animate {
  _ovRects.clear();
  CGFloat x0 = CGFLOAT_MAX, x1 = -CGFLOAT_MAX, y0 = CGFLOAT_MAX, y1 = -CGFLOAT_MAX;
  auto shows = [](const TsubasaPageInfo& p) {
    return !(p.flags & (kTsubasaPagePeek | kTsubasaPageMini | kTsubasaPageClosing | kTsubasaPageFolded)) && p.rect.w > 1;
  };
  for (uint32_t i = 0; i < count; ++i) {
    if (!shows(pages[i])) continue;
    const TsubasaRect& r = pages[i].rect;
    x0 = std::min<CGFloat>(x0, r.x);
    x1 = std::max<CGFloat>(x1, r.x + r.w);
    y0 = std::min<CGFloat>(y0, r.y);
    y1 = std::max<CGFloat>(y1, r.y + r.h);
  }
  const CGFloat W = _root.bounds.size.width;
  const CGFloat railW = std::max<CGFloat>(1, x1 - x0);
  const CGFloat s = std::min<CGFloat>(0.82, (W - 80) / railW);
  const CGFloat cy = (y0 + y1) / 2, left = (W - railW * s) / 2;
  _ring.hidden = YES;
  for (uint32_t i = 0; i < count; ++i) {
    const TsubasaPageInfo& p = pages[i];
    NSNumber* key = @(p.id);
    TsubasaColumnView* column = _columns[key];
    _shadows[key].hidden = YES;
    _grips[key].hidden = YES;
    _edges[key].hidden = YES;
    if (!column) continue;
    if (!shows(p)) {
      if (column.superview == _columnsView && !column.hidden) column.hidden = YES;
      continue;
    }
    const TsubasaRect& r = p.rect;
    const NSRect at = NSMakeRect(round(left + (r.x - x0) * s), round(cy + (r.y - cy) * s), r.w, r.h);
    const BOOL hover = p.id == _ovHover;
    CATransform3D t = CATransform3DMakeScale(s, s, 1);
    if (hover) t = CATransform3DTranslate(t, 0, -8 / s, 0);  // lifted
    if (!column.superview) [_columnsView addSubview:column];  // off screen it was out of the window
    column.hidden = NO;
    // Pages that were off screen never had their corners set.
    column.layer.cornerRadius = look.radius;
    column.layer.cornerCurve = look.continuous ? kCACornerCurveContinuous : kCACornerCurveCircular;
    NSView* page = column.subviews.firstObject;
    const NSRect pageFrame = NSMakeRect(0, 0, std::max(p.content_w, r.w), r.h);
    if (page && !NSEqualRects(page.frame, pageFrame)) page.frame = pageFrame;
    TsubasaMoveColumn(column, at, t, animate);
    const BOOL focused = (p.flags & kTsubasaPageFocused) != 0;
    column.layer.borderWidth = (hover ? 3 : focused ? 2 : 0.5) / s;
    column.layer.borderColor = (hover || focused) ? TsubasaColor(look.accent, hover ? 1 : 0.8).CGColor
                                                  : [NSColor colorWithWhite:1 alpha:0.16].CGColor;
    _ovRects[p.id] = NSMakeRect(at.origin.x, at.origin.y - (hover ? 8 : 0), r.w * s, r.h * s);
  }
  // Every other column (another space's, after a switch in Overview) goes, as `place:` does.
  for (NSNumber* key in _columns) {
    if (_ovRects.count(key.unsignedLongLongValue)) continue;
    TsubasaColumnView* c = _columns[key];
    if (c.superview == _columnsView && !c.hidden) c.hidden = YES;
  }
}

- (void)settleRingIn:(NSSize)size {
  CALayer* layer = _ring.layer;
  // From under the page (about 6 pt inside its edge, hidden by it), growing out into place.
  const CGFloat scale = 1 - 2 * (1 + _ringWidth + 6) / std::max<CGFloat>(size.width, 1);
  CASpringAnimation* t = [CASpringAnimation animationWithKeyPath:@"transform"];
  t.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(size, std::max<CGFloat>(scale, 0.5), 0)];
  t.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  t.stiffness = 340;
  t.damping = 26;
  t.duration = t.settlingDuration;
  CABasicAnimation* o = [CABasicAnimation animationWithKeyPath:@"opacity"];
  o.fromValue = @0;
  o.toValue = @1;
  o.duration = 0.18;
  o.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  layer.transform = CATransform3DIdentity;
  layer.opacity = 1;
  [layer addAnimation:t forKey:@"settle"];
  [layer addAnimation:o forKey:@"fade"];
}

@end
