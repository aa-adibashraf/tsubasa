// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// What sits above the strip and the tab bar, other than the command panel:
//   - Peek: a page opened from a link without adding a column, in a card over
//     a dimmed strip (Open as page, Mini window, close);
//   - the mini window: a small floating window holding one page;
//   - the ⌃⇥ switcher: recent pages as cards over a radial blur, stepped with
//     ⇥ while ⌃ is held, chosen when ⌃ is let go;
//   - Overview (⌥⌘O): every page in the space as a card; click one to go there;
//   - hover previews over the dock.
// A float's page is its own column view, moved into the card or window (the
// strip leaves floating pages alone) and handed back after.

#import "tsubasa_views.h"

#import <objc/message.h>

#include <algorithm>
#include <cmath>
#include <vector>

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

// A radial mask: opaque in the middle, clear at the edges.
NSImage* RadialMask(NSSize size) {
  return [NSImage imageWithSize:size
                        flipped:NO
                 drawingHandler:^BOOL(NSRect rect) {
                   // ⌘T's: strongest in the middle, gone at the edges.
                   NSGradient* g = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithWhite:0 alpha:0.9], 0.0,
                                                                                  [NSColor colorWithWhite:0 alpha:0.45], 0.55,
                                                                                  [NSColor colorWithWhite:0 alpha:0.0], 1.0, nil];
                   [g drawInRect:rect relativeCenterPosition:NSZeroPoint];
                   return YES;
                 }];
}

NSView* SnapshotView(NSImage* image, NSRect frame, CGFloat radius) {
  NSView* v = [[NSView alloc] initWithFrame:frame];
  v.wantsLayer = YES;
  v.layer.cornerRadius = radius;
  v.layer.cornerCurve = kCACornerCurveContinuous;
  v.layer.masksToBounds = YES;
  v.layer.backgroundColor = [NSColor colorWithWhite:0.5 alpha:0.18].CGColor;
  v.layer.contentsGravity = kCAGravityResizeAspectFill;
  v.layer.contents = image;
  v.layer.borderWidth = 0.5;
  v.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.16].CGColor;
  return v;
}

// The ⌃⇥ switcher's cards: 1.3× the old ones.
const CGFloat kSwitchW = 286, kSwitchPicH = 186, kSwitchLabelH = 36;

// A page's picture filling its card: scaled to cover it, keeping its shape, the top showing (a
// page reads from the top). The card (the image view's superview) clips it.
void FillTop(NSImageView* v, NSImage* image) {
  v.image = image;
  const NSSize box = v.superview.bounds.size;
  const NSSize sz = image.size;
  if (!image || sz.width < 1 || sz.height < 1) {
    v.frame = NSMakeRect(0, 0, box.width, box.height);
    return;
  }
  const CGFloat s = std::max(box.width / sz.width, box.height / sz.height);
  const CGFloat w = ceil(sz.width * s), h = ceil(sz.height * s);
  // The card is flipped: y 0 is its top.
  v.frame = NSMakeRect(round((box.width - w) / 2), 0, w, h);
}

}  // namespace

// A view that dims what's under it and reports clicks.
@interface TsubasaDim : NSView
@property(copy) void (^onClick)(void);
@end

@implementation TsubasaDim
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)mouseDown:(NSEvent*)event {
  if (self.onClick) self.onClick();
}
@end

// The mini window: activates its page in the browser when clicked.
@interface TsubasaMiniPanel : NSPanel
@property(copy) void (^onMouseDown)(NSEvent* event);
@property(copy) BOOL (^onKey)(NSEvent* event);  // YES: taken (its page's shortcuts, not the browser window's)
@end

// A menu item that runs a block (defined in tsubasa_menus.mm).
@interface TsubasaMenuAction : NSObject
@property(copy) void (^block)(void);
- (void)fire:(id)sender;
@end

// A key the page didn't take, which Chrome hands back to AppKit ([NSApp sendEvent:]) as the browser
// window's, for its menus and shortcuts. AppKit gives it to the key window, this one, whose page would
// take it a second time: every letter typed twice. Chrome's own windows turn such a key away
// (CommandDispatcher's preSendEvent:), so it goes back to the browser window, as Chrome expects.
static BOOL TsubasaKeyRedispatched(NSEvent* event, NSWindow* mine) {
  NSWindow* window = event.window;
  if (!window || window == mine || ![window respondsToSelector:@selector(commandDispatcher)]) return NO;
  id dispatcher = [window performSelector:@selector(commandDispatcher)];
  if (![dispatcher respondsToSelector:@selector(isEventBeingRedispatched:)]) return NO;
  BOOL (*being)(id, SEL, NSEvent*) = reinterpret_cast<BOOL (*)(id, SEL, NSEvent*)>(objc_msgSend);
  return being(dispatcher, @selector(isEventBeingRedispatched:), event);
}

@implementation TsubasaMiniPanel {
  TsubasaControl* _pressed;  // the control a press began on, until it's released
}
- (BOOL)canBecomeKeyWindow {
  return YES;
}
// Main too: when Tsubasa comes forward, macOS gives the keyboard to the main window, and it should be
// this one (not the browser's) while it's in front.
- (BOOL)canBecomeMainWindow {
  return YES;
}
- (BOOL)performKeyEquivalent:(NSEvent*)event {
  if (TsubasaKeyRedispatched(event, self)) return [event.window performKeyEquivalent:event];
  if (event.type == NSEventTypeKeyDown && self.onKey && self.onKey(event)) return YES;
  return [super performKeyEquivalent:event];
}
- (NSView*)viewAt:(NSPoint)windowPoint {
  NSView* content = self.contentView;
  return [content hitTest:[content.superview convertPoint:windowPoint fromView:nil]];
}
// The header's buttons get their clicks straight from here: AppKit's own routing didn't bring
// them there in Helium (the panel's title bar sits over the header, and the panel isn't always
// key), so a press on a control goes to it, and its drag and release follow it.
- (void)sendEvent:(NSEvent*)event {
  if ((event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp || event.type == NSEventTypeFlagsChanged) &&
      TsubasaKeyRedispatched(event, self)) {
    [event.window sendEvent:event];
    return;
  }
  if (event.type == NSEventTypeKeyDown && self.onKey && self.onKey(event)) return;
  switch (event.type) {
    case NSEventTypeLeftMouseDown:
      // The find bar's field (under the panel's title bar, which would take the click).
      for (NSView* v = [self viewAt:event.locationInWindow]; v; v = v.superview) {
        if ([v isKindOfClass:NSTextField.class] && static_cast<NSTextField*>(v).editable) {
          if (self.firstResponder != static_cast<NSTextField*>(v).currentEditor) [self makeFirstResponder:v];
          return;
        }
      }
      if (TsubasaControl* c = TsubasaControlAt([self viewAt:event.locationInWindow])) {
        _pressed = c;
        [c mouseDown:event];
        return;
      }
      break;
    case NSEventTypeLeftMouseDragged:
      if (_pressed) {
        [_pressed mouseDragged:event];
        return;
      }
      break;
    case NSEventTypeLeftMouseUp:
      if (TsubasaControl* c = _pressed) {
        _pressed = nil;
        [c mouseUp:event];
        return;
      }
      break;
    case NSEventTypeMouseMoved:
      [super sendEvent:event];
      TsubasaPointAt([self viewAt:event.locationInWindow]);
      return;
    default:
      break;
  }
  [super sendEvent:event];
  // A click on the page makes its tab the browser's active one.
  if (event.type == NSEventTypeLeftMouseDown && self.onMouseDown) self.onMouseDown(event);
}
@end

@interface TsubasaOverlays () <NSWindowDelegate, NSTextFieldDelegate>
@end

@implementation TsubasaOverlays {
  __weak NSView* _root;
  __weak id<TsubasaViewsHost> _host;
  TsubasaLook _look;
  // Peek.
  TsubasaDim* _peekDim;
  TsubasaPassView* _peekCard;
  TsubasaPassView* _peekHeader;
  TsubasaPassView* _peekBody;
  TsubasaTab _peekTab;
  NSRect _peekFrom;          // the link it came from (root view); empty: none
  TsubasaTab _peekShrinking;  // closed, shrinking back into its link
  CGFloat _peekCentre;        // the middle of the page it came from (root view); NAN: the window's
  // The mini window.
  TsubasaMiniPanel* _mini;
  TsubasaPassView* _miniHeader;
  TsubasaPassView* _miniBody;
  TsubasaTab _miniTab;
  BOOL _miniClosingByUs;
  BOOL _miniEarly;          // opened for a link before its page exists (openMiniEarly)
  CFTimeInterval _miniShownAt;
  NSVisualEffectView* _miniBlur;  // the frame: the desktop through it, tinted the space's colour
  CALayer* _miniTint;
  CALayer* _miniLoad;      // the loading line along the page's top
  NSString* _miniKey;      // what the header shows (redrawn when it changes)
  // Its page as last listed (copied: the core's strings last only until its next list).
  NSString *_miniTitle, *_miniURL, *_miniDomain, *_miniLetter;
  // Find in its page: the bar over the header's title.
  BOOL _miniFinding;
  NSView* _miniFind;
  NSTextField* _miniFindField;
  NSTextField* _miniFindCount;
  TsubasaControl *_miniFindUp, *_miniFindDown;
  TsubasaRgb _miniRgb;
  float _miniLoading;
  // The switcher.
  NSVisualEffectView* _switchBlur;
  NSView* _switchScrim;          // ⌘T's dark vignette (its gradient layer, _switchTint)
  CAGradientLayer* _switchTint;
  TsubasaPassView* _switchLayer;        // the cards, straight on the blur (no container)
  std::vector<TsubasaId> _switchIds;
  NSMutableArray<NSView*>* _switchCards;
  NSUInteger _switchSel;
  // Overview.
  // Hover previews.
  NSView* _preview;
  TsubasaTab _previewTab;
  NSUInteger _previewToken;
}

