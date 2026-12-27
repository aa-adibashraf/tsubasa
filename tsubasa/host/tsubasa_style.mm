// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.

#import "tsubasa_style.h"

#include <algorithm>

NSColor* TsubasaColor(TsubasaRgb c, CGFloat alpha) {
  return [NSColor colorWithSRGBRed:c.r green:c.g blue:c.b alpha:alpha];
}

NSColor* TsubasaFg(const TsubasaLook& look, CGFloat alpha) {
  return TsubasaColor(look.fg, alpha);
}

NSFont* TsubasaFont(CGFloat size, NSFontWeight weight) {
  return [NSFont systemFontOfSize:size weight:weight];
}

NSFont* TsubasaMono(CGFloat size, NSFontWeight weight) {
  return [NSFont monospacedSystemFontOfSize:size weight:weight];
}

NSImage* TsubasaSymbol(NSString* name, CGFloat size, NSFontWeight weight) {
  NSImage* image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
  NSImageSymbolConfiguration* config = [NSImageSymbolConfiguration configurationWithPointSize:size weight:weight];
  return [image imageWithSymbolConfiguration:config];
}

NSImageView* TsubasaSymbolView(NSString* name, CGFloat size, NSFontWeight weight, NSColor* tint) {
  NSImageView* v = [NSImageView imageViewWithImage:TsubasaSymbol(name, size, weight) ?: [[NSImage alloc] init]];
  v.contentTintColor = tint;
  v.imageScaling = NSImageScaleProportionallyDown;
  return v;
}

NSTextField* TsubasaLabel(NSString* text, NSFont* font, NSColor* color) {
  NSTextField* l = [NSTextField labelWithString:text];
  l.font = font;
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingTail;
  l.maximumNumberOfLines = 1;
  l.cell.truncatesLastVisibleLine = YES;
  return l;
}

CGFloat TsubasaTextWidth(NSTextField* label) {
  return ceil([label.attributedStringValue size].width) + 4;
}

void TsubasaSetAppearance(NSView* view, const TsubasaLook& look) {
  NSString* name = look.dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua;
  if (![view.appearance.name isEqualToString:name]) view.appearance = [NSAppearance appearanceNamed:name];
}

NSString* TsubasaLookKey(const TsubasaLook& look) {
  // Every page's tab and grip asks for the same look's, each time the lists change.
  static TsubasaLook last;
  static NSString* key;
  if (key && !memcmp(&last, &look, sizeof look)) return key;
  last = look;
  key = [NSString stringWithFormat:@"%u|%.3f|%.3f,%.3f,%.3f|%.3f,%.3f,%.3f|%u|%u|%u|%u,%.1f", look.dark, look.ui, look.fg.r, look.fg.g,
                                    look.fg.b, look.accent.r, look.accent.g, look.accent.b, look.bar_top, look.window_buttons,
                                    look.tab_titles * 2 + look.ai_tab_titles, look.concentric, look.radius];
  return key;
}

NSAppearance* TsubasaAppearance(const TsubasaLook& look) {
  return [NSAppearance appearanceNamed:look.dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
}

// --- Glass ---

TsubasaLook TsubasaGlassLook(TsubasaLook look) {
  look.dark = 1;
  look.fg = TsubasaRgb{1, 1, 1};
  return look;
}

CGFloat TsubasaGlassBleed(void) {
  if (@available(macOS 27.0, *)) return 3;
  return 0;
}

void TsubasaShadeGlass(NSView* glass, CGFloat radius) {
  NSView* content = TsubasaGlassContent(glass);
  content.wantsLayer = YES;
  CALayer* shade = [CALayer layer];
  shade.name = @"tsubasa-shade";
  shade.backgroundColor = TsubasaGlassTint().CGColor;
  const CGFloat bleed = TsubasaGlassBleed();
  shade.cornerRadius = radius + bleed;
  shade.cornerCurve = kCACornerCurveContinuous;
  shade.frame = CGRectInset(content.layer.bounds, -bleed, -bleed);
  shade.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  shade.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null, @"cornerRadius" : NSNull.null};
  [content.layer insertSublayer:shade atIndex:0];
}

NSColor* TsubasaGlassTint(void) {
  return [NSColor colorWithWhite:0.03 alpha:0.5];
}

