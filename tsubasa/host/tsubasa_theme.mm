// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// A space's look, where the space lives (its button's popover), in the spirit
// of Arc's: a dot-grid colour pad with one to three handles, light / auto /
// dark, presets, intensity, grain and darkness, and the wallpaper itself. Also
// the space icons (a catalogue by category, with search).

#import "tsubasa_views.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace {

NSColor* White(CGFloat a) {
  return [NSColor colorWithWhite:1 alpha:a];
}

NSColor* Hsl(float h, float s, float l) {
  const TsubasaRgb c = [] (float h, float s, float l) {
    const float a = s * std::min(l, 1 - l);
    auto f = [&](float n) {
      const float k = fmodf(n + h / 30.f, 12.f);
      return l - a * std::max(-1.f, std::min({k - 3.f, 9.f - k, 1.f}));
    };
    return TsubasaRgb{f(0), f(8), f(4)};
  }(h, s, l);
  return TsubasaColor(c, 1);
}

// The icon catalogue: the first four are the old fixed icons (saved spaces keep them).
struct IconGroup {
  NSString* name;
  NSArray<NSString*>* symbols;
};

const std::vector<IconGroup>& Catalogue() {
  static const std::vector<IconGroup> groups = {
      {@"General",
       @[ @"chevron.left.forwardslash.chevron.right", @"house.fill", @"book.fill", @"square.stack.3d.up.fill", @"star.fill",
          @"heart.fill", @"bolt.fill", @"flag.fill", @"bookmark.fill", @"tag.fill", @"folder.fill", @"tray.full.fill",
          @"archivebox.fill", @"paperplane.fill", @"bell.fill", @"pin.fill" ]},
      {@"Work",
       @[ @"briefcase.fill", @"building.2.fill", @"chart.bar.fill", @"chart.pie.fill", @"doc.text.fill", @"calendar",
          @"checklist", @"list.bullet.rectangle.fill", @"envelope.fill", @"phone.fill", @"person.2.fill",
          @"person.crop.circle.fill", @"dollarsign.circle.fill", @"creditcard.fill", @"cart.fill", @"clock.fill" ]},
      {@"Making",
       @[ @"hammer.fill", @"wrench.and.screwdriver.fill", @"paintbrush.fill", @"paintpalette.fill", @"pencil.and.outline",
          @"scissors", @"camera.fill", @"photo.fill", @"film.fill", @"music.note", @"mic.fill", @"headphones",
          @"gamecontroller.fill", @"puzzlepiece.fill", @"cube.fill", @"terminal.fill" ]},
      {@"Learning",
       @[ @"graduationcap.fill", @"books.vertical.fill", @"brain.head.profile", @"lightbulb.fill", @"atom", @"function",
          @"flask.fill", @"globe.americas.fill", @"map.fill", @"newspaper.fill", @"text.book.closed.fill",
          @"character.book.closed.fill", @"quote.bubble.fill", @"magnifyingglass", @"testtube.2", @"ruler.fill" ]},
      {@"Life",
       @[ @"leaf.fill", @"tree.fill", @"sun.max.fill", @"moon.fill", @"cloud.fill", @"snowflake", @"flame.fill", @"drop.fill",
          @"pawprint.fill", @"fork.knife", @"cup.and.saucer.fill", @"figure.run", @"bicycle", @"airplane", @"car.fill",
          @"bed.double.fill" ]},
      {@"Fun",
       @[ @"sparkles", @"wand.and.stars", @"crown.fill", @"gift.fill", @"balloon.fill", @"party.popper.fill",
          @"theatermasks.fill", @"die.face.5.fill", @"infinity", @"circle.fill", @"square.fill", @"triangle.fill",
          @"diamond.fill", @"hexagon.fill", @"seal.fill", @"burst.fill" ]},
      // Added 2026-11-25 (after the six above, so saved icons keep their place).
      {@"Tech",
       @[ @"server.rack", @"cpu.fill", @"desktopcomputer", @"laptopcomputer", @"iphone", @"externaldrive.fill", @"network",
          @"lock.fill", @"key.fill", @"shield.fill", @"ant.fill", @"curlybraces", @"gearshape.fill", @"bubble.left.and.bubble.right.fill",
          @"video.fill", @"play.rectangle.fill", @"tv.fill" ]},
      {@"Places and money",
       @[ @"bag.fill", @"storefront.fill", @"banknote.fill", @"bitcoinsign.circle.fill", @"building.columns.fill",
          @"mappin.and.ellipse", @"tram.fill", @"mountain.2.fill", @"beach.umbrella.fill", @"handbag.fill", @"tshirt.fill" ]},
      {@"Health and play",
       @[ @"heart.text.square.fill", @"cross.case.fill", @"pills.fill", @"dumbbell.fill", @"soccerball", @"basketball.fill",
          @"popcorn.fill", @"guitars.fill", @"pianokeys", @"book.pages.fill" ]},
  };
  return groups;
}

// Twelve presets (one to three colours, intensity, mode), two pages of nine on screen.
struct Preset {
  NSString* name;
  int dots;
  float h[3], s[3], light;
  uint32_t mode;
};
const Preset kPresets[] = {
    {@"Ocean", 2, {214, 190, 0}, {0.8, 0.7, 0}, 0.5, 1},     {@"Lilac", 2, {270, 300, 0}, {0.55, 0.5, 0}, 0.62, 0},
    {@"Ember", 2, {14, 40, 0}, {0.85, 0.8, 0}, 0.5, 1},      {@"Moss", 2, {110, 150, 0}, {0.45, 0.5, 0}, 0.45, 1},
    {@"Sand", 2, {38, 25, 0}, {0.45, 0.4, 0}, 0.72, 0},      {@"Rose", 2, {340, 10, 0}, {0.65, 0.6, 0}, 0.6, 0},
    {@"Ink", 1, {230, 0, 0}, {0.25, 0, 0}, 0.25, 1},         {@"Mint", 2, {160, 180, 0}, {0.55, 0.5, 0}, 0.65, 0},
    {@"Dusk", 3, {260, 320, 20}, {0.6, 0.6, 0.7}, 0.45, 1},   {@"Citrus", 2, {50, 90, 0}, {0.85, 0.7, 0}, 0.62, 0},
    {@"Glacier", 2, {195, 220, 0}, {0.35, 0.4, 0}, 0.75, 0},  {@"Neon", 3, {300, 190, 60}, {0.9, 0.9, 0.9}, 0.5, 1},
    {@"Clay", 2, {20, 350, 0}, {0.4, 0.35, 0}, 0.55, 0},      {@"Forest", 2, {140, 90, 0}, {0.6, 0.5, 0}, 0.32, 1},
    {@"Steel", 1, {210, 0, 0}, {0.12, 0, 0}, 0.5, 2},         {@"Peach", 2, {25, 350, 0}, {0.75, 0.6, 0}, 0.72, 0},
    {@"Aurora", 3, {150, 200, 280}, {0.7, 0.7, 0.7}, 0.4, 1}, {@"Night", 2, {240, 260, 0}, {0.5, 0.4, 0}, 0.2, 1},
};
const int kPresetCount = sizeof(kPresets) / sizeof(kPresets[0]);

}  // namespace

