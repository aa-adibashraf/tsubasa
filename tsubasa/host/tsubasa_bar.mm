// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The tab bar: a band at the bottom (or top) of the window with three glass
// groups: the space button, the dock (a favicon per page; the focused one
// shows its title), and the right cluster (extensions, downloads, memory,
// search, layout). Its popovers are NSPopovers.

#import "tsubasa_views.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <unordered_map>

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}


NSString* Megabytes(uint32_t mb) {
  return mb >= 1000 ? [NSString stringWithFormat:@"%.1f GB", mb / 1024.0] : [NSString stringWithFormat:@"%u MB", mb];
}


}  // namespace

// Blocks as targets for AppKit controls.
@interface TsubasaBlockTarget : NSObject
@property(copy) void (^block)(id sender);
- (void)fire:(id)sender;
@end

// An extension popup's popover: says when it closed (not when the browser closed it).
@interface TsubasaExtensionPopover : NSObject <NSPopoverDelegate>
@property(strong) NSPopover* popover;
@property(copy) void (^onClose)(void);
@property BOOL closingForBrowser;
@end

@implementation TsubasaExtensionPopover
- (void)popoverDidClose:(NSNotification*)note {
  if (!self.closingForBrowser && self.onClose) self.onClose();
}
@end

@implementation TsubasaBlockTarget
- (void)fire:(id)sender {
  if (self.block) self.block(sender);
}
@end

// The band: empty space in it (and the groups' glass between controls) drags
// the window.
@interface TsubasaBandView : NSView
@property(weak) id<TsubasaViewsHost> host;
@end

@implementation TsubasaBandView
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (NSView*)hitTest:(NSPoint)point {
  NSView* v = [super hitTest:point];
  if (!v) return nil;
  for (NSView* a = v; a && a != self; a = a.superview) {
    if ([a isKindOfClass:TsubasaControl.class]) return v;
  }
  return self;
}
- (void)mouseDown:(NSEvent*)event {
  if (event.modifierFlags & NSEventModifierFlagControl) {
    [self rightMouseDown:event];
    return;
  }
  [self.window performWindowDragWithEvent:event];
}
- (void)rightMouseDown:(NSEvent*)event {
  if (self.host) [NSMenu popUpContextMenu:TsubasaBandMenu(self.host) withEvent:event forView:self];
}
@end

// A page in the dock.
@interface TsubasaControl (Press)
- (void)setPressed:(BOOL)pressed;
@end

// Dragging a dock item: 0 begins, 1 moves, 2 drops; `at` in window coordinates.
typedef void (^TsubasaDockDrag)(id item, int phase, NSPoint at);

@interface TsubasaDockItem : TsubasaControl
@property TsubasaTab tab;
@property(copy) TsubasaDockDrag onDrag;
@property(copy) NSString* key;  // what it last showed
@property CGFloat width;
@property(nonatomic) CGFloat ui;
// Its corners (the bar's kItemR: a concentric window makes them follow the window's).
@property(nonatomic) CGFloat radius;
@property(readonly) TsubasaFavicon* favicon;
@property(readonly) NSTextField* title;
@property(readonly) NSView* audio;
// Developer tools open on its page: a ring of developer colour and a </> badge on its icon.
@property(nonatomic) BOOL developer;
// A page watch on its page: 1 watching (a small eye-coloured dot on its icon), 2 it happened (teal).
@property(nonatomic) int watch;
// A focused pinned page away from its pinned address: "icon /" leads its title, and that part is a
// button back to the pinned address (`onPinBack`).
@property(nonatomic) BOOL pinAway;
@property(copy) void (^onPinBack)(void);
// A double-click (renames the page).
@property(copy) void (^onDouble)(void);
// The page an agent is working on: a violet border, glowing softly.
@property(nonatomic) BOOL agent;
// Picked with others (⌘/⇧-click) for something done to them all: an accent ring and tint.
@property(nonatomic) BOOL picked;
// The page in front (its title shows whatever Settings › Layout › Tab titles says).
@property BOOL focused;
// Closes its page: a close button shows while the pointer is on the tab (at the title's end, or
// as a badge on the icon's corner when the tab is its icon alone).
@property(copy) void (^onClose)(void);
// The bar's colours for the close button: its glyph, its fill under the pointer, and the badge's
// solid fill (it sits over the icon).
- (void)setCloseGlyph:(NSColor*)glyph hover:(NSColor*)hover badge:(NSColor*)badge;
- (CGFloat)slashWidth;
@end

@implementation TsubasaDockItem {
  TsubasaControl* _pinBack;
  NSTextField* _slash;
  NSImageView* _devBadge;
  NSPoint _downAt;
  BOOL _dragging;
  NSView* _watchDot;
  TsubasaControl* _close;
  NSImageView* _closeGlyph;
  NSColor* _closeHover;
  NSColor* _closeBadge;
  BOOL _closeShown;
}
- (BOOL)iconOnly {
  return self.frame.size.width <= round(28 * (_ui > 0 ? _ui : 1)) + 1;
}
- (NSArray<NSAccessibilityCustomAction*>*)accessibilityCustomActions {
  if (!self.onClose) return @[];
  __weak TsubasaDockItem* weak = self;
  return @[ [[NSAccessibilityCustomAction alloc] initWithName:@"Close page" handler:^BOOL {
    TsubasaDockItem* me = weak;
    if (!me.onClose) return NO;
    me.onClose();
    return YES;
  }] ];
}
- (void)setCloseGlyph:(NSColor*)glyph hover:(NSColor*)hover badge:(NSColor*)badge {
  _closeHover = hover;
  _closeBadge = badge;
  if (!_close) {
    _close = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    _close.pressScale = 0.85;
    _close.toolTip = @"Close page";
    _close.alphaValue = 0;
    _close.hidden = YES;
    __weak TsubasaDockItem* weak = self;
    _close.action = ^(TsubasaControl*) {
      TsubasaDockItem* me = weak;
      if (me.onClose) me.onClose();
    };
    _closeGlyph = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _closeGlyph.imageScaling = NSImageScaleNone;
    [_close addSubview:_closeGlyph];
    [self addSubview:_close];
  }
  _closeGlyph.contentTintColor = glyph;
  [self restyleClose];
}
- (void)restyleClose {
  if (!_close) return;
  const BOOL badge = [self iconOnly];
  const CGFloat ui = _ui > 0 ? _ui : 1;
  _close.fill = badge ? _closeBadge : nil;
  _close.hoverFill = _closeHover;
  _close.layer.borderWidth = badge ? 0.5 : 0;
  _close.layer.borderColor = [NSColor colorWithWhite:0 alpha:0.25].CGColor;
  _closeGlyph.image = TsubasaSymbol(@"xmark", round((badge ? 6.5 : 8.5) * ui), NSFontWeightBold);
}
- (void)setTsubasaHovered:(BOOL)hovered {
  [super setTsubasaHovered:hovered];
  [self showClose:hovered && !_dragging];
}
- (void)showClose:(BOOL)show {
  if (!_close || !self.onClose || show == _closeShown) return;
  _closeShown = show;
  [self setFrameSize:self.frame.size];  // the title makes room
  TsubasaControl* close = _close;
  if (show) {
    [self restyleClose];
    close.hidden = NO;
  }
  // Pops in (a little small to full), fades out.
  CABasicAnimation* scale = [CABasicAnimation animationWithKeyPath:@"transform"];
  scale.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(close.bounds.size, show ? 0.6 : 1, 0)];
  scale.toValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(close.bounds.size, show ? 1 : 0.8, 0)];
  scale.duration = show ? 0.16 : 0.1;
  scale.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :1.4 :0.5 :1];
  [close.layer addAnimation:scale forKey:@"pop"];
  __weak TsubasaDockItem* weak = self;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = show ? 0.12 : 0.1;
        close.animator.alphaValue = show ? 1 : 0;
      }
      completionHandler:^{
        TsubasaDockItem* me = weak;
        if (me && !me->_closeShown) close.hidden = YES;
      }];
}
- (void)mouseDown:(NSEvent*)event {
  _downAt = event.locationInWindow;
  _dragging = NO;
  if (event.clickCount == 2 && self.onDouble && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift))) {
    self.onDouble();
    return;
  }
  [super mouseDown:event];
}
// A press that moves sideways becomes a drag (the click no longer happens).
- (void)mouseDragged:(NSEvent*)event {
  const NSPoint p = event.locationInWindow;
  if (!_dragging && self.onDrag && !(event.modifierFlags & NSEventModifierFlagControl) &&
      (std::abs(p.x - _downAt.x) > 4 || std::abs(p.y - _downAt.y) > 6)) {
    _dragging = YES;
    [self setPressed:NO];
    [self showClose:NO];
    self.onDrag(self, 0, _downAt);
  }
  if (_dragging) {
    self.onDrag(self, 1, p);
  } else {
    [super mouseDragged:event];
  }
}
- (void)mouseUp:(NSEvent*)event {
  if (_dragging) {
    _dragging = NO;
    self.onDrag(self, 2, event.locationInWindow);
    return;
  }
  [super mouseUp:event];
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _favicon = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(6, 6, 16, 16)];
    _title = TsubasaLabel(@"", TsubasaFont(12, NSFontWeightMedium), NSColor.labelColor);
    // A tab, as VoiceOver says it.
    self.accessibilityRole = NSAccessibilityRadioButtonRole;
    self.accessibilitySubrole = NSAccessibilityTabButtonSubrole;
    [self addSubview:_favicon];
    [self addSubview:_title];
    self.cornerRadius = 9;
    self.layer.masksToBounds = YES;
  }
  return self;
}
// One border, by what matters most: picked, then the agent's, then developer tools.
- (void)restyleBorder {
  NSColor* violet = [NSColor colorWithSRGBRed:0.66 green:0.52 blue:1 alpha:1];
  NSColor* c = _picked ? NSColor.controlAccentColor : _agent ? violet : _developer ? [TsubasaDeveloperColor() colorWithAlphaComponent:0.9] : nil;
  self.layer.borderWidth = c ? (_picked ? 2 : 1.5) : 0;
  self.layer.borderColor = c.CGColor;
  self.layer.backgroundColor = _picked ? [NSColor.controlAccentColor colorWithAlphaComponent:0.22].CGColor : self.layer.backgroundColor;
  [self.layer removeAnimationForKey:@"agent"];
  if (_agent && !_picked) {
    CABasicAnimation* glow = [CABasicAnimation animationWithKeyPath:@"borderColor"];
    glow.fromValue = (id)violet.CGColor;
    glow.toValue = (id)[violet colorWithAlphaComponent:0.35].CGColor;
    glow.duration = 1.4;
    glow.autoreverses = YES;
    glow.repeatCount = HUGE_VALF;
    glow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.layer addAnimation:glow forKey:@"agent"];
  }
}
- (void)setAgent:(BOOL)agent {
  if (agent == _agent) return;
  _agent = agent;
  [self restyleBorder];
}
- (void)setPicked:(BOOL)picked {
  if (picked == _picked) return;
  _picked = picked;
  if (!picked) self.layer.backgroundColor = self.fill.CGColor;
  [self restyleBorder];
}
- (void)setDeveloper:(BOOL)developer {
  if (developer == _developer) return;
  _developer = developer;
  [self restyleBorder];
  if (developer && !_devBadge) {
    _devBadge = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _devBadge.image = TsubasaSymbol(@"chevron.left.forwardslash.chevron.right", 7, NSFontWeightHeavy);
    _devBadge.contentTintColor = NSColor.blackColor;
    _devBadge.wantsLayer = YES;
    _devBadge.layer.backgroundColor = TsubasaDeveloperColor().CGColor;
    [self addSubview:_devBadge];
  }
  _devBadge.hidden = !developer;
  [self setFrameSize:self.frame.size];
}
- (void)setWatch:(int)watch {
  if (watch == _watch) return;
  _watch = watch;
  if (watch && !_watchDot) {
    _watchDot = [[NSView alloc] initWithFrame:NSZeroRect];
    _watchDot.wantsLayer = YES;
    _watchDot.layer.borderWidth = 1;
    _watchDot.layer.borderColor = [NSColor colorWithWhite:0 alpha:0.35].CGColor;
    [self addSubview:_watchDot];
  }
  _watchDot.layer.backgroundColor = (watch == 2 ? [NSColor colorWithSRGBRed:0.3 green:0.9 blue:0.75 alpha:1]
                                                : [NSColor colorWithSRGBRed:0.74 green:0.64 blue:1 alpha:1]).CGColor;
  _watchDot.hidden = !watch;
  [self setFrameSize:self.frame.size];
}
- (void)setRadius:(CGFloat)radius {
  if (radius == _radius) return;
  _radius = radius;
  [self setFrameSize:self.frame.size];
}
- (void)setUi:(CGFloat)ui {
  if (ui == _ui) return;
  _ui = ui;
  _title.font = TsubasaFont(12 * ui, NSFontWeightMedium);
  _slash.font = TsubasaFont(13 * ui, NSFontWeightMedium);
  [self setFrameSize:self.frame.size];
}
- (void)setPinAway:(BOOL)away {
  if (away == _pinAway) return;
  _pinAway = away;
  if (away && !_pinBack) {
    _pinBack = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    _pinBack.pressScale = 0.92;
    _pinBack.toolTip = @"Back to the pinned page";
    __weak TsubasaDockItem* weak = self;
    _pinBack.action = ^(TsubasaControl*) {
      TsubasaDockItem* me = weak;
      if (me.onPinBack) me.onPinBack();
    };
    [self addSubview:_pinBack positioned:NSWindowBelow relativeTo:_favicon];
    _slash = TsubasaLabel(@"/", TsubasaFont(13 * (_ui > 0 ? _ui : 1), NSFontWeightMedium), NSColor.labelColor);
    _slash.alignment = NSTextAlignmentCenter;
    [self addSubview:_slash];
  }
  _pinBack.hidden = !away;
  _slash.hidden = !away;
  [self setFrameSize:self.frame.size];
}
// The "icon /" part's width beyond the icon's square.
- (CGFloat)slashWidth {
  return round(12 * (_ui > 0 ? _ui : 1));
}
- (NSView*)hitTest:(NSPoint)point {
  // The "/" button takes clicks on its part (the rest of the item stays the item's: drag, focus).
  if (_pinAway && !_pinBack.hidden) {
    const NSPoint p = [self convertPoint:point fromView:self.superview];
    if (NSPointInRect(p, _pinBack.frame)) return _pinBack;
  }
  return [super hitTest:point];
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  const CGFloat ui = _ui > 0 ? _ui : 1, f = round(16 * ui), item = round(28 * ui);
  _favicon.frame = NSMakeRect((item - f) / 2, (size.height - f) / 2, f, f);
  if (_watchDot) {
    const CGFloat b = round(7 * ui);
    _watchDot.frame = NSMakeRect(NSMinX(_favicon.frame) - 2, NSMinY(_favicon.frame) - 2, b, b);
    _watchDot.layer.cornerRadius = b / 2;
  }
  if (_devBadge) {
    const CGFloat b = round(11 * ui);
    _devBadge.frame = NSMakeRect(NSMaxX(_favicon.frame) - b / 2 - 1, NSMinY(_favicon.frame) - 3, b, b);
    _devBadge.layer.cornerRadius = b / 2;
  }
  self.cornerRadius = _radius > 0 ? _radius : round(9 * ui);
  const CGFloat lh = _title.intrinsicContentSize.height;
  CGFloat tx = item;
  if (_pinAway) {
    const CGFloat sw = [self slashWidth];
    _pinBack.frame = NSMakeRect(2, 2, item - 4 + sw, size.height - 4);
    _pinBack.cornerRadius = std::max<CGFloat>(3, self.cornerRadius - 2);
    const CGFloat sh = _slash.intrinsicContentSize.height;
    _slash.frame = NSMakeRect(item - 4, (size.height - sh) / 2, sw, sh);
    tx += sw;
  }
  CGFloat room = 0;  // the close button's, at the title's end
  if (_close) {
    // The icon-only tab's badge sits on its corner, whole (the tab's rounding would cut it).
    self.layer.masksToBounds = ![self iconOnly];
    if ([self iconOnly]) {
      const CGFloat b = round(13 * ui);
      _close.frame = NSMakeRect(size.width - b, 0, b, b);
    } else {
      const CGFloat b = round(18 * ui);
      _close.frame = NSMakeRect(size.width - b - round(5 * ui), (size.height - b) / 2, b, b);
      if (_closeShown) room = b + round(2 * ui);
    }
    _close.cornerRadius = _close.frame.size.width / 2;
    _closeGlyph.frame = _close.bounds;
  }
  _title.frame = NSMakeRect(tx, (size.height - lh) / 2, std::max<CGFloat>(0, size.width - tx - 8 - room), lh);
}
@end

// The page in front's mark in the dock: one lit lens under its tab that glides to the next tab
// when the focus moves (TsubasaBar's lensTick:). A gradient layer, so its fill, rim and corners
// redraw at every size it passes through; it never takes the pointer.
@interface TsubasaDockLens : NSView
@end

@implementation TsubasaDockLens
- (BOOL)isFlipped {
  return YES;
}
- (CALayer*)makeBackingLayer {
  return [CAGradientLayer layer];
}
- (NSView*)hitTest:(NSPoint)point {
  return nil;
}
@end

@interface TsubasaBar () <NSPopoverDelegate, NSTextFieldDelegate>
- (id<TsubasaViewsHost>)host;
@end

// The bar's sizes at the chrome's scale (look.ui).
// The window's close, minimise and full-screen buttons, in the bar beside the space button (the
// window's own are hidden: AppKit puts real ones back in the title bar on its own, and their hover
// can't be had outside it). Glyphs show while the pointer is on any of them; grey while the window
// isn't key. Green: full screen; ⌥: zoom. Settings › General can turn them off.
@interface TsubasaTrafficLights : TsubasaPassView
- (void)updateKey;
@end

@implementation TsubasaTrafficLights {
  NSArray<TsubasaControl*>* _lights;
  NSArray<NSImageView*>* _glyphs;
  BOOL _hover;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  NSMutableArray* lights = [NSMutableArray array];
  NSMutableArray* glyphs = [NSMutableArray array];
  NSArray<NSString*>* symbols = @[ @"xmark", @"minus", @"arrow.up.left.and.arrow.down.right" ];
  __weak TsubasaTrafficLights* weak = self;
  for (int i = 0; i < 3; ++i) {
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(i * 20, 0, 12, 12)];
    c.cornerRadius = 6;
    c.pressScale = 0.9;
    c.wantsLayer = YES;
    c.layer.borderWidth = 0.5;
    c.layer.borderColor = [NSColor colorWithWhite:0 alpha:0.18].CGColor;
    c.action = ^(TsubasaControl*) {
      [weak press:i];
    };
    c.accessibilityLabel = @[ @"Close window", @"Minimize", @"Full screen" ][static_cast<NSUInteger>(i)];
    c.onHover = ^(TsubasaControl*, BOOL) {
      [weak hoverChanged];
    };
    NSImageView* g = TsubasaSymbolView(symbols[i], i == 2 ? 6 : 7, NSFontWeightBlack, [NSColor colorWithWhite:0 alpha:0.55]);
    g.frame = c.bounds;
    g.hidden = YES;
    [c addSubview:g];
    [self addSubview:c];
    [lights addObject:c];
    [glyphs addObject:g];
  }
  _lights = lights;
  _glyphs = glyphs;
  [self updateKey];
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  NSWindow* w = self.window;
  if (!w) return;
  for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                  NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification ]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateKey) name:n object:w];
  }
  [self updateKey];
}
- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)hoverChanged {
  BOOL any = NO;
  for (TsubasaControl* c in _lights) any |= c.hovered;
  _hover = any;
  for (NSImageView* g in _glyphs) g.hidden = !any;
  [self updateKey];
}
- (void)updateKey {
  const BOOL active = self.window.isKeyWindow || self.window.isMainWindow || _hover;
  NSArray<NSColor*>* colours = @[
    [NSColor colorWithSRGBRed:1.00 green:0.37 blue:0.34 alpha:1], [NSColor colorWithSRGBRed:1.00 green:0.74 blue:0.18 alpha:1],
    [NSColor colorWithSRGBRed:0.16 green:0.79 blue:0.25 alpha:1]
  ];
  for (NSUInteger i = 0; i < _lights.count; ++i) {
    _lights[i].fill = active ? colours[i] : [NSColor colorWithWhite:0.55 alpha:0.55];
    _lights[i].hoverFill = _lights[i].fill;
  }
}
- (void)press:(int)i {
  NSWindow* w = self.window;
  switch (i) {
    case 0: [w performClose:nil]; break;
    case 1: [w performMiniaturize:nil]; break;
    default:
      if (NSEvent.modifierFlags & NSEventModifierFlagOption) {
        [w performZoom:nil];
      } else {
        [w toggleFullScreen:nil];
      }
  }
}
@end

// The player's pill: a right-click mutes or unmutes the page, and is the pill's alone (not the
// bar's menu).
@interface TsubasaPlayerItem : TsubasaControl
@property(copy, nullable) void (^onRightClick)(void);
@end

@implementation TsubasaPlayerItem
- (void)rightMouseDown:(NSEvent*)event {
  if (self.onRightClick) {
    self.onRightClick();
  } else {
    [super rightMouseDown:event];
  }
}
- (void)mouseDown:(NSEvent*)event {
  // ⌃-click is a right-click, as everywhere.
  if ((event.modifierFlags & NSEventModifierFlagControl) && self.onRightClick) {
    self.onRightClick();
    return;
  }
  [super mouseDown:event];
}
@end

// A box the pointer can be over (the player's card: its buttons and slider take their own
// clicks, the box the rest, so nothing falls through to the page under it).
// A row of the spaces popover: a click switches to it, a drag up or down moves it in the list.
@interface TsubasaSpaceRow : TsubasaControl
@property(copy) void (^onDrag)(TsubasaSpaceRow* row, int phase, CGFloat y);  // 0 start, 1 move, 2 end
@property uint32_t index;
@end

@implementation TsubasaSpaceRow {
  CGFloat _downY;
  BOOL _dragging;
}
- (void)mouseDown:(NSEvent*)event {
  _downY = [self.superview convertPoint:event.locationInWindow fromView:nil].y;
  _dragging = NO;
  [super mouseDown:event];
}
- (void)mouseDragged:(NSEvent*)event {
  const CGFloat y = [self.superview convertPoint:event.locationInWindow fromView:nil].y;
  if (!_dragging && self.onDrag && std::abs(y - _downY) > 4) {
    _dragging = YES;
    [self setPressed:NO];
    self.onDrag(self, 0, _downY);
  }
  if (_dragging) {
    self.onDrag(self, 1, y);
  } else {
    [super mouseDragged:event];
  }
}
- (void)mouseUp:(NSEvent*)event {
  if (_dragging) {
    _dragging = NO;
    self.onDrag(self, 2, [self.superview convertPoint:event.locationInWindow fromView:nil].y);
    return;
  }
  [super mouseUp:event];
}
@end

@interface TsubasaHoverBox : NSView <TsubasaHoverable>
@property(readonly) BOOL hovered;
@property(copy, nullable) void (^onHover)(BOOL hovered);
@end

@implementation TsubasaHoverBox
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (void)mouseDown:(NSEvent*)event {
}
- (void)rightMouseDown:(NSEvent*)event {
}
- (void)setTsubasaHovered:(BOOL)hovered {
  if (_hovered == hovered) return;
  _hovered = hovered;
  if (self.onHover) self.onHover(hovered);
}
@end

#define kGroupH round(32 * _ui)
#define kItem round(28 * _ui)
// Squircles, not pills: the groups' corners, and their controls' (concentric: 2 pt inside). With
// a concentric window (Settings › Layout) the groups follow the window's corners too.
#define kGroupR _groupR
#define kItemR _itemR

@interface TsubasaSettingsBlockItem : NSMenuItem
@property(copy) void (^block)(void);
- (void)fire:(id)sender;
@end
@implementation TsubasaSettingsBlockItem
- (void)fire:(id)sender {
  if (self.block) self.block();
}
@end

// What the bar's right group shows (the person's choice; all of it unless they turned some off):
// "pins" (pinned extensions), "extensions", "downloads", "memory", "search", "layout"; and
// "searchWords" (Search with its words and ⌘T, else the magnifier alone).
static NSString* const kBarHiddenKey = @"TsubasaBarHidden";
BOOL TsubasaBarShows(NSString* item) {
  NSArray* hidden = [NSUserDefaults.standardUserDefaults arrayForKey:kBarHiddenKey];
  return ![hidden containsObject:item];
}
void TsubasaBarSetShows(NSString* item, BOOL shows) {
  NSMutableArray* hidden = [[NSUserDefaults.standardUserDefaults arrayForKey:kBarHiddenKey] mutableCopy] ?: [NSMutableArray array];
  [hidden removeObject:item];
  if (!shows) [hidden addObject:item];
  [NSUserDefaults.standardUserDefaults setObject:hidden forKey:kBarHiddenKey];
  [NSNotificationCenter.defaultCenter postNotificationName:@"TsubasaBarItemsChanged" object:nil];
}
NSArray<NSArray<NSString*>*>* TsubasaBarItems(void) {
  return @[
    @[ @"pins", @"Pinned extensions" ], @[ @"extensions", @"Extensions" ], @[ @"downloads", @"Downloads" ],
    @[ @"memory", @"Memory" ], @[ @"search", @"Search" ], @[ @"searchWords", @"Search with its words" ],
    @[ @"layout", @"Layout" ]
  ];
}
// A menu of them, each ticked when it shows (right-click on the group).
NSMenu* TsubasaBarItemsMenu(void) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  NSMenuItem* head = [[NSMenuItem alloc] initWithTitle:@"Show in the bar" action:nil keyEquivalent:@""];
  head.enabled = NO;
  [menu addItem:head];
  for (NSArray<NSString*>* it in TsubasaBarItems()) {
    NSString* item = it[0];
    TsubasaSettingsBlockItem* mi = [[TsubasaSettingsBlockItem alloc] initWithTitle:it[1] action:@selector(fire:) keyEquivalent:@""];
    mi.target = mi;
    mi.block = ^{ TsubasaBarSetShows(item, !TsubasaBarShows(item)); };
    mi.state = TsubasaBarShows(item) ? NSControlStateValueOn : NSControlStateValueOff;
    if ([item isEqualToString:@"searchWords"]) {
      mi.indentationLevel = 1;
      mi.enabled = TsubasaBarShows(@"search");
    }
    [menu addItem:mi];
  }
  return menu;
}