// Glass whose corners can differ (macOS 27's corner configurations): the ones in the window's
// corners follow the window's.
API_AVAILABLE(macos(26.0))
@interface TsubasaGlassView : NSGlassEffectView
@property(nonatomic) CGFloat windowRadius;        // 0: every corner is cornerRadius
@property(nonatomic) uint32_t windowCorners;      // 1 bottom left, 2 bottom right, 4 top left, 8 top right
@end
@implementation TsubasaGlassView
- (NSViewCornerConfiguration*)cornerConfiguration API_AVAILABLE(macos(27.0)) {
  if (self.windowRadius <= 0 || !self.windowCorners) return [super cornerConfiguration];
  auto at = ^(uint32_t corner) {
    return [NSViewCornerRadius fixedRadius:self.windowCorners & corner ? self.windowRadius : self.cornerRadius];
  };
  // AppKit's top is where y is greatest: in a flipped view (the bar) that's the bottom.
  const BOOL down = self.superview.isFlipped;
  return [NSViewCornerConfiguration configurationWithTopLeftRadius:at(down ? 1 : 4) topRightRadius:at(down ? 2 : 8)
                                                  bottomLeftRadius:at(down ? 4 : 1) bottomRightRadius:at(down ? 8 : 2)];
}
@end

void TsubasaSetGlassWindowCorners(NSView* glass, uint32_t corners, CGFloat radius) {
  if (@available(macOS 27.0, *)) {
    if (![glass isKindOfClass:TsubasaGlassView.class]) return;
    TsubasaGlassView* g = static_cast<TsubasaGlassView*>(glass);
    if (g.windowCorners == corners && g.windowRadius == radius) return;
    g.windowCorners = corners;
    g.windowRadius = radius;
    [g invalidateCornerConfiguration];
  }
}

NSView* TsubasaMakeGlass(CGFloat radius, BOOL strong) {
  TsubasaPassView* content = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  if (@available(macOS 26, *)) {
    NSGlassEffectView* g = [[TsubasaGlassView alloc] initWithFrame:NSZeroRect];
    g.cornerRadius = radius;
    g.contentView = content;
    if (strong) {
      g.style = NSGlassEffectViewStyleRegular;
    }
    return g;
  }
  NSVisualEffectView* v = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
  v.material = strong ? NSVisualEffectMaterialPopover : NSVisualEffectMaterialHUDWindow;
  v.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  v.state = NSVisualEffectStateActive;
  v.wantsLayer = YES;
  v.layer.cornerRadius = radius;
  v.layer.cornerCurve = kCACornerCurveContinuous;
  v.layer.masksToBounds = YES;
  content.frame = v.bounds;
  content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [v addSubview:content];
  return v;
}

NSView* TsubasaGlassContent(NSView* glass) {
  if (@available(macOS 26, *)) {
    if ([glass isKindOfClass:NSGlassEffectView.class]) {
      return static_cast<NSGlassEffectView*>(glass).contentView;
    }
    if ([glass isKindOfClass:NSGlassEffectContainerView.class]) {
      return static_cast<NSGlassEffectContainerView*>(glass).contentView;
    }
  }
  return glass.subviews.firstObject ?: glass;
}

void TsubasaSetGlassRadius(NSView* glass, CGFloat radius) {
  for (CALayer* l in TsubasaGlassContent(glass).layer.sublayers) {
    const CGFloat r = radius + TsubasaGlassBleed();
    if ([l.name isEqualToString:@"tsubasa-shade"] && l.cornerRadius != r) l.cornerRadius = r;
  }
  if (@available(macOS 26, *)) {
    if ([glass isKindOfClass:NSGlassEffectView.class]) {
      NSGlassEffectView* g = static_cast<NSGlassEffectView*>(glass);
      if (g.cornerRadius != radius) g.cornerRadius = radius;
      return;
    }
  }
  glass.layer.cornerRadius = radius;
}

void TsubasaSetGlassTint(NSView* glass, NSColor* tint) {
  if (@available(macOS 26, *)) {
    if ([glass isKindOfClass:NSGlassEffectView.class]) {
      static_cast<NSGlassEffectView*>(glass).tintColor = tint;
      return;
    }
  }
  glass.layer.backgroundColor = tint.CGColor;
}