@synthesize switcherShown = _switcherShown;

- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _root = root;
  _host = host;
  _switchCards = [NSMutableArray array];
  __weak TsubasaOverlays* weak = self;
  // Tsubasa came forward just as the mini window opened (a link from another app): the keyboard is
  // the mini window's, whatever macOS picked.
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification
                                                  object:nil
                                                   queue:nil
                                              usingBlock:^(NSNotification*) {
                                                TsubasaOverlays* me = weak;
                                                if (!me || !me->_mini.visible || CACurrentMediaTime() - me->_miniShownAt > 3) return;
                                                [me->_mini makeKeyAndOrderFront:nil];
                                              }];

  _peekDim = [[TsubasaDim alloc] initWithFrame:root.bounds];
  _peekDim.wantsLayer = YES;
  _peekDim.layer.backgroundColor = [NSColor colorWithSRGBRed:0.016 green:0.02 blue:0.04 alpha:0.38].CGColor;
  _peekDim.hidden = YES;
  _peekDim.onClick = ^{
    [weak closePeek];
  };
  [root addSubview:_peekDim];
  _peekCard = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _peekCard.wantsLayer = YES;
  _peekCard.layer.cornerRadius = 16;
  _peekCard.layer.cornerCurve = kCACornerCurveContinuous;
  _peekCard.layer.shadowColor = NSColor.blackColor.CGColor;
  _peekCard.layer.shadowOpacity = 0.5;
  _peekCard.layer.shadowRadius = 40;
  _peekCard.layer.shadowOffset = CGSizeMake(0, 24);
  _peekCard.hidden = YES;
  NSView* cardGlass = TsubasaMakeGlass(16, YES);
  TsubasaShadeGlass(cardGlass, 16);
  cardGlass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_peekCard addSubview:cardGlass];
  _peekHeader = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _peekBody = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _peekBody.wantsLayer = YES;
  _peekBody.layer.cornerRadius = 12;
  _peekBody.layer.cornerCurve = kCACornerCurveContinuous;
  _peekBody.layer.masksToBounds = YES;
  [_peekCard addSubview:_peekHeader];
  [_peekCard addSubview:_peekBody];
  [root addSubview:_peekCard];

  // The switcher's backdrop, as ⌘T's: a light blur fading out from the middle, under a dark
  // radial vignette (light in the middle, darker towards the edges).
  _switchBlur = [[NSVisualEffectView alloc] initWithFrame:root.bounds];
  _switchBlur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  _switchBlur.material = NSVisualEffectMaterialFullScreenUI;
  _switchBlur.state = NSVisualEffectStateActive;
  _switchBlur.hidden = YES;
  [root addSubview:_switchBlur];
  _switchScrim = [[NSView alloc] initWithFrame:root.bounds];
  _switchScrim.wantsLayer = YES;
  _switchScrim.hidden = YES;
  _switchTint = [CAGradientLayer layer];
  _switchTint.type = kCAGradientLayerRadial;
  _switchTint.colors = @[ (id)[NSColor colorWithWhite:0 alpha:0.10].CGColor, (id)[NSColor colorWithWhite:0 alpha:0.28].CGColor,
                          (id)[NSColor colorWithWhite:0 alpha:0.42].CGColor ];
  _switchTint.locations = @[ @0, @0.6, @1 ];
  _switchTint.startPoint = CGPointMake(0.5, 0.5);
  _switchTint.endPoint = CGPointMake(1, 1);
  [_switchScrim.layer addSublayer:_switchTint];
  [root addSubview:_switchScrim];
  _switchLayer = [[TsubasaPassView alloc] initWithFrame:root.bounds];
  _switchLayer.hidden = YES;
  [root addSubview:_switchLayer];
  return self;
}

// For tests: the card where it's drawn now (mid-animation too), in the root view.
- (NSRect)peekCardNow {
  if (getenv("TSUBASA_DEBUG_PEEK")) fprintf(stderr, "tsubasa-peek: keys %s shrinking %llu layer %p\n", [_peekCard.layer.animationKeys componentsJoinedByString:@","].UTF8String, _peekShrinking, _peekCard.layer);
  CALayer* l = _peekCard.layer.presentationLayer ?: _peekCard.layer;
  CALayer* root = _root.layer.presentationLayer ?: _root.layer;
  const CGRect r = [l convertRect:l.bounds toLayer:root];
  return NSMakeRect(r.origin.x, root.geometryFlipped || _root.isFlipped ? r.origin.y : _root.bounds.size.height - CGRectGetMaxY(r), r.size.width, r.size.height);
}

- (BOOL)peekShown {
  return _peekTab != 0;
}

- (BOOL)ownsWindow:(NSWindow*)window {
  return window && window == _mini;
}

- (TsubasaTab)peekTab {
  return _peekTab;
}

- (TsubasaTab)miniTab {
  return _miniTab;
}

- (NSWindow*)miniWindow {
  return _miniTab ? _mini : nil;
}

- (void)focusMini {
  if (!_miniTab || !_mini.visible) return;
  [_mini makeKeyAndOrderFront:nil];
}

// --- Find in the mini window's page ---

- (BOOL)miniFinding {
  return _miniFinding;
}

- (void)buildMiniFind {
  if (_miniFind) return;
  _miniFind = [[NSView alloc] initWithFrame:NSZeroRect];
  _miniFind.wantsLayer = YES;
  _miniFind.layer.cornerRadius = 9;
  _miniFind.layer.cornerCurve = kCACornerCurveContinuous;
  _miniFind.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.08].CGColor;
  NSImageView* glass = TsubasaSymbolView(@"magnifyingglass", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor);
  glass.identifier = @"glass";
  [_miniFind addSubview:glass];
  _miniFindField = [[NSTextField alloc] initWithFrame:NSZeroRect];
  _miniFindField.bordered = NO;
  _miniFindField.bezeled = NO;
  _miniFindField.drawsBackground = NO;
  _miniFindField.focusRingType = NSFocusRingTypeNone;
  _miniFindField.usesSingleLineMode = YES;
  _miniFindField.cell.scrollable = YES;
  _miniFindField.font = TsubasaFont(12.5, NSFontWeightMedium);
  _miniFindField.textColor = NSColor.labelColor;
  _miniFindField.placeholderString = @"Find in page";
  _miniFindField.delegate = self;
  [_miniFind addSubview:_miniFindField];
  _miniFindCount = TsubasaLabel(@"", TsubasaFont(11, NSFontWeightMedium), NSColor.secondaryLabelColor);
  _miniFindCount.alignment = NSTextAlignmentRight;
  [_miniFind addSubview:_miniFindCount];
  __weak TsubasaOverlays* weak = self;
  auto button = ^TsubasaControl*(NSString* symbol, NSString* tip, void (^act)(TsubasaOverlays*)) {
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, 22, 22)];
    c.cornerRadius = 6;
    c.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.12];
    NSImageView* icon = TsubasaSymbolView(symbol, 10, NSFontWeightSemibold, [NSColor.labelColor colorWithAlphaComponent:0.8]);
    icon.frame = c.bounds;
    [c addSubview:icon];
    c.toolTip = tip;
    c.action = ^(TsubasaControl*) {
      if (TsubasaOverlays* me = weak) act(me);
    };
    [self->_miniFind addSubview:c];
    return c;
  };
  _miniFindUp = button(@"chevron.up", @"Previous (⇧⌘G)", ^(TsubasaOverlays* me) { [me miniFindStep:NO]; });
  _miniFindDown = button(@"chevron.down", @"Next (⌘G)", ^(TsubasaOverlays* me) { [me miniFindStep:YES]; });
  TsubasaControl* close = button(@"xmark", @"Done (esc)", ^(TsubasaOverlays* me) { [me->_host stopFinding]; });
  close.identifier = @"close";
}

// Right to left inside the bar: ×, ↓, ↑, the count; the field fills the rest.
- (void)layoutMiniFind {
  const NSSize b = _miniFind.bounds.size;
  CGFloat x = b.width - 3;
  for (NSView* v in _miniFind.subviews) {
    if ([v.identifier isEqualToString:@"close"]) {
      x -= 22;
      v.frame = NSMakeRect(x, 3, 22, 22);
    }
  }
  x -= 22;
  _miniFindDown.frame = NSMakeRect(x, 3, 22, 22);
  x -= 22;
  _miniFindUp.frame = NSMakeRect(x, 3, 22, 22);
  const CGFloat cw = _miniFindCount.stringValue.length ? std::min<CGFloat>(90, TsubasaTextWidth(_miniFindCount) + 4) : 0;
  x -= cw + 4;
  const CGFloat ch = _miniFindCount.intrinsicContentSize.height;
  _miniFindCount.frame = NSMakeRect(x, (b.height - ch) / 2, cw, ch);
  for (NSView* v in _miniFind.subviews) {
    if ([v.identifier isEqualToString:@"glass"]) v.frame = NSMakeRect(8, 0, 14, b.height);
  }
  const CGFloat fh = _miniFindField.intrinsicContentSize.height;
  _miniFindField.frame = NSMakeRect(26, (b.height - fh) / 2, std::max<CGFloat>(30, x - 4 - 26), fh);
}