@implementation TsubasaBar {
  // Pages picked with ⌘/⇧-click, in the order picked; the bar over the tabs that acts on them all.
  NSMutableOrderedSet<NSNumber*>* _picked;
  TsubasaTab _pickAnchor;
  NSView* _pickGlass;
  // The + at the tabs' end (⌘T).
  TsubasaControl* _plusButton;
  CGFloat _tabsWidth;
  CGFloat _dockOffset;  // how far the tabs are scrolled (more than fit: the one in front stays in view)  // the tabs' own width in the dock (the + comes after, outside their clip)
  // A page being renamed in place: its field.
  NSTextField* _renameField;
  TsubasaTab _renameTab;
  BOOL _renameCancelled;
  CGFloat _ui;
  CGFloat _groupR, _itemR;  // kGroupR, kItemR
  __weak NSView* _root;
  __weak id<TsubasaViewsHost> _host;
  TsubasaBandView* _band;
  NSView* _groups;  // glass container
  TsubasaTrafficLights* _lights;
  NSView* _spaceGlass;
  NSView* _dockGlass;
  NSView* _rightGlass;
  // The player: a pill right of the space button while a page plays something (the newest; the
  // others fan out under it while the pointer is over it).
  NSView* _mediaGlass;
  NSView* _agentGlass;  // the agent's capsule: its own group, left of the right one
  CGFloat _agentWidth;
  CGFloat _agentLeftHold;    // while the capsule resizes: its leftmost edge, which the tabs keep clear of
  NSUInteger _agentHoldEpoch;
  // The capsule's words in full (✦ Claude  what it's doing) and with the name alone; which shows
  // (0 full, 1 the name, 2 the star alone, turning) is up to the room the bar has (layoutIn).
  NSAttributedString* _agentFull;
  NSAttributedString* _agentNamed;
  int _agentMode;
  BOOL _agentBusy;
  BOOL _agentNeeds;
  BOOL _agentDone;
  NSString* _agentTip;
  NSString* _agentPhase;  // what the capsule last said (busy, needs, done): a change to done or needs pops it
  TsubasaPassView* _mediaRow;
  BOOL _notesOn, _notesRunning;  // notes float out of the player while it plays
  BOOL _mediaPlaying;
  NSRect _mediaArt;  // the player's picture, in _mediaRow
  CGFloat _mediaWidth;
  BOOL _playerCompact;      // the bar is crowded: the player's words take less room
  BOOL _fanClosing;         // the card is folding back into the pill
  NSUInteger _fanEpoch;     // a fold-back in flight is cancelled by a newer show
  NSString* _mediaKey;
  TsubasaPassView* _mediaFan;  // over the pages: the card and the other players
  NSMutableArray<TsubasaControl*>* _mediaControls;  // the pill's and the fan's, for hover
  TsubasaHoverBox* _mediaCard;  // the player grown on hover: more controls and the volume
  NSSlider* _mediaVolume;
  NSString* _cardKey;
  NSMutableArray<TsubasaBlockTarget*>* _mediaTargets;
  TsubasaPassView* _dockClip;
  TsubasaPassView* _dockContent;
  // The lens under the page in front's tab: its edges (in _dockContent) each on a spring, the one
  // ahead quicker than the one behind, so it stretches toward the next tab and settles into it.
  TsubasaDockLens* _lens;
  CADisplayLink* _lensLink;
  TsubasaTab _lensTab;
  CGFloat _lensL, _lensR, _lensVL, _lensVR;
  int _lensDir;  // which way it's going: 1 right, -1 left, 0 settling in place
  BOOL _lensPlaced;
  CFTimeInterval _lensLast;
  TsubasaControl* _spaceButton;
  NSMutableDictionary<NSNumber*, TsubasaDockItem*>* _items;
  NSMutableArray<NSView*>* _dockDecor;  // separators and folder capsules
  NSMutableArray<CALayer*>* _tints;     // the groups' dark tints
  NSMutableArray<TsubasaControl*>* _right;
  TsubasaControl* _memoryButton;
  TsubasaControl* _agentButton;  // the agent at work: ✦ and its page; orange when it needs you
  TsubasaControl* _layoutButton;
  TsubasaControl* _extensionsButton;
  TsubasaControl* _downloadsButton;
  TsubasaControl* _updateButton;  // an update downloaded: a click restarts into it
  CAShapeLayer* _downloadRing;
  NSMutableArray<TsubasaControl*>* _extPins;
  TsubasaExtensionPopover* _extPopover;  // an extension's own popup, under its button
  NSString* _extSignature;
  TsubasaControl* _searchButton;
  CGFloat _dockWidth;
  // The room the tabs have between their neighbours (layoutIn), and what buildDock last fitted them to.
  CGFloat _dockRoom;
  CGFloat _dockRoomUsed;
  NSString* _spaceKey;
  NSString* _rightKey;
  CGFloat _spaceWidth;
  CGFloat _rightWidth;
  TsubasaLook _look;
  NSPopover* _popover;
  int _popoverKind;  // 1 spaces, 2 memory, 3 layout, 4 downloads, 5 extensions, 6 theme, 7 icons, 8 a new space's theme
  BOOL _iconsFromFresh;  // the icon picker came from a new space's theme (back goes there)
  uint32_t _popoverSpace;  // the space the theme and icon popovers (6, 7, 8) edit
  BOOL _popoverComing;     // one is about to show (a new space's theme): ⌘T keeps waiting
  NSMutableArray<TsubasaSpaceRow*>* _spaceRows;
  CGFloat _spaceRowsTop, _dragGrab;
  NSMutableArray<TsubasaBlockTarget*>* _targets;
  BOOL _built;
  // Dragging a page in the dock: the order as last built, each item's place there, and the drag.
  std::vector<TsubasaTab> _dockOrder;
  NSMutableDictionary<NSNumber*, NSValue*>* _homes;
  TsubasaTab _dragTab;
  CGFloat _grab;            // where in the item it was taken
  TsubasaTab _dropBefore;   // 0: at the end
  int _dropSpace;           // a space chip under the pointer, or -1
  uint32_t _dragFromSpace;
  // The dock in order, folder labels and pages (the labels stay while a page is dragged: a drop on
  // one puts the page in that folder); the labels by folder; the label under the pointer.
  NSMutableArray<NSView*>* _dockSlots;
  NSMutableDictionary<NSNumber*, TsubasaControl*>* _folderChips;
  TsubasaId _dropFolder;
  TsubasaPassView* _chips;  // the spaces to drop into, over the space button
  NSMutableArray<NSView*>* _chipViews;
}

- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _root = root;
  _host = host;
  _items = [NSMutableDictionary dictionary];
  _homes = [NSMutableDictionary dictionary];
  _dockSlots = [NSMutableArray array];
  _folderChips = [NSMutableDictionary dictionary];
  _chipViews = [NSMutableArray array];
  _dropSpace = -1;
  _dockDecor = [NSMutableArray array];
  _tints = [NSMutableArray array];
  _right = [NSMutableArray array];
  _ui = 1;
  _groupR = 11;
  _itemR = 9;
  _targets = [NSMutableArray array];
  _band = [[TsubasaBandView alloc] initWithFrame:NSZeroRect];
  _band.wantsLayer = YES;
  _band.host = host;
  _extPins = [NSMutableArray array];
  [root addSubview:_band];
  _groups = TsubasaMakeGlassGroup();
  _groups.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_band addSubview:_groups];
  NSView* holder = TsubasaGlassContent(_groups);
  _lights = [[TsubasaTrafficLights alloc] initWithFrame:NSMakeRect(0, 0, 52, 12)];
  [_band addSubview:_lights];
  _spaceGlass = TsubasaMakeGlass(kGroupR, NO);
  _dockGlass = TsubasaMakeGlass(kGroupR, NO);
  _rightGlass = TsubasaMakeGlass(kGroupR, NO);
  _mediaGlass = TsubasaMakeGlass(kGroupR, NO);
  _mediaGlass.hidden = YES;
  _agentGlass = TsubasaMakeGlass(kGroupR, NO);
  _agentGlass.hidden = YES;
  _mediaControls = [NSMutableArray array];
  for (NSView* g in @[ _spaceGlass, _dockGlass, _rightGlass, _mediaGlass, _agentGlass ]) {
    [holder addSubview:g];
    // The dark tint: under the group's contents, a little deeper at the bottom.
    NSView* content = TsubasaGlassContent(g);
    content.wantsLayer = YES;
    CAGradientLayer* tint = [CAGradientLayer layer];
    tint.colors = @[
      (id)[NSColor colorWithWhite:0.05 alpha:0.30].CGColor, (id)[NSColor colorWithWhite:0.02 alpha:0.50].CGColor
    ];
    tint.cornerRadius = kGroupR;
    tint.cornerCurve = kCACornerCurveContinuous;
    tint.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"cornerRadius" : NSNull.null};
    [content.layer insertSublayer:tint atIndex:0];
    [_tints addObject:tint];
  }

  _spaceButton = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  _spaceButton.accessibilityRole = NSAccessibilityPopUpButtonRole;
  _spaceButton.cornerRadius = kItemR;
  __weak TsubasaBar* weak = self;
  _spaceButton.action = ^(TsubasaControl* c) {
    [weak togglePopover:1 anchor:c];
  };
  [TsubasaGlassContent(_spaceGlass) addSubview:_spaceButton];
  _mediaRow = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  [TsubasaGlassContent(_mediaGlass) addSubview:_mediaRow];

  _dockClip = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _dockClip.wantsLayer = YES;
  _dockClip.layer.masksToBounds = YES;
  _dockContent = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  [_dockClip addSubview:_dockContent];
  // First in the dock, so the folders' capsules (put at the bottom as they're made) stay under it
  // and the tabs over it.
  _lens = [[TsubasaDockLens alloc] initWithFrame:NSZeroRect];
  _lens.wantsLayer = YES;
  _lens.alphaValue = 0;
  [_dockContent addSubview:_lens];
  [TsubasaGlassContent(_dockGlass) addSubview:_dockClip];
  return self;
}

- (NSView*)view {
  return _band;
}

// --- Building ---

- (TsubasaControl*)iconButton:(NSString*)symbol {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, kItem, kItem)];
  c.cornerRadius = kItemR;
  NSImageView* iv = TsubasaSymbolView(symbol, 13 * _ui, NSFontWeightMedium, NSColor.labelColor);
  iv.frame = NSMakeRect(0, 0, kItem, kItem);
  [c addSubview:iv];
  return c;
}

// The right cluster, made once; its colours follow the look.
- (void)buildRight {
  __weak TsubasaBar* weak = self;
  TsubasaControl* extensions = [self iconButton:@"puzzlepiece.extension"];
  extensions.toolTip = @"Extensions";
  extensions.action = ^(TsubasaControl* c) {
    [weak togglePopover:5 anchor:c];
  };
  _extensionsButton = extensions;
  TsubasaControl* downloads = [self iconButton:@"arrow.down.circle"];
  downloads.toolTip = @"Downloads (⌥⌘L)";
  downloads.action = ^(TsubasaControl* c) {
    [weak togglePopover:4 anchor:c];
  };
  // Links let go on it are sent for.
  downloads.onDrop = ^BOOL(NSPasteboard* board) {
    TsubasaBar* me = weak;
    NSString* links = TsubasaDroppedLinks(board);
    if (!me || !links || !TsubasaDownloadsOn(me->_host)) return NO;
    [me->_host addDownloads:links];
    return YES;
  };
  downloads.menuProvider = ^NSMenu* {
    TsubasaBar* me = weak;
    if (!me || !TsubasaDownloadsOn(me->_host)) return nil;
    NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
    [m addItem:TsubasaMenuItem(@"All downloads", @"arrow.down.circle", ^{ [weak.host showDownloads:0]; })];
    [m addItem:TsubasaMenuItem(@"Add downloads…", @"plus", ^{ [weak.host addDownloads:nil]; })];
    [m addItem:TsubasaMenuItem(@"Downloads settings…", @"gearshape", ^{ [weak.host showSettings:7]; })];
    return m;
  };
  _downloadsButton = downloads;
  // A ring round the icon while something downloads.
  _downloadRing = [CAShapeLayer layer];
  _downloadRing.fillColor = nil;
  _downloadRing.lineWidth = 2;
  _downloadRing.lineCap = kCALineCapRound;
  _downloadRing.strokeEnd = 0;
  _downloadRing.hidden = YES;
  [downloads.layer addSublayer:_downloadRing];
  // An agent at work, in its own capsule: what it's doing, orange when it needs the person, Done.
  // A click brings the chat back (or the agent's page, for an agent run elsewhere).
  _agentButton = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  _agentButton.cornerRadius = kItemR;
  [_agentButton addSubview:TsubasaAgentStarView(round(13 * _ui), NSColor.labelColor)];
  [_agentButton addSubview:TsubasaLabel(@"", TsubasaFont(12 * _ui, NSFontWeightMedium), NSColor.labelColor)];
  [TsubasaGlassContent(_agentGlass) addSubview:_agentButton];
  _agentButton.action = ^(TsubasaControl*) {
    TsubasaBar* me = weak;
    if (me) [me->_host showAgentPage];
  };
  _memoryButton = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  _memoryButton.accessibilityLabel = @"Memory";
  _memoryButton.cornerRadius = kItemR;
  [_memoryButton addSubview:TsubasaSymbolView(@"memorychip", 12 * _ui, NSFontWeightMedium, NSColor.labelColor)];
  [_memoryButton addSubview:TsubasaLabel(@"", TsubasaMono(11 * _ui, NSFontWeightMedium), NSColor.labelColor)];
  _memoryButton.action = ^(TsubasaControl* c) {
    [weak togglePopover:2 anchor:c];
  };
  _searchButton = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  _searchButton.cornerRadius = kItemR;
  _searchButton.action = ^(TsubasaControl*) {
    TsubasaBar* me = weak;
    if (!me) return;
    tsubasa_core_panel_open(me->_host.core, 0);
    [me->_host wake];
  };
  _layoutButton = [self iconButton:@"slider.horizontal.3"];
  _layoutButton.toolTip = @"Layout";
  _layoutButton.action = ^(TsubasaControl* c) {
    [weak togglePopover:3 anchor:c];
  };
  // Update: only while a downloaded update waits for Tsubasa to quit (tsubasa_updates.mm). After an
  // update, What's New in its place: the changelog, as a page beside the one in front.
  _updateButton = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  _updateButton.cornerRadius = kItemR;
  [_updateButton addSubview:TsubasaSymbolView(@"arrow.down.circle.fill", 12 * _ui, NSFontWeightMedium, NSColor.labelColor)];
  [_updateButton addSubview:TsubasaLabel(@"Update", TsubasaFont(12 * _ui, NSFontWeightMedium), NSColor.labelColor)];
  _updateButton.action = ^(TsubasaControl* c) {
    NSString* version = TsubasaUpdateReady();
    if (!version) {
      TsubasaBar* me = weak;
      if (!me) return;
      if (TsubasaCrash()) {
        TsubasaShowCrashReport(c.window, ^(NSString* url) {
          TsubasaBar* bar = weak;
          if (!bar) return;
          tsubasa_core_open(bar->_host.core, url.UTF8String);
          [bar->_host wake];
        });
        return;
      }
      tsubasa_core_open(me->_host.core, TsubasaChangelogURL().UTF8String);
      [me->_host wake];
      TsubasaDismissWhatsNew();
      return;
    }
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem* head = [[NSMenuItem alloc]
        initWithTitle:version.length ? [NSString stringWithFormat:@"Tsubasa %@ is ready", version] : @"A new Tsubasa is ready"
               action:nil
        keyEquivalent:@""];
    head.enabled = NO;
    [menu addItem:head];
    TsubasaSettingsBlockItem* now = [[TsubasaSettingsBlockItem alloc] initWithTitle:@"Restart to Update" action:@selector(fire:) keyEquivalent:@""];
    now.target = now;
    now.block = ^{ TsubasaRestartToUpdate(); };
    [menu addItem:now];
    NSMenuItem* later = [[NSMenuItem alloc] initWithTitle:@"Later: it installs when you quit" action:nil keyEquivalent:@""];
    later.enabled = NO;
    [menu addItem:later];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, -4) inView:c];
  };
  [_right addObjectsFromArray:@[ _updateButton, extensions, downloads, _memoryButton, _searchButton, _layoutButton ]];
  extensions.info = @"extensions";
  downloads.info = @"downloads";
  _memoryButton.info = @"memory";
  _searchButton.info = @"search";
  _layoutButton.info = @"layout";
  for (TsubasaControl* c in _right) {
    [TsubasaGlassContent(_rightGlass) addSubview:c];
    c.menuProvider = ^NSMenu* { return TsubasaBarItemsMenu(); };
  }
  static BOOL observing = NO;
  if (!observing) {
    observing = YES;
    [NSNotificationCenter.defaultCenter addObserverForName:@"TsubasaBarItemsChanged"
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification*) {
                                                  TsubasaBar* me = weak;
                                                  if (!me) return;
                                                  me->_rightKey = nil;
                                                  me->_extSignature = nil;
                                                  [me->_host relist];  // waking alone draws the bar only when something else changed
                                                }];
  }
}

// The agent's capsule in one of its sizes: 0 the star, the agent and what it's doing; 1 the star and
// the agent; 2 the star alone, turning while it works. Sets _agentWidth.
- (CGFloat)agentWidthFor:(int)mode {
  if (!_agentFull) return 0;
  if (mode == 2) return kItem + 4;
  NSAttributedString* t = mode == 0 ? _agentFull : _agentNamed;
  const CGFloat w = std::min<CGFloat>(ceil(t.size.width) + 2, round(260 * _ui));
  return round(28 * _ui) + w + round(11 * _ui) + 4;
}

- (void)placeAgent:(int)mode {
  if (mode == _agentMode || !_agentFull) return;
  _agentMode = mode;
  NSImageView* star = _agentButton.subviews[0];
  NSTextField* label = static_cast<NSTextField*>(_agentButton.subviews[1]);
  const CGFloat sz = round(13 * _ui);
  label.hidden = mode == 2;
  if (mode == 2) {
    star.frame = NSMakeRect(round((kItem - sz) / 2), round((kItem - sz) / 2), sz, sz);
    _agentButton.frame = NSMakeRect(2, 2, kItem, kItem);
    _agentButton.toolTip = [NSString stringWithFormat:@"%@\n%@", _agentFull.string, _agentTip ?: @""];
  } else {
    star.frame = NSMakeRect(round(9 * _ui), round((kItem - sz) / 2), sz, sz);
    _agentButton.toolTip = mode == 0 ? _agentTip : [NSString stringWithFormat:@"%@\n%@", _agentFull.string, _agentTip ?: @""];
    label.attributedStringValue = mode == 0 ? _agentFull : _agentNamed;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    const CGFloat lw = std::min<CGFloat>(TsubasaTextWidth(label), round(260 * _ui)), lh = label.intrinsicContentSize.height;
    label.frame = NSMakeRect(round(28 * _ui), (kItem - lh) / 2, lw, lh);
    _agentButton.frame = NSMakeRect(2, 2, NSMaxX(label.frame) + round(11 * _ui), kItem);
  }
  _agentWidth = _agentButton.frame.size.width + 4;
  // Working: the star breathes; alone in its capsule it turns instead (faster when it needs you).
  star.wantsLayer = YES;
  [star.layer removeAnimationForKey:@"busy"];
  [star.layer removeAnimationForKey:@"turn"];
  if (mode == 2 && (_agentBusy || _agentNeeds) && !_agentDone) {
    const CGFloat c = sz / 2;
    NSMutableArray* turns = [NSMutableArray array];
    for (int i = 0; i <= 12; ++i) {
      CATransform3D t = CATransform3DMakeTranslation(c, c, 0);
      t = CATransform3DRotate(t, -i * M_PI / 6, 0, 0, 1);
      t = CATransform3DTranslate(t, -c, -c, 0);
      [turns addObject:[NSValue valueWithCATransform3D:t]];
    }
    CAKeyframeAnimation* turn = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    turn.values = turns;
    turn.duration = _agentNeeds ? 1.2 : 2.4;
    turn.repeatCount = HUGE_VALF;
    [star.layer addAnimation:turn forKey:@"turn"];
  } else if (_agentBusy || _agentNeeds || _agentDone) {
    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"opacity"];
    a.fromValue = @1;
    a.toValue = _agentDone ? @0.55 : @0.3;
    a.duration = _agentNeeds ? 0.5 : _agentDone ? 1.2 : 0.8;
    a.autoreverses = YES;
    a.repeatCount = HUGE_VALF;
    [star.layer addAnimation:a forKey:@"busy"];
  }
}