NSView* TsubasaMakeGlassGroup(void) {
  TsubasaPassView* content = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  if (@available(macOS 26, *)) {
    NSGlassEffectContainerView* c = [[NSGlassEffectContainerView alloc] initWithFrame:NSZeroRect];
    c.spacing = 8;
    c.contentView = content;
    return c;
  }
  TsubasaPassView* c = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [c addSubview:content];
  return c;
}

// --- Animation ---

void TsubasaAnimate(CALayer* layer, NSString* key, id to, CFTimeInterval duration) {
  id from = [layer.presentationLayer valueForKeyPath:key] ?: [layer valueForKeyPath:key];
  [layer setValue:to forKeyPath:key];
  if (duration <= 0) {
    [layer removeAnimationForKey:key];
    return;
  }
  CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:key];
  a.fromValue = from;
  a.toValue = to;
  a.duration = duration;
  a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  [layer addAnimation:a forKey:key];
}

CATransform3D TsubasaScaleAboutCentre(CGSize size, CGFloat scale, CGFloat dy) {
  CATransform3D t = CATransform3DMakeTranslation(size.width / 2, size.height / 2 + dy, 0);
  t = CATransform3DScale(t, scale, scale, 1);
  return CATransform3DTranslate(t, -size.width / 2, -size.height / 2, 0);
}

// --- Views ---