- (void)beginMiniFind:(NSString*)text {
  if (!_miniTab || !_mini) return;
  if (!_miniFinding) {
    [self buildMiniFind];
    _miniFinding = YES;
    _miniFindField.stringValue = text ?: @"";
    _miniFindCount.stringValue = @"";
    _miniFindUp.enabled = _miniFindDown.enabled = NO;
    [_miniFind removeFromSuperview];
    [_miniHeader addSubview:_miniFind];
    [self fillMiniHeader];
  }
  [_mini makeFirstResponder:_miniFindField];
  [_miniFindField selectText:nil];
}

- (void)endMiniFind {
  if (!_miniFinding) return;
  _miniFinding = NO;
  [_miniFind removeFromSuperview];
  [self fillMiniHeader];
  // The keyboard back to the page.
  for (NSView* v in @[ _miniBody ]) {
    NSMutableArray<NSView*>* todo = [NSMutableArray arrayWithObject:v];
    while (todo.count) {
      NSView* n = todo.firstObject;
      [todo removeObjectAtIndex:0];
      if ([NSStringFromClass(n.class) containsString:@"RenderWidgetHostView"] && n.acceptsFirstResponder) {
        [_mini makeFirstResponder:n];
        return;
      }
      [todo addObjectsFromArray:n.subviews];
    }
  }
  [_mini makeFirstResponder:nil];
}

- (void)setMiniFindOrdinal:(int)ordinal count:(int)count {
  if (!_miniFinding) return;
  if (!_miniFindField.stringValue.length) {
    _miniFindCount.stringValue = @"";
  } else if (count <= 0) {
    _miniFindCount.stringValue = @"No matches";
  } else {
    _miniFindCount.stringValue = [NSString stringWithFormat:@"%d of %d", std::max(ordinal, 1), count];
  }
  _miniFindCount.textColor = count == 0 && _miniFindField.stringValue.length ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
  _miniFindUp.enabled = _miniFindDown.enabled = count > 0;
  [self layoutMiniFind];
}

- (void)miniFindStep:(BOOL)forward {
  if (_miniTab && _miniFindField.stringValue.length) {
    [_host findInTab:_miniTab text:_miniFindField.stringValue forward:forward next:YES];
  }
}

- (void)controlTextDidChange:(NSNotification*)note {
  if (note.object != _miniFindField || !_miniTab) return;
  if (!_miniFindField.stringValue.length) [self setMiniFindOrdinal:0 count:0];
  [_host findInTab:_miniTab text:_miniFindField.stringValue forward:YES next:NO];
}

// ↵ next, ⇧↵ previous, ↑ ↓ too; esc closes.
- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)sel {
  if (control != _miniFindField) return NO;
  if (sel == @selector(insertNewline:) || sel == @selector(insertNewlineIgnoringFieldEditor:)) {
    [self miniFindStep:!(NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift)];
    return YES;
  }
  if (sel == @selector(moveUp:) || sel == @selector(moveDown:)) {
    [self miniFindStep:sel == @selector(moveDown:)];
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    [_host stopFinding];
    return YES;
  }
  return NO;
}

- (void)miniCopiedLink {
  for (NSView* v in _miniHeader.subviews) {
    if (![v.toolTip isEqualToString:@"Copy link"]) continue;
    NSImageView* icon = v.subviews.firstObject;
    if (![icon isKindOfClass:NSImageView.class]) return;
    icon.image = TsubasaSymbol(@"checkmark", 11, NSFontWeightBold);
    __weak NSImageView* weak = icon;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      weak.image = TsubasaSymbol(@"link", 11, NSFontWeightSemibold);
    });
    return;
  }
}

- (void)layoutIn:(NSRect)bounds {
  _peekDim.frame = bounds;
  for (NSView* v in @[ _switchBlur, _switchScrim, _switchLayer ]) v.frame = bounds;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _switchTint.frame = NSRectToCGRect(bounds);
  [CATransaction commit];
  if (_peekTab) [self layoutPeek];
  if (_switcherShown) [self layoutSwitcher];
}

// --- Headers (Peek and the mini window) ---

- (TsubasaControl*)headerButton:(NSString*)title symbol:(NSString*)symbol keys:(NSString*)keys action:(void (^)(void))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  c.cornerRadius = 8;
  c.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.1];
  NSImageView* icon = TsubasaSymbolView(symbol, 11, NSFontWeightSemibold, NSColor.labelColor);
  CGFloat x = 8;
  icon.frame = NSMakeRect(x, 0, 14, 26);
  [c addSubview:icon];
  x += 18;
  if (title.length) {
    NSTextField* l = TsubasaLabel(title, TsubasaFont(12, NSFontWeightMedium), NSColor.labelColor);
    const CGFloat w = TsubasaTextWidth(l);
    l.frame = NSMakeRect(x, 5, w, 16);
    [c addSubview:l];
    x += w + 4;
  }
  if (keys.length) {
    NSView* caps = TsubasaKeycaps(keys, _look, 16);
    caps.frameOrigin = NSMakePoint(x, 5);
    [c addSubview:caps];
    x += caps.frame.size.width + 4;
  }
  c.frame = NSMakeRect(0, 0, x + 4, 26);
  c.action = ^(TsubasaControl*) {
    act();
  };
  return c;
}

- (void)fillHeader:(NSView*)header tab:(TsubasaTab)tab mini:(BOOL)mini width:(CGFloat)W {
  for (NSView* v in [header.subviews copy]) [v removeFromSuperview];
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_host.core, 1, pages.data(), 256));
  NSString* domain = @"";
  NSString* letter = @"";
  TsubasaRgb rgb{};
  for (const TsubasaPageInfo& p : pages) {
    if (p.id == tab) {
      domain = Str(p.domain);
      letter = Str(p.fav_letter);
      rgb = p.fav_rgb;
    }
  }
  TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(12, 9, 16, 16)];
  [fav setImage:[_host faviconForTab:tab] letter:letter rgb:rgb];
  [header addSubview:fav];
  NSTextField* l = TsubasaLabel(domain.length ? domain : @"New page", TsubasaFont(12.5, NSFontWeightSemibold), NSColor.labelColor);
  __weak TsubasaOverlays* weak = self;
  __weak id<TsubasaViewsHost> host = _host;
  NSMutableArray<TsubasaControl*>* buttons = [NSMutableArray array];
  // Open as a page: in the space shown now unless another is picked from the menu beside it.
  TsubasaSpaceInfo spaces[32];
  const uint32_t ns = tsubasa_core_spaces(_host.core, spaces, 32);
  uint32_t cur = 0;
  for (uint32_t i = 0; i < ns; ++i) {
    if (spaces[i].current) cur = i;
  }
  NSString* curName = ns ? Str(spaces[cur].name) : @"";
  [buttons addObject:[self headerButton:curName.length ? [@"Open in " stringByAppendingString:curName] : @"Open as page"
                                 symbol:@"rectangle.portrait.on.rectangle.portrait"
                                   keys:mini ? @"" : @"⌘ ↵"
                                 action:^{
                                   tsubasa_core_unfloat_into(host.core, tab, cur);
                                   [host wake];
                                 }]];
  if (ns > 1) {
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    NSMutableArray<NSColor*>* colours = [NSMutableArray array];
    for (uint32_t i = 0; i < ns; ++i) {
      [names addObject:Str(spaces[i].name)];
      [colours addObject:TsubasaColor(spaces[i].swatch, 1)];
    }
    __block TsubasaControl* more = nil;
    more = [self headerButton:@"" symbol:@"chevron.down" keys:@"" action:^{
      // The other spaces, each with its colour.
      NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Open in"];
      [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Open in another space"]];
      for (uint32_t i = 0; i < names.count; ++i) {
        if (i == cur) continue;
        TsubasaMenuAction* act = [[TsubasaMenuAction alloc] init];
        act.block = ^{
          tsubasa_core_unfloat_into(host.core, tab, i);
          [host wake];
        };
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:names[i] action:@selector(fire:) keyEquivalent:@""];
        item.target = act;
        item.representedObject = act;  // kept alive with the item
        NSColor* c = colours[i];
        item.image = [NSImage imageWithSize:NSMakeSize(12, 12)
                                    flipped:NO
                             drawingHandler:^BOOL(NSRect r) {
                               [c setFill];
                               [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 1, 1)] fill];
                               return YES;
                             }];
        [menu addItem:item];
      }
      TsubasaControl* b = more;
      [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(b.bounds) + 4) inView:b];
    }];
    more.toolTip = @"Open in another space";
    [buttons addObject:more];
  }
  if (!mini) {
    [buttons addObject:[self headerButton:@"Mini window" symbol:@"macwindow" keys:@"⌥ ↵" action:^{
               tsubasa_core_tab_float(host.core, tab, 2);
               [host wake];
             }]];
  }
  [buttons addObject:[self headerButton:@"" symbol:@"xmark" keys:mini ? @"" : @"esc" action:^{
             TsubasaOverlays* me = weak;
             if (!me) return;
             tsubasa_core_page(host.core, tab, 3);
             [host wake];
           }]];
  CGFloat x = W - 8;
  for (TsubasaControl* b in buttons.reverseObjectEnumerator) {
    x -= b.frame.size.width;
    b.frameOrigin = NSMakePoint(x, 4);
    [header addSubview:b];
    x -= 4;
  }
  l.frame = NSMakeRect(36, 9, std::max<CGFloat>(40, x - 44), 16);
  [header addSubview:l];
}