- (void)styleRight:(const TsubasaLists&)lists {
  const TsubasaLook& look = lists.look;
  NSMutableString* key = [NSMutableString stringWithFormat:@"%u|%@|%lu", lists.memoryMb, TsubasaLookKey(look),
                                                           static_cast<unsigned long>(_right.count)];
  for (NSDictionary* d in _host.downloads) [key appendFormat:@"|%@:%@:%@:%@:%@", d[@"id"], d[@"state"], d[@"progress"], d[@"held"], d[@"paused"]];
  if (TsubasaDownloadsOn(_host)) {
    double part = 0;
    const NSUInteger air = TsubasaDownloadsInTheAir(&part);
    [key appendFormat:@"|air:%lu:%.0f", (unsigned long)air, part * 50];
  }
  for (NSDictionary* e in _host.extensions) [key appendFormat:@"|%@:%@", e[@"id"], e[@"pinned"]];
  [key appendFormat:@"|update:%@:%d", TsubasaUpdateReady(), TsubasaWhatsNew()];
  [key appendFormat:@"|shows:%@", [[NSUserDefaults.standardUserDefaults arrayForKey:@"TsubasaBarHidden"] componentsJoinedByString:@","]];
  // The chat's agent (its capsule), else one run elsewhere while it works.
  NSDictionary* chat = TsubasaAgentChatCapsule();
  NSDictionary* engine = TsubasaAgentChatShown() || TsubasaAgentChatRunning() || ![_host agentInUseTab] ? nil : _host.agentState;
  [key appendFormat:@"|chat:%@:%@:%@:%@", chat[@"text"], chat[@"busy"], chat[@"needs"], chat[@"done"]];
  [key appendFormat:@"|agent:%@:%@:%@:%@", engine[@"title"], engine[@"busy"], engine[@"needs"], engine[@"name"]];
  if ([key isEqualToString:_rightKey]) return;
  _rightKey = key;
  NSColor* ink = TsubasaFg(look, 0.82);
  for (TsubasaControl* c in _right) {
    c.hoverFill = TsubasaFg(look, 0.10);
    for (NSView* v in c.subviews) {
      if ([v isKindOfClass:NSImageView.class]) static_cast<NSImageView*>(v).contentTintColor = ink;
      if ([v isKindOfClass:NSTextField.class]) static_cast<NSTextField*>(v).textColor = ink;
    }
  }
  // The agent's capsule: ✦ Claude · what it's doing (the star breathes), orange "Needs you", Done.
  _agentWidth = 0;
  if (!chat && !engine) {
    _agentFull = nil;
    _agentNamed = nil;
    _agentMode = -1;
  }
  if (chat || engine) {
    NSImageView* star = _agentButton.subviews[0];
    NSTextField* label = static_cast<NSTextField*>(_agentButton.subviews[1]);
    const BOOL needs = chat ? [chat[@"needs"] boolValue] : [engine[@"needs"] length] > 0;
    const BOOL busy = chat ? [chat[@"busy"] boolValue] : [engine[@"busy"] boolValue];
    NSColor* violet = [NSColor colorWithSRGBRed:0.74 green:0.64 blue:1 alpha:1];
    NSColor* tint = needs ? [NSColor colorWithSRGBRed:1 green:0.64 blue:0.24 alpha:1] : violet;
    NSString* name = chat ? chat[@"name"] : (engine[@"name"] ?: @"Agent");
    NSString* what = chat ? chat[@"text"] : (needs ? @"Needs you" : engine[@"title"]);
    if (what.length > 34) what = [[what substringToIndex:33] stringByAppendingString:@"…"];
    NSMutableAttributedString* text = [[NSMutableAttributedString alloc]
        initWithString:name
            attributes:@{NSFontAttributeName : TsubasaFont(12 * _ui, NSFontWeightSemibold), NSForegroundColorAttributeName : needs ? tint : ink}];
    if (what.length) {
      [text appendAttributedString:[[NSAttributedString alloc]
                                       initWithString:[@"  " stringByAppendingString:what]
                                           attributes:@{NSFontAttributeName : TsubasaFont(12 * _ui, NSFontWeightRegular),
                                                        NSForegroundColorAttributeName : needs ? tint : TsubasaFg(look, 0.6)}]];
    }
    _agentFull = text;
    _agentNamed = [text attributedSubstringFromRange:NSMakeRange(0, name.length)];
    // Done: a check instead of the star (until the chat is opened).
    const BOOL done = [chat[@"done"] boolValue];
    NSColor* teal = [NSColor colorWithSRGBRed:0.3 green:0.9 blue:0.75 alpha:1];
    star.image = done ? [NSImage imageWithSystemSymbolName:@"checkmark.circle.fill" accessibilityDescription:nil] : TsubasaAgentStarImage(round(13 * _ui));
    star.imageScaling = done ? NSImageScaleProportionallyUpOrDown : NSImageScaleNone;
    star.contentTintColor = done ? teal : tint;
    _agentButton.fill = needs ? [tint colorWithAlphaComponent:0.2] : nil;
    _agentButton.hoverFill = TsubasaFg(look, 0.10);
    _agentTip = chat ? @"Your agent's chat (click to open it)" : @"The page your agent is on";
    _agentBusy = busy;
    _agentNeeds = needs;
    _agentDone = done;
    _agentMode = -1;  // laid out again for the room there is
    [self placeAgent:0];
    (void)label;
  }
  // Done or needing the person: the capsule pops (a spring from a little bigger), so it's seen.
  NSString* phase = [chat[@"needs"] boolValue] || [engine[@"needs"] length] ? @"needs" : [chat[@"done"] boolValue] ? @"done" : (chat || engine) ? @"busy" : nil;
  if (phase && ![phase isEqualToString:_agentPhase] && ([phase isEqualToString:@"done"] || [phase isEqualToString:@"needs"])) {
    __weak NSView* glass = _agentGlass;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSView* g = glass;
      if (!g || g.hidden) return;
      g.wantsLayer = YES;
      CASpringAnimation* pop = [CASpringAnimation animationWithKeyPath:@"transform"];
      pop.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(g.layer.bounds.size, 1.28, 0)];
      pop.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
      pop.mass = 1;
      pop.stiffness = 260;
      pop.damping = 11;
      pop.initialVelocity = 4;
      pop.duration = pop.settlingDuration;
      [g.layer addAnimation:pop forKey:@"pop"];
    });
  }
  _agentPhase = phase;
  // Memory: chip + total.
  NSImageView* chip = _memoryButton.subviews[0];
  NSTextField* total = static_cast<NSTextField*>(_memoryButton.subviews[1]);
  total.stringValue = Megabytes(lists.memoryMb);
  const CGFloat tw = TsubasaTextWidth(total);
  chip.frame = NSMakeRect(round(8 * _ui), 0, round(16 * _ui), kItem);
  const CGFloat th = total.intrinsicContentSize.height;
  total.frame = NSMakeRect(kItem, (kItem - th) / 2, tw, th);
  _memoryButton.frame = NSMakeRect(0, 0, kItem + tw + 10, kItem);
  // Search ⌘T.
  for (NSView* v in [_searchButton.subviews copy]) [v removeFromSuperview];
  NSImageView* glass = TsubasaSymbolView(@"magnifyingglass", 12 * _ui, NSFontWeightMedium, ink);
  glass.frame = NSMakeRect(round(9 * _ui), 0, round(14 * _ui), kItem);
  if (TsubasaBarShows(@"searchWords")) {
    NSTextField* label = TsubasaLabel(@"Search", TsubasaFont(12 * _ui, NSFontWeightMedium), ink);
    const CGFloat lh = label.intrinsicContentSize.height;
    label.frame = NSMakeRect(kItem, (kItem - lh) / 2, TsubasaTextWidth(label), lh);
    NSView* caps = TsubasaKeycaps(@"⌘ T", look, round(17 * _ui));
    caps.frameOrigin = NSMakePoint(NSMaxX(label.frame) + 8, (kItem - caps.frame.size.height) / 2);
    for (NSView* v in @[ glass, label, caps ]) [_searchButton addSubview:v];
    _searchButton.frame = NSMakeRect(0, 0, NSMaxX(caps.frame) + 6, kItem);
    _searchButton.toolTip = nil;
  } else {
    glass.frame = NSMakeRect(0, 0, kItem, kItem);
    [_searchButton addSubview:glass];
    _searchButton.frame = NSMakeRect(0, 0, kItem, kItem);
    _searchButton.toolTip = @"Search (⌘T)";
  }
  // Update: a bright green arrow (like the agent's own colours, the same in every theme), the word in
  // the bar's ink, on a tint of the green. What's New: sparkles, in the same green.
  {
    NSColor* green = [NSColor colorWithSRGBRed:0.3 green:0.9 blue:0.55 alpha:1];
    NSImageView* arrow = _updateButton.subviews[0];
    NSTextField* word = static_cast<NSTextField*>(_updateButton.subviews[1]);
    const BOOL ready = TsubasaUpdateReady() != nil, crashed = !ready && TsubasaCrash() != nil;
    if (crashed) green = [NSColor colorWithSRGBRed:1 green:0.62 blue:0.25 alpha:1];
    arrow.image = TsubasaSymbol(ready ? @"arrow.down.circle.fill" : crashed ? @"exclamationmark.triangle.fill" : @"sparkles", 12 * _ui, NSFontWeightMedium);
    word.stringValue = ready ? @"Update" : crashed ? @"Crash Report" : @"What's New";
    _updateButton.toolTip = ready     ? @"An update is ready: your pages come back after the restart"
                            : crashed ? @"Tsubasa quit unexpectedly: see the report, and send it if you like"
                                      : @"Tsubasa was updated: see what changed";
    arrow.contentTintColor = green;
    word.textColor = ink;
    arrow.frame = NSMakeRect(round(8 * _ui), 0, round(16 * _ui), kItem);
    const CGFloat ww = TsubasaTextWidth(word), wh = word.intrinsicContentSize.height;
    word.frame = NSMakeRect(kItem, (kItem - wh) / 2, ww, wh);
    _updateButton.frame = NSMakeRect(0, 0, kItem + ww + 10, kItem);
    _updateButton.fill = [green colorWithAlphaComponent:0.2];
  }
  // What the person chose to show. Downloads shows itself while something downloads; Update only
  // while one waits (or What's New, after one).
  BOOL downloading = NO;
  for (NSDictionary* d in _host.downloads) downloading |= [d[@"state"] intValue] == 0;
  for (TsubasaControl* c in _right) {
    NSString* item = c.info;
    const BOOL shows = c == _updateButton ? TsubasaUpdateReady() != nil || TsubasaCrash() != nil || TsubasaWhatsNew()
                                          : !item || TsubasaBarShows(item) || (c == _downloadsButton && downloading);
    if (c.hidden == shows) c.hidden = !shows;
  }
  // Pinned extensions sit before the puzzle button.
  [self buildExtensionPins:look];
  CGFloat x = 2;
  for (TsubasaControl* c in _extPins) {
    c.hidden = !TsubasaBarShows(@"pins");
    if (c.hidden) continue;
    c.frameOrigin = NSMakePoint(x, 2);
    x += c.frame.size.width + 2;
  }
  for (TsubasaControl* c in _right) {
    if (c.hidden) continue;
    c.frameOrigin = NSMakePoint(x, 2);
    x += c.frame.size.width + 2;
  }
  _rightWidth = x > 2 ? x : 0;  // nothing chosen: no group
  // The downloads ring: overall progress of what's in progress.
  double done = 0, count = 0;
  const BOOL ours = TsubasaDownloadsOn(_host);
  if (ours) {
    double part = 0;
    count = TsubasaDownloadsInTheAir(&part);
    done = std::max(0.05, part) * count;
  }
  for (NSDictionary* d in ours ? @[] : _host.downloads) {
    if ([d[@"state"] intValue] == 0) {
      done += std::max(0.05, [d[@"progress"] doubleValue]);
      count += 1;
    }
  }
  const CGFloat r = kItem / 2 - 3;
  CGPathRef path = CGPathCreateWithEllipseInRect(CGRectMake(kItem / 2 - r, kItem / 2 - r, 2 * r, 2 * r), nullptr);
  _downloadRing.path = path;
  CGPathRelease(path);
  _downloadRing.frame = CGRectMake(0, 0, kItem, kItem);
  _downloadRing.strokeColor = TsubasaColor(look.accent, 1).CGColor;
  _downloadRing.hidden = count == 0;
  _downloadRing.strokeEnd = count ? done / count : 0;
}

- (void)buildExtensionPins:(const TsubasaLook&)look {
  NSMutableString* sig = [NSMutableString string];
  NSArray* exts = _host.extensions;
  for (NSDictionary* e in exts) {
    if ([e[@"pinned"] boolValue]) [sig appendFormat:@"%@|", e[@"id"]];
  }
  [sig appendFormat:@"%.2f", _ui];
  if ([sig isEqualToString:_extSignature ?: @""]) return;
  _extSignature = sig;
  for (TsubasaControl* c in _extPins) [c removeFromSuperview];
  [_extPins removeAllObjects];
  __weak TsubasaBar* weak = self;
  for (NSDictionary* e in exts) {
    if (![e[@"pinned"] boolValue]) continue;
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, kItem, kItem)];
    c.cornerRadius = kItemR;
    c.hoverFill = TsubasaFg(look, 0.10);
    c.toolTip = e[@"name"];
    NSImage* icon = e[@"icon"];
    NSView* iv;
    if (icon) {
      NSImageView* v = [NSImageView imageViewWithImage:icon];
      v.imageScaling = NSImageScaleProportionallyUpOrDown;
      v.frame = NSMakeRect((kItem - 16 * _ui) / 2, (kItem - 16 * _ui) / 2, 16 * _ui, 16 * _ui);
      iv = v;
    } else {
      TsubasaFavicon* f = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect((kItem - 16) / 2, (kItem - 16) / 2, 16, 16)];
      [f setImage:nil letter:[e[@"name"] length] ? [e[@"name"] substringToIndex:1] : @"?" rgb:look.accent];
      iv = f;
    }
    [c addSubview:iv];
    NSString* eid = e[@"id"];
    c.info = eid;
    c.action = ^(TsubasaControl*) {
      [weak.host extension:eid action:0];
    };
    c.menuProvider = ^NSMenu* {
      NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
      NSMenuItem* unpin = [[NSMenuItem alloc] initWithTitle:@"Unpin" action:@selector(fire:) keyEquivalent:@""];
      TsubasaBlockTarget* t = [[TsubasaBlockTarget alloc] init];
      t.block = ^(id) {
        [weak.host extension:eid action:2];
      };
      unpin.target = t;
      unpin.representedObject = t;
      [m addItem:unpin];
      return m;
    };
    [TsubasaGlassContent(_rightGlass) addSubview:c];
    [_extPins addObject:c];
  }
}

// --- Extension popups ---

- (void)showExtensionPopup:(NSView*)view size:(NSSize)size extension:(NSString*)extensionId {
  [self closeExtensionPopup];
  [_popover close];
  // Under its pinned button, or the extensions button it was run from.
  NSView* anchor = _extensionsButton;
  for (TsubasaControl* c in _extPins) {
    if ([c.info isEqual:extensionId]) anchor = c;
  }
  if (!anchor.window || anchor.hiddenOrHasHiddenAncestor) anchor = _rightGlass;
  NSView* box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
  view.frame = box.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [box addSubview:view];
  NSViewController* vc = [[NSViewController alloc] init];
  vc.view = box;
  TsubasaExtensionPopover* p = [[TsubasaExtensionPopover alloc] init];
  p.popover = [[NSPopover alloc] init];
  p.popover.behavior = NSPopoverBehaviorTransient;
  p.popover.animates = YES;
  p.popover.contentViewController = vc;
  p.popover.contentSize = size;
  p.popover.delegate = p;
  __weak TsubasaBar* weak = self;
  p.onClose = ^{
    TsubasaBar* me = weak;
    if (!me) return;
    me->_extPopover = nil;
    [me.host extensionPopupClosed];
  };
  _extPopover = p;
  // Away from the bar: above it at the bottom, below it at the top (the band is flipped).
  [p.popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:_look.bar_top ? NSRectEdgeMaxY : NSRectEdgeMinY];
  [view.window makeFirstResponder:view];
}

- (void)setExtensionPopupSize:(NSSize)size {
  if (_extPopover.popover.shown && !NSEqualSizes(_extPopover.popover.contentSize, size)) {
    _extPopover.popover.contentSize = size;
  }
}

- (void)closeExtensionPopup {
  TsubasaExtensionPopover* p = _extPopover;
  if (!p) return;
  _extPopover = nil;
  p.closingForBrowser = YES;
  [p.popover close];
}

- (void)dismissExtensionPopupForTest {
  [_extPopover.popover performClose:nil];
}

- (NSRect)windowFrameOfExtensionPopup {
  NSWindow* w = _extPopover.popover.contentViewController.view.window;
  return _extPopover.popover.shown && w ? w.frame : NSZeroRect;
}

- (id<TsubasaViewsHost>)host {
  return _host;
}

- (void)showPopover:(int)which {
  // kTsubasaCmdShow's ids → this bar's popovers.
  switch (which) {
    case 2: [self togglePopover:4 anchor:_downloadsButton]; break;
    case 3: [self togglePopover:5 anchor:_extensionsButton]; break;
    case 4: [self togglePopover:1 anchor:_spaceButton]; break;
    case 5: [self togglePopover:2 anchor:_memoryButton]; break;
    case 8: [self togglePopover:6 anchor:_spaceButton]; break;  // the space's theme
    case 9: [self togglePopover:7 anchor:_spaceButton]; break;  // its icon
    case 11: [self togglePopover:8 anchor:_spaceButton]; break;  // a new space's theme (name, icon, colours)
    case 10: [self togglePopover:3 anchor:_layoutButton]; break;  // Layout
  }
}

- (void)rebuild:(const TsubasaLists&)themed {
  // The groups are tinted dark (like ⌘T) so they read over any wallpaper, light or busy:
  // their contents are always light on dark, whatever the space's theme.
  TsubasaLists lists = themed;
  lists.look.dark = 1;
  lists.look.fg = TsubasaRgb{1, 1, 1};
  _look = lists.look;
  const CGFloat ui = lists.look.ui > 0 ? lists.look.ui : 1;
  // The groups' corners: squircles at the chrome's scale, or (concentric window) the window's radius
  // less the margin to its edge, up to where they'd turn into pills; their controls 2 pt further in.
  const CGFloat groupR = lists.look.concentric ? std::clamp<CGFloat>(round(lists.look.window_radius - lists.look.pad), 6, round(13 * ui))
                                               : round(11 * ui);
  const CGFloat itemR = lists.look.concentric ? std::max<CGFloat>(4, groupR - 2) : round(9 * ui);
  if (ui != _ui || groupR != _groupR || itemR != _itemR) {
    // A new scale: the right cluster is made again at it.
    _ui = ui;
    _groupR = groupR;
    _itemR = itemR;
    _spaceButton.cornerRadius = itemR;
    _plusButton.cornerRadius = itemR;
    for (TsubasaControl* c in _extPins) c.cornerRadius = itemR;
    _extSignature = nil;
    _rightKey = nil;  // the new controls need placing, whatever else stayed the same
    for (TsubasaControl* c in _right) [c removeFromSuperview];
    [_right removeAllObjects];
    _built = NO;
    [_agentButton removeFromSuperview];
    for (NSView* g in @[ _spaceGlass, _dockGlass, _rightGlass, _mediaGlass, _agentGlass ]) TsubasaSetGlassRadius(g, kGroupR);
    _mediaKey = nil;
  }
  if (!_built) {
    [self buildRight];
    _built = YES;
  }
  TsubasaSetAppearance(_band, lists.look);
  if (_popover.shown && ![_popover.appearance.name isEqualToString:_band.appearance.name]) {
    _popover.appearance = _band.appearance;
  }
  [self buildSpace:lists];
  [self buildMedia];
  [self buildDock:lists];
  [self styleRight:lists];
  [self layoutIn:_root.bounds look:lists.look];
  // A popover that's up shows the new numbers. Not the theme and icon popovers: they make the
  // changes themselves, and making them again would pull the field or slider out from under the
  // person (a name took one letter, a click did nothing after the first). They close if Tsubasa
  // moves to another space.
  if (_popover.shown && _popoverKind) {
    const BOOL editor = _popoverKind == 6 || _popoverKind == 7 || _popoverKind == 8;
    if (!editor) {
      [self fillPopover:_popoverKind];
    } else if ([self currentSpace] != _popoverSpace) {
      [_popover close];
    }
  }
}

- (void)buildSpace:(const TsubasaLists&)lists {
  const TsubasaLook& look = lists.look;
  uint32_t current = 0;
  for (uint32_t i = 0; i < lists.spaces.size(); ++i) {
    if (lists.spaces[i].current) current = i;
  }
  if (lists.spaces.empty()) return;
  const TsubasaSpaceInfo& s = lists.spaces[current];
  // Another space has something new to check: the first such space (its colour on the dot).
  int unread = -1;
  for (uint32_t i = 0; i < lists.spaces.size(); ++i) {
    if (lists.spaces[i].unread && unread < 0) unread = (int)i;
  }
  NSString* key = [NSString stringWithFormat:@"%@|%u|%.3f,%.3f,%.3f|%u/%zu|%d|%@", Str(s.name), s.icon, s.swatch.r, s.swatch.g,
                                             s.swatch.b, current, lists.spaces.size(), unread, TsubasaLookKey(look)];
  if ([key isEqualToString:_spaceKey]) return;
  _spaceKey = key;
  for (NSView* v in [_spaceButton.subviews copy]) [v removeFromSuperview];
  const CGFloat sw = round(20 * _ui);
  NSView* swatch = [[NSView alloc] initWithFrame:NSMakeRect((kItem - sw) / 2, (kItem - sw) / 2, sw, sw)];
  swatch.wantsLayer = YES;
  swatch.layer.cornerRadius = sw / 2;
  swatch.layer.backgroundColor = TsubasaColor(s.swatch, 1).CGColor;
  NSImageView* icon = TsubasaSymbolView(TsubasaSpaceSymbol(s.icon), 9 * _ui, NSFontWeightBold, NSColor.whiteColor);
  icon.frame = swatch.bounds;
  [swatch addSubview:icon];
  NSTextField* name = TsubasaLabel(Str(s.name), TsubasaFont(12.5 * _ui, NSFontWeightSemibold), TsubasaFg(look, 0.9));
  NSImageView* chevron = TsubasaSymbolView(@"chevron.up.chevron.down", 9 * _ui, NSFontWeightSemibold, TsubasaFg(look, 0.55));
  CGFloat x = kItem + 2;
  {
    const CGFloat lh = name.intrinsicContentSize.height;
    name.frame = NSMakeRect(x, (kItem - lh) / 2, std::min<CGFloat>(TsubasaTextWidth(name), 140), lh);
    x = NSMaxX(name.frame) + 6;
  }
  chevron.frame = NSMakeRect(x - 2, 0, round(12 * _ui), kItem);
  x += round(14 * _ui);
  for (NSView* v in @[ swatch, name, chevron ]) [_spaceButton addSubview:v];
  // Quiet: a small dot in that space's colour on the swatch's shoulder, rimmed so it reads on it.
  if (unread >= 0) {
    const CGFloat d = round(7 * _ui);
    NSView* dot = [[NSView alloc] initWithFrame:NSMakeRect(NSMaxX(swatch.frame) - d + 1.5, NSMinY(swatch.frame) - 1.5, d, d)];
    dot.wantsLayer = YES;
    dot.layer.cornerRadius = d / 2;
    dot.layer.backgroundColor = TsubasaColor(lists.spaces[unread].swatch, 1).CGColor;
    dot.layer.borderWidth = 1.5;
    dot.layer.borderColor = [NSColor colorWithWhite:look.dark ? 0.1 : 1 alpha:0.9].CGColor;
    [_spaceButton addSubview:dot];
    _spaceButton.toolTip = [NSString stringWithFormat:@"Something new in %@", Str(lists.spaces[unread].name)];
  } else {
    _spaceButton.toolTip = nil;
  }
  _spaceButton.frame = NSMakeRect(2, 2, x, kItem);
  _spaceButton.hoverFill = TsubasaFg(look, 0.10);
  _spaceWidth = x + 4;
}

// --- The player ---

- (TsubasaControl*)mediaButton:(NSString*)symbol action:(void (^)(void))action {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, round(24 * _ui), kItem)];
  c.cornerRadius = kItemR;
  c.hoverFill = TsubasaFg(_look, 0.12);
  NSImageView* iv = TsubasaSymbolView(symbol, 11 * _ui, NSFontWeightSemibold, TsubasaFg(_look, 0.9));
  iv.frame = c.bounds;
  [c addSubview:iv];
  c.action = ^(TsubasaControl*) {
    action();
  };
  return c;
}

// One player in `row`: the page's picture, what plays and where, then play/pause and next. Clicking
// it goes to the page; right-clicking mutes or unmutes it. Returns its width.
- (CGFloat)fillPlayer:(TsubasaPassView*)row media:(NSDictionary<NSString*, id>*)m more:(NSUInteger)more {
  for (NSView* v in [row.subviews copy]) [v removeFromSuperview];
  const TsubasaLook& look = _look;
  const TsubasaTab tab = [m[@"tab"] unsignedLongLongValue];
  id<TsubasaViewsHost> host = _host;
  __weak id<TsubasaViewsHost> weakHost = host;
  __weak TsubasaBar* weak = self;
  NSString* (^text)(NSString*) = ^NSString*(NSString* key) {
    return [m[key] isKindOfClass:NSString.class] ? m[key] : @"";
  };
  const BOOL playing = [m[@"playing"] boolValue], muted = [m[@"muted"] boolValue];
  const uint32_t actions = [m[@"actions"] unsignedIntValue];

  TsubasaPlayerItem* page = [[TsubasaPlayerItem alloc] initWithFrame:NSZeroRect];
  page.cornerRadius = kItemR;
  page.hoverFill = TsubasaFg(look, 0.10);
  // The picture: the media's artwork, else the page's icon, else a note.
  const CGFloat art = round(22 * _ui);
  NSView* picture = [[NSView alloc] initWithFrame:NSMakeRect(3, (kItem - art) / 2, art, art)];
  picture.wantsLayer = YES;
  picture.layer.cornerRadius = round(5 * _ui);
  picture.layer.cornerCurve = kCACornerCurveContinuous;
  picture.layer.masksToBounds = YES;
  NSImage* artwork = [m[@"artwork"] isKindOfClass:NSImage.class] ? m[@"artwork"] : nil;
  NSImage* favicon = artwork ? nil : [host faviconForTab:tab];
  if (artwork || favicon) {
    NSImageView* iv = [NSImageView imageViewWithImage:artwork ?: favicon];
    iv.imageScaling = artwork ? NSImageScaleProportionallyUpOrDown : NSImageScaleProportionallyDown;
    const CGFloat inset = artwork ? 0 : round(4 * _ui);
    iv.frame = NSInsetRect(picture.bounds, inset, inset);
    if (!artwork) picture.layer.backgroundColor = TsubasaFg(look, 0.12).CGColor;
    [picture addSubview:iv];
  } else {
    picture.layer.backgroundColor = TsubasaFg(look, 0.12).CGColor;
    NSImageView* note = TsubasaSymbolView(@"music.note", 11 * _ui, NSFontWeightSemibold, TsubasaFg(look, 0.8));
    note.frame = picture.bounds;
    [picture addSubview:note];
  }
  [page addSubview:picture];
  // What plays, and who sings it (or the site, when the page doesn't say).
  NSString* subtitle = text(@"artist").length ? text(@"artist") : text(@"source");
  NSTextField* title = TsubasaLabel(text(@"title"), TsubasaFont(12 * _ui, NSFontWeightSemibold), TsubasaFg(look, 0.92));
  title.lineBreakMode = NSLineBreakByTruncatingTail;
  NSTextField* sub = TsubasaLabel(subtitle, TsubasaFont(10.5 * _ui, NSFontWeightMedium), TsubasaFg(look, 0.55));
  sub.lineBreakMode = NSLineBreakByTruncatingTail;
  const CGFloat tx = NSMaxX(picture.frame) + round(7 * _ui), maxW = round((_playerCompact ? 72 : 150) * _ui);
  const CGFloat th = title.intrinsicContentSize.height, sh = sub.intrinsicContentSize.height;
  const CGFloat tw = std::min(TsubasaTextWidth(title), maxW), sw = std::min(TsubasaTextWidth(sub), maxW);
  if (subtitle.length) {
    const CGFloat top = round((kItem - th - sh + 2) / 2);
    title.frame = NSMakeRect(tx, top, tw, th);
    sub.frame = NSMakeRect(tx, top + th - 2, sw, sh);
    [page addSubview:sub];
  } else {
    title.frame = NSMakeRect(tx, (kItem - th) / 2, tw, th);
  }
  [page addSubview:title];
  CGFloat x = tx + std::max(tw, subtitle.length ? sw : 0) + round(6 * _ui);
  if (muted) {
    NSImageView* mute = TsubasaSymbolView(@"speaker.slash.fill", 9.5 * _ui, NSFontWeightSemibold, TsubasaFg(look, 0.6));
    mute.frame = NSMakeRect(x, 0, round(14 * _ui), kItem);
    [page addSubview:mute];
    x += round(16 * _ui);
  }
  if (more) {
    NSTextField* count = TsubasaLabel([NSString stringWithFormat:@"+%lu", static_cast<unsigned long>(more)],
                                      TsubasaMono(10 * _ui, NSFontWeightSemibold), TsubasaFg(look, 0.55));
    const CGFloat ch = count.intrinsicContentSize.height;
    count.frame = NSMakeRect(x, (kItem - ch) / 2, TsubasaTextWidth(count), ch);
    [page addSubview:count];
    x = NSMaxX(count.frame) + round(6 * _ui);
  }
  page.frame = NSMakeRect(2, 2, x, kItem);
  page.toolTip = [NSString stringWithFormat:@"%@%@\nClick: go to the page · Right-click: %@", text(@"title"),
                                            subtitle.length ? [@" — " stringByAppendingString:subtitle] : @"",
                                            muted ? @"unmute" : @"mute"];
  page.action = ^(TsubasaControl*) {
    id<TsubasaViewsHost> h = weakHost;
    if (!h) return;
    tsubasa_core_go(h.core, tab);  // in whichever space it is
    [h wake];
  };
  page.onRightClick = ^{
    // After the event: the pill is made again with the new state.
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakHost media:tab action:5];
    });
  };
  [row addSubview:page];
  // No buttons here: the card that grows out of the pill on hover has them. Paused, the picture
  // dims; playing, notes float up out of it (the bar's note emitter, placed in layoutIn).
  picture.alphaValue = playing ? 1 : 0.55;
  if (!playing) {
    NSImageView* paused = TsubasaSymbolView(@"pause.fill", 8 * _ui, NSFontWeightBold, NSColor.whiteColor);
    paused.frame = picture.frame;
    [page addSubview:paused];
  }
  _mediaPlaying = playing;
  _mediaArt = picture.frame;
  const CGFloat end = NSMaxX(page.frame);
  for (NSView* v in row.subviews) {
    if (![v isKindOfClass:TsubasaControl.class]) continue;
    TsubasaControl* c = (TsubasaControl*)v;
    c.onHover = ^(TsubasaControl*, BOOL hovered) {
      [weak mediaHovered:hovered];
    };
    [_mediaControls addObject:c];
  }
  return end + round(4 * _ui);
}