@implementation TsubasaPassView
- (BOOL)isFlipped {
  return YES;
}
- (NSView*)hitTest:(NSPoint)point {
  NSView* v = [super hitTest:point];
  return v == self ? nil : v;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
@end

// The words showing in a view: its labels, not a favicon's letter, a shortcut's keycaps or the words
// of a control inside it.
static void TsubasaWordsIn(NSView* view, NSMutableArray<NSString*>* out) {
  for (NSView* v in view.subviews) {
    if (v.hidden || [v isKindOfClass:TsubasaControl.class] || [v isKindOfClass:TsubasaFavicon.class] ||
        [v.identifier isEqualToString:@"keycaps"]) {
      continue;
    }
    if ([v isKindOfClass:NSTextField.class]) {
      NSString* s = [((NSTextField*)v).stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      if (s.length) [out addObject:s];
    } else {
      TsubasaWordsIn(v, out);
    }
  }
}
static void TsubasaControlsIn(NSView* view, NSMutableArray<TsubasaControl*>* out) {
  for (NSView* v in view.subviews) {
    if (v.hidden) continue;
    if ([v isKindOfClass:TsubasaControl.class]) {
      if (((TsubasaControl*)v).action) [out addObject:(TsubasaControl*)v];
    } else {
      TsubasaControlsIn(v, out);
    }
  }
}

@implementation TsubasaControl {
  BOOL _pressed;
}

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _pressScale = 0.94;
    self.accessibilityRole = NSAccessibilityButtonRole;
    _enabled = YES;
    _cornerRadius = 8;
    self.layer.cornerRadius = 8;
  }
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
- (NSView*)hitTest:(NSPoint)point {
  if (self.hidden || self.alphaValue < 0.05) return nil;
  const NSPoint p = [self convertPoint:point fromView:self.superview];
  if (!NSPointInRect(p, self.bounds)) return nil;
  // A control inside this one (a row's own button: a space's sleep, an extension's pin) takes
  // its own hits; everything else inside is this control's.
  for (NSView* sub in self.subviews.reverseObjectEnumerator) {
    NSView* hit = [sub hitTest:p];
    if ([hit isKindOfClass:TsubasaControl.class]) return hit;
  }
  return self;
}

- (void)setOnDrop:(BOOL (^)(NSPasteboard*))drop {
  _onDrop = [drop copy];
  if (drop) [self registerForDraggedTypes:@[ NSPasteboardTypeURL, NSPasteboardTypeString ]]; else [self unregisterDraggedTypes];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
  if (!self.onDrop) return NSDragOperationNone;
  [self setTsubasaHovered:YES];
  return (info.draggingSourceOperationMask & NSDragOperationCopy) ? NSDragOperationCopy : NSDragOperationLink;
}
- (void)draggingExited:(id<NSDraggingInfo>)info {
  [self setTsubasaHovered:NO];
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
  [self setTsubasaHovered:NO];
  return self.onDrop && self.onDrop(info.draggingPasteboard);
}

- (void)resetCursorRects {
  if (_enabled && self.action) [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor];
}

- (void)setCornerRadius:(CGFloat)r {
  _cornerRadius = r;
  self.layer.cornerRadius = r;
  self.layer.cornerCurve = kCACornerCurveContinuous;
}

- (void)setFill:(NSColor*)fill {
  _fill = fill;
  [self updateFill:0.12];
}

- (void)setHoverFill:(NSColor*)fill {
  _hoverFill = fill;
  [self updateFill:0];
}

- (void)updateFill:(CFTimeInterval)duration {
  NSColor* c = (_hovered && _enabled && _hoverFill) ? _hoverFill : _fill;
  CGColorRef to = c ? c.CGColor : NSColor.clearColor.CGColor;
  if (self.layer.backgroundColor && CGColorEqualToColor(self.layer.backgroundColor, to)) return;
  TsubasaAnimate(self.layer, @"backgroundColor", (__bridge id)to, duration);
}

- (void)setTsubasaHovered:(BOOL)hovered {
  if (hovered == _hovered) return;
  _hovered = hovered;
  [self updateFill:hovered ? 0.08 : 0.18];
  if (self.onHover) self.onHover(self, hovered);
}

// --- VoiceOver ---
//
// A control is a button, called by the label its owner gave it, else by the words in it, else by its
// tooltip (without the shortcut at its end). The controls inside it are its actions.

- (BOOL)isAccessibilityElement {
  return self.action != nil;
}
- (BOOL)isAccessibilityEnabled {
  return _enabled;
}
- (NSString*)accessibilityLabel {
  NSString* given = [super accessibilityLabel];
  if (given.length) return given;
  NSMutableArray<NSString*>* words = [NSMutableArray array];
  TsubasaWordsIn(self, words);
  if (words.count) return [words componentsJoinedByString:@", "];
  NSString* tip = [self.toolTip componentsSeparatedByString:@"\n"].firstObject;
  const NSRange keys = [tip rangeOfString:@" (" options:NSBackwardsSearch];
  return keys.location != NSNotFound && [tip hasSuffix:@")"] ? [tip substringToIndex:keys.location] : tip;
}
- (NSString*)accessibilityHelp {
  return [self.toolTip isEqualToString:self.accessibilityLabel] ? nil : self.toolTip;
}
- (NSArray*)accessibilityChildren {
  // Only what can be typed in (a name being changed).
  NSMutableArray* fields = [NSMutableArray array];
  for (NSView* v in self.subviews) {
    if (!v.hidden && [v isKindOfClass:NSTextField.class] && ((NSTextField*)v).editable) [fields addObject:v];
  }
  return NSAccessibilityUnignoredChildren(fields);
}
- (BOOL)accessibilityPerformPress {
  if (!_enabled || !self.action) return NO;
  self.action(self);
  return YES;
}
- (BOOL)accessibilityPerformShowMenu {
  NSMenu* menu = self.menuProvider ? self.menuProvider() : nil;
  if (!menu) return NO;
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(self.bounds)) inView:self];
  return YES;
}
- (NSArray<NSAccessibilityCustomAction*>*)accessibilityCustomActions {
  NSMutableArray<TsubasaControl*>* inner = [NSMutableArray array];
  TsubasaControlsIn(self, inner);
  NSMutableArray* actions = [NSMutableArray array];
  for (TsubasaControl* c in inner) {
    NSString* name = c.accessibilityLabel;
    if (!name.length) continue;
    __weak TsubasaControl* weak = c;
    [actions addObject:[[NSAccessibilityCustomAction alloc] initWithName:name handler:^BOOL { return [weak accessibilityPerformPress]; }]];
  }
  return actions;
}

- (void)setPressed:(BOOL)pressed {
  if (pressed == _pressed) return;
  _pressed = pressed;
  CASpringAnimation* a = [CASpringAnimation animationWithKeyPath:@"transform"];
  a.fromValue = [NSValue valueWithCATransform3D:self.layer.presentationLayer ? self.layer.presentationLayer.transform
                                                                              : self.layer.transform];
  const CATransform3D to = pressed ? TsubasaScaleAboutCentre(self.bounds.size, _pressScale, 0) : CATransform3DIdentity;
  a.toValue = [NSValue valueWithCATransform3D:to];
  a.mass = 1;
  a.stiffness = pressed ? 900 : 500;
  a.damping = pressed ? 50 : 22;
  a.duration = a.settlingDuration;
  self.layer.transform = to;
  [self.layer addAnimation:a forKey:@"press"];
}