// --- Floats ---

- (void)placeFloats:(const TsubasaPageInfo*)pages count:(uint32_t)count look:(const TsubasaLook&)look {
  _look = TsubasaGlassLook(look);
  TsubasaTab peek = 0, mini = 0;
  NSString* miniKey = nil;
  for (uint32_t i = 0; i < count; ++i) {
    if (pages[i].flags & kTsubasaPageClosing) continue;
    if ((pages[i].flags & kTsubasaPagePeek) && !peek) peek = pages[i].id;
    if ((pages[i].flags & kTsubasaPageMini) && !mini) {
      mini = pages[i].id;
      // Copied now: Peek's header below lists the pages again, which ends these strings.
      _miniTitle = Str(pages[i].title);
      _miniURL = Str(pages[i].url);
      _miniDomain = Str(pages[i].domain);
      _miniLetter = Str(pages[i].fav_letter);
      _miniRgb = pages[i].fav_rgb;
      _miniLoading = pages[i].loading;
      miniKey = [NSString stringWithFormat:@"%@|%@|%d", _miniTitle, _miniURL, [_host faviconForTab:mini] != nil];
    }
  }
  if (getenv("TSUBASA_DEBUG_PEEK")) {
    NSMutableString* floats = [NSMutableString string];
    for (uint32_t i = 0; i < count; ++i) {
      if (pages[i].flags & (kTsubasaPagePeek | kTsubasaPageMini)) {
        [floats appendFormat:@" %llu%s%s", pages[i].id, (pages[i].flags & kTsubasaPagePeek) ? "p" : "m", (pages[i].flags & kTsubasaPageClosing) ? "c" : ""];
      }
    }
    static NSString* last;
    NSString* line = [NSString stringWithFormat:@"floats:%@ shown=%llu want=%llu", floats, _peekTab, peek];
    if (![line isEqualToString:last]) fprintf(stderr, "tsubasa-peek: %s\n", line.UTF8String);
    last = line;
  }
  if (peek != _peekTab) {
    // Closed (not kept or made a mini window): it shrinks back into the link it came from.
    BOOL closed = _peekTab != 0;
    for (uint32_t i = 0; i < count && closed; ++i) {
      if (pages[i].id == _peekTab && !(pages[i].flags & kTsubasaPageClosing)) closed = NO;
    }
    [self showPeek:peek closed:closed];
  }
  if (mini != _miniTab) [self showMini:mini];
  // The mini window follows its page: the title and address as they arrive, the loading line.
  if (_miniTab && mini == _miniTab) {
    if (![miniKey isEqualToString:_miniKey]) {
      _miniKey = miniKey;
      [self fillMiniHeader];
    }
    [self setMiniLoading:_miniLoading];
  }
}

// The loading line: grows with the page's progress, fades when it's done.
- (void)setMiniLoading:(float)loading {
  if (!_miniLoad) return;
  const CGFloat W = _miniBody.bounds.size.width;
  const BOOL on = loading >= 0 && loading < 1;
  [CATransaction begin];
  [CATransaction setAnimationDuration:on ? 0.25 : 0.4];
  _miniLoad.opacity = on ? 1 : 0;
  if (on) _miniLoad.frame = CGRectMake(0, 0, std::max<CGFloat>(16, W * std::max(0.08f, loading)), 2);
  [CATransaction commit];
}

// The mini window's header: the page's icon, its title over its site (a lock for https), then
// copy the link, Open in ‹space› (a pill in the space's colour, with a menu of the others), close.
- (void)fillMiniHeader {
  NSView* header = _miniHeader;
  const TsubasaTab tab = _miniTab;
  if (!header || !tab) return;
  for (NSView* v in [header.subviews copy]) {
    if (v != _miniFind) [v removeFromSuperview];
  }
  const CGFloat W = header.bounds.size.width;
  NSString* title = _miniTitle ?: @"";
  NSString* url = _miniURL ?: @"";
  NSString* domain = [_miniDomain hasPrefix:@"www."] ? [_miniDomain substringFromIndex:4] : (_miniDomain ?: @"");
  NSString* letter = _miniLetter ?: @"";
  const TsubasaRgb rgb = _miniRgb;
  __weak id<TsubasaViewsHost> host = _host;
  TsubasaSpaceInfo spaces[32];
  const uint32_t ns = tsubasa_core_spaces(_host.core, spaces, 32);
  uint32_t cur = 0;
  for (uint32_t i = 0; i < ns; ++i) {
    if (spaces[i].current) cur = i;
  }
  NSColor* spaceColour = ns ? TsubasaColor(spaces[cur].swatch, 1) : NSColor.controlAccentColor;

  // Right to left: close, Open in ‹space› (+ its menu), copy link.
  CGFloat x = W - 10;
  auto circle = ^TsubasaControl*(NSString* symbol, NSString* tip, void (^act)(TsubasaControl*)) {
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, 28, 28)];
    c.cornerRadius = 14;
    c.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.12];
    c.pressScale = 0.9;
    NSImageView* icon = TsubasaSymbolView(symbol, 11, NSFontWeightSemibold, [NSColor.labelColor colorWithAlphaComponent:0.8]);
    icon.frame = c.bounds;
    [c addSubview:icon];
    c.toolTip = tip;
    c.action = act;
    return c;
  };
  TsubasaControl* close = circle(@"xmark", @"Close", ^(TsubasaControl*) {
    tsubasa_core_page(host.core, tab, 3);
    [host wake];
  });
  x -= 28;
  close.frameOrigin = NSMakePoint(x, 8);
  [header addSubview:close];

  NSString* curName = ns ? Str(spaces[cur].name) : @"";
  TsubasaControl* open = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  open.fill = [spaceColour colorWithAlphaComponent:0.85];
  open.hoverFill = spaceColour;
  open.pressScale = 0.95;
  NSImageView* openIcon = TsubasaSymbolView(@"arrow.up.left.and.arrow.down.right", 10, NSFontWeightBold, NSColor.whiteColor);
  NSTextField* openLabel = TsubasaLabel(curName.length ? [@"Open in " stringByAppendingString:curName] : @"Open as page",
                                        TsubasaFont(12, NSFontWeightSemibold), NSColor.whiteColor);
  openLabel.lineBreakMode = NSLineBreakByTruncatingTail;
  const CGFloat lw = std::min<CGFloat>(150, TsubasaTextWidth(openLabel));
  openIcon.frame = NSMakeRect(10, 6, 14, 14);
  openLabel.frame = NSMakeRect(28, (26 - openLabel.intrinsicContentSize.height) / 2, lw, openLabel.intrinsicContentSize.height);
  [open addSubview:openIcon];
  [open addSubview:openLabel];
  CGFloat ow = 28 + lw + 10;
  // The other spaces: a chevron inside the pill's right end.
  if (ns > 1) {
    NSImageView* chevron = TsubasaSymbolView(@"chevron.down", 8, NSFontWeightBold, [NSColor colorWithWhite:1 alpha:0.8]);
    chevron.frame = NSMakeRect(ow - 2, 7, 12, 12);
    [open addSubview:chevron];
    ow += 14;
  }
  open.frame = NSMakeRect(0, 0, ow, 26);
  open.cornerRadius = 13;
  open.toolTip = @"Open as a page in this space (the arrow: another space)";
  NSMutableArray<NSString*>* names = [NSMutableArray array];
  NSMutableArray<NSColor*>* colours = [NSMutableArray array];
  for (uint32_t i = 0; i < ns; ++i) {
    [names addObject:Str(spaces[i].name)];
    [colours addObject:TsubasaColor(spaces[i].swatch, 1)];
  }
  open.action = ^(TsubasaControl* c) {
    // The chevron's end opens the menu of spaces; the rest opens it here.
    const NSPoint at = [c convertPoint:NSApp.currentEvent.locationInWindow fromView:nil];
    if (names.count > 1 && at.x > c.bounds.size.width - 22) {
      NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Open in"];
      [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Open in"]];
      for (uint32_t i = 0; i < names.count; ++i) {
        TsubasaMenuAction* act = [[TsubasaMenuAction alloc] init];
        act.block = ^{
          tsubasa_core_unfloat_into(host.core, tab, i);
          [host wake];
        };
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:names[i] action:@selector(fire:) keyEquivalent:@""];
        item.target = act;
        item.representedObject = act;
        if (i == cur) item.state = NSControlStateValueOn;
        NSColor* col = colours[i];
        item.image = [NSImage imageWithSize:NSMakeSize(12, 12)
                                    flipped:NO
                             drawingHandler:^BOOL(NSRect r) {
                               [col setFill];
                               [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 1, 1)] fill];
                               return YES;
                             }];
        [menu addItem:item];
      }
      [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(c.bounds) + 4) inView:c];
      return;
    }
    tsubasa_core_unfloat_into(host.core, tab, cur);
    [host wake];
  };
  x -= 6 + ow;
  open.frameOrigin = NSMakePoint(x, 9);
  [header addSubview:open];

  if (url.length) {
    __block TsubasaControl* copy = nil;
    copy = circle(@"link", @"Copy link", ^(TsubasaControl* c) {
      [NSPasteboard.generalPasteboard clearContents];
      [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
      // A tick for a moment.
      NSImageView* icon = c.subviews.firstObject;
      icon.image = TsubasaSymbol(@"checkmark", 11, NSFontWeightBold);
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        icon.image = TsubasaSymbol(@"link", 11, NSFontWeightSemibold);
      });
    });
    x -= 4 + 28;
    copy.frameOrigin = NSMakePoint(x, 8);
    [header addSubview:copy];
  }

  // Left: the find bar while finding, else the icon, the title over the site.
  const CGFloat left = 14;
  if (_miniFinding && _miniFind) {
    _miniFind.frame = NSMakeRect(left - 4, 8, std::max<CGFloat>(120, x - 8 - (left - 4)), 28);
    [self layoutMiniFind];
    return;
  }
  TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(left, 13, 18, 18)];
  [fav setImage:[_host faviconForTab:tab] letter:letter rgb:rgb];
  [header addSubview:fav];
  const CGFloat tx = left + 26, tw = std::max<CGFloat>(40, x - 8 - tx);
  NSString* shownTitle = title.length ? title : domain.length ? domain : @"Loading…";
  NSTextField* t = TsubasaLabel(shownTitle, TsubasaFont(12.5, NSFontWeightSemibold), NSColor.labelColor);
  t.lineBreakMode = NSLineBreakByTruncatingTail;
  // One line (no address yet): centred beside the icon.
  t.frame = NSMakeRect(tx, url.length || domain.length ? 6 : 13, tw, 17);
  [header addSubview:t];
  if (!url.length && !domain.length) return;
  const BOOL secure = [url hasPrefix:@"https://"];
  CGFloat dx = tx;
  if (secure) {
    NSImageView* lock = TsubasaSymbolView(@"lock.fill", 8, NSFontWeightSemibold, NSColor.tertiaryLabelColor);
    lock.frame = NSMakeRect(tx, 24, 10, 13);
    [header addSubview:lock];
    dx += 12;
  }
  NSTextField* d = TsubasaLabel(domain.length ? domain : url, TsubasaFont(11, NSFontWeightRegular), NSColor.secondaryLabelColor);
  d.lineBreakMode = NSLineBreakByTruncatingMiddle;
  d.frame = NSMakeRect(dx, 23, tw - (dx - tx), 15);
  [header addSubview:d];
}