- (void)buildMedia {
  NSArray<NSDictionary<NSString*, id>*>* media = _host.media;
  NSMutableString* key = [NSMutableString stringWithString:TsubasaLookKey(_look)];
  for (NSDictionary* m in media) {
    [key appendFormat:@"|%@:%@:%@:%@:%@:%@:%p:%p", m[@"tab"], m[@"title"], m[@"artist"], m[@"playing"], m[@"muted"],
                      m[@"actions"], m[@"artwork"], [_host faviconForTab:[m[@"tab"] unsignedLongLongValue]]];
  }
  if ([key isEqualToString:_mediaKey]) return;
  _mediaKey = key;
  [_mediaControls removeAllObjects];
  if (!media.count) {
    for (NSView* v in [_mediaRow.subviews copy]) [v removeFromSuperview];
    _mediaWidth = 0;
    [self hideFan];
    return;
  }
  _mediaWidth = [self fillPlayer:_mediaRow media:media[0] more:media.count - 1];
  if (_mediaFan && !_mediaFan.hidden) [self showFan];
}

// Notes floating up out of the player's picture while it plays (away from the bar, over the page):
// one at a time, now and then two close together, at uneven gaps, each drifting a little sideways
// as it rises and fades.
- (void)placeNotes:(BOOL)player {
  const BOOL on = player && _mediaPlaying && !_mediaGlass.hidden;
  _notesOn = on;
  if (on && !_notesRunning) {
    _notesRunning = YES;
    [self nextNote:0.25];
  }
}

- (void)nextNote:(double)after {
  __weak TsubasaBar* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaBar* me = weak;
    if (!me) return;
    if (!me->_notesOn) {
      me->_notesRunning = NO;
      return;
    }
    [me releaseNote];
    if (arc4random_uniform(100) < 30) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.18 + arc4random_uniform(20) / 100.0) * NSEC_PER_SEC)),
                     dispatch_get_main_queue(), ^{
                       TsubasaBar* again = weak;
                       if (again && again->_notesOn) [again releaseNote];
                     });
    }
    [me nextNote:0.75 + arc4random_uniform(90) / 100.0];
  });
}

- (void)releaseNote {
  static NSArray* images = nil;
  if (!images) {
    NSMutableArray* list = [NSMutableArray array];
    for (NSString* name in @[ @"music.note", @"music.quarternote.3", @"music.note.list" ]) {
      NSImage* sym = TsubasaSymbol(name, 22, NSFontWeightBold);
      if (!sym) continue;
      NSImage* white = [NSImage imageWithSize:sym.size
                                      flipped:NO
                               drawingHandler:^BOOL(NSRect r) {
                                 [sym drawInRect:r];
                                 [NSColor.whiteColor set];
                                 NSRectFillUsingOperation(r, NSCompositingOperationSourceAtop);
                                 return YES;
                               }];
      [list addObject:(__bridge id)[white CGImageForProposedRect:nullptr context:nil hints:nil]];
    }
    images = list;
  }
  if (!images.count || !_band.layer) return;
  // In the bar's own coordinates: up on screen is away from a bottom bar (down from a top one).
  const NSRect art = [_mediaRow convertRect:_mediaArt toView:_band];
  const BOOL awayIsUp = !_look.bar_top;
  const CGFloat rise = 70 + arc4random_uniform(40);
  const CGFloat dir = (awayIsUp == !_band.isFlipped) ? 1 : -1;  // view y for "away"
  const CGFloat drift = (static_cast<CGFloat>(arc4random_uniform(2)) * 2 - 1) * (6 + arc4random_uniform(14));
  const NSPoint start = NSMakePoint(NSMidX(art) + (static_cast<CGFloat>(arc4random_uniform(13)) - 6), NSMidY(art));
  const NSPoint mid = NSMakePoint(start.x + drift * 0.9, start.y + dir * rise * 0.5);
  const NSPoint end = NSMakePoint(start.x + drift * 0.3, start.y + dir * rise);
  const CGPoint s0 = [_band convertPointToLayer:start], s1 = [_band convertPointToLayer:mid], s2 = [_band convertPointToLayer:end];

  CALayer* note = [CALayer layer];
  note.contents = images[arc4random_uniform(static_cast<uint32_t>(images.count))];
  note.contentsGravity = kCAGravityResizeAspect;
  const CGFloat size = 11 + arc4random_uniform(5);
  note.bounds = CGRectMake(0, 0, size, size);
  note.position = s2;
  note.opacity = 0;
  note.zPosition = 50;
  note.shadowColor = NSColor.blackColor.CGColor;
  note.shadowOpacity = 0.3;
  note.shadowRadius = 2;
  note.shadowOffset = CGSizeZero;
  [_band.layer addSublayer:note];

  const double life = 2.2 + arc4random_uniform(80) / 100.0;
  CGMutablePathRef path = CGPathCreateMutable();
  CGPathMoveToPoint(path, nullptr, s0.x, s0.y);
  CGPathAddQuadCurveToPoint(path, nullptr, s1.x, s1.y, s2.x, s2.y);
  CAKeyframeAnimation* move = [CAKeyframeAnimation animationWithKeyPath:@"position"];
  move.path = path;
  move.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.6 :0.4 :1];
  CGPathRelease(path);
  CAKeyframeAnimation* fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
  fade.values = @[ @0, @0.92, @0.8, @0 ];
  fade.keyTimes = @[ @0, @0.15, @0.6, @1 ];
  CAKeyframeAnimation* grow = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
  const CGFloat tilt = (static_cast<CGFloat>(arc4random_uniform(40)) - 20) * M_PI / 180;
  grow.values = @[
    [NSValue valueWithCATransform3D:CATransform3DMakeScale(0.6, 0.6, 1)],
    [NSValue valueWithCATransform3D:CATransform3DRotate(CATransform3DMakeScale(1.05, 1.05, 1), tilt * 0.5, 0, 0, 1)],
    [NSValue valueWithCATransform3D:CATransform3DRotate(CATransform3DMakeScale(0.95, 0.95, 1), tilt, 0, 0, 1)],
  ];
  grow.keyTimes = @[ @0, @0.3, @1 ];
  CAAnimationGroup* g = [CAAnimationGroup animation];
  g.animations = @[ move, fade, grow ];
  g.duration = life;
  [CATransaction begin];
  [CATransaction setCompletionBlock:^{
    [note removeFromSuperlayer];
  }];
  [note addAnimation:g forKey:@"float"];
  [CATransaction commit];
}

// The pointer came onto or left the player, its card or a fanned-out one: the card grows out of
// the pill (and the other players fan out beyond it), and folds back a moment after the pointer
// has left them all.
- (void)mediaHovered:(BOOL)hovered {
  if (hovered) {
    if (_host.media.count && (!_mediaFan || _mediaFan.hidden || _fanClosing)) [self showFan];
    return;
  }
  __weak TsubasaBar* weak = self;
  // Folds back almost at once (a moment only to cross from the pill or card to a fanned-out player).
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaBar* me = weak;
    if (!me) return;
    if (me->_mediaCard.hovered || me->_mediaVolume.highlighted) return;
    if (NSEvent.pressedMouseButtons & 1) {
      // Dragging the volume past the card's edge: wait for the button to come up.
      [me mediaHovered:NO];
      return;
    }
    for (TsubasaControl* c in me->_mediaControls) {
      if (c.hovered) return;
    }
    [me foldFan];
  });
}

// The card: the pill grown away from the bar. Next to the bar, what plays (as the pill shows it,
// bigger); beyond it, back, play/pause, forward and the volume. Returns its frame.
- (NSRect)buildCard:(NSDictionary<NSString*, id>*)m anchor:(NSRect)anchor {
  const TsubasaLook& look = _look;
  const TsubasaTab tab = [m[@"tab"] unsignedLongLongValue];
  id<TsubasaViewsHost> host = _host;
  __weak id<TsubasaViewsHost> weakHost = host;
  __weak TsubasaBar* weak = self;
  NSString* (^text)(NSString*) = ^NSString*(NSString* key) {
    return [m[key] isKindOfClass:NSString.class] ? m[key] : @"";
  };
  const BOOL playing = [m[@"playing"] boolValue], muted = [m[@"muted"] boolValue];
  const uint32_t actions = [m[@"actions"] unsignedIntValue];
  const CGFloat ui = _ui, pad = round(8 * ui), infoH = round(44 * ui), controlsH = round(36 * ui);
  const CGFloat W = std::max(anchor.size.width, round(300 * ui)), H = pad + infoH + round(2 * ui) + controlsH + pad;
  // Grows away from the bar, from the pill's edge on the bar's side.
  const NSRect frame = _look.bar_top ? NSMakeRect(NSMinX(anchor), NSMinY(anchor), W, H)
                                     : NSMakeRect(NSMinX(anchor), NSMaxY(anchor) - H, W, H);
  const CGFloat infoY = _look.bar_top ? pad : H - pad - infoH;
  const CGFloat controlsY = _look.bar_top ? pad + infoH + round(2 * ui) : pad;

  if (!_mediaCard) {
    _mediaCard = [[TsubasaHoverBox alloc] initWithFrame:NSZeroRect];
    _mediaCard.onHover = ^(BOOL hovered) {
      [weak mediaHovered:hovered];
    };
  }
  _mediaTargets = [NSMutableArray array];
  for (NSView* v in [_mediaCard.subviews copy]) [v removeFromSuperview];
  _mediaCard.frame = frame;
  NSView* glass = TsubasaMakeGlass(round(16 * ui), YES);
  glass.frame = _mediaCard.bounds;
  NSView* content = TsubasaGlassContent(glass);
  content.wantsLayer = YES;
  content.layer.backgroundColor = [NSColor colorWithWhite:0.03 alpha:0.5].CGColor;
  content.layer.cornerRadius = round(16 * ui);
  content.layer.cornerCurve = kCACornerCurveContinuous;
  [_mediaCard addSubview:glass];

  // What plays: click goes to the page, right-click mutes it.
  TsubasaPlayerItem* info = [[TsubasaPlayerItem alloc] initWithFrame:NSMakeRect(round(4 * ui), infoY, W - round(8 * ui), infoH)];
  info.cornerRadius = round(12 * ui);
  info.hoverFill = TsubasaFg(look, 0.08);
  info.action = ^(TsubasaControl*) {
    id<TsubasaViewsHost> h = weakHost;
    if (!h) return;
    tsubasa_core_go(h.core, tab);  // in whichever space it is
    [h wake];
  };
  info.onRightClick = ^{
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakHost media:tab action:5];
    });
  };
  const CGFloat art = round(36 * ui);
  NSView* picture = [[NSView alloc] initWithFrame:NSMakeRect(round(4 * ui), (infoH - art) / 2, art, art)];
  picture.wantsLayer = YES;
  picture.layer.cornerRadius = round(8 * ui);
  picture.layer.cornerCurve = kCACornerCurveContinuous;
  picture.layer.masksToBounds = YES;
  picture.layer.backgroundColor = TsubasaFg(look, 0.12).CGColor;
  NSImage* artwork = [m[@"artwork"] isKindOfClass:NSImage.class] ? m[@"artwork"] : nil;
  NSImage* favicon = artwork ? nil : [host faviconForTab:tab];
  if (artwork || favicon) {
    NSImageView* iv = [NSImageView imageViewWithImage:artwork ?: favicon];
    iv.imageScaling = artwork ? NSImageScaleProportionallyUpOrDown : NSImageScaleProportionallyDown;
    iv.frame = NSInsetRect(picture.bounds, artwork ? 0 : round(8 * ui), artwork ? 0 : round(8 * ui));
    [picture addSubview:iv];
  } else {
    NSImageView* note = TsubasaSymbolView(@"music.note", 15 * ui, NSFontWeightSemibold, TsubasaFg(look, 0.8));
    note.frame = picture.bounds;
    [picture addSubview:note];
  }
  [info addSubview:picture];
  NSString* subtitle = text(@"artist").length ? text(@"artist") : text(@"source");
  NSTextField* title = TsubasaLabel(text(@"title"), TsubasaFont(13 * ui, NSFontWeightSemibold), TsubasaFg(look, 0.95));
  title.lineBreakMode = NSLineBreakByTruncatingTail;
  NSTextField* sub = TsubasaLabel(subtitle, TsubasaFont(11.5 * ui, NSFontWeightMedium), TsubasaFg(look, 0.6));
  sub.lineBreakMode = NSLineBreakByTruncatingTail;
  const CGFloat tx = NSMaxX(picture.frame) + round(10 * ui), tw = info.frame.size.width - tx - round(8 * ui);
  const CGFloat th = title.intrinsicContentSize.height, sh = sub.intrinsicContentSize.height;
  const CGFloat top = round((infoH - th - (subtitle.length ? sh - 1 : 0)) / 2);
  title.frame = NSMakeRect(tx, top, tw, th);
  sub.frame = NSMakeRect(tx, top + th - 1, tw, sh);
  [info addSubview:title];
  if (subtitle.length) [info addSubview:sub];
  [_mediaCard addSubview:info];

  // Back and forward: tracks when the page has them, else 10 s skips; play/pause between.
  TsubasaControl* (^button)(NSString*, CGFloat, CGFloat, uint32_t, NSString*) =
      ^TsubasaControl*(NSString* symbol, CGFloat size, CGFloat x, uint32_t action, NSString* tip) {
        TsubasaBar* me = weak;
        const CGFloat w = round(size * ui);
        TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(x, controlsY + (controlsH - w) / 2, w, w)];
        c.cornerRadius = round(w * 0.32);
        c.hoverFill = TsubasaFg(look, 0.12);
        NSImageView* iv = TsubasaSymbolView(symbol, (size > 34 ? 17 : 13.5) * ui, NSFontWeightSemibold, TsubasaFg(look, 0.95));
        iv.frame = c.bounds;
        [c addSubview:iv];
        c.toolTip = tip;
        c.action = ^(TsubasaControl*) {
          [weakHost media:tab action:action];
        };
        c.onHover = ^(TsubasaControl*, BOOL hovered) {
          [weak mediaHovered:hovered];
        };
        if (me) [me->_mediaControls addObject:c];
        return c;
      };
  CGFloat x = round(8 * ui);
  NSString* backSymbol = (actions & 8) ? @"backward.fill" : @"gobackward.10";
  TsubasaControl* back = button(backSymbol, 32, x, (actions & 8) ? 4 : 6, (actions & 8) ? @"Previous" : @"Back 10 seconds");
  back.enabled = (actions & (8 | 16)) != 0;
  if (!back.enabled) back.alphaValue = 0.35;
  x = NSMaxX(back.frame) + round(4 * ui);
  const uint32_t want = playing ? 2 : 1;
  TsubasaControl* toggle = button(playing ? @"pause.fill" : @"play.fill", 38, x, want, playing ? @"Pause" : @"Play");
  toggle.enabled = !actions || (actions & want);
  x = NSMaxX(toggle.frame) + round(4 * ui);
  TsubasaControl* forward = button((actions & 4) ? @"forward.fill" : @"goforward.10", 32, x,
                                   (actions & 4) ? 3 : 7, (actions & 4) ? @"Next" : @"Forward 10 seconds");
  forward.enabled = (actions & (4 | 32)) != 0;
  if (!forward.enabled) forward.alphaValue = 0.35;
  for (TsubasaControl* c in @[ back, toggle, forward ]) [_mediaCard addSubview:c];

  // The volume: the speaker mutes, the slider sets the page's own volume.
  const CGFloat sliderW = round(96 * ui), right = W - round(12 * ui);
  TsubasaControl* speaker = button(muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill", 28,
                                   right - sliderW - round(32 * ui), 5, muted ? @"Unmute" : @"Mute");
  [_mediaCard addSubview:speaker];
  TsubasaBlockTarget* target = [[TsubasaBlockTarget alloc] init];
  target.block = ^(NSSlider* sender) {
    [weakHost media:tab volume:sender.doubleValue];
  };
  [_mediaTargets addObject:target];
  const double volume = [m[@"volume"] isKindOfClass:NSNumber.class] ? [m[@"volume"] doubleValue] : 1;
  _mediaVolume = [NSSlider sliderWithValue:volume minValue:0 maxValue:1 target:target action:@selector(fire:)];
  _mediaVolume.controlSize = NSControlSizeSmall;
  _mediaVolume.continuous = YES;
  _mediaVolume.enabled = !muted;
  const CGFloat sh2 = _mediaVolume.intrinsicContentSize.height;
  _mediaVolume.frame = NSMakeRect(right - sliderW, controlsY + (controlsH - sh2) / 2, sliderW, sh2);
  [_mediaCard addSubview:_mediaVolume];
  return frame;
}

- (void)showFan {
  NSArray<NSDictionary<NSString*, id>*>* media = _host.media;
  NSView* root = _root;
  if (!media.count || !root) {
    [self hideFan];
    return;
  }
  if (!_mediaFan) {
    _mediaFan = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _mediaFan.wantsLayer = YES;
  }
  if (_mediaFan.superview != root) [root addSubview:_mediaFan positioned:NSWindowAbove relativeTo:nil];
  _mediaFan.appearance = _band.appearance;
  _mediaFan.frame = root.bounds;
  // The card again only when what it shows changed (not for the volume: the slider may be in use).
  NSDictionary* top = media[0];
  NSString* key = [NSString stringWithFormat:@"%@|%@|%@:%@:%@:%@:%@:%@:%p|%lu", TsubasaLookKey(_look), @(_look.bar_top),
                                             top[@"tab"], top[@"title"], top[@"artist"], top[@"playing"], top[@"muted"],
                                             top[@"actions"], top[@"artwork"], static_cast<unsigned long>(media.count)];
  const NSRect anchor = [_mediaGlass convertRect:_mediaGlass.bounds toView:root];
  NSMutableArray* own = [NSMutableArray array];
  for (TsubasaControl* c in _mediaControls) {
    if ([c isDescendantOf:_mediaRow]) [own addObject:c];
  }
  if (![key isEqualToString:_cardKey] || _mediaCard.superview != _mediaFan) {
    _cardKey = key;
    for (NSView* v in [_mediaFan.subviews copy]) [v removeFromSuperview];
    [_mediaControls setArray:own];
    const NSRect card = [self buildCard:top anchor:anchor];
    [_mediaFan addSubview:_mediaCard];
    // The other players, beyond the card.
    const CGFloat gap = round(6 * _ui);
    for (NSUInteger i = 1; i < media.count; ++i) {
      NSView* glass = TsubasaMakeGlass(kGroupR, YES);
      TsubasaPassView* row = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
      const CGFloat w = [self fillPlayer:row media:media[i] more:0];
      const CGFloat step = (kGroupH + gap) * (i - 1) + gap;
      const CGFloat y = _look.bar_top ? NSMaxY(card) + step : NSMinY(card) - step - kGroupH;
      glass.frame = NSMakeRect(NSMinX(card), y, w, kGroupH);
      row.frame = NSMakeRect(0, 0, w, kGroupH);
      NSView* content = TsubasaGlassContent(glass);
      content.wantsLayer = YES;
      content.layer.backgroundColor = [NSColor colorWithWhite:0.03 alpha:0.5].CGColor;
      content.layer.cornerRadius = kGroupR;
      content.layer.cornerCurve = kCACornerCurveContinuous;
      [content addSubview:row];
      [_mediaFan addSubview:glass];
    }
  } else if (_mediaVolume && !_mediaVolume.highlighted) {
    const double volume = [top[@"volume"] isKindOfClass:NSNumber.class] ? [top[@"volume"] doubleValue] : 1;
    if (fabs(_mediaVolume.doubleValue - volume) > 0.001) _mediaVolume.doubleValue = volume;
  }
  if (_mediaFan.hidden || _fanClosing) {
    _fanEpoch++;
    _fanClosing = NO;
    _mediaFan.hidden = NO;
    _mediaFan.alphaValue = 1;
    [self morphCard:YES anchor:anchor];
  }
}

// The card grows out of the pill: its outline springs from the pill's shape to its own while what's
// in it fades in, and the other players fade in after; folding back runs the other way.
- (void)morphCard:(BOOL)open anchor:(NSRect)anchor {
  if (!_mediaCard || _mediaCard.superview != _mediaFan) return;
  CALayer* l = _mediaCard.layer;
  if (!l) return;
  const NSRect pillRect = [_mediaCard convertRect:anchor fromView:_mediaFan];
  const CGRect from = [_mediaCard convertRectToLayer:pillRect];
  const CGRect to = [_mediaCard convertRectToLayer:_mediaCard.bounds];
  const BOOL reduce = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  CGPathRef pill = CGPathCreateWithRoundedRect(from, std::min<CGFloat>(kGroupR, from.size.height / 2), std::min<CGFloat>(kGroupR, from.size.height / 2), nullptr);
  CGPathRef card = CGPathCreateWithRoundedRect(to, round(16 * _ui), round(16 * _ui), nullptr);
  CAShapeLayer* mask = [l.mask isKindOfClass:CAShapeLayer.class] ? static_cast<CAShapeLayer*>(l.mask) : [CAShapeLayer layer];
  mask.frame = l.bounds;
  CGPathRef now = mask.presentationLayer ? mask.presentationLayer.path : nullptr;
  CABasicAnimation* m;
  if (open) {
    // A spring without overshoot (critically damped): it settles into the card's outline.
    CASpringAnimation* spring = [CASpringAnimation animationWithKeyPath:@"path"];
    spring.stiffness = 320;
    spring.damping = 2 * std::sqrt(320.0);
    spring.duration = spring.settlingDuration;
    m = spring;
  } else {
    m = [CABasicAnimation animationWithKeyPath:@"path"];
    m.duration = 0.2;
    m.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.4 :0 :0.2 :1];
  }
  m.fromValue = (__bridge id)(now ?: (open ? pill : card));
  m.toValue = (__bridge id)(open ? card : pill);
  if (reduce) m.duration = 0.01;
  mask.path = open ? card : pill;
  [mask addAnimation:m forKey:@"morph"];
  l.mask = mask;
  // What's in it: in a beat after the outline starts opening; out at once when folding.
  // What's on the card (its title row, buttons, volume): everything over its glass.
  NSView* glass = _mediaCard.subviews.firstObject;
  NSMutableArray<NSView*>* parts = [NSMutableArray array];
  for (NSView* v in _mediaCard.subviews) {
    if (v != glass) [parts addObject:v];
  }
  NSMutableArray<NSView*>* others = [NSMutableArray array];
  for (NSView* v in _mediaFan.subviews) {
    if (v != _mediaCard) [others addObject:v];
  }
  if (open) {
    // Whole once it has settled: no mask left to clip a rebuilt card.
    const NSUInteger epoch = _fanEpoch;
    __weak TsubasaBar* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((m.duration + 0.05) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      TsubasaBar* me = weak;
      if (!me || me->_fanEpoch != epoch || me->_fanClosing) return;
      me->_mediaCard.layer.mask = nil;
    });
    for (NSView* v in parts) v.alphaValue = 0;
    for (NSView* v in others) v.alphaValue = 0;
    // Its contents once the outline is most of the way open (never clipped by a pill-sized one).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.13 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (self->_fanEpoch != epoch || self->_fanClosing) return;
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.16;
        for (NSView* v in parts) v.animator.alphaValue = 1;
      }];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.14 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.2;
        for (NSView* v in others) v.animator.alphaValue = 1;
      }];
    });
  } else {
    // Folding: its contents go at once, so only the outline shrinks back into the pill.
    for (NSView* v in parts) v.alphaValue = 0;
    for (NSView* v in others) v.alphaValue = 0;
  }
  CGPathRelease(pill);
  CGPathRelease(card);
}

// Leaving: back to the pill at once (a quick fade; a show meanwhile keeps it).
- (void)foldFan {
  if (!_mediaFan || _mediaFan.hidden || _fanClosing) return;
  _fanClosing = YES;
  const NSUInteger epoch = ++_fanEpoch;
  __weak TsubasaBar* weak = self;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.1;
        self->_mediaFan.animator.alphaValue = 0;
      }
      completionHandler:^{
        TsubasaBar* me = weak;
        if (!me || me->_fanEpoch != epoch) return;
        [me hideFan];
      }];
  // In case the completion comes early or never (it did once elsewhere): hide on time anyway.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaBar* me = weak;
    if (!me || me->_fanEpoch != epoch) return;
    [me hideFan];
  });
}