- (void)mouseDown:(NSEvent*)event {
  if (!_enabled) return;
  if ((event.modifierFlags & NSEventModifierFlagControl) && self.menuProvider) {
    [self rightMouseDown:event];
    return;
  }
  [self setPressed:YES];
}

- (void)rightMouseDown:(NSEvent*)event {
  NSMenu* menu = self.menuProvider ? self.menuProvider() : nil;
  if (menu) {
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
  } else {
    [super rightMouseDown:event];
  }
}

- (void)mouseDragged:(NSEvent*)event {
  if (!_enabled) return;
  const NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  [self setPressed:NSPointInRect(p, self.bounds)];
}

- (void)mouseUp:(NSEvent*)event {
  if (!_enabled) return;
  const NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  [self setPressed:NO];
  if (NSPointInRect(p, self.bounds) && self.action) {
    self.action(self);
  }
}
@end

@implementation TsubasaFavicon {
  NSImageView* _image;
  NSTextField* _letter;
}
// A picture of what its row or tab already says.
- (BOOL)isAccessibilityElement {
  return NO;
}
- (NSArray*)accessibilityChildren {
  return @[];
}

- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _image = [[NSImageView alloc] initWithFrame:self.bounds];
    _image.imageScaling = NSImageScaleProportionallyUpOrDown;
    _image.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _letter = TsubasaLabel(@"", TsubasaFont(10, NSFontWeightBold), NSColor.whiteColor);
    _letter.alignment = NSTextAlignmentCenter;
    [self addSubview:_image];
    [self addSubview:_letter];
  }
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
  const NSSize s = self.bounds.size;
  self.layer.cornerRadius = s.width * 0.26;
  _letter.font = TsubasaFont(std::max<CGFloat>(7, s.width * 0.56), NSFontWeightBold);
  const CGFloat h = _letter.intrinsicContentSize.height;
  _letter.frame = NSMakeRect(0, (s.height - h) / 2, s.width, h);
}

- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  self.needsLayout = YES;
}

- (void)setImage:(NSImage*)image letter:(NSString*)letter rgb:(TsubasaRgb)rgb {
  _image.image = image;
  _image.hidden = image == nil;
  _letter.hidden = image != nil;
  _letter.stringValue = letter ?: @"";
  self.layer.backgroundColor = image ? nil : TsubasaColor(rgb, 1).CGColor;
  self.needsLayout = YES;
}
@end

NSView* TsubasaKeycaps(NSString* keys, const TsubasaLook& look, CGFloat height) {
  TsubasaPassView* row = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  row.identifier = @"keycaps";
  CGFloat x = 0;
  for (NSString* k in [keys componentsSeparatedByString:@" "]) {
    if (!k.length) continue;
    NSTextField* l = TsubasaLabel(k, TsubasaFont(height * 0.58, NSFontWeightMedium), TsubasaFg(look, 0.62));
    l.alignment = NSTextAlignmentCenter;
    const CGFloat w = std::max(height, TsubasaTextWidth(l) + 8);
    NSView* cap = [[NSView alloc] initWithFrame:NSMakeRect(x, 0, w, height)];
    cap.wantsLayer = YES;
    cap.layer.cornerRadius = 4;
    cap.layer.cornerCurve = kCACornerCurveContinuous;
    cap.layer.backgroundColor = TsubasaFg(look, 0.08).CGColor;
    cap.layer.borderColor = TsubasaFg(look, 0.10).CGColor;
    cap.layer.borderWidth = 0.5;
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(0, (height - lh) / 2, w, lh);
    [cap addSubview:l];
    [row addSubview:cap];
    x += w + 3;
  }
  row.frame = NSMakeRect(0, 0, std::max<CGFloat>(0, x - 3), height);
  return row;
}

BOOL TsubasaForgetForeignResponder(NSWindow* window) {
  NSResponder* r = window.firstResponder;
  if (!r || r == window) return NO;
  NSWindow* owner = [r isKindOfClass:NSWindow.class] ? (NSWindow*)r : [r isKindOfClass:NSView.class] ? ((NSView*)r).window : window;
  if (owner == window) return NO;
  [window makeFirstResponder:nil];
  return YES;
}