// The card as the link it grows from: a transform that puts the card at `rect`'s centre, scaled
// uniformly to its width (so the page isn't squashed), and a mask (TsubasaLinkMask) that cuts it to
// the link's shape: a band across the card as wide as the card and as tall as the link (at that
// scale), its ends round. The two spring together into the whole card, and back.
static CGFloat TsubasaLinkScale(NSRect card, NSRect rect) {
  return std::clamp<CGFloat>(rect.size.width / std::max<CGFloat>(1, card.size.width), 0.04, 1);
}
static CGPathRef TsubasaLinkMask(NSRect card, NSRect rect) {
  const CGFloat s = TsubasaLinkScale(card, rect);
  const CGFloat w = card.size.width, h = card.size.height;
  const CGFloat band = std::min<CGFloat>(h, rect.size.height / s);
  const CGFloat r = std::min<CGFloat>(band / 2, std::min<CGFloat>(8 / s, w / 2));
  return CGPathCreateWithRoundedRect(CGRectMake(0, (h - band) / 2, w, band), r, r, nullptr);
}
static CGPathRef TsubasaCardMask(NSRect card) {
  return CGPathCreateWithRoundedRect(CGRectMake(0, 0, card.size.width, card.size.height), 16, 16, nullptr);
}
static CATransform3D TsubasaCardAt(NSRect card, NSRect rect) {
  const CGFloat s = TsubasaLinkScale(card, rect);
  CATransform3D t = CATransform3DMakeTranslation(NSMidX(rect) - card.origin.x, NSMidY(rect) - card.origin.y, 0);
  t = CATransform3DScale(t, s, s, 1);
  return CATransform3DTranslate(t, -card.size.width / 2, -card.size.height / 2, 0);
}

- (void)finishShrink {
  if (!_peekShrinking) return;
  if (getenv("TSUBASA_DEBUG_PEEK")) fprintf(stderr, "tsubasa-peek: finish shrink\n");
  const TsubasaTab tab = _peekShrinking;
  _peekShrinking = 0;
  [_peekCard.layer removeAnimationForKey:@"vanish"];
  [_peekCard.layer removeAnimationForKey:@"vanishFade"];
  _peekCard.layer.transform = CATransform3DIdentity;
  _peekCard.layer.mask = nil;
  _peekCard.layer.shadowOpacity = 0.5;
  [_host returnColumn:tab];
}

- (void)showPeek:(TsubasaTab)tab {
  [self showPeek:tab closed:NO];
}

- (void)showPeek:(TsubasaTab)tab closed:(BOOL)closed {
  id<TsubasaViewsHost> host = _host;
  [self finishShrink];
  const TsubasaTab was = _peekTab;
  const NSRect from = _peekFrom;
  _peekTab = tab;
  if (!tab) {
    if (getenv("TSUBASA_DEBUG_PEEK")) fprintf(stderr, "tsubasa-peek: close %llu closed=%d from=%s\n", was, closed, NSStringFromRect(from).UTF8String);
    const BOOL shrink = closed && was && !NSIsEmptyRect(from) && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (shrink) {
      // Back into the link it came from, the page still in it, fading as it goes; then the strip
      // has the column back.
      _peekShrinking = was;
      CALayer* l = _peekCard.layer;
      CASpringAnimation* t = [CASpringAnimation animationWithKeyPath:@"transform"];
      t.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
      t.toValue = [NSValue valueWithCATransform3D:TsubasaCardAt(_peekCard.frame, from)];
      t.stiffness = 380;
      t.damping = 38;
      t.duration = 0.32;
      t.fillMode = kCAFillModeForwards;
      t.removedOnCompletion = NO;
      [l addAnimation:t forKey:@"vanish"];
      // Its shape goes back to the link's (the shadow goes first: a mask would cut it anyway).
      l.shadowOpacity = 0;
      CAShapeLayer* mask = [CAShapeLayer layer];
      mask.frame = l.bounds;
      CGPathRef full = TsubasaCardMask(_peekCard.frame), link = TsubasaLinkMask(_peekCard.frame, from);
      mask.path = link;
      CASpringAnimation* m = [CASpringAnimation animationWithKeyPath:@"path"];
      m.fromValue = (__bridge id)full;
      m.toValue = (__bridge id)link;
      m.stiffness = t.stiffness;
      m.damping = t.damping;
      m.duration = t.duration;
      [mask addAnimation:m forKey:@"shape"];
      CGPathRelease(full);
      CGPathRelease(link);
      l.mask = mask;
      CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
      fade.fromValue = @1;
      fade.toValue = @0;
      fade.beginTime = CACurrentMediaTime() + 0.08;
      fade.duration = 0.22;
      fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
      fade.fillMode = kCAFillModeBoth;
      fade.removedOnCompletion = NO;
      [l addAnimation:fade forKey:@"vanishFade"];
      [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.28;
        self->_peekDim.animator.alphaValue = 0;
      }];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_peekShrinking != was) return;
        if (!self->_peekTab) {
          self->_peekCard.hidden = YES;
          self->_peekDim.hidden = YES;
          self->_peekCard.alphaValue = 0;
        }
        [self finishShrink];
      });
      return;
    }
    if (was) [host returnColumn:was];
    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext* ctx) {
          ctx.duration = 0.18;
          self->_peekCard.animator.alphaValue = 0;
          self->_peekDim.animator.alphaValue = 0;
        }
        completionHandler:^{
          if (self->_peekTab) return;
          self->_peekCard.hidden = YES;
          self->_peekDim.hidden = YES;
        }];
    return;
  }
  if (was) [host returnColumn:was];
  NSView* column = [host columnOf:tab];
  if (!column) return;
  _peekFrom = [host respondsToSelector:@selector(peekOrigin)] ? [host peekOrigin] : NSZeroRect;
  _peekCentre = [self peekCentreFrom:_peekFrom];
  // In front of everything but the command panel.
  NSView* root = _root;
  for (NSView* v in @[ _peekDim, _peekCard ]) {
    [v removeFromSuperview];
    [root addSubview:v];
  }
  [column removeFromSuperview];
  [_peekBody addSubview:column];
  column.hidden = NO;
  column.layer.opacity = 1;
  _peekCard.appearance = TsubasaAppearance(_look);
  // The page inside keeps the window's own appearance (only the card's chrome is dark).
  _peekBody.appearance = _root.window.effectiveAppearance;
  [self layoutPeek];
  _peekDim.hidden = NO;
  _peekCard.hidden = NO;
  _peekDim.alphaValue = 0;
  _peekCard.alphaValue = 0;
  [_peekCard.layer removeAllAnimations];
  _peekCard.layer.transform = CATransform3DIdentity;
  const BOOL fromLink = !NSIsEmptyRect(_peekFrom) && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  // Out of the link that opened it (else up from a little below, a little smaller).
  CASpringAnimation* t = [CASpringAnimation animationWithKeyPath:@"transform"];
  t.fromValue = [NSValue valueWithCATransform3D:fromLink ? TsubasaCardAt(_peekCard.frame, _peekFrom)
                                                         : TsubasaScaleAboutCentre(_peekCard.bounds.size, 0.94, 16)];
  t.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  t.stiffness = fromLink ? 260 : 320;
  t.damping = fromLink ? 30 : 28;
  t.duration = t.settlingDuration;
  [_peekCard.layer addAnimation:t forKey:@"appear"];
  _peekCard.layer.mask = nil;
  _peekCard.layer.shadowOpacity = 0.5;
  if (fromLink) {
    // From the link's shape to the card's, on the same spring; the shadow comes in once it's whole.
    CALayer* l = _peekCard.layer;
    CAShapeLayer* mask = [CAShapeLayer layer];
    mask.frame = l.bounds;
    CGPathRef full = TsubasaCardMask(_peekCard.frame), link = TsubasaLinkMask(_peekCard.frame, _peekFrom);
    mask.path = full;
    CASpringAnimation* m = [CASpringAnimation animationWithKeyPath:@"path"];
    m.fromValue = (__bridge id)link;
    m.toValue = (__bridge id)full;
    m.stiffness = t.stiffness;
    m.damping = t.damping;
    m.duration = t.duration;
    [mask addAnimation:m forKey:@"shape"];
    CGPathRelease(full);
    CGPathRelease(link);
    l.mask = mask;
    l.shadowOpacity = 0;
    const TsubasaTab shown = tab;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(std::min<double>(t.duration, 0.6) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     if (self->_peekTab != shown || self->_peekShrinking || l.mask != mask) return;
                     l.mask = nil;
                     TsubasaAnimate(l, @"shadowOpacity", @0.5f, 0.2);
                   });
  }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = fromLink ? 0.12 : 0.24;
    self->_peekCard.animator.alphaValue = 1;
  }];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.28;
    self->_peekDim.animator.alphaValue = 1;
  }];
  [host activateBrowserTab:tab];
}