NSString* TsubasaSpaceSymbol(uint32_t icon) {
  uint32_t i = icon;
  for (const IconGroup& g : Catalogue()) {
    if (i < g.symbols.count) return g.symbols[i];
    i -= static_cast<uint32_t>(g.symbols.count);
  }
  return @"square.stack.3d.up.fill";
}

// --- The dot-grid colour pad ---

// Hue across, saturation down (full at the top): a grid of dots in their colours, and a handle
// per colour of the space (the first larger). Drag a handle; the theme changes when it's let go.
@interface TsubasaDotPad : NSView
@property(copy) void (^onChange)(BOOL done);
@property(nonatomic) int count;
@property float light;
- (void)setHue:(const float*)hue sat:(const float*)sat count:(int)count;
- (float)hue:(int)i;
- (float)sat:(int)i;
@end

@implementation TsubasaDotPad {
  float _hue[3], _sat[3];
  int _drag;
}
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)setHue:(const float*)hue sat:(const float*)sat count:(int)count {
  for (int i = 0; i < 3; ++i) {
    _hue[i] = hue[i];
    _sat[i] = sat[i];
  }
  for (int i = 1; i < 3; ++i) {
    if (_sat[i] <= 0.01f) {
      _hue[i] = fmodf(_hue[0] + 40.f * i, 360.f);
      _sat[i] = 0.7f;
    }
  }
  _count = std::clamp(count, 1, 3);
  self.needsDisplay = YES;
}
- (void)setCount:(int)count {
  _count = std::clamp(count, 1, 3);
  self.needsDisplay = YES;
}
- (float)hue:(int)i {
  return _hue[i];
}
- (float)sat:(int)i {
  return _sat[i];
}
- (NSRect)grid {
  return NSInsetRect(self.bounds, 14, 14);
}
- (NSPoint)pointFor:(int)i {
  const NSRect g = [self grid];
  return NSMakePoint(NSMinX(g) + _hue[i] / 360.f * g.size.width, NSMinY(g) + (1 - _sat[i]) * g.size.height);
}
- (void)drawRect:(NSRect)dirty {
  const NSRect b = self.bounds;
  NSBezierPath* bg = [NSBezierPath bezierPathWithRoundedRect:b xRadius:18 yRadius:18];
  [White(0.04) setFill];
  [bg fill];
  const NSRect g = [self grid];
  const int cols = 25, rows = 15;
  const float light = self.light > 0 ? self.light : 0.55f;
  for (int r = 0; r < rows; ++r) {
    for (int c = 0; c < cols; ++c) {
      const float h = 360.f * c / (cols - 1), s = 1 - float(r) / (rows - 1) * 0.92f;
      const CGFloat x = NSMinX(g) + g.size.width * c / (cols - 1), y = NSMinY(g) + g.size.height * r / (rows - 1);
      [[Hsl(h, s, std::clamp(light, 0.35f, 0.7f)) colorWithAlphaComponent:0.85] setFill];
      [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - 1.7, y - 1.7, 3.4, 3.4)] fill];
    }
  }
  for (int i = _count - 1; i >= 0; --i) {
    const NSPoint p = [self pointFor:i];
    const CGFloat r = i == 0 ? 15 : 11;
    NSShadow* sh = [[NSShadow alloc] init];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.5];
    sh.shadowBlurRadius = 6;
    sh.shadowOffset = NSMakeSize(0, -2);
    [NSGraphicsContext saveGraphicsState];
    [sh set];
    NSBezierPath* dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x - r, p.y - r, 2 * r, 2 * r)];
    [Hsl(_hue[i], _sat[i], light) setFill];
    [dot fill];
    [NSGraphicsContext restoreGraphicsState];
    dot.lineWidth = 3;
    [NSColor.whiteColor setStroke];
    [dot stroke];
  }
}
- (void)moveDot:(NSPoint)p {
  const NSRect g = [self grid];
  _hue[_drag] = std::clamp<float>((p.x - NSMinX(g)) / g.size.width, 0, 1) * 359.9f;
  _sat[_drag] = 1 - std::clamp<float>((p.y - NSMinY(g)) / g.size.height, 0, 1) * 0.92f;
  self.needsDisplay = YES;
}
- (void)mouseDown:(NSEvent*)event {
  const NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  _drag = 0;
  CGFloat best = 1e9;
  for (int i = 0; i < _count; ++i) {
    const NSPoint q = [self pointFor:i];
    const CGFloat d = hypot(q.x - p.x, q.y - p.y);
    if (d < best) {
      best = d;
      _drag = i;
    }
  }
  [self moveDot:p];
  if (self.onChange) self.onChange(NO);
}
- (void)mouseDragged:(NSEvent*)event {
  [self moveDot:[self convertPoint:event.locationInWindow fromView:nil]];
  if (self.onChange) self.onChange(NO);
}
- (void)mouseUp:(NSEvent*)event {
  if (self.onChange) self.onChange(YES);
}
@end

// --- The theme popover ---
//
// Top to bottom: the space's icon and name (both editable here), Auto / Light / Dark, the colour
// pad with − / + for one to three colours, the presets (all on show), intensity, grain and
// darkness (every change shows at once), the wallpaper and its texture. A space just made
// opens here with its name selected and a Done button.

@interface TsubasaThemeView : TsubasaPassView <NSTextFieldDelegate>
- (instancetype)initWithHost:(id<TsubasaViewsHost>)host space:(uint32_t)space look:(const TsubasaLook&)look fresh:(BOOL)fresh;
@property(copy) void (^onIcon)(void);  // the icon button: the picker
@property(copy) void (^onDone)(void);  // Done (a new space)
@property(copy) void (^onPicking)(BOOL picking);  // the open panel is up / gone
@end