@implementation TsubasaSegments {
  NSView* _track;
  NSView* _lens;
  CALayer* _lensFill;  // inside the lens: glass alone barely tints
  NSArray<TsubasaControl*>* _items;
  NSArray<NSTextField*>* _labels;
  CGFloat _h;
}
@synthesize selected = _selected;

- (instancetype)initWithLabels:(NSArray<NSString*>*)names height:(CGFloat)h width:(CGFloat)width {
  if (!(self = [super initWithFrame:NSZeroRect])) return nil;
  _selected = -1;
  _h = h;
  const CGFloat inset = 3, ih = h - 2 * inset;
  _track = [[NSView alloc] initWithFrame:NSZeroRect];
  _track.wantsLayer = YES;
  _track.layer.cornerCurve = kCACornerCurveContinuous;
  [self addSubview:_track];
  _lens = TsubasaMakeGlass(ih / 2, NO);
  NSView* lensContent = TsubasaGlassContent(_lens);
  lensContent.wantsLayer = YES;
  _lensFill = [CALayer layer];
  _lensFill.cornerRadius = ih / 2;
  _lensFill.cornerCurve = kCACornerCurveContinuous;
  _lensFill.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  _lensFill.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
  [lensContent.layer addSublayer:_lensFill];
  [self addSubview:_lens];
  NSMutableArray* items = [NSMutableArray array];
  NSMutableArray* labels = [NSMutableArray array];
  const CGFloat font = std::clamp<CGFloat>(h * 0.375, 10.5, 12.5);
  NSMutableArray<NSNumber*>* widths = [NSMutableArray array];
  for (NSString* n in names) {
    NSTextField* l = TsubasaLabel(n, TsubasaFont(font, NSFontWeightSemibold), NSColor.secondaryLabelColor);
    l.alignment = NSTextAlignmentCenter;
    [labels addObject:l];
    const CGFloat w = TsubasaTextWidth(l) + 22;
    [widths addObject:@(w)];
  }
  const CGFloat share = width > 0 ? (width - 2 * inset) / std::max<NSUInteger>(names.count, 1) : 0;
  CGFloat x = inset;
  __weak TsubasaSegments* weak = self;
  for (NSUInteger i = 0; i < names.count; ++i) {
    const CGFloat w = share > 0 ? share : widths[i].doubleValue;
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(x, inset, w, ih)];
    c.cornerRadius = ih / 2;
    c.pressScale = 0.96;
    c.accessibilityRole = NSAccessibilityRadioButtonRole;
    c.accessibilityValue = @NO;
    NSTextField* l = labels[i];
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(0, (ih - lh) / 2, w, lh);
    [c addSubview:l];
    c.action = ^(TsubasaControl*) {
      TsubasaSegments* me = weak;
      if (!me) return;
      const BOOL changed = me->_selected != static_cast<NSInteger>(i);
      [me select:static_cast<NSInteger>(i) animated:YES];
      if (changed && me.onPick) me.onPick(static_cast<NSInteger>(i));
    };
    [self addSubview:c];
    [items addObject:c];
    x += w;
  }
  _items = items;
  _labels = labels;
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityRadioGroupRole;
  self.frameSize = NSMakeSize(x + inset, h);
  _track.frame = self.bounds;
  _track.layer.cornerRadius = h / 2;
  [self updateColours];
  return self;
}

- (BOOL)isFlipped {
  return YES;
}

- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self updateColours];
}

- (void)updateColours {
  const BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[
    NSAppearanceNameAqua, NSAppearanceNameDarkAqua
  ]] == NSAppearanceNameDarkAqua;
  _track.layer.backgroundColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.06 : 0.05].CGColor;
  // Dark: a light lens; light: a white one, as the system's.
  TsubasaSetGlassTint(_lens, dark ? [NSColor colorWithWhite:1 alpha:0.16] : nil);
  _lensFill.backgroundColor = [NSColor colorWithWhite:1 alpha:dark ? 0.06 : 0.95].CGColor;
  _lensFill.frame = TsubasaGlassContent(_lens).layer.bounds;
  _lens.wantsLayer = YES;
  _lens.layer.shadowOpacity = dark ? 0 : 0.12;
  _lens.layer.shadowRadius = 2;
  _lens.layer.shadowOffset = CGSizeMake(0, -0.5);
  for (TsubasaControl* c in _items) c.hoverFill = [NSColor colorWithWhite:dark ? 1 : 0 alpha:0.05];
}