// The middle of the page a Peek came from: the column under the link that opened it, else the
// focused page's (NAN: neither is on screen; the card goes in the window's middle).
- (CGFloat)peekCentreFrom:(NSRect)from {
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_host.core, 1, pages.data(), 256));
  const NSRect b = _root.bounds;
  CGFloat focused = NAN;
  for (const TsubasaPageInfo& p : pages) {
    if (!(p.flags & kTsubasaPageVisible) || (p.flags & (kTsubasaPagePeek | kTsubasaPageMini | kTsubasaPageClosing))) continue;
    NSView* column = [_host columnOf:p.id];
    if (!column.window || column.hidden) continue;
    const NSRect r = NSIntersectionRect([column convertRect:column.bounds toView:_root], b);
    if (NSIsEmptyRect(r)) continue;
    if (!NSIsEmptyRect(from) && NSMidX(from) >= NSMinX(r) && NSMidX(from) <= NSMaxX(r)) return NSMidX(r);
    if (p.flags & kTsubasaPageFocused) focused = NSMidX(r);
  }
  return focused;
}

- (void)layoutPeek {
  const NSRect b = _root.bounds;
  const CGFloat band = _look.band, W = b.size.width, H = b.size.height;
  const CGFloat w = std::min<CGFloat>(W - 80, 1040);
  const CGFloat top = _look.bar_top ? band + 24 : 28, bottom = _look.bar_top ? 28 : band + 24;
  // Over the page it came from, kept inside the window.
  CGFloat x = round((W - w) / 2);
  if (!isnan(_peekCentre)) x = round(std::clamp<CGFloat>(_peekCentre - w / 2, 20, std::max<CGFloat>(20, W - w - 20)));
  const NSRect card = NSMakeRect(x, top, w, std::max<CGFloat>(200, H - top - bottom));
  _peekCard.frame = card;
  _peekHeader.frame = NSMakeRect(0, 0, w, 34);
  _peekBody.frame = NSMakeRect(6, 34, w - 12, card.size.height - 40);
  [self fillHeader:_peekHeader tab:_peekTab mini:NO width:w];
  NSView* column = [_host columnOf:_peekTab];
  if (column.superview == _peekBody) {
    column.frame = _peekBody.bounds;
    column.layer.cornerRadius = 12;
    NSView* page = column.subviews.firstObject;
    page.frame = column.bounds;
  }
}

- (void)closePeek {
  if (!_peekTab) return;
  tsubasa_core_page(_host.core, _peekTab, 3);
  [_host wake];
}

- (void)keepPeek {
  if (!_peekTab) return;
  TsubasaSpaceInfo spaces[32];
  const uint32_t ns = tsubasa_core_spaces(_host.core, spaces, 32);
  uint32_t cur = 0;
  for (uint32_t i = 0; i < ns; ++i) {
    if (spaces[i].current) cur = i;
  }
  tsubasa_core_unfloat_into(_host.core, _peekTab, cur);
  [_host wake];
}

- (void)miniPeek {
  if (!_peekTab) return;
  tsubasa_core_tab_float(_host.core, _peekTab, 2);
  [_host wake];
}

// The mini window itself (built if there's none), laid out and in the space's colour; its page goes
// in after. YES when it already has a place (where the person left it, or it was on screen).
- (BOOL)makeMiniWindow {
  id<TsubasaViewsHost> host = _host;
  const CGFloat kHeader = 44, kInset = 6, kRadius = 11;
  BOOL placed = YES;
  if (!_mini) {
    placed = NO;
    _mini = [[TsubasaMiniPanel alloc] initWithContentRect:NSMakeRect(0, 0, 420, 600)
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                       NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    _mini.titlebarAppearsTransparent = YES;
    _mini.titleVisibility = NSWindowTitleHidden;
    _mini.restorable = NO;  // holds a page's view while open: nothing AppKit should archive
    _mini.floatingPanel = YES;
    _mini.hidesOnDeactivate = NO;
    _mini.acceptsMouseMovedEvents = YES;  // the hand cursor over its buttons
    _mini.releasedWhenClosed = NO;
    _mini.delegate = self;
    _mini.title = @"Tsubasa mini window";
    _mini.minSize = NSMakeSize(320, 260);
    _mini.opaque = NO;
    _mini.backgroundColor = NSColor.clearColor;
    _mini.hasShadow = YES;
    // Its own close button is in the header.
    for (NSWindowButton b : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton}) {
      [_mini standardWindowButton:b].hidden = YES;
    }
    // Where the person left it last time (size and place); else top right of the browser window.
    _mini.frameAutosaveName = @"TsubasaMiniWindow";
    placed = [_mini setFrameUsingName:@"TsubasaMiniWindow"];
    TsubasaPassView* content = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, 420, 600)];
    content.wantsLayer = YES;
    _mini.contentView = content;
    _miniBlur = [[NSVisualEffectView alloc] initWithFrame:content.bounds];
    _miniBlur.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _miniBlur.material = NSVisualEffectMaterialHUDWindow;
    _miniBlur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    _miniBlur.state = NSVisualEffectStateActive;
    _miniBlur.wantsLayer = YES;
    _miniTint = [CALayer layer];
    _miniTint.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    _miniTint.frame = _miniBlur.bounds;
    [_miniBlur.layer addSublayer:_miniTint];
    [content addSubview:_miniBlur];
    _miniHeader = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _miniHeader.autoresizingMask = NSViewWidthSizable;
    _miniBody = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    _miniBody.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _miniBody.wantsLayer = YES;
    // The page's rounded edge, a hairline over it, and its loading line.
    _miniBody.layer.cornerRadius = kRadius;
    _miniBody.layer.cornerCurve = kCACornerCurveContinuous;
    _miniBody.layer.masksToBounds = YES;
    _miniBody.layer.borderWidth = 0.5;
    _miniBody.layer.borderColor = [NSColor colorWithWhite:0 alpha:0.25].CGColor;
    _miniBody.layer.backgroundColor = NSColor.whiteColor.CGColor;
    _miniLoad = [CALayer layer];
    _miniLoad.opacity = 0;
    _miniLoad.zPosition = 10;
    [content addSubview:_miniHeader];
    [content addSubview:_miniBody];
  }
  __weak TsubasaOverlays* weak = self;
  _mini.onMouseDown = ^(NSEvent* event) {
    TsubasaOverlays* me = weak;
    if (!me || !me->_miniTab) return;
    NSView* body = me->_miniBody;
    if (!NSPointInRect([body convertPoint:event.locationInWindow fromView:nil], body.bounds)) return;  // the header
    [me->_host activateBrowserTab:me->_miniTab];
  };
  __weak id<TsubasaViewsHost> weakHost = host;
  _mini.onKey = ^BOOL(NSEvent* event) {
    return [weakHost handleMiniKey:event];
  };
  _mini.appearance = TsubasaAppearance(_look);
  // The frame takes the space's colour.
  TsubasaSpaceInfo spaces[32];
  const uint32_t ns = tsubasa_core_spaces(host.core, spaces, 32);
  NSColor* colour = NSColor.controlAccentColor;
  for (uint32_t i = 0; i < ns; ++i) {
    if (spaces[i].current) colour = TsubasaColor(spaces[i].swatch, 1);
  }
  _miniTint.backgroundColor = [colour colorWithAlphaComponent:0.28].CGColor;
  _miniLoad.backgroundColor = colour.CGColor;
  NSView* content = _mini.contentView;
  const NSSize size = content.bounds.size;
  _miniHeader.frame = NSMakeRect(0, size.height - kHeader, size.width, kHeader);
  _miniBody.frame = NSMakeRect(kInset, kInset, size.width - 2 * kInset, size.height - kHeader - kInset);
  if (!content.isFlipped) {
    _miniHeader.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
  } else {
    _miniHeader.frame = NSMakeRect(0, 0, size.width, kHeader);
    _miniBody.frame = NSMakeRect(kInset, kHeader, size.width - 2 * kInset, size.height - kHeader - kInset);
  }
  return placed;
}