- (void)hideFan {
  _fanClosing = NO;
  _mediaCard.layer.mask = nil;
  if (!_mediaFan || _mediaFan.hidden) return;
  NSMutableArray* own = [NSMutableArray array];
  for (TsubasaControl* c in _mediaControls) {
    if ([c isDescendantOf:_mediaRow]) [own addObject:c];
  }
  [_mediaControls setArray:own];
  _mediaFan.hidden = YES;
  _cardKey = nil;
  for (NSView* v in [_mediaFan.subviews copy]) [v removeFromSuperview];
}

- (void)buildDock:(const TsubasaLists&)lists {
  const TsubasaLook& look = lists.look;
  id<TsubasaViewsHost> host = _host;
  std::unordered_map<TsubasaId, TsubasaRgb> foldRgb;
  std::unordered_map<TsubasaId, std::pair<NSString*, BOOL>> foldName;  // name, collapsed
  for (const TsubasaFoldInfo& f : lists.folds) {
    foldRgb[f.id] = f.rgb;
    foldName[f.id] = {Str(f.name), f.collapsed != 0};
  }
  // Folders whose every page is asleep: they dim like asleep tabs.
  std::unordered_map<TsubasaId, BOOL> foldAsleep;
  for (const TsubasaPageInfo& p : lists.pages) {
    if (!p.folder || (p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini))) continue;
    const BOOL asleep = (p.flags & kTsubasaPageAsleep) != 0;
    auto it = foldAsleep.find(p.folder);
    foldAsleep[p.folder] = it == foldAsleep.end() ? asleep : (it->second && asleep);
  }
  __weak TsubasaBar* weakSelf = self;
  const TsubasaTab agentTab = [host agentInUseTab];
  for (NSView* v in _dockDecor) [v removeFromSuperview];
  [_dockDecor removeAllObjects];
  [_dockSlots removeAllObjects];
  [_folderChips removeAllObjects];

  NSMutableSet<NSNumber*>* live = [NSMutableSet set];
  CGFloat x = 2;
  TsubasaId run = 0;
  CGFloat runStart = 0;
  BOOL wasPinned = NO;
  auto closeRun = [&](CGFloat end) -> bool {
    if (!run) return false;
    NSView* capsule = [[NSView alloc] initWithFrame:NSMakeRect(runStart, 2, end - runStart, kItem)];
    capsule.wantsLayer = YES;
    capsule.layer.cornerRadius = kItemR;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    // Open: its pages sit in the folder's colour. Closed: a quiet outline round its label, so it
    // doesn't read as the page in front (and dimmer still when every page in it is asleep).
    const BOOL folded = foldName[run].second;
    capsule.layer.backgroundColor = TsubasaColor(foldRgb[run], folded ? 0.08 : 0.3).CGColor;
    capsule.layer.borderWidth = 1;
    capsule.layer.borderColor = TsubasaColor(foldRgb[run], folded ? 0.3 : 0.65).CGColor;
    capsule.alphaValue = foldAsleep[run] ? 0.5 : 1;
    [_dockContent addSubview:capsule positioned:NSWindowBelow relativeTo:nil];
    [_dockDecor addObject:capsule];
    run = 0;
    return true;
  };
  NSMutableArray<TsubasaDockItem*>* appeared = [NSMutableArray array];
  std::vector<std::pair<TsubasaDockItem*, NSRect>> moves;
  // What each tab shows for its title, and (Settings › Layout › Tab titles) how much of it the tabs
  // not in front get: the most that lets every tab fit beside the others, in steps; when even the
  // smallest step doesn't fit, the tabs furthest from the one in front fold to their icons one by
  // one, so the titles near it stay. The page in front always shows its title; the full one is
  // every tab's tooltip.
  const BOOL titles = look.tab_titles != 0, ai = look.ai_tab_titles != 0;
  std::unordered_map<TsubasaId, NSString*> shown;
  std::unordered_map<TsubasaId, CGFloat> capOf;  // a tab not in front: its title's room (0: its icon alone)
  {
    __weak id<TsubasaViewsHost> weakHost = host;
    dispatch_block_t changed = ^{
      [weakHost relist];
    };
    NSDictionary* attrs = @{NSFontAttributeName : TsubasaFont(12 * _ui, NSFontWeightMedium)};
    std::vector<CGFloat> widths;  // the tabs not in front: their titles' widths
    std::vector<TsubasaId> ids;   // … whose they are
    std::vector<int> places;      // … and where they are in the bar
    int place = 0, front = -1;
    // The same widths the tabs get below (their titles' TsubasaTextWidth is 4 over the text's own,
    // the row starts 2 in, and pinned pages end with a separator): planned narrower than drawn, the
    // last tab was cut off at the dock's edge instead of folding.
    CGFloat fixed = 2;
    TsubasaId lastFolder = 0;
    BOOL lastPinned = NO;
    for (const TsubasaPageInfo& p : lists.pages) {
      if (p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini)) continue;
      const BOOL pinnedPage = (p.flags & kTsubasaPagePinned) != 0;
      if (lastPinned && !pinnedPage) fixed += 8;
      lastPinned = pinnedPage;
      if (p.folder != lastFolder && p.folder && foldName.count(p.folder)) fixed += round(120 * _ui);  // its label
      lastFolder = p.folder;
      if (p.folder && foldName.count(p.folder) && foldName[p.folder].second) continue;
      NSString* full = Str(p.title);
      if (!full.length) full = Str(p.domain);
      if (!full.length) full = @"New page";
      NSString* text = full;
      // A name the person gave the page stays as they wrote it.
      char own[8];
      if ((titles || ai) && tsubasa_core_page_own_title(host.core, p.id, own, sizeof own) != 1) {
        NSString* url = nil;
        char u[2048];
        if (ai && tsubasa_core_page_url(host.core, p.id, u, sizeof u)) url = @(u);
        text = TsubasaTabTitle(full, Str(p.domain), url ?: @"", ai, 24, changed);
      }
      shown[p.id] = text;
      const BOOL inFront = (p.flags & kTsubasaPageFocused) != 0;
      fixed += kItem + 2;
      const CGFloat tw = ceil([text sizeWithAttributes:attrs].width) + 4;
      if (inFront) {
        fixed += 12 + std::min<CGFloat>(150, tw) + ((p.flags & kTsubasaPagePinAway) ? round(12 * _ui) : 0);
        front = place;
      } else {
        widths.push_back(tw);
        ids.push_back(p.id);
        places.push_back(place);
      }
      ++place;
    }
    if (titles && !widths.empty()) {
      const CGFloat room = _dockRoom > 0 ? _dockRoom : CGFLOAT_MAX;
      auto cost = [&](size_t i, CGFloat c) { return 4 + std::min<CGFloat>(c, widths[i]) + 8; };
      BOOL fits = NO;
      for (CGFloat step : {130.0, 104.0, 80.0, 56.0}) {
        const CGFloat c = round(step * _ui);
        CGFloat need = fixed;
        for (size_t i = 0; i < widths.size(); ++i) need += cost(i, c);
        if (need <= room) {
          for (TsubasaId id : ids) capOf[id] = c;
          fits = YES;
          break;
        }
      }
      if (!fits) {
        // The furthest from the one in front fold first (on the right before the left at the same
        // distance), until the rest fit with titles of 80.
        const CGFloat c = round(80 * _ui);
        CGFloat need = fixed;
        for (size_t i = 0; i < widths.size(); ++i) need += cost(i, c);
        std::vector<size_t> order(widths.size());
        for (size_t i = 0; i < order.size(); ++i) order[i] = i;
        const int at = front >= 0 ? front : 0;
        std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
          const int da = std::abs(places[a] - at), db = std::abs(places[b] - at);
          return da != db ? da > db : places[a] > places[b];
        });
        for (size_t i = 0; i < widths.size(); ++i) capOf[ids[i]] = c;
        for (size_t i : order) {
          if (need <= room) break;
          need -= cost(i, c);  // its title's room and padding go; the icon stays in `fixed`
          capOf[ids[i]] = 0;
        }
      }
    }
    _dockRoomUsed = _dockRoom;
  }
  for (const TsubasaPageInfo& p : lists.pages) {
    if (p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini)) continue;
    const BOOL pinned = (p.flags & kTsubasaPagePinned) != 0;
    if (wasPinned && !pinned) {
      closeRun(x);
      NSView* sep = [[NSView alloc] initWithFrame:NSMakeRect(x + 3, 8, 1, kGroupH - 16)];
      sep.wantsLayer = YES;
      sep.layer.backgroundColor = TsubasaFg(look, 0.18).CGColor;
      [_dockContent addSubview:sep];
      [_dockDecor addObject:sep];
      x += 8;
    }
    wasPinned = pinned;
    if (p.folder != run) {
      // A gap after a folder's capsule, so the next folder's outline doesn't touch it.
      if (closeRun(x)) x += 2;
      if (p.folder && foldRgb.count(p.folder)) {
        run = p.folder;
        runStart = x;
        x += 2;
        // The folder's label leads its pages: its colour, its name; a click folds it, a right-click
        // renames it.
        const TsubasaId fid = p.folder;
        TsubasaControl* chip = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
        chip.cornerRadius = kItemR;
        chip.hoverFill = TsubasaColor(foldRgb[fid], 0.3);
        const auto& [fname, folded] = foldName[fid];
        NSImageView* icon = TsubasaSymbolView(folded ? @"folder.fill" : @"folder", 11 * _ui, NSFontWeightSemibold, TsubasaColor(foldRgb[fid], 1));
        icon.frame = NSMakeRect(round(6 * _ui), 0, round(16 * _ui), kItem);
        // Closed, the name is in the bar's own colour (only the icon keeps the folder's).
        NSTextField* label = TsubasaLabel(fname, TsubasaFont(11.5 * _ui, folded ? NSFontWeightMedium : NSFontWeightSemibold),
                                          folded ? TsubasaFg(look, 0.72) : TsubasaColor(foldRgb[fid], 1));
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        const CGFloat lw = std::min<CGFloat>(TsubasaTextWidth(label), round(90 * _ui)), lh = label.intrinsicContentSize.height;
        label.frame = NSMakeRect(round(25 * _ui), (kItem - lh) / 2, lw, lh);
        [chip addSubview:icon];
        [chip addSubview:label];
        chip.frame = NSMakeRect(x, 2, round(25 * _ui) + lw + round(7 * _ui), kItem);
        chip.toolTip = [NSString stringWithFormat:@"%@ — click to %@, right-click for more", fname, folded ? @"open" : @"fold"];
        chip.action = ^(TsubasaControl*) {
          TsubasaBar* me = weakSelf;
          if (!me) return;
          tsubasa_core_toggle_folder(me->_host.core, fid);
          [me->_host wake];
        };
        __weak TsubasaControl* weakChip = chip;
        chip.menuProvider = ^NSMenu* {
          TsubasaBar* me = weakSelf;
          return me ? TsubasaFolderMenu(me->_host, fid, weakChip) : nil;
        };
        chip.info = @(fid);
        chip.alphaValue = foldAsleep[fid] ? 0.5 : 1;
        [_dockContent addSubview:chip];
        [_dockDecor addObject:chip];
        [_dockSlots addObject:chip];
        _folderChips[@(fid)] = chip;
        x = NSMaxX(chip.frame) + 2;
      }
    }
    // A closed folder is its label alone: its pages' tabs show again when it opens.
    if (p.folder && foldName.count(p.folder) && foldName[p.folder].second) continue;
    NSNumber* key = @(p.id);
    [live addObject:key];
    TsubasaDockItem* item = _items[key];
    if (!item) {
      item = [[TsubasaDockItem alloc] initWithFrame:NSZeroRect];
      item.tab = p.id;
      __weak id<TsubasaViewsHost> weakHost = host;
      const TsubasaTab tab = p.id;
      __weak TsubasaBar* weakBar = self;
      item.action = ^(TsubasaControl*) {
        TsubasaBar* bar = weakBar;
        const NSEventModifierFlags mods = NSApp.currentEvent.modifierFlags;
        // ⌘-click picks a page (or lets it go), ⇧-click picks the run from the last one picked.
        if (bar && (mods & (NSEventModifierFlagCommand | NSEventModifierFlagShift))) {
          [bar pick:tab range:(mods & NSEventModifierFlagShift) != 0];
          return;
        }
        if (bar && bar->_picked.count) [bar clearPicked];
        tsubasa_core_focus(weakHost.core, tab);
        [weakHost wake];
      };
      item.onDouble = ^{
        [weakHost renameTab:tab];
      };
      item.onClose = ^{
        id<TsubasaViewsHost> h = weakHost;
        if (!h) return;
        tsubasa_core_page(h.core, tab, 3);
        [h wake];
      };
      item.menuProvider = ^NSMenu* {
        id<TsubasaViewsHost> h = weakHost;
        TsubasaBar* bar = weakBar;
        if (h && bar && bar->_picked.count > 1 && [bar->_picked containsObject:@(tab)]) {
          return TsubasaPagesMenu(h, [bar pickedInOrder], ^{ [weakBar clearPicked]; });
        }
        return h ? TsubasaPageMenu(h, tab) : nil;
      };
      item.onDrag = ^(id dragged, int phase, NSPoint at) {
        [weakBar dockItem:dragged drag:phase at:at];
      };
      item.onHover = ^(TsubasaControl* c, BOOL hovered) {
        TsubasaBar* bar = weakBar;
        if (!bar || !bar.onItemHover) return;
        bar.onItemHover(tab, [c convertRect:c.bounds toView:bar->_root], hovered);
      };
      _items[key] = item;
      [_dockContent addSubview:item];
      [appeared addObject:item];
    }
    const BOOL focused = (p.flags & kTsubasaPageFocused) != 0;
    item.developer = (p.flags & kTsubasaPageDeveloper) != 0;
    item.agent = p.id == agentTab;
    item.picked = [_picked containsObject:@(p.id)];
    {
      int watch = 0;
      if (p.url && !strncmp(p.url, "http", 4)) {
        for (NSDictionary* wt in TsubasaWatchesOn(@(p.url))) {
          if ([wt[@"state"] isEqualToString:@"fired"]) watch = 2;
          else if (!watch && [wt[@"state"] isEqualToString:@"watching"]) watch = 1;
        }
      }
      item.watch = watch;
    }
    NSString* title = Str(p.title);
    if (!title.length) title = Str(p.domain);
    if (!title.length) title = @"New page";
    NSString* text = shown.count(p.id) ? shown[p.id] : title;
    NSImage* fav = [host faviconForTab:p.id];
    const BOOL pinAway = focused && (p.flags & kTsubasaPagePinAway) != 0;
    if (!item.onPinBack) {
      __weak id<TsubasaViewsHost> weakHost = host;
      const TsubasaTab tab = p.id;
      item.onPinBack = ^{
        id<TsubasaViewsHost> h = weakHost;
        if (!h) return;
        tsubasa_core_back_to_pin(h.core, tab);
        [h wake];
      };
    }
    // Settings › Layout › Tab titles: the pages not in front show theirs too, as long as `cap`.
    const CGFloat cap = !focused && capOf.count(p.id) ? capOf[p.id] : 0;
    const BOOL titled = focused || cap > 0;
    NSString* itemKey = [NSString stringWithFormat:@"%@|%@|%.0f|%d|%d|%d|%p|%s|%.3f,%.3f,%.3f|%@", title, text, focused ? 0 : cap, focused, pinAway,
                                               (p.flags & kTsubasaPageAsleep) != 0, fav, p.fav_letter ?: "", p.fav_rgb.r,
                                               p.fav_rgb.g, p.fav_rgb.b, TsubasaLookKey(look)];
    item.radius = kItemR;
    if (![itemKey isEqualToString:item.key]) {
      const BOOL cameToFront = focused && !item.focused && item.key && item.title.hidden;
      item.key = itemKey;
      item.ui = _ui;
      item.title.stringValue = text;
      item.title.textColor = TsubasaFg(look, focused ? 0.9 : 0.72);
      item.focused = focused;
      item.title.hidden = !titled;
      item.toolTip = title;
      item.accessibilityLabel = (p.flags & kTsubasaPageAsleep) ? [title stringByAppendingString:@", asleep"] : title;
      item.accessibilityValue = @(focused);
      [item.favicon setImage:fav letter:Str(p.fav_letter) rgb:p.fav_rgb];
      item.alphaValue = (p.flags & kTsubasaPageAsleep) ? 0.5 : 1;
      // The page in front is marked by the lens under it (aimLens), not a fill of its own.
      item.fill = nil;
      item.hoverFill = TsubasaFg(look, focused ? 0.06 : 0.10);
      if (cameToFront) {
        // Its title shows as the lens arrives and the tab opens to it.
        NSTextField* t = item.title;
        t.alphaValue = 0;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
          ctx.duration = 0.22;
          ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
          t.animator.alphaValue = 1;
        }];
      } else if (titled) {
        item.title.alphaValue = 1;
      }
      [item setCloseGlyph:TsubasaFg(look, 0.8)
                    hover:TsubasaFg(look, 0.18)
                    badge:look.dark ? [NSColor colorWithWhite:0.22 alpha:1] : [NSColor colorWithWhite:0.98 alpha:1]];
      item.pinAway = pinAway;
      if (pinAway) {
        for (NSView* v in item.subviews) {
          if ([v isKindOfClass:TsubasaControl.class]) ((TsubasaControl*)v).hoverFill = TsubasaFg(look, 0.14);
          if (v != item.title && [v isKindOfClass:NSTextField.class]) ((NSTextField*)v).textColor = TsubasaFg(look, 0.45);
        }
      }
      item.width = focused ? kItem + 6 + (pinAway ? [item slashWidth] : 0) + std::min<CGFloat>(150, TsubasaTextWidth(item.title)) + 6
                   : titled ? kItem + 4 + std::min<CGFloat>(cap, TsubasaTextWidth(item.title)) + 8
                            : kItem;
    }
    // Being renamed: room for the name being typed.
    const CGFloat w = p.id == _renameTab ? std::max<CGFloat>(item.width, kItem + round(190 * _ui)) : item.width;
    moves.push_back({item, NSMakeRect(x, 2, w, kItem)});
    [_dockSlots addObject:item];
    x += w + 2;
  }
  closeRun(x);
  // + at the end of the tabs: a new page (⌘T).
  if (!_plusButton) {
    _plusButton = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    _plusButton.cornerRadius = kItemR;
    _plusButton.toolTip = @"New page (⌘T)";
    _plusButton.action = ^(TsubasaControl*) {
      TsubasaBar* me = weakSelf;
      if (!me) return;
      tsubasa_core_panel_open(me->_host.core, 0);
      [me->_host wake];
    };
    // Outside the tabs' scrolling clip: always at the dock's right end (layoutIn places it).
    [TsubasaGlassContent(_dockGlass) addSubview:_plusButton];
  }
  {
    NSString* plusKey = TsubasaLookKey(look);
    if (![_plusButton.info isEqual:plusKey]) {
      _plusButton.info = plusKey;
      [_plusButton.subviews.firstObject removeFromSuperview];
      NSImageView* plus = TsubasaSymbolView(@"plus", 12 * _ui, NSFontWeightSemibold, TsubasaFg(look, 0.7));
      [_plusButton addSubview:plus];
      _plusButton.hoverFill = TsubasaFg(look, 0.10);
    }
    _plusButton.frameSize = NSMakeSize(kItem, kItem);
    _plusButton.subviews.firstObject.frame = _plusButton.bounds;
    _tabsWidth = x;
    x += kItem + 4;
  }
  for (NSNumber* t in [_picked copy]) {
    if (![live containsObject:t]) [_picked removeObject:t];
  }
  if (_pickGlass && !_picked.count) [self hidePickBar];
  _dockOrder.clear();
  [_homes removeAllObjects];
  for (auto& [item, frame] : moves) {
    _dockOrder.push_back(item.tab);
    _homes[@(item.tab)] = [NSValue valueWithRect:frame];
  }
  for (NSNumber* key in [_items.allKeys copy]) {
    if (![live containsObject:key]) {
      [_items[key] removeFromSuperview];
      [_items removeObjectForKey:key];
    }
  }
  // The + keeps the dock even without pages.
  _dockWidth = std::max<CGFloat>(x, kItem + 4);
  // While a page is dragged the drag places the items (the new homes apply at the drop). A drag
  // whose mouse-up never came (its tab went from under it, or something else took the release) is
  // over: left on, it froze every tab where it was, titles changing inside the old places, a wide
  // gap where a long title had been and new tabs never placed.
  if (_dragTab && (NSEvent.pressedMouseButtons & 1) && _items[@(_dragTab)]) {
    [self hideDecorForDrag];
    return;
  }
  if (_dragTab) [self endStaleDrag];
  // Items slide to their new places; new ones fade in where they land. Those scrolled out of sight,
  // before and after, are just put there: with a hundred tabs, sliding them all was a frame's work.
  const CGFloat seen0 = -NSMinX(_dockContent.frame) - 300, seen1 = -NSMinX(_dockContent.frame) + _dockClip.bounds.size.width + 300;
  auto unseen = [&](NSRect f) { return NSMaxX(f) < seen0 || NSMinX(f) > seen1; };
  if (_dockClip.bounds.size.width > 0) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0;
      for (auto& [item, frame] : moves) {
        if (!NSEqualRects(item.frame, frame) && !NSIsEmptyRect(item.frame) && unseen(item.frame) && unseen(frame)) item.animator.frame = frame;
      }
    }];
  }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.24;
    ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.25 :1];
    for (auto& [item, frame] : moves) {
      if ([appeared containsObject:item] || NSIsEmptyRect(item.frame)) {
        item.frame = frame;
      } else if (!NSEqualRects(item.frame, frame)) {
        item.animator.frame = frame;
      }
    }
  }];
  for (TsubasaDockItem* item in appeared) {
    const CGFloat a = item.alphaValue;
    item.alphaValue = 0;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.2;
      item.animator.alphaValue = a;
    }];
  }
  [self aimLens];
}

// --- The lens under the page in front ---

// Points the lens at the page in front's tab (or fades it when that page has none: it's in Peek,
// the mini window or a closed folder) and lets it glide there.
- (void)aimLens {
  TsubasaTab front = 0;
  for (NSNumber* key in _items) {
    if (_items[key].focused) front = key.unsignedLongLongValue;
  }
  // Lit from above: brighter at its top, a hairline rim, a little shadow under it.
  CAGradientLayer* g = static_cast<CAGradientLayer*>(_lens.layer);
  if (![g isKindOfClass:CAGradientLayer.class]) return;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  g.colors = @[ (id)[NSColor colorWithWhite:1 alpha:0.25].CGColor, (id)[NSColor colorWithWhite:1 alpha:0.14].CGColor ];
  // The view is flipped: its layer's unit square runs top to bottom.
  g.startPoint = CGPointMake(0.5, g.geometryFlipped ? 1 : 0);
  g.endPoint = CGPointMake(0.5, g.geometryFlipped ? 0 : 1);
  g.cornerRadius = kItemR;
  g.cornerCurve = kCACornerCurveContinuous;
  g.borderWidth = 0.5;
  g.borderColor = [NSColor colorWithWhite:1 alpha:0.22].CGColor;
  g.shadowColor = NSColor.blackColor.CGColor;
  g.shadowOpacity = 0.3;
  g.shadowRadius = 1.5;
  g.shadowOffset = CGSizeMake(0, -0.5);
  [CATransaction commit];
  TsubasaDockItem* item = front ? _items[@(front)] : nil;
  if (!item) {
    if (_lensTab) {
      _lensTab = 0;
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.15;
        self->_lens.animator.alphaValue = 0;
      }];
    }
    _lensPlaced = NO;
    return;
  }
  const NSRect to = [_homes[@(front)] rectValue];
  if (!_lensPlaced || NSIsEmptyRect(_lens.frame)) {
    // Nothing to glide from: it shows where the tab is.
    _lensPlaced = YES;
    _lensTab = front;
    const NSRect at = NSIsEmptyRect(item.frame) ? to : item.frame;
    _lensL = NSMinX(at);
    _lensR = NSMaxX(at);
    _lensVL = _lensVR = 0;
    _lensDir = 0;
    _lens.frame = at;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.18;
      self->_lens.animator.alphaValue = 1;
    }];
  } else if (front != _lensTab) {
    _lensTab = front;
    const CGFloat from = (_lensL + _lensR) / 2, mid = NSMidX(to);
    _lensDir = std::abs(mid - from) < 1 ? 0 : (mid > from ? 1 : -1);
    if (_lens.alphaValue < 1) _lens.animator.alphaValue = 1;
  }
  [self kickLens];
}