@implementation TsubasaThemeView {
  __weak id<TsubasaViewsHost> _host;
  uint32_t _space;
  BOOL _fresh;
  TsubasaTheme _theme;
  NSString* _imagePath;
  TsubasaDotPad* _pad;
  TsubasaSegments* _modes;
  NSArray<TsubasaControl*>* _presetDots;
  NSArray<NSSlider*>* _sliders;  // intensity, grain, darkness
  NSTextField* _name;
  BOOL _focusedOnce;  // a new space's name took the keyboard (viewDidMoveToWindow)
  TsubasaControl* _iconButton;
  NSPopUpButton* _wallpaper;
  TsubasaLook _look;
  // Texture: the dither pattern, two-tone, its cell size, contrast and exposure.
  TsubasaSegments* _dither;
  NSSwitch* _twoTone;
  NSTextField* _twoToneLabel;
  NSArray<NSSlider*>* _ditherSliders;
  NSArray<NSView*>* _ditherRows;  // each row's label and control, dimmed with no dither
  NSTextField* _ditherHint;
}

- (BOOL)isFlipped {
  return YES;
}

- (instancetype)initWithHost:(id<TsubasaViewsHost>)host space:(uint32_t)space look:(const TsubasaLook&)look fresh:(BOOL)fresh {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 320, 10)])) return nil;
  _host = host;
  _space = space;
  _fresh = fresh;
  _look = TsubasaGlassLook(look);
  tsubasa_core_space_theme(host.core, space, &_theme);
  _imagePath = _theme.image ? @(_theme.image) : nil;
  _theme.image = nullptr;
  [self build];
  return self;
}

- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (_fresh && self.window && !_focusedOnce) {
    // A new space: type its name straight away, once the popover is showing. Started while it was
    // still coming up, the edit kept that first field editor in the field, and the window gave out
    // another for the typing: the old name stayed, selected, under the new ("Sp7ace 7").
    _focusedOnce = YES;
    __weak TsubasaThemeView* weak = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      TsubasaThemeView* me = weak;
      if (!me || !me.window) return;
      [me.window makeFirstResponder:me->_name];
      [me->_name.currentEditor selectAll:nil];
    });
  }
}

- (void)viewWillMoveToWindow:(NSWindow*)window {
  // As the icon picker does: never leave the name's editor as a window's first responder (Chrome's
  // window can't archive it when it saves its state).
  if (!window) [self commitName];
  for (NSWindow* w : {self.window, self.window.parentWindow}) {
    NSResponder* r = w.firstResponder;
    if (r == _name || (_name.currentEditor && r == _name.currentEditor)) [w makeFirstResponder:nil];
  }
  [super viewWillMoveToWindow:window];
}

// Writes the theme back. `live`: in the middle of a drag (the wallpaper follows without a fade).
- (void)apply:(BOOL)live {
  TsubasaTheme t = _theme;
  t.dots = static_cast<uint32_t>(_pad.count);
  for (int i = 0; i < 3; ++i) {
    t.hue[i] = [_pad hue:i];
    t.sat[i] = [_pad sat:i];
  }
  t.image = _imagePath.UTF8String;
  _theme = t;
  _theme.image = nullptr;
  id<TsubasaViewsHost> host = _host;
  [host themeEditing:live];
  tsubasa_core_set_space_theme(host.core, _space, &t);
  [host wake];
  [self styleIcon];
}
- (void)apply {
  [self apply:NO];
}

- (void)commitName {
  NSString* n = [_name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (!n.length) return;
  tsubasa_core_space_edit(_host.core, _space, n.UTF8String, UINT32_MAX);
  [_host wake];
}
- (void)controlTextDidChange:(NSNotification*)note {
  [self commitName];  // the bar's name follows as it's typed
}
- (BOOL)control:(NSControl*)control textView:(NSTextView*)tv doCommandBySelector:(SEL)sel {
  if (sel == @selector(insertNewline:)) {
    [self commitName];
    [self.window makeFirstResponder:nil];
    if (_fresh && self.onDone) self.onDone();
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    [self.window makeFirstResponder:nil];
    return YES;
  }
  return NO;
}

- (TsubasaControl*)button:(NSString*)symbol frame:(NSRect)frame action:(void (^)(void))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:frame];
  c.cornerRadius = frame.size.height / 2;
  c.fill = White(0.06);
  c.hoverFill = White(0.14);
  c.pressScale = 0.92;
  NSImageView* icon = TsubasaSymbolView(symbol, 11, NSFontWeightSemibold, White(0.85));
  icon.frame = c.bounds;
  [c addSubview:icon];
  c.action = ^(TsubasaControl*) {
    act();
  };
  [self addSubview:c];
  return c;
}

- (NSTextField*)label:(NSString*)text x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w {
  NSTextField* l = TsubasaLabel(text, TsubasaFont(12, NSFontWeightMedium), White(0.62));
  l.frame = NSMakeRect(x, y, w, 16);
  [self addSubview:l];
  return l;
}

// A labelled slider; every move shows at once.
- (NSSlider*)slider:(NSString*)name y:(CGFloat)y value:(double)v min:(double)mn max:(double)mx action:(SEL)sel {
  const CGFloat W = self.frame.size.width;
  [self label:name x:16 y:y + 3 w:80];
  NSSlider* s = [NSSlider sliderWithValue:v minValue:mn maxValue:mx target:self action:sel];
  s.frame = NSMakeRect(96, y, W - 112, 22);
  s.continuous = YES;
  s.controlSize = NSControlSizeSmall;
  [self addSubview:s];
  return s;
}

- (void)rule:(CGFloat)y {
  NSBox* b = [[NSBox alloc] initWithFrame:NSMakeRect(16, y, self.frame.size.width - 32, 1)];
  b.boxType = NSBoxCustom;
  b.borderWidth = 0;
  b.fillColor = White(0.08);
  [self addSubview:b];
}

- (void)styleIcon {
  // The icon's swatch is the space's first colour, as on the bar.
  const float light = std::clamp(_theme.light, 0.3f, 0.65f);
  _iconButton.fill = Hsl([_pad hue:0], [_pad sat:0], light);
}