// A link from another app: the mini window opens now, before its page exists, so it's the window
// that has the keyboard when Tsubasa comes forward (not the browser's, which a window manager would
// follow to its workspace). Its page goes in when the browser has it (showMini:).
- (void)openMiniEarly {
  if (_miniTab || _miniEarly || getenv("TSUBASA_TEST_MINI_HIDDEN")) return;
  [self dropMiniWindow];
  if (![self makeMiniWindow]) {
    const NSRect hf = _host.window.frame;
    [_mini setFrameTopLeftPoint:NSMakePoint(NSMaxX(hf) - 30 - _mini.frame.size.width, NSMaxY(hf) - 46)];
  }
  _miniEarly = YES;
  _miniShownAt = CACurrentMediaTime();
  _mini.alphaValue = 1;
  [_mini makeKeyAndOrderFront:nil];
  // No page came (the link didn't open): it goes.
  __weak TsubasaOverlays* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaOverlays* me = weak;
    if (!me || !me->_miniEarly) return;
    me->_miniEarly = NO;
    me->_miniClosingByUs = YES;
    [me->_mini orderOut:nil];
    me->_miniClosingByUs = NO;
    [me dropMiniWindow];
  });
}

// Lets go of the mini window. A new window each time: a window manager (AeroSpace) knows a window
// by its number and would put a reused one back where it was (the browser's workspace), not where
// the person is now.
- (void)dropMiniWindow {
  if (!_mini) return;
  _mini.frameAutosaveName = @"";  // the next one takes the name (and the place it saved)
  _mini.delegate = nil;
  _mini.onKey = nil;
  _mini.onMouseDown = nil;
  _mini = nil;
}

- (void)showMini:(TsubasaTab)tab {
  id<TsubasaViewsHost> host = _host;
  if (_miniFinding) [host stopFinding];  // the find was this page's
  _miniFinding = NO;
  [_miniFind removeFromSuperview];
  if (_miniTab) {
    [host returnColumn:_miniTab];
    _miniClosingByUs = YES;
    [_mini orderOut:nil];
    _miniClosingByUs = NO;
  }
  // The window opened early for this page (a link from another app) takes it; otherwise a new one.
  const BOOL early = _miniEarly && tab && !_miniTab;
  _miniEarly = NO;
  if (!early) [self dropMiniWindow];
  _miniTab = tab;
  _miniKey = nil;
  if (!tab) return;
  NSView* column = [host columnOf:tab];
  if (!column) return;
  const BOOL placed = [self makeMiniWindow];
  [self fillMiniHeader];
  [column removeFromSuperview];
  [_miniBody addSubview:column];
  column.hidden = NO;
  column.layer.opacity = 1;
  column.layer.cornerRadius = 0;
  column.frame = _miniBody.bounds;
  column.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  NSView* page = column.subviews.firstObject;
  page.frame = column.bounds;
  page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_miniLoad removeFromSuperlayer];
  [_miniBody.layer addSublayer:_miniLoad];
  if (!placed) {
    NSWindow* host_window = host.window;
    const NSRect hf = host_window.frame;
    [_mini setFrameTopLeftPoint:NSMakePoint(NSMaxX(hf) - 30 - _mini.frame.size.width, NSMaxY(hf) - 46)];
  }
  // Tests on the bench display: a tiling window manager (AeroSpace) may tile the new window first;
  // put it back at its usual place and size once it has (the recordings for the website).
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    __weak NSPanel* mini = _mini;
    NSWindow* host_window = host.window;
    for (double after : {0.6, 1.3, 2.1}) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        const NSRect f = host_window.frame;
        const NSSize size = NSMakeSize(440, 620);
        [mini setFrame:NSMakeRect(NSMaxX(f) - 30 - size.width, NSMaxY(f) - 46 - size.height, size.width, size.height)
               display:YES
               animate:after < 1];
      });
    }
  }
  _miniShownAt = CACurrentMediaTime();
  if (getenv("TSUBASA_DEBUG_PEEK")) {
    // Tests: which page the mini window holds, once it has an address.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      char url[1024] = "";
      tsubasa_core_page_url(host.core, tab, url, sizeof url);
      fprintf(stderr, "tsubasa-mini: tab %llu %s\n", tab, url);
    });
  }
  if (early) {
    // Already on screen with the keyboard.
    [_mini makeKeyAndOrderFront:nil];
    [host activateBrowserTab:tab];
    return;
  }
  // In: a quick fade and settle.
  _mini.alphaValue = 0;
  // Tests: never on screen (a window manager would put it on the person's desktop).
  if (getenv("TSUBASA_TEST_MINI_HIDDEN")) {
    [host activateBrowserTab:tab];
    return;
  }
  [_mini makeKeyAndOrderFront:nil];
  CALayer* layer = _mini.contentView.layer;
  CASpringAnimation* grow = [CASpringAnimation animationWithKeyPath:@"transform"];
  grow.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(layer.bounds.size, 0.96, 0)];
  grow.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  grow.stiffness = 420;
  grow.damping = 32;
  grow.duration = grow.settlingDuration;
  [layer addAnimation:grow forKey:@"appear"];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.16;
    self->_mini.animator.alphaValue = 1;
  }];
  [host activateBrowserTab:tab];
}

- (void)windowWillClose:(NSNotification*)note {
  // The person closed the mini window: its page goes.
  if (_miniClosingByUs || !_miniTab) return;
  const TsubasaTab tab = _miniTab;
  [_host returnColumn:tab];
  _miniTab = 0;
  tsubasa_core_page(_host.core, tab, 3);
  [_host wake];
}

// The mini window has the keyboard: its page is the browser's active tab, so Chrome's own menu
// commands (zoom, print, developer tools…) act on it, not on the strip's page.
- (void)windowDidBecomeKey:(NSNotification*)note {
  if (note.object == _mini && _miniTab) [_host activateBrowserTabKeepingAsleep:_miniTab];
}

- (void)windowDidResize:(NSNotification*)note {
  if (note.object == _mini && _miniTab) [self fillMiniHeader];
}

// --- The switcher ---

- (void)switcherStep:(int)step look:(const TsubasaLook&)look {
  _look = TsubasaGlassLook(look);
  if (!_switcherShown) {
    _switchIds.resize(64);
    _switchIds.resize(tsubasa_core_recent(_host.core, _switchIds.data(), 64));
    if (_switchIds.size() < 2) return;
    _switchSel = step >= 0 ? 1 : _switchIds.size() - 1;
    [self buildSwitcher];
    return;
  }
  const NSInteger n = static_cast<NSInteger>(_switchIds.size());
  _switchSel = static_cast<NSUInteger>(((static_cast<NSInteger>(_switchSel) + step) % n + n) % n);
  [self layoutSwitcher];
}