// Runs the lens's frames until it settles (the link holds the bar meanwhile, and goes after).
- (void)kickLens {
  if (!_lensTab || _lensLink) return;
  _lensLast = 0;
  _lensLink = [_dockContent displayLinkWithTarget:self selector:@selector(lensTick:)];
  [_lensLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stopLens {
  [_lensLink invalidate];
  _lensLink = nil;
}

// One frame of the lens: each edge springs toward its tab's edge as the tab is on screen now (it
// may be growing to show its title, or dragged). The edge ahead is quicker and a little bouncy,
// the one behind slower, so the lens stretches toward the next tab, then gathers itself into it,
// flattening a touch while it's stretched.
- (void)lensTick:(CADisplayLink*)link {
  TsubasaDockItem* item = _lensTab ? _items[@(_lensTab)] : nil;
  if (!item || item.superview != _dockContent) {
    [self stopLens];
    return;
  }
  const CFTimeInterval now = link.targetTimestamp;
  const CGFloat dt = _lensLast > 0 ? std::clamp<CGFloat>(now - _lensLast, 0, 1.0 / 30) : 1.0 / 60;
  _lensLast = now;
  CALayer* shown = item.layer.presentationLayer ?: item.layer;
  const NSRect f = _dragTab == _lensTab ? item.frame : NSMakeRect(shown.frame.origin.x, item.frame.origin.y, shown.frame.size.width, item.frame.size.height);
  const CGFloat tl = NSMinX(f), tr = NSMaxX(f);
  // Response (seconds) and damping ratio: ahead 0.26 s / 0.72, behind 0.4 s / 0.9.
  auto spring = [](CGFloat& x, CGFloat& v, CGFloat target, CGFloat response, CGFloat zeta, CGFloat dt) {
    const CGFloat k = std::pow(2 * M_PI / response, 2), c = 4 * M_PI * zeta / response;
    const int steps = 4;
    for (int i = 0; i < steps; ++i) {
      const CGFloat h = dt / steps;
      v += (k * (target - x) - c * v) * h;
      x += v * h;
    }
  };
  const BOOL leftLeads = _lensDir < 0, rightLeads = _lensDir > 0;
  spring(_lensL, _lensVL, tl, leftLeads || !_lensDir ? 0.26 : 0.4, leftLeads || !_lensDir ? 0.72 : 0.9, dt);
  spring(_lensR, _lensVR, tr, rightLeads || !_lensDir ? 0.26 : 0.4, rightLeads || !_lensDir ? 0.72 : 0.9, dt);
  if (_lensR - _lensL < 4) _lensR = _lensL + 4;
  const CGFloat stretch = std::max<CGFloat>(0, (_lensR - _lensL) - (tr - tl));
  const CGFloat squash = std::min<CGFloat>(2.5, stretch * 0.025);
  const NSRect at = NSMakeRect(_lensL, NSMinY(f) + squash, _lensR - _lensL, f.size.height - 2 * squash);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  if (!NSEqualRects(_lens.frame, at)) _lens.frame = at;
  [CATransaction commit];
  const BOOL still = std::abs(_lensL - tl) < 0.25 && std::abs(_lensR - tr) < 0.25 && std::abs(_lensVL) < 2 && std::abs(_lensVR) < 2;
  const BOOL itemMoving = item.layer.animationKeys.count > 0 || _dragTab != 0;
  if (still && !itemMoving) {
    _lensL = tl;
    _lensR = tr;
    _lensVL = _lensVR = 0;
    _lensDir = 0;
    _lens.frame = f;
    [self stopLens];
  }
}

// Where the lens is (window coordinates; tests). NSZeroRect when it isn't showing.
- (NSRect)windowFrameOfLens {
  if (!_lensTab || _lens.alphaValue <= 0) return NSZeroRect;
  return [_lens convertRect:_lens.bounds toView:nil];
}

// --- Picking several pages (⌘/⇧-click) ---

- (NSArray<NSNumber*>*)pickedInOrder {
  NSMutableArray* out = [NSMutableArray array];
  for (TsubasaTab t : _dockOrder) {
    if ([_picked containsObject:@(t)]) [out addObject:@(t)];
  }
  return out;
}

- (void)pick:(TsubasaTab)tab range:(BOOL)range {
  if (!_picked) _picked = [NSMutableOrderedSet orderedSet];
  // The first ⌘-click also picks the page in front, so "this one and that one" just works.
  if (!_picked.count) {
    for (NSNumber* key in _items) {
      TsubasaDockItem* item = _items[key];
      if (item.focused && key.unsignedLongLongValue != tab && !range) [_picked addObject:key];
      if (item.focused && range) _pickAnchor = key.unsignedLongLongValue;
    }
  }
  if (range && _pickAnchor) {
    auto a = std::find(_dockOrder.begin(), _dockOrder.end(), _pickAnchor);
    auto b = std::find(_dockOrder.begin(), _dockOrder.end(), tab);
    if (a != _dockOrder.end() && b != _dockOrder.end()) {
      if (a > b) std::swap(a, b);
      for (auto it = a; it <= b; ++it) [_picked addObject:@(*it)];
    }
  } else if ([_picked containsObject:@(tab)]) {
    [_picked removeObject:@(tab)];
  } else {
    [_picked addObject:@(tab)];
  }
  if (!range) _pickAnchor = tab;
  for (NSNumber* key in _items) _items[key].picked = [_picked containsObject:key];
  _picked.count ? [self showPickBar] : [self hidePickBar];
}

- (BOOL)clearPicked {
  if (!_picked.count) return NO;
  [_picked removeAllObjects];
  _pickAnchor = 0;
  for (NSNumber* key in _items) _items[key].picked = NO;
  [self hidePickBar];
  return YES;
}

// A glass bar over the tabs while pages are picked: how many, and what to do with them all.
- (void)showPickBar {
  NSView* root = _root;
  if (!root) return;
  [_pickGlass removeFromSuperview];
  const CGFloat ui = _ui, h = round(36 * ui), pad = round(6 * ui);
  NSView* glass = TsubasaMakeGlass(h / 2, YES);
  TsubasaShadeGlass(glass, h / 2);
  NSView* content = TsubasaGlassContent(glass);
  const TsubasaLook look = TsubasaGlassLook(_look);
  const NSUInteger n = _picked.count;
  NSTextField* count = TsubasaLabel([NSString stringWithFormat:@"%lu picked", (unsigned long)n], TsubasaFont(12 * ui, NSFontWeightSemibold), TsubasaFg(look, 0.9));
  const CGFloat ch = count.intrinsicContentSize.height;
  CGFloat x = round(14 * ui);
  count.frame = NSMakeRect(x, (h - ch) / 2, TsubasaTextWidth(count) + 2, ch);
  [content addSubview:count];
  x = NSMaxX(count.frame) + round(8 * ui);
  __weak TsubasaBar* weak = self;
  struct Act {
    NSString* symbol;
    NSString* title;
    int what;
  };
  const Act acts[] = {{@"folder.badge.plus", @"Folder", 0}, {@"moon.zzz", @"Sleep", 1}, {@"archivebox", @"Archive", 2},
                      {@"square.stack", @"Move", 4}, {@"xmark", @"Close", 3}};
  for (const Act& a : acts) {
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    c.cornerRadius = round(10 * ui);
    c.hoverFill = TsubasaFg(look, 0.12);
    NSImageView* icon = TsubasaSymbolView(a.symbol, 11.5 * ui, NSFontWeightSemibold, a.what == 3 ? [NSColor colorWithSRGBRed:1 green:0.55 blue:0.5 alpha:1] : TsubasaFg(look, 0.85));
    NSTextField* label = TsubasaLabel(a.title, TsubasaFont(12 * ui, NSFontWeightMedium), TsubasaFg(look, 0.85));
    const CGFloat lw = TsubasaTextWidth(label) + 2, lh = label.intrinsicContentSize.height, bh = h - 2 * pad;
    icon.frame = NSMakeRect(round(8 * ui), 0, round(16 * ui), bh);
    label.frame = NSMakeRect(round(28 * ui), (bh - lh) / 2, lw, lh);
    [c addSubview:icon];
    [c addSubview:label];
    c.frame = NSMakeRect(x, pad, round(28 * ui) + lw + round(9 * ui), bh);
    const int what = a.what;
    c.toolTip = what == 4 ? @"Move them to another space" : nil;
    c.action = ^(TsubasaControl* control) {
      TsubasaBar* me = weak;
      if (!me) return;
      NSArray* tabs = [me pickedInOrder];
      if (what == 4) {
        NSMenu* menu = TsubasaSpacesMenu(me->_host, ^(uint32_t space) {
          TsubasaBar* me2 = weak;
          if (!me2) return;
          TsubasaPagesDo(me2->_host, tabs, 4, space);
          [me2 clearPicked];
        });
        if (menu.numberOfItems) [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(control.bounds) + 4) inView:control];
        return;
      } else {
        TsubasaPagesDo(me->_host, tabs, what, 0);
      }
      [me clearPicked];
    };
    [content addSubview:c];
    x = NSMaxX(c.frame) + 2;
  }
  TsubasaControl* done = [[TsubasaControl alloc] initWithFrame:NSMakeRect(x + round(4 * ui), pad, h - 2 * pad, h - 2 * pad)];
  done.cornerRadius = (h - 2 * pad) / 2;
  done.hoverFill = TsubasaFg(look, 0.12);
  done.toolTip = @"Let them go (esc)";
  NSImageView* xmark = TsubasaSymbolView(@"xmark.circle.fill", 13 * ui, NSFontWeightSemibold, TsubasaFg(look, 0.5));
  xmark.frame = done.bounds;
  [done addSubview:xmark];
  done.action = ^(TsubasaControl*) { [weak clearPicked]; };
  [content addSubview:done];
  const CGFloat W = NSMaxX(done.frame) + pad;
  const NSRect dock = [_dockGlass convertRect:_dockGlass.bounds toView:root];
  const CGFloat cx = std::clamp<CGFloat>(NSMidX(dock) - W / 2, 8, root.bounds.size.width - W - 8);
  const BOOL up = !_look.bar_top;
  const CGFloat y = root.isFlipped ? (up ? NSMinY(dock) - 10 - h : NSMaxY(dock) + 10) : (up ? NSMaxY(dock) + 10 : NSMinY(dock) - 10 - h);
  glass.frame = NSMakeRect(cx, y, W, h);
  [root addSubview:glass];
  _pickGlass = glass;
  glass.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.16;
    glass.animator.alphaValue = 1;
  }];
}

- (void)hidePickBar {
  NSView* glass = _pickGlass;
  _pickGlass = nil;
  if (!glass) return;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.14;
        glass.animator.alphaValue = 0;
      }
      completionHandler:^{
        [glass removeFromSuperview];
      }];
}

// --- Renaming a page in place ---

- (void)beginRenameTab:(TsubasaTab)tab {
  [self endRename:YES];
  TsubasaDockItem* item = _items[@(tab)];
  if (!item) return;
  // Edited in the page in front: focus it first, then edit once it has widened.
  if (!item.focused) {
    tsubasa_core_focus(_host.core, tab);
    [_host wake];
    __weak TsubasaBar* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      TsubasaBar* me = weak;
      if (me && me->_items[@(tab)].focused) [me beginRenameTab:tab];
    });
    return;
  }
  _renameTab = tab;
  _renameCancelled = NO;
  if (getenv("TSUBASA_DEBUG_AGENT")) fprintf(stderr, "tsubasa: rename %llu begins\n", tab);
  char own[1024] = {};
  const BOOL named = tsubasa_core_page_own_title(_host.core, tab, own, sizeof own) == 1;
  NSString* ownTitle = @(own);
  NSTextField* f = [[NSTextField alloc] initWithFrame:NSZeroRect];
  f.font = item.title.font;
  f.textColor = item.title.textColor;
  f.bordered = NO;
  f.bezeled = NO;
  f.drawsBackground = NO;
  f.focusRingType = NSFocusRingTypeNone;
  f.stringValue = named ? item.title.stringValue : (ownTitle.length ? ownTitle : item.title.stringValue);
  f.placeholderString = ownTitle.length ? ownTitle : @"Name this page";
  f.delegate = self;
  f.cell.lineBreakMode = NSLineBreakByClipping;
  f.cell.scrollable = YES;
  f.toolTip = @"↵ to name it · esc to leave it · empty: the page's own title";
  _renameField = f;
  item.title.hidden = YES;
  // Room for the name (buildDock widens the item while it's being renamed).
  const CGFloat w = std::max<CGFloat>(item.frame.size.width, kItem + round(190 * _ui));
  [item setFrameSize:NSMakeSize(w, item.frame.size.height)];
  const NSRect tf = item.title.frame;
  const CGFloat fh = f.intrinsicContentSize.height;
  f.frame = NSMakeRect(NSMinX(tf) - 2, (item.bounds.size.height - fh) / 2, w - NSMinX(tf) - 6, fh);
  [item addSubview:f];
  item.fill = TsubasaFg(_look, 0.2);
  [item.window makeFirstResponder:f];
  [f.currentEditor selectAll:nil];
  [self layoutIn:_band.superview.bounds look:_look];
  [_host wake];
}

- (void)endRename:(BOOL)commit {
  NSTextField* f = _renameField;
  const TsubasaTab tab = _renameTab;
  if (!f) return;
  if (getenv("TSUBASA_DEBUG_AGENT")) fprintf(stderr, "tsubasa: rename ends (commit %d)\n", commit);
  _renameField = nil;
  _renameTab = 0;
  if (commit && !_renameCancelled) {
    char own[1024] = {};
    tsubasa_core_page_own_title(_host.core, tab, own, sizeof own);
    NSString* text = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Its own title again (or nothing): no name of the person's.
    if ([text isEqualToString:@(own)]) text = @"";
    tsubasa_core_page_rename(_host.core, tab, text.UTF8String);
  }
  TsubasaDockItem* item = _items[@(tab)];
  item.key = nil;  // shown again with its (new) name
  [f removeFromSuperview];
  [_host focusPageBeforeKey];
  [_host wake];
}

- (void)controlTextDidEndEditing:(NSNotification*)note {
  if (note.object == _renameField) [self endRename:YES];
}

- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)command {
  if (control != _renameField) return NO;
  if (command == @selector(cancelOperation:)) {
    _renameCancelled = YES;
    [self endRename:NO];
    return YES;
  }
  if (command == @selector(insertNewline:)) {
    [self endRename:YES];
    return YES;
  }
  return NO;
}

- (BOOL)renaming {
  return _renameField != nil;
}

// --- Dragging a page in the dock ---
// The page follows the pointer and the others make room; a drop puts it there. Over the space
// button the spaces appear above it as chips: a drop on one moves the page to that space.

- (void)dockItem:(TsubasaDockItem*)item drag:(int)phase at:(NSPoint)at {
  id<TsubasaViewsHost> host = _host;
  if (!host) return;
  const NSPoint inDock = [_dockContent convertPoint:at fromView:nil];
  if (phase == 0) {
    _dragTab = item.tab;
    _grab = inDock.x - NSMinX(item.frame);
    _dropBefore = 0;
    _dropSpace = -1;
    if (self.onItemHover) self.onItemHover(item.tab, NSZeroRect, NO);
    item.layer.zPosition = 10;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.15;
      item.animator.alphaValue = 0.92;
    }];
    item.layer.shadowOpacity = 0.35;
    item.layer.shadowRadius = 6;
    item.layer.shadowOffset = CGSizeMake(0, -2);
    item.layer.masksToBounds = NO;
    _dropFolder = 0;
    [self kickLens];  // it follows the page in front's tab while tabs move
    [self hideDecorForDrag];
    TsubasaPageInfo pages[256];
    const uint32_t n = tsubasa_core_pages(host.core, 1, pages, 256);
    for (uint32_t i = 0; i < n; ++i) {
      if (pages[i].id == item.tab) _dragFromSpace = pages[i].space;
    }
    return;
  }
  if (phase == 1) {
    // The item under the pointer, held where it was taken, inside the dock.
    NSRect f = item.frame;
    f.origin.x = std::clamp<CGFloat>(inDock.x - _grab, 0, std::max<CGFloat>(0, _dockContent.frame.size.width - f.size.width));
    item.frame = f;
    // Over a folder's label: into that folder (the others stay where they are).
    TsubasaId folder = 0;
    for (NSNumber* fid in _folderChips) {
      TsubasaControl* chip = _folderChips[fid];
      if (NSPointInRect(inDock, NSInsetRect(chip.frame, -3, -6))) folder = fid.unsignedLongLongValue;
    }
    [self hoverFolder:folder item:item];
    if (folder) return;
    // The others, with a gap where it would land (a gap before a folder's label: before the folder).
    const CGFloat mid = NSMidX(f);
    CGFloat x = 2;
    TsubasaTab before = 0;
    BOOL gapPlaced = NO, wantNext = NO;
    std::vector<std::pair<NSView*, NSRect>> moves;
    for (NSView* slot in _dockSlots) {
      TsubasaDockItem* other = [slot isKindOfClass:TsubasaDockItem.class] ? static_cast<TsubasaDockItem*>(slot) : nil;
      if (other && other.tab == _dragTab) continue;
      if (other && !_items[@(other.tab)]) continue;
      const CGFloat w = slot.frame.size.width;
      if (!gapPlaced && mid < x + w / 2) {
        gapPlaced = YES;
        if (other) before = other.tab; else wantNext = YES;
        x += f.size.width + 2;
      } else if (wantNext && other) {
        before = other.tab;
        wantNext = NO;
      }
      moves.push_back({slot, NSMakeRect(x, slot.frame.origin.y, w, slot.frame.size.height)});
      x += w + 2;
    }
    _dropBefore = before;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.18;
      ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.25 :1];
      for (auto& [v, r] : moves) {
        if (!NSEqualRects(v.frame, r)) v.animator.frame = r;
      }
    }];
    // Over the space button (or the chips): the spaces to drop into.
    const NSPoint inRoot = [_root convertPoint:at fromView:nil];
    const NSRect space = [_spaceGlass convertRect:_spaceGlass.bounds toView:_root];
    if (NSPointInRect(inRoot, NSInsetRect(space, -6, -6))) [self showChips];
    _dropSpace = -1;
    for (NSUInteger i = 0; i < _chipViews.count; ++i) {
      NSView* chip = _chipViews[i];
      const BOOL over = !_chips.hidden && NSPointInRect(inRoot, [chip convertRect:NSInsetRect(chip.bounds, -4, -3) toView:_root]);
      if (over && [chip.identifier integerValue] != static_cast<NSInteger>(_dragFromSpace)) _dropSpace = static_cast<int>([chip.identifier integerValue]);
      chip.layer.borderWidth = over ? 1.5 : 0;
    }
    if (_chips && !_chips.hidden && _dropSpace < 0 && !NSPointInRect(inRoot, NSInsetRect(NSUnionRect(_chips.frame, space), -12, -12))) {
      [self hideChips];
    }
    return;
  }
  // The drop.
  const TsubasaTab tab = _dragTab;
  _dragTab = 0;
  item.layer.zPosition = 0;
  item.layer.shadowOpacity = 0;
  item.layer.masksToBounds = YES;
  const int toSpace = _dropSpace;
  [self hideChips];
  const TsubasaId folder = _dropFolder;
  if (folder && toSpace < 0) {
    [self dropItem:item intoFolder:folder];
    return;
  }
  [self hoverFolder:0 item:item];
  item.alphaValue = 1;
  BOOL changed = NO;
  if (toSpace >= 0) {
    tsubasa_core_page_move(host.core, tab, static_cast<uint32_t>(toSpace));
    changed = YES;
  } else {
    changed = tsubasa_core_page_place(host.core, tab, _dropBefore) != 0;
  }
  for (NSView* v in _dockDecor) v.hidden = NO;
  if (!changed) {
    // Back where they were.
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.22;
      for (TsubasaTab t : self->_dockOrder) {
        TsubasaDockItem* v = self->_items[@(t)];
        NSValue* home = self->_homes[@(t)];
        if (v && home) v.animator.frame = home.rectValue;
      }
    }];
  }
  [host wake];
}

// A drag that lost its mouse-up: nothing moves, the dragged tab looks like the others again and
// buildDock places every tab.
- (void)endStaleDrag {
  TsubasaDockItem* item = _items[@(_dragTab)];
  _dragTab = 0;
  if (item) {
    item.layer.zPosition = 0;
    item.layer.shadowOpacity = 0;
    item.layer.masksToBounds = YES;
    [self hoverFolder:0 item:item];
    item.alphaValue = 1;
    item.key = nil;  // its look again (asleep's dimming) on the next lists
    [_host relist];
  }
  [self hideChips];
  for (NSView* v in _dockDecor) v.hidden = NO;
}

// While a page is dragged the folders' capsules and the separators go; the folders' labels stay
// (to drop on).
- (void)hideDecorForDrag {
  for (NSView* v in _dockDecor) {
    const BOOL label = [v isKindOfClass:TsubasaControl.class] && [static_cast<TsubasaControl*>(v).info isKindOfClass:NSNumber.class];
    v.hidden = !label;
  }
}

static void TsubasaSpringScale(NSView* v, CGFloat scale, CGFloat stiffness, CGFloat damping) {
  CALayer* l = v.layer;
  const CATransform3D to = scale == 1 ? CATransform3DIdentity : TsubasaScaleAboutCentre(v.bounds.size, scale, 0);
  CASpringAnimation* a = [CASpringAnimation animationWithKeyPath:@"transform"];
  a.fromValue = [NSValue valueWithCATransform3D:l.presentationLayer ? l.presentationLayer.transform : l.transform];
  a.toValue = [NSValue valueWithCATransform3D:to];
  a.stiffness = stiffness;
  a.damping = damping;
  a.duration = a.settlingDuration;
  l.transform = to;
  [l addAnimation:a forKey:@"swell"];
}

// The folder label's icon: a folder, or (a page over it) a folder with a +, bouncing in.
- (void)folderChip:(TsubasaControl*)chip open:(BOOL)open {
  NSImageView* icon = nil;
  for (NSView* v in chip.subviews) {
    if ([v isKindOfClass:NSImageView.class]) icon = static_cast<NSImageView*>(v);
  }
  if (!icon) return;
  NSImage* img = TsubasaSymbol(open ? @"folder.fill.badge.plus" : @"folder", 11 * _ui, NSFontWeightSemibold);
  if (img) icon.image = img;
  if (open) {
    if (@available(macOS 14.0, *)) [icon addSymbolEffect:[NSSymbolBounceEffect bounceUpEffect] options:[NSSymbolEffectOptions options] animated:YES];
  }
}

// A page dragged over a folder's label (0: over none): the label swells and opens, its tint
// brightens; the page shrinks a little, as if about to go in.
- (void)hoverFolder:(TsubasaId)folder item:(TsubasaDockItem*)item {
  if (folder == _dropFolder) return;
  if (TsubasaControl* was = _folderChips[@(_dropFolder)]) {
    TsubasaSpringScale(was, 1, 420, 26);
    was.fill = nil;
    [self folderChip:was open:NO];
  }
  _dropFolder = folder;
  if (TsubasaControl* chip = _folderChips[@(folder)]) {
    TsubasaSpringScale(chip, 1.14, 520, 18);
    chip.fill = chip.hoverFill;
    [self folderChip:chip open:YES];
    [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment
                                                     performanceTime:NSHapticFeedbackPerformanceTimeNow];
  }
  TsubasaSpringScale(item, folder ? 0.82 : 1, 520, 26);
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.15;
    item.animator.alphaValue = folder ? 0.75 : 0.92;
  }];
}

// The drop on a folder's label: the page flies into the label and goes, the label gulps it (a
// squeeze and a bounce), then the page shows up in the folder.
- (void)dropItem:(TsubasaDockItem*)item intoFolder:(TsubasaId)folder {
  id<TsubasaViewsHost> host = _host;
  TsubasaControl* chip = _folderChips[@(folder)];
  const TsubasaTab tab = item.tab;
  _dropFolder = 0;
  if (!chip) {
    tsubasa_core_folder_add(host.core, folder, tab);
    [host wake];
    return;
  }
  const NSPoint c = NSMakePoint(NSMidX(chip.frame), NSMidY(chip.frame));
  const CGFloat s = 8;
  [item.layer removeAnimationForKey:@"swell"];
  item.layer.transform = CATransform3DIdentity;
  __weak TsubasaBar* weak = self;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.2;
        ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.5 :0 :0.9 :0.6];
        item.animator.frame = NSMakeRect(c.x - s / 2, c.y - s / 2, s, s);
        item.animator.alphaValue = 0;
      }
      completionHandler:^{
        TsubasaBar* me = weak;
        if (!me) return;
        // The gulp: squeezed, then a springy bounce back.
        CALayer* l = chip.layer;
        CAKeyframeAnimation* gulp = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
        const CGSize size = chip.bounds.size;
        gulp.values = @[
          [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(size, 1.14, 0)],
          [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(size, 0.9, 0)],
          [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(size, 1.06, 0)],
          [NSValue valueWithCATransform3D:CATransform3DIdentity],
        ];
        gulp.keyTimes = @[ @0, @0.3, @0.65, @1 ];
        gulp.duration = 0.38;
        gulp.timingFunctions = @[
          [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn],
          [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
          [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
        ];
        l.transform = CATransform3DIdentity;
        [l addAnimation:gulp forKey:@"swell"];
        chip.fill = nil;
        [me folderChip:chip open:NO];
        [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternLevelChange
                                                         performanceTime:NSHapticFeedbackPerformanceTimeNow];
        // Into the folder; the dock rebuilds with it there. It slides out of the label to its place.
        for (NSView* v in me->_dockDecor) v.hidden = NO;
        item.key = nil;  // its look (and alpha) comes back with the rebuild
        tsubasa_core_folder_add(me->_host.core, folder, tab);
        [me->_host wake];
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
          ctx.duration = 0.25;
          item.animator.alphaValue = 1;
        }];
      }];
}

- (NSRect)windowFrameOfFolderLabel:(TsubasaId)folder {
  TsubasaControl* chip = _folderChips[@(folder)];
  return chip ? [chip convertRect:chip.bounds toView:nil] : NSZeroRect;
}

- (NSRect)windowFrameOfDockItem:(TsubasaTab)tab {
  TsubasaDockItem* item = _items[@(tab)];
  return item ? [item convertRect:item.bounds toView:nil] : NSZeroRect;
}