- (void)build {
  for (NSView* v in [self.subviews copy]) [v removeFromSuperview];
  const CGFloat W = self.frame.size.width;
  __weak TsubasaThemeView* weak = self;
  CGFloat y = 14;

  // The icon and the name.
  TsubasaSpaceInfo spaces[32];
  const uint32_t ns = tsubasa_core_spaces(_host.core, spaces, 32);
  const TsubasaSpaceInfo* sp = _space < ns ? &spaces[_space] : nullptr;
  _iconButton = [[TsubasaControl alloc] initWithFrame:NSMakeRect(14, y, 38, 38)];
  _iconButton.cornerRadius = 19;
  _iconButton.pressScale = 0.9;
  NSImageView* icon = TsubasaSymbolView(TsubasaSpaceSymbol(sp ? sp->icon : 3), 15, NSFontWeightBold, NSColor.whiteColor);
  icon.frame = _iconButton.bounds;
  [_iconButton addSubview:icon];
  // A small pencil badge: the icon is a button.
  NSView* badge = [[NSView alloc] initWithFrame:NSMakeRect(26, 26, 14, 14)];
  badge.wantsLayer = YES;
  badge.layer.cornerRadius = 7;
  badge.layer.backgroundColor = [NSColor colorWithWhite:0.15 alpha:1].CGColor;
  badge.layer.borderWidth = 1;
  badge.layer.borderColor = White(0.25).CGColor;
  NSImageView* pencil = TsubasaSymbolView(@"pencil", 7, NSFontWeightBold, White(0.9));
  pencil.frame = badge.bounds;
  [badge addSubview:pencil];
  [_iconButton addSubview:badge];
  _iconButton.action = ^(TsubasaControl*) {
    TsubasaThemeView* me = weak;
    if (!me) return;
    [me commitName];
    if (me.onIcon) me.onIcon();
  };
  _iconButton.toolTip = @"Choose an icon";
  [self addSubview:_iconButton];
  NSView* nameTrack = [[NSView alloc] initWithFrame:NSMakeRect(62, y + 2, W - 76, 34)];
  nameTrack.wantsLayer = YES;
  nameTrack.layer.cornerRadius = 10;
  nameTrack.layer.cornerCurve = kCACornerCurveContinuous;
  nameTrack.layer.backgroundColor = White(0.07).CGColor;
  [self addSubview:nameTrack];
  _name = [[NSTextField alloc] initWithFrame:NSMakeRect(72, y + 9, W - 96, 20)];
  _name.stringValue = sp ? @(sp->name) : @"";
  _name.placeholderAttributedString = [[NSAttributedString alloc]
      initWithString:@"Name"
          attributes:@{NSForegroundColorAttributeName : White(0.35), NSFontAttributeName : TsubasaFont(15, NSFontWeightSemibold)}];
  _name.font = TsubasaFont(15, NSFontWeightSemibold);
  _name.textColor = White(0.95);
  _name.bezeled = NO;
  _name.bordered = NO;
  _name.drawsBackground = NO;
  _name.focusRingType = NSFocusRingTypeNone;
  _name.editable = YES;
  _name.delegate = self;
  _name.cell.scrollable = YES;
  [self addSubview:_name];
  y += 50;

  // Auto / Light / Dark.
  _modes = [[TsubasaSegments alloc] initWithLabels:@[ @"Auto", @"Light", @"Dark" ] height:28 width:W - 28];
  _modes.frameOrigin = NSMakePoint(14, y);
  [_modes select:_theme.mode == 2 ? 0 : _theme.mode == 0 ? 1 : 2 animated:NO];
  _modes.onPick = ^(NSInteger i) {
    TsubasaThemeView* me = weak;
    if (!me) return;
    me->_theme.mode = std::array<uint32_t, 3>{2, 0, 1}[static_cast<size_t>(i)];
    [me apply];
  };
  [self addSubview:_modes];
  y += 40;

  // The pad.
  _pad = [[TsubasaDotPad alloc] initWithFrame:NSMakeRect(14, y, W - 28, 164)];
  _pad.light = _theme.light;
  [_pad setHue:_theme.hue sat:_theme.sat count:static_cast<int>(_theme.dots)];
  _pad.onChange = ^(BOOL done) {
    [weak apply:!done];
  };
  [self addSubview:_pad];
  y += 172;

  // Colours: how many, then the presets.
  [self label:@"Colours" x:16 y:y + 4 w:80];
  [self button:@"minus" frame:NSMakeRect(W - 76, y, 28, 24) action:^{
    TsubasaThemeView* me = weak;
    if (!me || me->_pad.count <= 1) return;
    me->_pad.count = me->_pad.count - 1;
    [me apply];
  }];
  [self button:@"plus" frame:NSMakeRect(W - 44, y, 28, 24) action:^{
    TsubasaThemeView* me = weak;
    if (!me || me->_pad.count >= 3) return;
    me->_pad.count = me->_pad.count + 1;
    [me->_pad setHue:me->_theme.hue sat:me->_theme.sat count:me->_pad.count];
    [me apply];
  }];
  y += 32;
  NSMutableArray* dots = [NSMutableArray array];
  const int perRow = 9;
  const CGFloat step = (W - 28) / perRow, d = 26;
  for (int i = 0; i < kPresetCount; ++i) {
    const Preset& p = kPresets[i];
    TsubasaControl* c = [[TsubasaControl alloc]
        initWithFrame:NSMakeRect(round(14 + (i % perRow) * step + (step - d) / 2), y + (i / perRow) * (d + 8), d, d)];
    c.cornerRadius = d / 2;
    c.pressScale = 0.85;
    c.wantsLayer = YES;
    CAGradientLayer* g = [CAGradientLayer layer];
    g.frame = c.bounds;
    g.cornerRadius = d / 2;
    g.startPoint = CGPointMake(0, 0);
    g.endPoint = CGPointMake(1, 1);
    g.colors = @[ (id)Hsl(p.h[0], p.s[0], p.light).CGColor, (id)Hsl(p.h[p.dots - 1], p.s[p.dots - 1], p.light).CGColor ];
    g.borderWidth = 1;
    g.borderColor = White(0.2).CGColor;
    [c.layer addSublayer:g];
    c.toolTip = p.name;
    c.action = ^(TsubasaControl*) {
      TsubasaThemeView* me = weak;
      if (!me) return;
      const Preset& q = kPresets[i];
      for (int k = 0; k < 3; ++k) {
        me->_theme.hue[k] = q.h[k];
        me->_theme.sat[k] = q.s[k];
      }
      me->_theme.dots = static_cast<uint32_t>(q.dots);
      me->_theme.light = q.light;
      me->_theme.mode = q.mode;
      [me->_pad setHue:me->_theme.hue sat:me->_theme.sat count:q.dots];
      me->_pad.light = q.light;
      [me->_modes select:q.mode == 2 ? 0 : q.mode == 0 ? 1 : 2 animated:YES];
      me->_sliders[0].doubleValue = q.light;
      [me apply];
    };
    [self addSubview:c];
    [dots addObject:c];
  }
  _presetDots = dots;
  y += ((kPresetCount + perRow - 1) / perRow) * (d + 8) + 6;

  // Intensity, grain, darkness.
  NSSlider* light = [self slider:@"Intensity" y:y value:_theme.light min:0.15 max:0.85 action:@selector(lightChanged:)];
  y += 28;
  NSSlider* grain = [self slider:@"Grain" y:y value:_theme.grain min:0 max:0.6 action:@selector(grainChanged:)];
  y += 28;
  NSSlider* dark = [self slider:@"Darkness" y:y value:_theme.darkness min:0 max:1 action:@selector(darknessChanged:)];
  _sliders = @[ light, grain, dark ];
  y += 34;
  [self rule:y];
  y += 12;

  // The wallpaper.
  [self label:@"Wallpaper" x:16 y:y + 4 w:80];
  _wallpaper = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(W - 176, y, 160, 24) pullsDown:NO];
  _wallpaper.controlSize = NSControlSizeSmall;
  _wallpaper.font = TsubasaFont(12, NSFontWeightRegular);
  [self fillWallpaperMenu];
  [self addSubview:_wallpaper];
  y += 34;

  // Texture: dither (none, halftone, Bayer, noise), two-tone, and the dither's cell, contrast and
  // exposure. Every change shows at once.
  [self label:@"Dither" x:16 y:y w:80];
  _ditherHint = TsubasaLabel(@"Not on Gradient", TsubasaFont(11, NSFontWeightMedium), White(0.42));
  _ditherHint.alignment = NSTextAlignmentRight;
  _ditherHint.frame = NSMakeRect(W - 176, y, 160, 16);
  _ditherHint.toolTip = @"Dither shows on Cumulus, Aurora, Dusk and your own images; the plain gradient stays smooth.";
  [self addSubview:_ditherHint];
  y += 22;
  _dither = [[TsubasaSegments alloc] initWithLabels:@[ @"None", @"Halftone", @"Bayer", @"Noise" ] height:26 width:W - 28];
  _dither.frameOrigin = NSMakePoint(14, y);
  [_dither select:std::min<uint32_t>(_theme.dither, 3) animated:NO];
  _dither.onPick = ^(NSInteger i) {
    TsubasaThemeView* me = weak;
    if (!me) return;
    me->_theme.dither = static_cast<uint32_t>(i);
    [me styleTexture];
    [me apply];
  };
  [self addSubview:_dither];
  y += 36;
  _twoToneLabel = [self label:@"Two-tone" x:16 y:y + 3 w:120];
  _twoToneLabel.toolTip = @"Ink and paper from your colours.";
  _twoTone = [[NSSwitch alloc] initWithFrame:NSMakeRect(W - 56, y, 40, 22)];
  _twoTone.controlSize = NSControlSizeSmall;
  [_twoTone sizeToFit];
  _twoTone.frameOrigin = NSMakePoint(W - 16 - _twoTone.frame.size.width, y);
  _twoTone.state = _theme.two_tone ? NSControlStateValueOn : NSControlStateValueOff;
  _twoTone.target = self;
  _twoTone.action = @selector(twoToneChanged:);
  [self addSubview:_twoTone];
  y += 30;
  const NSUInteger before = self.subviews.count;
  NSSlider* cell = [self slider:@"Size" y:y value:_theme.cell min:1 max:6 action:@selector(cellChanged:)];
  y += 28;
  NSSlider* contrast = [self slider:@"Contrast" y:y value:_theme.contrast min:0.5 max:2.5 action:@selector(contrastChanged:)];
  y += 28;
  NSSlider* exposure = [self slider:@"Exposure" y:y value:_theme.exposure min:-0.5 max:0.5 action:@selector(exposureChanged:)];
  _ditherSliders = @[ cell, contrast, exposure ];
  // The sliders and their labels (just added), with two-tone's.
  _ditherRows = [[self.subviews subarrayWithRange:NSMakeRange(before, self.subviews.count - before)]
      arrayByAddingObjectsFromArray:@[ _twoTone, _twoToneLabel ]];
  y += 34;
  [self styleTexture];

  if (_fresh) {
    // A new space: Done.
    TsubasaControl* done = [[TsubasaControl alloc] initWithFrame:NSMakeRect(14, y, W - 28, 32)];
    done.cornerRadius = 16;
    done.fill = [NSColor.controlAccentColor colorWithAlphaComponent:0.85];
    done.hoverFill = NSColor.controlAccentColor;
    done.pressScale = 0.97;
    NSTextField* l = TsubasaLabel(@"Done", TsubasaFont(13, NSFontWeightSemibold), NSColor.whiteColor);
    l.alignment = NSTextAlignmentCenter;
    l.frame = NSMakeRect(0, 7, W - 28, 18);
    [done addSubview:l];
    done.action = ^(TsubasaControl*) {
      TsubasaThemeView* me = weak;
      if (!me) return;
      [me commitName];
      if (me.onDone) me.onDone();
    };
    [self addSubview:done];
    y += 44;
  }
  [self styleIcon];
  self.frameSize = NSMakeSize(W, y);
}