- (void)select:(NSInteger)index animated:(BOOL)animated {
  if (index == _selected || index < 0 || index >= static_cast<NSInteger>(_items.count)) return;
  _selected = index;
  const NSRect to = _items[static_cast<NSUInteger>(index)].frame;
  for (NSUInteger i = 0; i < _labels.count; ++i) {
    _items[i].accessibilityValue = @(static_cast<NSInteger>(i) == index);
    _labels[i].textColor = static_cast<NSInteger>(i) == index ? NSColor.labelColor : NSColor.secondaryLabelColor;
  }
  if (!animated || NSIsEmptyRect(_lens.frame)) {
    _lens.frame = to;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _lensFill.frame = CGRectMake(0, 0, to.size.width, to.size.height);
    [CATransaction commit];
    return;
  }
  _lensFill.frame = CGRectMake(0, 0, to.size.width, to.size.height);
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.32;
    ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.25 :1.35 :0.4 :1];  // a little overshoot
    ctx.allowsImplicitAnimation = YES;
    self->_lens.animator.frame = to;
  }];
}
@end

@implementation TsubasaHoverRoot {
  NSArray<id<TsubasaHoverable>>* _hovered;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* area in self.trackingAreas) [self removeTrackingArea:area];
  [self addTrackingArea:[[NSTrackingArea alloc]
                            initWithRect:NSZeroRect
                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                         NSTrackingActiveAlways | NSTrackingInVisibleRect
                                   owner:self
                                userInfo:nil]];
}
- (void)hoverAt:(NSEvent*)event {
  NSMutableArray<id<TsubasaHoverable>>* path = [NSMutableArray array];
  NSView* hit = nil;
  if (event) {
    const NSPoint p = [self.superview convertPoint:event.locationInWindow fromView:nil];
    hit = [self hitTest:p];
    for (NSView* v = hit; v && v != self; v = v.superview) {
      if ([v conformsToProtocol:@protocol(TsubasaHoverable)]) [path addObject:static_cast<id<TsubasaHoverable>>(v)];
    }
  }
  for (id<TsubasaHoverable> old in _hovered) {
    if (![path containsObject:old]) [old setTsubasaHovered:NO];
  }
  for (id<TsubasaHoverable> now in path) {
    if (![_hovered containsObject:now]) [now setTsubasaHovered:YES];
  }
  _hovered = path;
  if (event) TsubasaPointAt(hit);
}
- (void)mouseMoved:(NSEvent*)event {
  [self hoverAt:event];
}
- (void)mouseEntered:(NSEvent*)event {
  [self hoverAt:event];
}
- (void)mouseExited:(NSEvent*)event {
  [self hoverAt:nil];
}
- (void)didAddSubview:(NSView*)subview {
  [super didAddSubview:subview];
  _hovered = @[];  // refilled: the old rows are gone
}
@end

TsubasaControl* TsubasaControlAt(NSView* view) {
  for (NSView* v = view; v; v = v.superview) {
    if ([v isKindOfClass:TsubasaControl.class]) {
      TsubasaControl* c = static_cast<TsubasaControl*>(v);
      return c.enabled && c.action && !c.hidden ? c : nil;
    }
  }
  return nil;
}

void TsubasaPointAt(NSView* view) {
  static NSCursor* shown = nil;
  // A view may name its own cursor (a page's edge: resize), else a control's is the hand.
  NSCursor* want = nil;
  for (NSView* v = view; v && !want; v = v.superview) {
    if ([v respondsToSelector:@selector(tsubasaCursor)]) want = [static_cast<id>(v) tsubasaCursor];
  }
  if (!want && TsubasaControlAt(view)) want = NSCursor.pointingHandCursor;
  if (!want && !shown) return;  // over a page or Tsubasa's own surface: leave the cursor alone
  shown = want;
  dispatch_async(dispatch_get_main_queue(), ^{
    [(want ?: NSCursor.arrowCursor) set];
  });
}