- (NSRect)windowFrameOfSpaceButton {
  return [_spaceGlass convertRect:_spaceGlass.bounds toView:nil];
}

- (NSRect)windowFrameOfPlayerCard {
  return _mediaCard.window && !_mediaFan.hidden ? [_mediaCard convertRect:_mediaCard.bounds toView:nil] : NSZeroRect;
}

- (NSRect)windowFrameOfAgentCapsule {
  return _agentGlass.hidden || _agentWidth <= 0 ? NSZeroRect
                                                 : [_agentGlass convertRect:NSMakeRect(0, 0, _agentWidth, _agentGlass.frame.size.height) toView:nil];
}

- (NSRect)windowFrameOfPlayer {
  return _mediaGlass.hidden ? NSZeroRect : [_mediaGlass convertRect:_mediaGlass.bounds toView:nil];
}

- (void)flyDownload:(NSString*)name from:(NSPoint)from {
  NSView* root = _root;
  if (!root || !_downloadsButton.window || _downloadsButton.hiddenOrHasHiddenAncestor) return;
  const NSRect button = [_downloadsButton convertRect:_downloadsButton.bounds toView:root];
  const NSPoint to = NSMakePoint(NSMidX(button), NSMidY(button));
  TsubasaControl* target = _downloadsButton;
  // The button bumps: a quick spring up and back.
  auto bump = ^{
    CASpringAnimation* a = [CASpringAnimation animationWithKeyPath:@"transform"];
    a.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(target.bounds.size, 1.3, 0)];
    a.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
    a.stiffness = 420;
    a.damping = 14;
    a.duration = a.settlingDuration;
    [target.layer addAnimation:a forKey:@"bump"];
  };
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    bump();
    return;
  }
  // The file's own icon (by its extension).
  UTType* type = name.pathExtension.length ? [UTType typeWithFilenameExtension:name.pathExtension] : nil;
  NSImage* icon = [NSWorkspace.sharedWorkspace iconForContentType:type ?: UTTypeData];
  const CGFloat size = 72;
  CALayer* fly = [CALayer layer];
  fly.bounds = CGRectMake(0, 0, size, size);
  fly.contents = [icon layerContentsForContentsScale:root.window.backingScaleFactor ?: 2];
  fly.contentsScale = root.window.backingScaleFactor ?: 2;
  fly.shadowOpacity = 0.35;
  fly.shadowRadius = 10;
  fly.shadowOffset = CGSizeMake(0, 4);
  fly.zPosition = 1000;
  fly.position = to;
  [root.layer addSublayer:fly];
  // An arc: up (away from the bar) and over, then down into the button.
  const BOOL barBelow = to.y > from.y;  // root is flipped: larger y is lower
  // High enough that it visibly rises before it falls (a quadratic peaks halfway to its control).
  const CGFloat lift = std::max<CGFloat>(240, std::hypot(to.x - from.x, to.y - from.y) * 0.6);
  CGMutablePathRef path = CGPathCreateMutable();
  CGPathMoveToPoint(path, nullptr, from.x, from.y);
  CGPathAddQuadCurveToPoint(path, nullptr, from.x + (to.x - from.x) * 0.35, (barBelow ? std::min(from.y, to.y) - lift : std::max(from.y, to.y) + lift),
                            to.x, to.y);
  CAKeyframeAnimation* move = [CAKeyframeAnimation animationWithKeyPath:@"position"];
  move.path = path;
  move.calculationMode = kCAAnimationPaced;
  CGPathRelease(path);
  // It pops in at full size, then shrinks to the button's icon as it nears it.
  CAKeyframeAnimation* scale = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
  scale.values = @[ @0.4, @1.08, @1.0, @0.26 ];
  scale.keyTimes = @[ @0, @0.14, @0.3, @1 ];
  CAKeyframeAnimation* fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
  fade.values = @[ @0, @1, @1, @0.0 ];
  fade.keyTimes = @[ @0, @0.1, @0.9, @1 ];
  CAAnimationGroup* group = [CAAnimationGroup animation];
  group.animations = @[ move, scale, fade ];
  group.duration = 0.75;
  group.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.45 :0.05 :0.35 :1];
  fly.opacity = 0;
  [CATransaction begin];
  [CATransaction setCompletionBlock:^{
    [fly removeFromSuperlayer];
    bump();
  }];
  [fly addAnimation:group forKey:@"fly"];
  [CATransaction commit];
}

- (void)showChips {
  if (_chips && !_chips.hidden) return;
  id<TsubasaViewsHost> host = _host;
  NSView* root = _root;
  if (!host || !root) return;
  if (!_chips) {
    _chips = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _chips.wantsLayer = YES;
    [root addSubview:_chips];
  }
  for (NSView* v in _chipViews) [v removeFromSuperview];
  [_chipViews removeAllObjects];
  TsubasaSpaceInfo spaces[16];
  const uint32_t n = tsubasa_core_spaces(host.core, spaces, 16);
  const CGFloat h = 30, gap = 6;
  CGFloat w = 0;
  for (uint32_t i = 0; i < n; ++i) {
    NSTextField* l = TsubasaLabel(spaces[i].name ? @(spaces[i].name) : @"", TsubasaFont(12, NSFontWeightSemibold), [NSColor colorWithWhite:1 alpha:0.95]);
    w = std::max(w, 34 + TsubasaTextWidth(l) + 14);
  }
  w = std::clamp<CGFloat>(w, 120, 240);
  for (uint32_t i = 0; i < n; ++i) {
    NSView* chip = TsubasaMakeGlass(h / 2, NO);
    TsubasaShadeGlass(chip, h / 2);  // legible over any wallpaper, as the bar's groups
    chip.identifier = [NSString stringWithFormat:@"%u", i];
    chip.wantsLayer = YES;
    chip.layer.cornerRadius = round(h * 0.34);
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    chip.layer.borderColor = TsubasaColor(spaces[i].swatch, 1).CGColor;
    NSView* content = TsubasaGlassContent(chip);
    NSView* dot = [[NSView alloc] initWithFrame:NSMakeRect(8, (h - 18) / 2, 18, 18)];
    dot.wantsLayer = YES;
    dot.layer.cornerRadius = 9;
    dot.layer.backgroundColor = TsubasaColor(spaces[i].swatch, 1).CGColor;
    NSImageView* icon = TsubasaSymbolView(TsubasaSpaceSymbol(spaces[i].icon), 9, NSFontWeightBold, NSColor.whiteColor);
    icon.frame = dot.bounds;
    [dot addSubview:icon];
    NSTextField* l = TsubasaLabel(spaces[i].name ? @(spaces[i].name) : @"", TsubasaFont(12, NSFontWeightSemibold),
                               [NSColor colorWithWhite:1 alpha:i == _dragFromSpace ? 0.45 : 0.95]);
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(34, (h - lh) / 2, w - 34 - 10, lh);
    [content addSubview:dot];
    [content addSubview:l];
    if (i == _dragFromSpace) chip.alphaValue = 0.7;
    [_chips addSubview:chip];
    [_chipViews addObject:chip];
  }
  // A column over the space button, away from the bar's edge of the window.
  const NSRect space = [_spaceGlass convertRect:_spaceGlass.bounds toView:root];
  const CGFloat H = n * h + (n ? n - 1 : 0) * gap;
  const BOOL up = !_look.bar_top;
  _chips.frame = NSMakeRect(NSMinX(space), up ? NSMinY(space) - 10 - H : NSMaxY(space) + 10, w, H);
  for (uint32_t i = 0; i < n; ++i) {
    // The current space nearest the button.
    const uint32_t k = up ? n - 1 - i : i;
    _chipViews[i].frame = NSMakeRect(0, k * (h + gap), w, h);
  }
  _chips.hidden = NO;
  _chips.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.16;
    self->_chips.animator.alphaValue = 1;
  }];
}

- (void)hideChips {
  if (!_chips || _chips.hidden) return;
  _chips.hidden = YES;
  for (NSView* v in _chipViews) v.layer.borderWidth = 0;
}

- (void)layoutIn:(NSRect)bounds look:(const TsubasaLook&)look {
  const CGFloat W = bounds.size.width, H = bounds.size.height, band = look.band, pad = look.pad;
  const NSRect frame = look.bar_top ? NSMakeRect(0, 0, W, band) : NSMakeRect(0, H - band, W, band);
  if (!NSEqualRects(_band.frame, frame)) _band.frame = frame;
  _groups.frame = _band.bounds;
  // In the middle of the band, concentric or not: only the corners follow the window's.
  const CGFloat y = round((band - kGroupH) / 2);
  // The window's buttons first, bare like the system's, then the space button.
  const CGFloat lx = pad + 8;
  // Without them (Settings), the space button starts at the left edge.
  const BOOL lights = look.window_buttons != 0;
  if (_lights.hidden != !lights) _lights.hidden = !lights;
  _lights.frame = NSMakeRect(lx, y + round((kGroupH - 12) / 2), 52, 12);
  _spaceGlass.frame = NSMakeRect(lights ? lx + 52 + 10 : pad, y, _spaceWidth, kGroupH);
  _rightGlass.frame = NSMakeRect(W - pad - _rightWidth, y, _rightWidth, kGroupH);
  if (_rightGlass.hidden != (_rightWidth <= 0)) _rightGlass.hidden = _rightWidth <= 0;
  const CGFloat outer = look.concentric && look.window_radius > pad ? std::min<CGFloat>(look.window_radius - pad, kGroupH - kGroupR) : 0;
  TsubasaSetGlassWindowCorners(_rightGlass, look.bar_top ? 8 : 2, outer);
  TsubasaSetGlassWindowCorners(_spaceGlass, lights ? 0 : look.bar_top ? 4 : 1, outer);
  // The agent's capsule takes what the tabs leave: its words in full, else its name, else the star.
  if (_agentFull) {
    const CGFloat left = NSMaxX(_spaceGlass.frame) + 10 + (_mediaWidth > 0 ? _mediaWidth + 10 : 0);
    const CGFloat room = NSMinX(_rightGlass.frame) - 10 - left - 10;
    const CGFloat spare = std::max(room - _dockWidth, room * 0.3);
    const int mode = [self agentWidthFor:0] <= spare ? 0 : [self agentWidthFor:1] <= spare ? 1 : 2;
    [self placeAgent:mode];
  }
  const BOOL agent = _agentWidth > 0;
  if (_agentGlass.hidden == agent) _agentGlass.hidden = !agent;
  if (agent) {
    const NSRect af = NSMakeRect(NSMinX(_rightGlass.frame) - 10 - _agentWidth, y, _agentWidth, kGroupH);
    if (_agentGlass.frame.size.width > 0 && std::abs(_agentGlass.frame.size.width - af.size.width) > 1) {
      const CGFloat was = NSMinX(_agentGlass.frame);
      // What it's doing changed length: the capsule eases to it. No overshoot: the tabs are already
      // in their new place, and glass closer than the group's spacing fuses with theirs.
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.24;
        ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :0.1 :0.25 :1];
        ctx.allowsImplicitAnimation = YES;
        self->_agentGlass.animator.frame = af;
      }];
      // The tabs keep clear of where it was until it's there (shrinking, it leaves room slowly).
      _agentLeftHold = std::min(_agentLeftHold > 0 ? _agentLeftHold : CGFLOAT_MAX, std::min(was, NSMinX(af)));
      const NSUInteger epoch = ++_agentHoldEpoch;
      __weak TsubasaBar* weak = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.27 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TsubasaBar* me = weak;
        if (!me || me->_agentHoldEpoch != epoch) return;
        me->_agentLeftHold = 0;
        [me layoutIn:me->_band.superview.bounds look:me->_look];
      });
    } else if (!NSEqualRects(_agentGlass.frame, af)) {
      _agentGlass.frame = af;
    }
  } else {
    _agentGlass.frame = NSZeroRect;
  }
  // The player, right of the space button while something plays; shorter words when the tabs
  // wouldn't fit beside it.
  if (_mediaWidth > 0 && _host.media.count) {
    const CGFloat full = _playerCompact ? _mediaWidth + round(78 * _ui) : _mediaWidth;
    const BOOL compact = NSMaxX(_spaceGlass.frame) + 10 + full + 10 + _dockWidth > NSMinX(_rightGlass.frame) - 10;
    if (compact != _playerCompact) {
      _playerCompact = compact;
      NSMutableArray* keep = [NSMutableArray array];
      for (TsubasaControl* c in _mediaControls) {
        if (![c isDescendantOf:_mediaRow]) [keep addObject:c];
      }
      [_mediaControls setArray:keep];
      NSArray* media = _host.media;
      _mediaWidth = [self fillPlayer:_mediaRow media:media[0] more:media.count - 1];
    }
  }
  const BOOL player = _mediaWidth > 0;
  if (_mediaGlass.hidden == player) _mediaGlass.hidden = !player;
  const NSRect mediaFrame = NSMakeRect(NSMaxX(_spaceGlass.frame) + 10, y, player ? _mediaWidth : 0, kGroupH);
  if (player && _mediaGlass.frame.size.width > 0 && !NSEqualRects(_mediaGlass.frame, mediaFrame) &&
      std::abs(_mediaGlass.frame.size.width - mediaFrame.size.width) > 1) {
    // Something else plays, or it paused: the pill morphs to its new size.
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.38;
      ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3 :1.25 :0.45 :1];
      ctx.allowsImplicitAnimation = YES;
      self->_mediaGlass.animator.frame = mediaFrame;
    }];
  } else if (player && _mediaGlass.frame.size.width == 0) {
    // Appearing: it grows out of the space button's side.
    _mediaGlass.frame = NSMakeRect(mediaFrame.origin.x, y, kItem, kGroupH);
    _mediaGlass.alphaValue = 0;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.42;
      ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3 :1.2 :0.45 :1];
      ctx.allowsImplicitAnimation = YES;
      self->_mediaGlass.animator.frame = mediaFrame;
      self->_mediaGlass.animator.alphaValue = 1;
    }];
  } else {
    _mediaGlass.frame = mediaFrame;
  }
  _mediaRow.frame = NSMakeRect(0, 0, mediaFrame.size.width, kGroupH);
  [self placeNotes:player];
  const CGFloat lo = NSMaxX(player ? mediaFrame : _spaceGlass.frame) + 10, hi = std::min(NSMinX(agent ? _agentGlass.frame : _rightGlass.frame), agent && _agentLeftHold > 0 ? _agentLeftHold : CGFLOAT_MAX) - 10;
  // Tab titles fit the room they have: a new room (the window, the player, the agent) fits them again.
  _dockRoom = std::max<CGFloat>(0, hi - lo - (kItem + 4));
  if (look.tab_titles && std::abs(_dockRoom - _dockRoomUsed) > 1) {
    _dockRoomUsed = _dockRoom;
    [_host relist];
  }
  const CGFloat dw = std::max<CGFloat>(0, std::min(_dockWidth, hi - lo));
  const CGFloat dx = std::clamp<CGFloat>(round((W - dw) / 2), lo, std::max(lo, hi - dw));
  _dockGlass.frame = NSMakeRect(dx, y, dw, kGroupH);
  _dockGlass.hidden = dw < kItem;
  const CGFloat plusW = kItem + 4, clipW = std::max<CGFloat>(0, dw - plusW);
  _dockClip.frame = NSMakeRect(0, 0, clipW, kGroupH);
  // More tabs than fit: scrolled so the page in front (or the one being renamed) shows, with a
  // little of its neighbours.
  {
    TsubasaTab show = _renameTab;
    if (!show) {
      for (NSNumber* key in _items) {
        if (_items[key].focused) show = key.unsignedLongLongValue;
      }
    }
    NSValue* home = show ? _homes[@(show)] : nil;
    const CGFloat maxOff = std::max<CGFloat>(0, _tabsWidth - clipW);
    if (home) {
      NSRect r = home.rectValue;
      if (show == _renameTab) r.size.width = std::max<CGFloat>(r.size.width, kItem + round(190 * _ui));
      const CGFloat margin = kItem;
      if (NSMinX(r) - margin < _dockOffset) _dockOffset = NSMinX(r) - margin;
      if (NSMaxX(r) + margin > _dockOffset + clipW) _dockOffset = NSMaxX(r) + margin - clipW;
    }
    _dockOffset = std::clamp<CGFloat>(_dockOffset, 0, maxOff);
  }
  _dockContent.frame = NSMakeRect(-_dockOffset, 0, std::max(_tabsWidth, clipW + _dockOffset), kGroupH);
  _plusButton.frameOrigin = NSMakePoint(clipW + 2, 2);
  NSArray<NSView*>* glasses = @[ _spaceGlass, _dockGlass, _rightGlass, _mediaGlass, _agentGlass ];
  // The tints run past the groups' edges: the glass shapes them (TsubasaGlassBleed).
  const CGFloat bleed = TsubasaGlassBleed();
  for (NSUInteger i = 0; i < glasses.count && i < _tints.count; ++i) {
    const CGRect r = CGRectInset(CGRectMake(0, 0, glasses[i].frame.size.width, kGroupH), -bleed, -bleed);
    if (!CGRectEqualToRect(_tints[i].frame, r)) _tints[i].frame = r;
    if (_tints[i].cornerRadius != kGroupR + bleed) _tints[i].cornerRadius = kGroupR + bleed;
  }
}

// --- Popovers ---

- (void)closePopover {
  [_popover close];
}

- (void)togglePopover:(int)kind anchor:(NSView*)anchor {
  if (_popover.shown) {
    const BOOL same = _popoverKind == kind;
    [_popover close];
    if (same) return;
  }
  _popoverKind = kind;
  _popoverSpace = [self currentSpace];
  _popoverComing = NO;
  // While it's up, an empty space's ⌘T waits (it would push the popover away).
  tsubasa_core_hold_panel(_host.core, 1);
  _popover = [[NSPopover alloc] init];
  _popover.behavior = NSPopoverBehaviorTransient;
  _popover.animates = YES;
  _popover.delegate = self;
  _popover.appearance = _band.appearance;
  if ([_popover respondsToSelector:NSSelectorFromString(@"setShouldHideAnchor:")]) {
    [_popover setValue:@YES forKey:@"shouldHideAnchor"];
  }
  NSViewController* vc = [[NSViewController alloc] init];
  vc.view = [[TsubasaHoverRoot alloc] initWithFrame:NSMakeRect(0, 0, 280, 100)];
  _popover.contentViewController = vc;
  [self fillPopover:kind];
  // Away from the band: up from a bottom bar, down from a top one (the
  // anchor is flipped, so its top is min y).
  [_popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:_look.bar_top ? NSRectEdgeMaxY : NSRectEdgeMinY];
}

- (void)hideWindowButtons {
  for (NSWindowButton k : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton}) {
    NSButton* b = [_band.window standardWindowButton:k];
    if (b && !b.hidden) b.hidden = YES;
  }
}

- (void)popoverDidClose:(NSNotification*)note {
  // AppKit hands the window's first responder back after this: check once it has. A responder
  // left in the popover (its window, a field's editor) goes, and the focused page gets the keys.
  __weak TsubasaBar* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaBar* me = weak;
    if (!me) return;
    if (TsubasaForgetForeignResponder(me->_band.window)) [me->_host focusPageBeforeKey];
    // Nothing else up (another popover may have taken this one's place): an empty space's ⌘T
    // may open now.
    if (!me->_popover.shown && !me->_popoverComing) {
      tsubasa_core_hold_panel(me->_host.core, 0);
      [me->_host wake];
    }
  });
}

- (BOOL)popoverShown {
  return _popover.shown;
}

// A popover meant to show didn't (no anchor on screen): ⌘T needn't wait for it.
- (void)releasePanelHold {
  if (_popover.shown) return;
  _popoverComing = NO;
  tsubasa_core_hold_panel(_host.core, 0);
  [_host wake];
}

- (void)fillPopover:(int)kind {
  NSView* root = _popover.contentViewController.view;
  for (NSView* v in [root.subviews copy]) [v removeFromSuperview];
  [_targets removeAllObjects];
  CGFloat h = 0;
  switch (kind) {
    case 1: h = [self fillSpaces:root]; break;
    case 2: h = [self fillMemory:root]; break;
    case 3: h = [self fillLayout:root]; break;
    case 4: h = [self fillDownloads:root]; break;
    case 5: h = [self fillExtensions:root]; break;
    case 6: h = [self fillTheme:root fresh:NO]; break;
    case 8: h = [self fillTheme:root fresh:YES]; break;
    case 7: h = [self fillIcons:root]; break;
  }
  const NSSize size = NSMakeSize(root.frame.size.width, h);
  root.frameSize = size;
  _popover.contentSize = size;
  // A dark backing under the rows: the popover's glass alone lets a white page behind it wash the
  // light rows out (the theme popover's icons went missing over a white page).
  root.wantsLayer = YES;
  root.layer.backgroundColor = [NSColor colorWithWhite:0.06 alpha:0.5].CGColor;
}

// The current space's theme (6) and its icons (7), in the space button's popover.
- (uint32_t)currentSpace {
  TsubasaSpaceInfo spaces[32];
  const uint32_t n = tsubasa_core_spaces(_host.core, spaces, 32);
  for (uint32_t i = 0; i < n; ++i) {
    if (spaces[i].current) return i;
  }
  return 0;
}

- (CGFloat)fillTheme:(NSView*)root fresh:(BOOL)fresh {
  __weak TsubasaBar* weak = self;
  NSView* v = TsubasaThemePopoverView(_host, [self currentSpace], _look, fresh, ^{
    TsubasaBar* me = weak;
    if (!me) return;
    me->_iconsFromFresh = me->_popoverKind == 8;
    me->_popoverKind = 7;
    [me fillPopover:7];
  }, ^{
    TsubasaBar* me = weak;
    [me->_popover close];
  }, ^(BOOL picking) {
    // While the open panel is up the popover stays; a click elsewhere closes it again after.
    TsubasaBar* me = weak;
    if (me) me->_popover.behavior = picking ? NSPopoverBehaviorApplicationDefined : NSPopoverBehaviorTransient;
  });
  // Taller than the screen has room for (a laptop): it scrolls.
  NSScreen* screen = _spaceButton.window.screen ?: NSScreen.mainScreen;
  const CGFloat room = screen ? screen.visibleFrame.size.height - 120 : 10000;
  if (v.frame.size.height > room) {
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, v.frame.size.width, room)];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.autohidesScrollers = YES;
    scroll.documentView = v;
    [scroll.contentView scrollToPoint:NSZeroPoint];  // from the top (the view is flipped)
    root.frameSize = scroll.frame.size;
    [root addSubview:scroll];
    return room;
  }
  root.frameSize = NSMakeSize(v.frame.size.width, v.frame.size.height);
  [root addSubview:v];
  return v.frame.size.height;
}

- (CGFloat)fillIcons:(NSView*)root {
  __weak TsubasaBar* weak = self;
  NSView* v = TsubasaIconPickerView(_host, [self currentSpace], ^{
    TsubasaBar* me = weak;
    if (!me) return;
    me->_popoverKind = me->_iconsFromFresh ? 8 : 6;
    [me fillPopover:me->_popoverKind];
  });
  root.frameSize = v.frame.size;
  [root addSubview:v];
  return v.frame.size.height;
}

- (NSTextField*)heading:(NSString*)text in:(NSView*)root y:(CGFloat)y {
  NSTextField* l = TsubasaLabel(text, TsubasaFont(11, NSFontWeightSemibold), NSColor.secondaryLabelColor);
  l.frame = NSMakeRect(14, y, root.frame.size.width - 28, 16);
  [root addSubview:l];
  return l;
}