// Two-tone and the dither's sliders work only with a dither on; the note says when the wallpaper
// (the plain gradient) won't show it.
- (void)styleTexture {
  const BOOL on = _theme.dither != 0;
  _twoTone.enabled = on;
  for (NSSlider* s in _ditherSliders) s.enabled = on;
  for (NSView* v in _ditherRows) v.alphaValue = on ? 1 : 0.35;
  _ditherHint.hidden = !(on && _theme.source == 0);
}
- (void)twoToneChanged:(NSSwitch*)s {
  _theme.two_tone = s.state == NSControlStateValueOn;
  [self apply];
}
- (void)cellChanged:(NSSlider*)s {
  _theme.cell = static_cast<float>(s.doubleValue);
  [self apply:[self sliderLive]];
}
- (void)contrastChanged:(NSSlider*)s {
  _theme.contrast = static_cast<float>(s.doubleValue);
  [self apply:[self sliderLive]];
}
- (void)exposureChanged:(NSSlider*)s {
  _theme.exposure = static_cast<float>(s.doubleValue);
  [self apply:[self sliderLive]];
}

// The live sliders: each move shows at once; the wallpaper follows without a fade until let go.
- (BOOL)sliderLive {
  NSEvent* e = NSApp.currentEvent;
  return e.type == NSEventTypeLeftMouseDragged || e.type == NSEventTypeLeftMouseDown;
}
- (void)lightChanged:(NSSlider*)s {
  _theme.light = static_cast<float>(s.doubleValue);
  _pad.light = _theme.light;
  _pad.needsDisplay = YES;
  [self apply:[self sliderLive]];
}
- (void)grainChanged:(NSSlider*)s {
  _theme.grain = static_cast<float>(s.doubleValue);
  [self apply:[self sliderLive]];
}
- (void)darknessChanged:(NSSlider*)s {
  _theme.darkness = static_cast<float>(s.doubleValue);
  [self apply:[self sliderLive]];
}
- (void)fillWallpaperMenu {
  [_wallpaper removeAllItems];
  NSMenu* menu = _wallpaper.menu;
  NSArray<NSString*>* names = @[ @"Gradient", @"Cumulus", @"Aurora", @"Dusk" ];
  NSMenuItem* chosen = nil;
  for (NSUInteger i = 0; i < names.count; ++i) {
    NSMenuItem* item = [menu addItemWithTitle:names[i] action:@selector(pickSource:) keyEquivalent:@""];
    item.target = self;
    item.tag = static_cast<NSInteger>(i);
    if (_theme.source == i) chosen = item;
  }
  // The built-in sky (the website's), dithered as the site shows it; then the person's own image.
  const BOOL sky = [_imagePath isEqualToString:@"tsubasa:sky"];
  NSMenuItem* skyItem = [menu addItemWithTitle:@"Sky" action:@selector(pickSky:) keyEquivalent:@""];
  skyItem.target = self;
  if (_theme.source == 4 && sky) chosen = skyItem;
  if (_imagePath.length && !sky) {
    NSMenuItem* item = [menu addItemWithTitle:_imagePath.lastPathComponent action:@selector(pickSource:) keyEquivalent:@""];
    item.target = self;
    item.tag = 4;
    if (_theme.source == 4) chosen = item;
  }
  [menu addItem:NSMenuItem.separatorItem];
  NSMenuItem* choose = [menu addItemWithTitle:@"Choose an Image…" action:@selector(chooseImage:) keyEquivalent:@""];
  choose.target = self;
  NSMenuItem* more = [menu addItemWithTitle:@"More in Settings…" action:@selector(openSettings:) keyEquivalent:@""];
  more.target = self;
  if (chosen) [_wallpaper selectItem:chosen];
}
- (void)pickSky:(NSMenuItem*)item {
  _imagePath = @"tsubasa:sky";
  _theme.source = 4;
  _theme.dither = 2;  // as the site shows it: Bayer dither in its own colours
  _theme.two_tone = 0;
  [self styleTexture];
  [self apply];
  [self fillWallpaperMenu];
}
- (void)pickSource:(NSMenuItem*)item {
  _theme.source = static_cast<uint32_t>(item.tag);
  [self styleTexture];
  [self apply];
}
- (void)chooseImage:(id)sender {
  [self fillWallpaperMenu];  // the popup shows the source until an image is picked
  NSOpenPanel* open = [NSOpenPanel openPanel];
  open.allowedContentTypes = @[ UTTypeImage ];
  open.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSPicturesDirectory inDomains:NSUserDomainMask].firstObject;
  // The popover stays up while the panel is (it used to close behind it, taking the answer with it).
  void (^picking)(BOOL) = self.onPicking;
  if (picking) picking(YES);
  __weak TsubasaThemeView* weak = self;
  __weak id<TsubasaViewsHost> weakHost = _host;
  const uint32_t space = _space;
  [open beginWithCompletionHandler:^(NSModalResponse r) {
    if (picking) picking(NO);
    if (r != NSModalResponseOK || !open.URL) return;
    TsubasaThemeView* me = weak;
    if (me) {
      me->_imagePath = open.URL.path;
      me->_theme.source = 4;
      [me styleTexture];
      [me apply];
      [me fillWallpaperMenu];
      return;
    }
    // The popover went anyway: the image still becomes the space's wallpaper.
    id<TsubasaViewsHost> host = weakHost;
    if (!host) return;
    TsubasaTheme t;
    tsubasa_core_space_theme(host.core, space, &t);
    t.image = open.URL.path.UTF8String;
    t.source = 4;
    tsubasa_core_set_space_theme(host.core, space, &t);
    [host wake];
  }];
}
- (void)openSettings:(id)sender {
  [self fillWallpaperMenu];
  [_host showSettings:0];
}
@end