- (void)buildSwitcher {
  _switcherShown = YES;
  for (NSView* v in _switchCards) [v removeFromSuperview];
  [_switchCards removeAllObjects];
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_host.core, 1, pages.data(), 256));
  for (size_t i = 0; i < _switchIds.size(); ++i) {
    const TsubasaId id = _switchIds[i];
    const TsubasaPageInfo* p = nullptr;
    for (const TsubasaPageInfo& q : pages) {
      if (q.id == id) p = &q;
    }
    // A card: the page's picture filling it (top-aligned, never squeezed), its name underneath.
    TsubasaPassView* card = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, kSwitchW, kSwitchPicH + kSwitchLabelH)];
    TsubasaPassView* pic = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(0, 0, kSwitchW, kSwitchPicH)];
    pic.wantsLayer = YES;
    pic.layer.cornerRadius = 16;
    pic.layer.cornerCurve = kCACornerCurveContinuous;
    pic.layer.masksToBounds = YES;
    pic.layer.backgroundColor = [NSColor colorWithWhite:0.5 alpha:0.18].CGColor;
    pic.identifier = @"pic";
    NSImageView* image = [[NSImageView alloc] initWithFrame:pic.bounds];
    image.imageScaling = NSImageScaleAxesIndependently;  // sized to the picture's own shape below
    [pic addSubview:image];
    FillTop(image, [_host snapshotForTab:id]);
    // The ring and the edge sit over the picture.
    NSView* edge = [[NSView alloc] initWithFrame:pic.bounds];
    edge.wantsLayer = YES;
    edge.layer.cornerRadius = 16;
    edge.layer.cornerCurve = kCACornerCurveContinuous;
    edge.layer.borderWidth = 0.5;
    edge.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.18].CGColor;
    edge.identifier = @"edge";
    [pic addSubview:edge];
    [card addSubview:pic];
    if (!image.image) {
      // A letter until the picture arrives.
      TsubasaFavicon* big = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect((kSwitchW - 52) / 2, (kSwitchPicH - 52) / 2, 52, 52)];
      [big setImage:[_host faviconForTab:id] letter:p ? Str(p->fav_letter) : @"" rgb:p ? p->fav_rgb : TsubasaRgb{}];
      [pic addSubview:big positioned:NSWindowBelow relativeTo:edge];
    }
    NSString* title = p ? Str(p->title) : @"";
    if (!title.length && p) title = Str(p->domain);
    TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSZeroRect];
    [fav setImage:[_host faviconForTab:id] letter:p ? Str(p->fav_letter) : @"" rgb:p ? p->fav_rgb : TsubasaRgb{}];
    NSTextField* l = TsubasaLabel(title.length ? title : @"New page", TsubasaFont(13, NSFontWeightSemibold), NSColor.whiteColor);
    l.identifier = @"title";
    NSShadow* sh = [[NSShadow alloc] init];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.5];
    sh.shadowBlurRadius = 4;
    l.shadow = sh;
    const CGFloat tw = std::min<CGFloat>(TsubasaTextWidth(l), kSwitchW - 26), lh = l.intrinsicContentSize.height;
    const CGFloat x0 = round((kSwitchW - (18 + 6 + tw)) / 2);
    fav.frame = NSMakeRect(x0, kSwitchPicH + 9, 18, 18);
    l.frame = NSMakeRect(x0 + 24, kSwitchPicH + 9 + (18 - lh) / 2, tw, lh);
    [card addSubview:fav];
    [card addSubview:l];
    __weak NSImageView* weakImage = image;
    [_host refreshSnapshotOfTab:id
                           done:^(NSImage* fresh) {
                             NSImageView* v = weakImage;
                             if (!v || !fresh) return;
                             FillTop(v, fresh);
                             for (NSView* sub in [v.superview.subviews copy]) {
                               if ([sub isKindOfClass:TsubasaFavicon.class]) [sub removeFromSuperview];
                             }
                           }];
    [_switchLayer addSubview:card];
    [_switchCards addObject:card];
  }
  NSView* root = _root;
  for (NSView* v in @[ _switchBlur, _switchScrim, _switchLayer ]) {
    [v removeFromSuperview];
    [root addSubview:v];
    v.hidden = NO;
    v.frame = root.bounds;
  }
  _switchBlur.maskImage = RadialMask(root.bounds.size);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _switchTint.frame = NSRectToCGRect(root.bounds);
  [CATransaction commit];
  [self layoutSwitcher];
  for (NSView* v in @[ _switchBlur, _switchScrim, _switchLayer ]) v.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.16;
    for (NSView* v in @[ self->_switchBlur, self->_switchScrim, self->_switchLayer ]) v.animator.alphaValue = 1;
  }];
}

- (void)layoutSwitcher {
  const NSRect b = _root.bounds;
  const NSUInteger n = _switchCards.count;
  if (!n) return;
  // As many cards as fit, the chosen one kept in view, centred in the window.
  const CGFloat cw = kSwitchW, gap = 22, ch = kSwitchPicH + kSwitchLabelH;
  const NSUInteger fit = std::max<NSUInteger>(1, static_cast<NSUInteger>((b.size.width - 80 + gap) / (cw + gap)));
  const NSUInteger shown = std::min(n, fit);
  NSUInteger first = 0;
  if (_switchSel >= shown) first = _switchSel - shown + 1;
  const CGFloat rowW = shown * cw + (shown - 1) * gap;
  const CGFloat x0 = round((b.size.width - rowW) / 2), y0 = round((b.size.height - ch) / 2);
  for (NSUInteger i = 0; i < n; ++i) {
    NSView* card = _switchCards[i];
    const BOOL in = i >= first && i < first + shown;
    card.hidden = !in;
    if (!in) continue;
    card.frameOrigin = NSMakePoint(x0 + (i - first) * (cw + gap), y0);
    const BOOL sel = i == _switchSel;
    for (NSView* sub in card.subviews) {
      if ([sub.identifier isEqualToString:@"pic"]) {
        sub.alphaValue = sel ? 1 : 0.82;
        for (NSView* e in sub.subviews) {
          if (![e.identifier isEqualToString:@"edge"]) continue;
          e.layer.borderWidth = sel ? 3 : 0.5;
          e.layer.borderColor = sel ? TsubasaColor(_look.accent, 1).CGColor : [NSColor colorWithWhite:1 alpha:0.18].CGColor;
        }
      } else {
        sub.alphaValue = sel ? 1 : 0.7;
      }
    }
  }
}

- (void)switcherCommit {
  if (!_switcherShown) return;
  const TsubasaId id = _switchSel < _switchIds.size() ? _switchIds[_switchSel] : 0;
  [self switcherCancel];
  if (id) {
    tsubasa_core_go(_host.core, id);
    [_host wake];
  }
}

- (void)switcherCancel {
  if (!_switcherShown) return;
  _switcherShown = NO;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.12;
        for (NSView* v in @[ self->_switchBlur, self->_switchScrim, self->_switchLayer ]) v.animator.alphaValue = 0;
      }
      completionHandler:^{
        if (self->_switcherShown) return;
        for (NSView* v in @[ self->_switchBlur, self->_switchScrim, self->_switchLayer ]) v.hidden = YES;
      }];
}

// --- Hover previews ---

- (void)previewTab:(TsubasaTab)tab at:(NSRect)rect shown:(BOOL)shown look:(const TsubasaLook&)look {
  _look = TsubasaGlassLook(look);
  const NSUInteger token = ++_previewToken;
  if (!shown) {
    if (tab != _previewTab) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      if (token != self->_previewToken) return;
      self->_previewTab = 0;
      NSView* v = self->_preview;
      self->_preview = nil;
      [NSAnimationContext
          runAnimationGroup:^(NSAnimationContext* ctx) {
            ctx.duration = 0.12;
            v.animator.alphaValue = 0;
          }
          completionHandler:^{
            [v removeFromSuperview];
          }];
    });
    return;
  }
  // A beat before it shows; at once when moving between items.
  const BOOL quick = _preview != nil;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (quick ? 0 : 450) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (token != self->_previewToken) return;
    [self buildPreview:tab at:rect];
  });
}

- (void)buildPreview:(TsubasaTab)tab at:(NSRect)rect {
  [_preview removeFromSuperview];
  _previewTab = tab;
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(_host.core, 1, pages.data(), 256));
  const TsubasaPageInfo* p = nullptr;
  for (const TsubasaPageInfo& q : pages) {
    if (q.id == tab) p = &q;
  }
  if (!p) return;
  const CGFloat W = 264, H = 206;
  NSView* card = TsubasaMakeGlass(14, YES);
  TsubasaShadeGlass(card, 14);
  card.appearance = TsubasaAppearance(_look);
  const NSRect b = _root.bounds;
  const CGFloat x = std::clamp<CGFloat>(NSMidX(rect) - W / 2, 8, b.size.width - W - 8);
  const CGFloat y = _look.bar_top ? NSMaxY(rect) + 10 : NSMinY(rect) - 10 - H;
  card.frame = NSMakeRect(x, y, W, H);
  NSView* content = TsubasaGlassContent(card);
  content.frame = card.bounds;
  NSView* snap = SnapshotView([_host snapshotForTab:tab], NSMakeRect(8, 8, W - 16, 150), 9);
  if (!snap.layer.contents) {
    TsubasaFavicon* big = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect((W - 16 - 40) / 2, 55, 40, 40)];
    [big setImage:[_host faviconForTab:tab] letter:Str(p->fav_letter) rgb:p->fav_rgb];
    [snap addSubview:big];
  }
  NSString* t = Str(p->title).length ? Str(p->title) : Str(p->domain);
  NSTextField* title = TsubasaLabel(t.length ? t : @"New page", TsubasaFont(12.5, NSFontWeightSemibold), NSColor.labelColor);
  title.frame = NSMakeRect(12, 164, W - 24, 17);
  NSString* sub = Str(p->domain);
  if (p->flags & kTsubasaPageAsleep) sub = [sub stringByAppendingString:@" · asleep"];
  NSTextField* domain = TsubasaLabel(sub, TsubasaFont(11, NSFontWeightRegular), NSColor.secondaryLabelColor);
  domain.frame = NSMakeRect(12, 182, W - 24, 15);
  for (NSView* v in @[ snap, title, domain ]) [content addSubview:v];
  // Asleep pages keep their last picture; awake ones get a fresh one.
  if (!(p->flags & kTsubasaPageAsleep) || !snap.layer.contents) {
    __weak NSView* weakSnap = snap;
    [_host refreshSnapshotOfTab:tab
                           done:^(NSImage* image) {
                             NSView* s = weakSnap;
                             if (!s || !image) return;
                             s.layer.contents = image;
                             for (NSView* sub2 in [s.subviews copy]) [sub2 removeFromSuperview];
                           }];
  }
  [_root addSubview:card];
  _preview = card;
  card.alphaValue = 0;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.14;
    card.animator.alphaValue = 1;
  }];
}

@end