- (CGFloat)fillSpaces:(NSView*)root {
  TsubasaCore* core = _host.core;
  TsubasaSpaceInfo spaces[16];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 16);
  const CGFloat W = 280;
  root.frameSize = NSMakeSize(W, 10);
  CGFloat y = 12;
  [self heading:@"Spaces" in:root y:y];
  y += 22;
  _spaceRows = [NSMutableArray array];
  _spaceRowsTop = y;
  __weak TsubasaBar* weak = self;
  for (uint32_t i = 0; i < n; ++i) {
    const TsubasaSpaceInfo& s = spaces[i];
    TsubasaSpaceRow* row = [[TsubasaSpaceRow alloc] initWithFrame:NSMakeRect(6, y, W - 12, 40)];
    row.index = i;
    row.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.12];
    row.fill = s.current ? [NSColor.labelColor colorWithAlphaComponent:0.07] : nil;
    row.toolTip = n > 1 ? @"Drag to reorder" : nil;
    if (n > 1) {
      row.onDrag = ^(TsubasaSpaceRow* r, int phase, CGFloat py) {
        [weak dragSpaceRow:r phase:phase y:py count:n];
      };
    }
    row.pressScale = 0.98;
    NSView* swatch = [[NSView alloc] initWithFrame:NSMakeRect(8, 9, 22, 22)];
    swatch.wantsLayer = YES;
    swatch.layer.cornerRadius = 11;
    swatch.layer.backgroundColor = TsubasaColor(s.swatch, 1).CGColor;
    NSImageView* icon = TsubasaSymbolView(TsubasaSpaceSymbol(s.icon), 10, NSFontWeightBold, NSColor.whiteColor);
    icon.frame = swatch.bounds;
    [swatch addSubview:icon];
    NSTextField* name = TsubasaLabel(Str(s.name), TsubasaFont(13, NSFontWeightMedium), NSColor.labelColor);
    name.frame = NSMakeRect(40, 4, 150, 17);
    NSString* sub = s.asleep ? [NSString stringWithFormat:@"%u pages · %u asleep", s.pages, s.asleep]
                             : [NSString stringWithFormat:@"%u page%@", s.pages, s.pages == 1 ? @"" : @"s"];
    if (s.isolated) sub = [sub stringByAppendingString:@" · own logins"];
    NSTextField* detail = TsubasaLabel(sub, TsubasaFont(11, NSFontWeightRegular), NSColor.secondaryLabelColor);
    detail.frame = NSMakeRect(40, 21, 150, 15);
    NSView* caps = TsubasaKeycaps([NSString stringWithFormat:@"⌃ %u", i + 1], _look, 18);
    caps.frameOrigin = NSMakePoint(row.frame.size.width - caps.frame.size.width - 10, 11);
    for (NSView* v in @[ swatch, name, detail, caps ]) [row addSubview:v];
    if (s.unread) {
      NSView* dot = [[NSView alloc] initWithFrame:NSMakeRect(NSMaxX(swatch.frame) - 6, NSMinY(swatch.frame) - 1, 7, 7)];
      dot.wantsLayer = YES;
      dot.layer.cornerRadius = 3.5;
      dot.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
      dot.toolTip = @"Something new here";
      [row addSubview:dot];
      detail.stringValue = [detail.stringValue stringByAppendingString:@" · new"];
    }
    const uint32_t index = i;
    // Sleep the whole space (the page in front of you stays awake): beside its shortcut.
    const uint32_t sleepable = s.pages - s.asleep - (s.current && s.pages > s.asleep ? 1 : 0);
    TsubasaControl* nap = [[TsubasaControl alloc]
        initWithFrame:NSMakeRect(caps.frame.origin.x - 32, 8, 26, 24)];
    nap.cornerRadius = 8;
    nap.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.14];
    nap.pressScale = 0.9;
    nap.enabled = sleepable > 0;
    nap.toolTip = sleepable > 0 ? [NSString stringWithFormat:@"Sleep %u page%@ in this space", sleepable, sleepable == 1 ? @"" : @"s"]
                                : @"Nothing to sleep";
    NSImageView* moon = TsubasaSymbolView(@"moon.zzz", 11, NSFontWeightMedium,
                                          sleepable > 0 ? NSColor.secondaryLabelColor : NSColor.quaternaryLabelColor);
    moon.frame = nap.bounds;
    [nap addSubview:moon];
    nap.action = ^(TsubasaControl*) {
      TsubasaBar* me = weak;
      if (!me) return;
      tsubasa_core_sleep_space(me->_host.core, index);
      [me->_host wake];
    };
    [row addSubview:nap];
    // Delete the space (asks where its pages go): beside the moon; not the only space.
    if (n > 1) {
      TsubasaControl* trash = [[TsubasaControl alloc] initWithFrame:NSMakeRect(nap.frame.origin.x - 28, 8, 26, 24)];
      trash.cornerRadius = 8;
      trash.hoverFill = [NSColor.systemRedColor colorWithAlphaComponent:0.22];
      trash.pressScale = 0.9;
      trash.toolTip = @"Delete this space…";
      NSImageView* bin = TsubasaSymbolView(@"trash", 11, NSFontWeightMedium, NSColor.secondaryLabelColor);
      bin.frame = trash.bounds;
      [trash addSubview:bin];
      trash.action = ^(TsubasaControl*) {
        TsubasaBar* me = weak;
        if (!me) return;
        [me->_popover close];
        dispatch_async(dispatch_get_main_queue(), ^{
          TsubasaDeleteSpace(me->_host, index);
        });
      };
      [row addSubview:trash];
      name.frame = NSMakeRect(40, 4, trash.frame.origin.x - 44, 17);
      detail.frame = NSMakeRect(40, 21, trash.frame.origin.x - 44, 15);
    }
    if (n > 1) row.menuProvider = ^NSMenu* {
      NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
      NSMenuItem* del = [m addItemWithTitle:@"Delete Space…" action:@selector(fire:) keyEquivalent:@""];
      TsubasaBlockTarget* t = [[TsubasaBlockTarget alloc] init];
      t.block = ^(id) {
        TsubasaBar* me = weak;
        if (!me) return;
        [me->_popover close];
        dispatch_async(dispatch_get_main_queue(), ^{
          TsubasaDeleteSpace(me->_host, index);
        });
      };
      del.target = t;
      del.representedObject = t;
      return m;
    };
    row.action = ^(TsubasaControl*) {
      TsubasaBar* me = weak;
      if (!me) return;
      tsubasa_core_switch_space(me->_host.core, index);
      [me->_popover close];
      [me->_host wake];
    };
    [root addSubview:row];
    [_spaceRows addObject:row];
    y += 42;
  }
  NSBox* line = [[NSBox alloc] initWithFrame:NSMakeRect(14, y + 4, W - 28, 1)];
  line.boxType = NSBoxSeparator;
  [root addSubview:line];
  y += 10;
  for (NSArray* item in @[ @[ @"plus", @"New space" ], @[ @"paintpalette", @"Theme and icon…" ] ]) {
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(6, y, W - 12, 30)];
    row.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.08];
    row.pressScale = 0.98;
    const BOOL isNew = [item[1] isEqualToString:@"New space"];
    row.action = ^(TsubasaControl*) {
      TsubasaBar* me = weak;
      if (!me) return;
      // Its theme popover comes next: ⌘T waits for it, not for the gap between the two.
      if (isNew) me->_popoverComing = YES;
      [me->_popover close];
      if (isNew) {
        tsubasa_core_new_space(me->_host.core, nullptr);
        [me->_host wake];
        // Then straight into making it its own: the name, the icon, the colours.
        dispatch_async(dispatch_get_main_queue(), ^{
          [me togglePopover:8 anchor:me->_spaceButton];
        });
      } else {
        // The theme in the same place (a new popover from the space button).
        dispatch_async(dispatch_get_main_queue(), ^{
          [me togglePopover:6 anchor:me->_spaceButton];
        });
      }
    };
    NSImageView* icon = TsubasaSymbolView(item[0], 12, NSFontWeightMedium, NSColor.labelColor);
    icon.frame = NSMakeRect(10, 0, 18, 30);
    NSTextField* l = TsubasaLabel(item[1], TsubasaFont(13, NSFontWeightRegular), NSColor.labelColor);
    l.frame = NSMakeRect(40, 6, 160, 17);
    [row addSubview:icon];
    [row addSubview:l];
    [root addSubview:row];
    y += 30;
  }
  return y + 8;
}

// Dragging a space's row: it follows the pointer, the others make room, and letting go moves the
// space there (the core keeps the current space current).
- (void)dragSpaceRow:(TsubasaSpaceRow*)row phase:(int)phase y:(CGFloat)y count:(uint32_t)n {
  const CGFloat pitch = 42;
  if (phase == 0) {
    _dragGrab = y - row.frame.origin.y;
    row.layer.zPosition = 10;
    row.layer.shadowOpacity = 0.35;
    row.layer.shadowRadius = 8;
    row.layer.shadowOffset = CGSizeMake(0, 3);
    row.layer.masksToBounds = NO;
    row.fill = [NSColor.labelColor colorWithAlphaComponent:0.16];
    return;
  }
  const CGFloat top = _spaceRowsTop;
  const CGFloat at = std::clamp<CGFloat>(y - _dragGrab, top, top + (n - 1) * pitch);
  const uint32_t to = static_cast<uint32_t>(std::lround((at - top) / pitch));
  if (phase == 1) {
    row.frameOrigin = NSMakePoint(row.frame.origin.x, at);
    // The others slide to where they'd be with the row at `to`.
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.18;
      ctx.allowsImplicitAnimation = YES;
      for (TsubasaSpaceRow* r in self->_spaceRows) {
        if (r == row) continue;
        uint32_t slot = r.index;
        if (row.index < r.index && r.index <= to) slot -= 1;
        if (to <= r.index && r.index < row.index) slot += 1;
        r.animator.frameOrigin = NSMakePoint(r.frame.origin.x, top + slot * pitch);
      }
    }];
    return;
  }
  row.layer.zPosition = 0;
  row.layer.shadowOpacity = 0;
  if (to != row.index) {
    tsubasa_core_move_space(_host.core, row.index, to);
    [_host wake];
  }
  [self fillPopover:1];
}

- (CGFloat)fillMemory:(NSView*)root {
  TsubasaCore* core = _host.core;
  const CGFloat W = 320;
  root.frameSize = NSMakeSize(W, 10);
  CGFloat y = 12;
  NSTextField* title = [self heading:@"Memory" in:root y:y];
  NSTextField* total = TsubasaLabel(Megabytes(tsubasa_core_memory_mb(core)), TsubasaMono(11, NSFontWeightSemibold),
                                 NSColor.labelColor);
  total.alignment = NSTextAlignmentRight;
  total.frame = NSMakeRect(W - 114, y, 100, 16);
  [root addSubview:total];
  (void)title;
  y += 24;
  TsubasaSpaceInfo spaces[16];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 16);
  uint32_t most = 1;
  for (uint32_t i = 0; i < n; ++i) most = std::max(most, spaces[i].awake_mb);
  for (uint32_t i = 0; i < n; ++i) {
    const TsubasaSpaceInfo& s = spaces[i];
    NSTextField* name = TsubasaLabel(Str(s.name), TsubasaFont(12, NSFontWeightMedium), NSColor.labelColor);
    name.frame = NSMakeRect(14, y, 90, 16);
    NSView* track = [[NSView alloc] initWithFrame:NSMakeRect(108, y + 5, W - 108 - 80, 6)];
    track.wantsLayer = YES;
    track.layer.cornerRadius = 3;
    track.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.08].CGColor;
    CALayer* bar = [CALayer layer];
    bar.cornerRadius = 3;
    bar.backgroundColor = TsubasaColor(s.swatch, 1).CGColor;
    bar.frame = CGRectMake(0, 0, track.frame.size.width * s.awake_mb / most, 6);
    [track.layer addSublayer:bar];
    NSTextField* mb = TsubasaLabel(Megabytes(s.awake_mb), TsubasaMono(11, NSFontWeightRegular), NSColor.secondaryLabelColor);
    mb.alignment = NSTextAlignmentRight;
    mb.frame = NSMakeRect(W - 80, y, 66, 16);
    for (NSView* v in @[ name, track, mb ]) [root addSubview:v];
    y += 22;
  }
  y += 6;
  [self heading:@"Heaviest awake pages" in:root y:y];
  y += 22;
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(core, 1, pages.data(), static_cast<uint32_t>(pages.size())));
  std::vector<TsubasaPageInfo> awake;
  for (const TsubasaPageInfo& p : pages) {
    if (!(p.flags & kTsubasaPageAsleep)) awake.push_back(p);
  }
  std::sort(awake.begin(), awake.end(), [](const TsubasaPageInfo& a, const TsubasaPageInfo& b) { return a.mem_mb > b.mem_mb; });
  if (awake.size() > 5) awake.resize(5);
  __weak TsubasaBar* weak = self;
  for (const TsubasaPageInfo& p : awake) {
    TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(14, y + 3, 16, 16)];
    [fav setImage:[_host faviconForTab:p.id] letter:Str(p.fav_letter) rgb:p.fav_rgb];
    NSString* t = Str(p.title).length ? Str(p.title) : Str(p.domain);
    NSTextField* title = TsubasaLabel(t.length ? t : @"New page", TsubasaFont(12, NSFontWeightRegular), NSColor.labelColor);
    title.frame = NSMakeRect(38, y + 3, W - 38 - 140, 16);
    NSTextField* mb = TsubasaLabel(Megabytes(p.mem_mb), TsubasaMono(11, NSFontWeightRegular), NSColor.secondaryLabelColor);
    mb.alignment = NSTextAlignmentRight;
    mb.frame = NSMakeRect(W - 140, y + 3, 62, 16);
    TsubasaControl* sleep = [[TsubasaControl alloc] initWithFrame:NSMakeRect(W - 70, y, 56, 22)];
    sleep.cornerRadius = 11;
    sleep.fill = [NSColor.labelColor colorWithAlphaComponent:0.07];
    sleep.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.14];
    NSTextField* sl = TsubasaLabel(@"Sleep", TsubasaFont(11, NSFontWeightMedium), NSColor.labelColor);
    sl.alignment = NSTextAlignmentCenter;
    sl.frame = NSMakeRect(0, 3, 56, 15);
    [sleep addSubview:sl];
    const TsubasaTab tab = p.id;
    sleep.action = ^(TsubasaControl*) {
      TsubasaBar* me = weak;
      if (!me) return;
      tsubasa_core_sleep(me->_host.core, tab);
      [me->_host wake];
    };
    for (NSView* v in @[ fav, title, mb, sleep ]) [root addSubview:v];
    y += 26;
  }
  if (awake.empty()) {
    NSTextField* none = TsubasaLabel(@"Every page is asleep.", TsubasaFont(12, NSFontWeightRegular), NSColor.secondaryLabelColor);
    none.frame = NSMakeRect(14, y, W - 28, 16);
    [root addSubview:none];
    y += 22;
  }
  y += 6;
  TsubasaControl* idle = [[TsubasaControl alloc] initWithFrame:NSMakeRect(10, y, W - 20, 30)];
  idle.cornerRadius = 9;
  idle.fill = [NSColor.labelColor colorWithAlphaComponent:0.07];
  idle.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.14];
  idle.pressScale = 0.98;
  NSImageView* moon = TsubasaSymbolView(@"moon.zzz", 12, NSFontWeightMedium, NSColor.labelColor);
  moon.frame = NSMakeRect(10, 0, 18, 30);
  NSTextField* il = TsubasaLabel(@"Sleep pages idle over 1 hour", TsubasaFont(12.5, NSFontWeightMedium), NSColor.labelColor);
  il.frame = NSMakeRect(36, 7, W - 80, 16);
  [idle addSubview:moon];
  [idle addSubview:il];
  idle.action = ^(TsubasaControl*) {
    TsubasaBar* me = weak;
    if (!me) return;
    tsubasa_core_sleep_idle(me->_host.core);
    [me->_host wake];
  };
  [root addSubview:idle];
  return y + 30 + 12;
}

- (CGFloat)fillDownloads:(NSView*)root {
  if (TsubasaDownloadsOn(_host)) {
    root.frameSize = NSMakeSize(368, 10);
    __weak TsubasaBar* me = self;
    return TsubasaFillDownloadsGlance(_host, root, ^{ [me closePopover]; }, ^{
      TsubasaBar* bar = me;
      if (bar->_popover.shown && bar->_popoverKind == 4) [bar fillPopover:4];
    });
  }
  const CGFloat W = 340;
  root.frameSize = NSMakeSize(W, 10);
  CGFloat y = 12;
  [self heading:@"Downloads" in:root y:y];
  y += 24;
  NSArray<NSDictionary*>* list = _host.downloads;
  __weak TsubasaBar* weak = self;
  if (!list.count) {
    NSTextField* none = TsubasaLabel(@"Nothing downloaded yet.", TsubasaFont(12.5, NSFontWeightRegular), NSColor.secondaryLabelColor);
    none.frame = NSMakeRect(14, y, W - 28, 18);
    [root addSubview:none];
    return y + 34;
  }
  for (NSDictionary* d in [list subarrayWithRange:NSMakeRange(0, std::min<NSUInteger>(list.count, 8))]) {
    const uint32_t did = [d[@"id"] unsignedIntValue];
    const int state = [d[@"state"] intValue];
    // Held back until the person says it may land; or on its way, to be paused.
    const BOOL held = [d[@"held"] intValue] != 0, paused = [d[@"paused"] boolValue], more = state == 0 && d[@"held"];
    const CGFloat words = W - 12 - 42 - 44 - (more ? 28 : 0);
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(6, y, W - 12, 44)];
    row.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.07];
    row.pressScale = 0.985;
    row.enabled = state == 1;
    NSImageView* icon = TsubasaSymbolView(state == 2 ? @"exclamationmark.circle" : @"doc", 18, NSFontWeightRegular,
                                       state == 2 ? NSColor.systemRedColor : NSColor.secondaryLabelColor);
    icon.frame = NSMakeRect(8, 8, 26, 28);
    NSTextField* name = TsubasaLabel(d[@"name"] ?: @"", TsubasaFont(12.5, NSFontWeightMedium), NSColor.labelColor);
    name.frame = NSMakeRect(42, 5, words, 17);
    [row addSubview:icon];
    [row addSubview:name];
    if (state == 0 && !held) {
      NSView* track = [[NSView alloc] initWithFrame:NSMakeRect(42, 27, words, 4)];
      track.wantsLayer = YES;
      track.layer.cornerRadius = 2;
      track.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.1].CGColor;
      CALayer* bar = [CALayer layer];
      bar.cornerRadius = 2;
      bar.backgroundColor = NSColor.controlAccentColor.CGColor;
      bar.frame = CGRectMake(0, 0, track.frame.size.width * std::clamp([d[@"progress"] doubleValue], 0.03, 1.0), 4);
      [track.layer addSublayer:bar];
      [row addSubview:track];
    } else {
      // A download Apple Intelligence named says what it was called.
      NSString* detailText = held ? ([d[@"held"] intValue] == 2 ? @"Its connection wasn’t secure. Keep it?" : @"It could harm the Mac. Keep it?") : d[@"detail"] ?: @"";
      if ([d[@"was"] isKindOfClass:NSString.class]) {
        detailText = detailText.length ? [NSString stringWithFormat:@"%@ · was %@", detailText, d[@"was"]] : [@"was " stringByAppendingString:d[@"was"]];
      }
      NSTextField* detail = TsubasaLabel(detailText, TsubasaFont(11, NSFontWeightRegular), NSColor.secondaryLabelColor);
      detail.lineBreakMode = NSLineBreakByTruncatingMiddle;
      detail.toolTip = d[@"was"] ? [@"Named by Apple Intelligence. It was " stringByAppendingString:d[@"was"]] : nil;
      detail.frame = NSMakeRect(42, 23, words, 15);
      [row addSubview:detail];
    }
    // Cancel while it runs; show in Finder when it's done.
    TsubasaControl* act = [[TsubasaControl alloc] initWithFrame:NSMakeRect(W - 12 - 38, 9, 26, 26)];
    act.cornerRadius = 13;
    act.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.12];
    NSImageView* ai = TsubasaSymbolView(state == 0 ? @"xmark" : state == 1 ? @"magnifyingglass" : @"arrow.clockwise", 11,
                                     NSFontWeightSemibold, NSColor.secondaryLabelColor);
    ai.frame = act.bounds;
    [act addSubview:ai];
    act.toolTip = state == 0 ? @"Cancel" : state == 1 ? @"Show in Finder" : @"Remove";
    act.action = ^(TsubasaControl*) {
      [weak.host download:did action:state == 0 ? 2 : state == 1 ? 1 : 3];
    };
    [row addSubview:act];
    if (more) {
      TsubasaControl* also = [[TsubasaControl alloc] initWithFrame:NSOffsetRect(act.frame, -28, 0)];
      also.cornerRadius = 13;
      also.hoverFill = act.hoverFill;
      NSImageView* i = TsubasaSymbolView(held ? @"checkmark" : paused ? @"play.fill" : @"pause.fill", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor);
      i.frame = also.bounds;
      [also addSubview:i];
      also.toolTip = held ? @"Keep it" : paused ? @"Resume" : @"Pause";
      also.action = ^(TsubasaControl*) { [weak.host download:did action:held ? 6 : paused ? 5 : 4]; };
      [row addSubview:also];
    }
    row.action = ^(TsubasaControl*) {
      [weak.host download:did action:0];
    };
    [root addSubview:row];
    y += 46;
  }
  return y + 8;
}

- (CGFloat)fillExtensions:(NSView*)root {
  const CGFloat W = 320;
  root.frameSize = NSMakeSize(W, 10);
  CGFloat y = 12;
  [self heading:@"Extensions" in:root y:y];
  y += 24;
  NSArray<NSDictionary*>* list = _host.extensions;
  __weak TsubasaBar* weak = self;
  if (!list.count) {
    NSTextField* none = TsubasaLabel(@"No extensions with buttons.", TsubasaFont(12.5, NSFontWeightRegular), NSColor.secondaryLabelColor);
    none.frame = NSMakeRect(14, y, W - 28, 18);
    [root addSubview:none];
    y += 28;
  }
  for (NSDictionary* e in list) {
    NSString* eid = e[@"id"];
    const BOOL pinned = [e[@"pinned"] boolValue];
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(6, y, W - 12, 34)];
    row.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.07];
    row.pressScale = 0.985;
    NSView* icon;
    if (NSImage* img = e[@"icon"]) {
      NSImageView* v = [NSImageView imageViewWithImage:img];
      v.imageScaling = NSImageScaleProportionallyUpOrDown;
      icon = v;
    } else {
      TsubasaFavicon* f = [[TsubasaFavicon alloc] initWithFrame:NSZeroRect];
      [f setImage:nil letter:[e[@"name"] length] ? [e[@"name"] substringToIndex:1] : @"?" rgb:_look.accent];
      icon = f;
    }
    icon.frame = NSMakeRect(10, 8, 18, 18);
    NSTextField* name = TsubasaLabel(e[@"name"] ?: @"", TsubasaFont(12.5, NSFontWeightRegular), NSColor.labelColor);
    name.frame = NSMakeRect(38, 8, W - 12 - 38 - 40, 17);
    TsubasaControl* pin = [[TsubasaControl alloc] initWithFrame:NSMakeRect(W - 12 - 34, 4, 26, 26)];
    pin.cornerRadius = 13;
    pin.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.12];
    pin.toolTip = pinned ? @"Unpin from the tab bar" : @"Pin to the tab bar";
    NSImageView* pi = TsubasaSymbolView(pinned ? @"pin.fill" : @"pin", 11, NSFontWeightSemibold,
                                     pinned ? NSColor.controlAccentColor : NSColor.secondaryLabelColor);
    pi.frame = pin.bounds;
    [pin addSubview:pi];
    pin.action = ^(TsubasaControl*) {
      [weak.host extension:eid action:pinned ? 2 : 1];
    };
    row.action = ^(TsubasaControl*) {
      TsubasaBar* me = weak;
      [me->_popover close];
      [me.host extension:eid action:0];
    };
    for (NSView* v in @[ icon, name, pin ]) [row addSubview:v];
    [root addSubview:row];
    y += 36;
  }
  NSBox* line = [[NSBox alloc] initWithFrame:NSMakeRect(14, y + 3, W - 28, 1)];
  line.boxType = NSBoxSeparator;
  [root addSubview:line];
  y += 8;
  for (NSArray* item in @[ @[ @"puzzlepiece.extension", @"Manage extensions", @3 ], @[ @"bag", @"Chrome Web Store", @4 ] ]) {
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(6, y, W - 12, 30)];
    row.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.07];
    NSImageView* icon = TsubasaSymbolView(item[0], 12, NSFontWeightMedium, NSColor.labelColor);
    icon.frame = NSMakeRect(10, 0, 18, 30);
    NSTextField* l = TsubasaLabel(item[1], TsubasaFont(12.5, NSFontWeightRegular), NSColor.labelColor);
    l.frame = NSMakeRect(38, 6, W - 60, 17);
    [row addSubview:icon];
    [row addSubview:l];
    const uint32_t action = [item[2] unsignedIntValue];
    row.action = ^(TsubasaControl*) {
      TsubasaBar* me = weak;
      [me->_popover close];
      [me.host extension:@"" action:action];
    };
    [root addSubview:row];
    y += 30;
  }
  return y + 10;
}

- (CGFloat)fillLayout:(NSView*)root {
  const CGFloat W = 340;
  root.frameSize = NSMakeSize(W, 10);
  CGFloat y = 12;
  [self heading:@"Layout" in:root y:y];
  y += 24;
  const TsubasaLook& look = _look;
  struct Row {
    NSString* label;
    NSArray<NSString*>* options;
    uint32_t which;
    NSInteger selected;
  };
  // Focus offers glow, hairline and lift only (values 0, 1, 3).
  const NSInteger ring = look.ring == 3 ? 2 : (look.ring == 1 ? 1 : 0);
  const Row rows[] = {
      {@"Spacing", @[ @"Tight", @"Compact", @"Relaxed", @"Airy" ], 0, static_cast<NSInteger>(look.spacing)},
      {@"Corners", @[ @"Squircle", @"Round" ], 1, look.continuous ? 0 : 1},
      // Concentric window corners: the window's corners follow the pages' (on, off).
      {@"Window", @[ @"Concentric", @"System" ], 20, look.concentric ? 0 : 1},
      {@"Focus", @[ @"Glow", @"Hairline", @"Lift only" ], 2, ring},
      {@"Folders", @[ @"Spine", @"Outline" ], 3, static_cast<NSInteger>(look.folders)},
      {@"Tab bar", @[ @"Bottom", @"Top" ], 4, static_cast<NSInteger>(look.bar_top)},
  };
  __weak TsubasaBar* weak = self;
  for (const Row& r : rows) {
    NSTextField* l = TsubasaLabel(r.label, TsubasaFont(12.5, NSFontWeightMedium), NSColor.labelColor);
    l.frame = NSMakeRect(14, y + 4, 70, 17);
    TsubasaSegments* seg = [[TsubasaSegments alloc] initWithLabels:r.options height:26 width:W - 88 - 14];
    [seg select:r.selected animated:NO];
    seg.frameOrigin = NSMakePoint(88, y - 1);
    const uint32_t which = r.which;
    seg.onPick = ^(NSInteger i) {
      TsubasaBar* me = weak;
      if (!me) return;
      uint32_t v = static_cast<uint32_t>(i);
      if (which == 2 && v == 2) v = 3;
      if (which == 20) v = i == 0 ? 1 : 0;
      tsubasa_core_set(me->_host.core, which, v);
      [me->_host wake];
    };
    [root addSubview:l];
    [root addSubview:seg];
    y += 32;
  }
  return y + 6;
}

@end