NSView* TsubasaThemePopoverView(id<TsubasaViewsHost> host, uint32_t space, const TsubasaLook& look, BOOL fresh,
                                void (^onIcon)(void), void (^_Nullable onDone)(void),
                                void (^_Nullable onPicking)(BOOL picking)) {
  TsubasaThemeView* v = [[TsubasaThemeView alloc] initWithHost:host space:space look:look fresh:fresh];
  v.onIcon = onIcon;
  v.onDone = onDone;
  v.onPicking = onPicking;
  return v;
}

// --- The icon picker ---
//
// A search field (its own: a placeholder label that hides as soon as there's text, so typing never
// draws over it), then the catalogue by group. Search matches the symbols' words, a few everyday
// words for each (mail finds the envelope), and the groups' names.

namespace {

// Everyday words for symbols whose names don't say them.
NSDictionary<NSString*, NSString*>* IconWords() {
  static NSDictionary* words = @{
    @"chevron.left.forwardslash.chevron.right" : @"code dev developer programming html web",
    @"house.fill" : @"home",
    @"square.stack.3d.up.fill" : @"layers stack",
    @"tray.full.fill" : @"inbox",
    @"archivebox.fill" : @"archive box storage",
    @"paperplane.fill" : @"send mail message telegram",
    @"bell.fill" : @"notification alert",
    @"pin.fill" : @"pinned",
    @"briefcase.fill" : @"work job office business",
    @"building.2.fill" : @"office company city",
    @"chart.bar.fill" : @"stats analytics graph",
    @"chart.pie.fill" : @"stats analytics finance",
    @"doc.text.fill" : @"document file notes writing",
    @"calendar" : @"date schedule events",
    @"checklist" : @"todo tasks list",
    @"list.bullet.rectangle.fill" : @"list notes",
    @"envelope.fill" : @"mail email letter inbox message",
    @"phone.fill" : @"call contact",
    @"person.2.fill" : @"people team friends social",
    @"person.crop.circle.fill" : @"profile account user me",
    @"dollarsign.circle.fill" : @"money finance bank",
    @"creditcard.fill" : @"money payment bank shopping",
    @"cart.fill" : @"shopping store buy",
    @"clock.fill" : @"time history",
    @"hammer.fill" : @"build tools",
    @"wrench.and.screwdriver.fill" : @"tools settings fix",
    @"paintbrush.fill" : @"art design paint",
    @"paintpalette.fill" : @"art design colour color",
    @"pencil.and.outline" : @"write draw edit",
    @"camera.fill" : @"photo picture",
    @"photo.fill" : @"image picture gallery",
    @"film.fill" : @"movie video cinema",
    @"music.note" : @"song audio",
    @"mic.fill" : @"podcast record audio",
    @"headphones" : @"music audio listen",
    @"gamecontroller.fill" : @"games play gaming",
    @"puzzlepiece.fill" : @"extension game",
    @"cube.fill" : @"3d box model",
    @"terminal.fill" : @"code shell console dev",
    @"graduationcap.fill" : @"school university study education",
    @"books.vertical.fill" : @"library reading study",
    @"brain.head.profile" : @"think mind ai",
    @"lightbulb.fill" : @"idea",
    @"atom" : @"science physics",
    @"function" : @"math",
    @"flask.fill" : @"science chemistry lab",
    @"globe.americas.fill" : @"world web internet travel",
    @"map.fill" : @"travel location places",
    @"newspaper.fill" : @"news reading",
    @"text.book.closed.fill" : @"book reading",
    @"character.book.closed.fill" : @"dictionary language",
    @"quote.bubble.fill" : @"chat message talk",
    @"magnifyingglass" : @"search research",
    @"testtube.2" : @"science lab test",
    @"ruler.fill" : @"design measure",
    @"leaf.fill" : @"nature plant green",
    @"tree.fill" : @"nature forest",
    @"sun.max.fill" : @"weather day",
    @"moon.fill" : @"night sleep",
    @"cloud.fill" : @"weather sky",
    @"flame.fill" : @"fire hot trending",
    @"drop.fill" : @"water",
    @"pawprint.fill" : @"pet dog cat animal",
    @"fork.knife" : @"food restaurant cooking recipe eat",
    @"cup.and.saucer.fill" : @"coffee tea cafe",
    @"figure.run" : @"sport fitness exercise health",
    @"bicycle" : @"cycling sport",
    @"airplane" : @"travel flight trip",
    @"car.fill" : @"drive travel",
    @"bed.double.fill" : @"sleep hotel home",
    @"sparkles" : @"magic ai new",
    @"crown.fill" : @"king queen premium",
    @"gift.fill" : @"present birthday",
    @"party.popper.fill" : @"celebration fun",
    @"theatermasks.fill" : @"theatre drama entertainment",
    @"die.face.5.fill" : @"dice game",
    @"bubble.left.and.bubble.right.fill" : @"chat messages talk social",
    @"video.fill" : @"call meeting camera",
    @"play.rectangle.fill" : @"youtube video watch stream",
    @"tv.fill" : @"television watch stream",
    @"server.rack" : @"servers hosting cloud backend",
    @"cpu.fill" : @"chip computer hardware",
    @"desktopcomputer" : @"computer mac",
    @"laptopcomputer" : @"computer macbook",
    @"iphone" : @"phone mobile",
    @"externaldrive.fill" : @"disk storage backup",
    @"network" : @"internet web",
    @"lock.fill" : @"security private password",
    @"key.fill" : @"password security",
    @"shield.fill" : @"security privacy",
    @"ant.fill" : @"bug debug",
    @"curlybraces" : @"code json dev",
    @"gearshape.fill" : @"settings",
    @"bag.fill" : @"shopping",
    @"storefront.fill" : @"shop store",
    @"banknote.fill" : @"money cash",
    @"bitcoinsign.circle.fill" : @"crypto money",
    @"heart.text.square.fill" : @"health",
    @"cross.case.fill" : @"health medical doctor",
    @"pills.fill" : @"health medicine",
    @"dumbbell.fill" : @"gym fitness workout",
    @"soccerball" : @"football sport",
    @"basketball.fill" : @"sport",
    @"mountain.2.fill" : @"hiking outdoors nature",
    @"beach.umbrella.fill" : @"holiday vacation travel",
    @"building.columns.fill" : @"bank government museum",
    @"mappin.and.ellipse" : @"location place",
    @"tram.fill" : @"transit travel",
    @"handbag.fill" : @"fashion shopping",
    @"tshirt.fill" : @"fashion clothes",
    @"popcorn.fill" : @"movies cinema",
    @"guitars.fill" : @"music band",
    @"pianokeys" : @"music",
    @"book.pages.fill" : @"reading book",
  };
  return words;
}

}  // namespace

@interface TsubasaIconPicker : TsubasaPassView <NSTextFieldDelegate>
- (instancetype)initWithHost:(id<TsubasaViewsHost>)host space:(uint32_t)space done:(void (^)(void))done;
@end

@implementation TsubasaIconPicker {
  __weak id<TsubasaViewsHost> _host;
  uint32_t _space;
  void (^_done)(void);
  NSTextField* _search;
  NSTextField* _placeholder;
  TsubasaControl* _clear;
  NSScrollView* _scroll;
  TsubasaPassView* _grid;
  uint32_t _current;
  TsubasaRgb _swatch;
}
- (BOOL)isFlipped {
  return YES;
}
- (instancetype)initWithHost:(id<TsubasaViewsHost>)host space:(uint32_t)space done:(void (^)(void))done {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 320, 380)])) return nil;
  _host = host;
  _space = space;
  _done = [done copy];
  TsubasaSpaceInfo spaces[32];
  const uint32_t n = tsubasa_core_spaces(host.core, spaces, 32);
  _current = space < n ? spaces[space].icon : 3;
  _swatch = space < n ? spaces[space].swatch : TsubasaRgb{0.4f, 0.4f, 0.5f};

  // Back to the theme, then the search field.
  __weak TsubasaIconPicker* weak = self;
  TsubasaControl* back = [[TsubasaControl alloc] initWithFrame:NSMakeRect(12, 12, 30, 30)];
  back.cornerRadius = 15;
  back.fill = White(0.06);
  back.hoverFill = White(0.14);
  NSImageView* chev = TsubasaSymbolView(@"chevron.left", 11, NSFontWeightSemibold, White(0.85));
  chev.frame = back.bounds;
  [back addSubview:chev];
  back.toolTip = @"Back";
  back.action = ^(TsubasaControl*) {
    TsubasaIconPicker* me = weak;
    if (me && me->_done) me->_done();
  };
  [self addSubview:back];
  NSView* track = [[NSView alloc] initWithFrame:NSMakeRect(50, 12, 258, 30)];
  track.wantsLayer = YES;
  track.layer.cornerRadius = 15;
  track.layer.backgroundColor = White(0.08).CGColor;
  track.layer.borderWidth = 1;
  track.layer.borderColor = White(0.1).CGColor;
  [self addSubview:track];
  NSImageView* glass = TsubasaSymbolView(@"magnifyingglass", 11, NSFontWeightMedium, White(0.5));
  glass.frame = NSMakeRect(60, 12, 16, 30);
  [self addSubview:glass];
  _placeholder = TsubasaLabel(@"Search icons", TsubasaFont(13, NSFontWeightRegular), White(0.38));
  _placeholder.frame = NSMakeRect(82, 19, 200, 17);
  [self addSubview:_placeholder];
  _search = [[NSTextField alloc] initWithFrame:NSMakeRect(80, 18, 200, 18)];
  _search.font = TsubasaFont(13, NSFontWeightRegular);
  _search.textColor = White(0.95);
  _search.bezeled = NO;
  _search.bordered = NO;
  _search.drawsBackground = NO;
  _search.focusRingType = NSFocusRingTypeNone;
  _search.delegate = self;
  _search.cell.scrollable = YES;
  [self addSubview:_search];
  _clear = [[TsubasaControl alloc] initWithFrame:NSMakeRect(284, 17, 20, 20)];
  _clear.cornerRadius = 10;
  _clear.hoverFill = White(0.12);
  NSImageView* x = TsubasaSymbolView(@"xmark.circle.fill", 12, NSFontWeightMedium, White(0.45));
  x.frame = _clear.bounds;
  [_clear addSubview:x];
  _clear.hidden = YES;
  _clear.action = ^(TsubasaControl*) {
    TsubasaIconPicker* me = weak;
    if (!me) return;
    me->_search.stringValue = @"";
    [me searchChanged];
    [me.window makeFirstResponder:me->_search];
  };
  [self addSubview:_clear];

  _scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 52, 320, 328)];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.scrollerStyle = NSScrollerStyleOverlay;
  _scroll.automaticallyAdjustsContentInsets = NO;
  _grid = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _scroll.documentView = _grid;
  [self addSubview:_scroll];
  [self fill:@""];
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window) [self.window makeFirstResponder:_search];
}
- (void)viewWillMoveToWindow:(NSWindow*)window {
  // Leaving (an icon chosen, the popover closing): hand back the first responder wherever the field
  // had it, before AppKit does. AppKit would make the popover's window the first responder, and its
  // parent (Chrome's window) would hold that window: saving its restorable state then throws (the
  // crash on changing a space's icon).
  for (NSWindow* w : {self.window, self.window.parentWindow}) {
    NSResponder* r = w.firstResponder;
    if (r == _search || (_search.currentEditor && r == _search.currentEditor)) [w makeFirstResponder:nil];
  }
  [super viewWillMoveToWindow:window];
}
- (void)searchChanged {
  const BOOL empty = _search.stringValue.length == 0;
  _placeholder.hidden = !empty;
  _clear.hidden = empty;
  [self fill:_search.stringValue];
}
- (void)controlTextDidChange:(NSNotification*)note {
  [self searchChanged];
}
- (BOOL)control:(NSControl*)control textView:(NSTextView*)tv doCommandBySelector:(SEL)sel {
  if (sel == @selector(cancelOperation:) && _search.stringValue.length) {
    _search.stringValue = @"";
    [self searchChanged];
    return YES;
  }
  if (sel == @selector(insertNewline:)) {
    // ↵ picks the first match.
    for (NSView* v in _grid.subviews) {
      if ([v isKindOfClass:TsubasaControl.class]) {
        TsubasaControl* c = static_cast<TsubasaControl*>(v);
        if (c.action) c.action(c);
        return YES;
      }
    }
    return YES;
  }
  return NO;
}
- (void)fill:(NSString*)query {
  for (NSView* v in [_grid.subviews copy]) [v removeFromSuperview];
  NSString* q = [query.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  const CGFloat cell = 42, x0 = 13;
  const NSUInteger cols = 7;
  CGFloat y = 4;
  uint32_t index = 0;
  __weak TsubasaIconPicker* weak = self;
  NSDictionary<NSString*, NSString*>* everyday = IconWords();
  NSColor* tint = TsubasaColor(_swatch, 1);
  for (const IconGroup& g : Catalogue()) {
    NSMutableArray<NSNumber*>* hits = [NSMutableArray array];
    const BOOL groupHit = q.length && [g.name.lowercaseString hasPrefix:q];
    for (NSUInteger i = 0; i < g.symbols.count; ++i) {
      NSString* words = [[g.symbols[i] stringByReplacingOccurrencesOfString:@"." withString:@" "] lowercaseString];
      if (NSString* more = everyday[g.symbols[i]]) words = [words stringByAppendingFormat:@" %@", more];
      BOOL match = !q.length || groupHit;
      if (!match) {
        // Every word of the query starts a word of the symbol's.
        match = YES;
        for (NSString* part in [q componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
          if (!part.length) continue;
          if (![words hasPrefix:part] && ![words containsString:[@" " stringByAppendingString:part]]) {
            match = NO;
            break;
          }
        }
      }
      if (match) [hits addObject:@(index + i)];
    }
    index += static_cast<uint32_t>(g.symbols.count);
    if (!hits.count) continue;
    NSTextField* h = TsubasaLabel(g.name.uppercaseString, TsubasaFont(10.5, NSFontWeightSemibold), White(0.45));
    h.frame = NSMakeRect(x0 + 4, y + 4, 200, 14);
    [_grid addSubview:h];
    y += 24;
    for (NSUInteger k = 0; k < hits.count; ++k) {
      const uint32_t icon = hits[k].unsignedIntValue;
      TsubasaControl* c = [[TsubasaControl alloc]
          initWithFrame:NSMakeRect(x0 + (k % cols) * cell, y + (k / cols) * cell, cell - 4, cell - 4)];
      c.cornerRadius = 11;
      const BOOL on = icon == _current;
      c.fill = on ? tint : White(0.05);
      c.hoverFill = on ? tint : White(0.16);
      c.pressScale = 0.88;
      NSImageView* img = TsubasaSymbolView(TsubasaSpaceSymbol(icon), 15, NSFontWeightMedium, on ? NSColor.whiteColor : White(0.9));
      img.frame = c.bounds;
      [c addSubview:img];
      c.toolTip = [TsubasaSpaceSymbol(icon) stringByReplacingOccurrencesOfString:@"." withString:@" "];
      c.action = ^(TsubasaControl*) {
        TsubasaIconPicker* me = weak;
        if (!me) return;
        tsubasa_core_space_edit(me->_host.core, me->_space, nullptr, icon);
        [me->_host wake];
        if (me->_done) me->_done();
      };
      [_grid addSubview:c];
    }
    y += std::ceil(static_cast<double>(hits.count) / cols) * cell + 8;
  }
  if (y <= 4) {
    NSTextField* none = TsubasaLabel(@"No icons match", TsubasaFont(13, NSFontWeightRegular), White(0.55));
    none.alignment = NSTextAlignmentCenter;
    none.frame = NSMakeRect(0, 40, 320, 18);
    [_grid addSubview:none];
    y = 80;
  }
  _grid.frame = NSMakeRect(0, 0, 320, std::max<CGFloat>(y, _scroll.frame.size.height));
  [_scroll.contentView scrollToPoint:NSZeroPoint];
  [_scroll reflectScrolledClipView:_scroll.contentView];
}
@end

NSView* TsubasaIconPickerView(id<TsubasaViewsHost> host, uint32_t space, void (^done)(void)) {
  return [[TsubasaIconPicker alloc] initWithHost:host space:space done:done];
}
