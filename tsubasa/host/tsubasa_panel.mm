// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The command panel, in the style of macOS 27's Spotlight: a dark radial scrim
// (a click closes), a faint radial blur over the pages, and a very round panel
// of clear Liquid Glass under a dark tint that fades towards the bottom. Inside:
// a real NSTextField (input methods, the caret, VoiceOver), scopes picked by a
// gliding glass lens, the pinned sites, results with a gliding selection beside
// a preview that acts (pictures of pages, Go / Pin / Sleep / Close, Open in a new
// page, Copy), and only the hints you wouldn't guess.

#import "tsubasa_views.h"

#include <algorithm>
#include <vector>

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

const CGFloat kInputH = 62, kPinsH = 82, kRowH = 42, kGroupH = 28, kFooterH = 30, kPreviewW = 300, kRadius = 34;

// The panel is always dark: the look its parts draw with.
TsubasaLook DarkLook(TsubasaLook look) {
  look.dark = 1;
  look.fg = TsubasaRgb{1, 1, 1};
  return look;
}

NSColor* White(CGFloat a) {
  return [NSColor colorWithWhite:1 alpha:a];
}

NSString* RowSymbol(uint32_t kind) {
  switch (kind) {
    case kTsubasaRowCommand: return @"command";
    case kTsubasaRowUrl: return @"arrow.up.right.square";
    case kTsubasaRowSearch: return @"magnifyingglass";
    case kTsubasaRowCalc: return @"equal";
    case kTsubasaRowHistory: return @"clock";
    case kTsubasaRowSuggest: return @"magnifyingglass";
    default: return @"globe";
  }
}

NSString* CalcText(double v) {
  if (v == static_cast<long long>(v) && std::abs(v) < 1e15) return [NSString stringWithFormat:@"%lld", static_cast<long long>(v)];
  return [NSString stringWithFormat:@"%.10g", v];
}

// A visit's time of day ("14:32"), as the user's locale writes it.
NSString* VisitTime(double seconds) {
  static NSDateFormatter* f;
  if (!f) {
    f = [[NSDateFormatter alloc] init];
    f.dateStyle = NSDateFormatterNoStyle;
    f.timeStyle = NSDateFormatterShortStyle;
  }
  return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:seconds]];
}

// A visit for the preview: "Visited today at 14:32", "Visited Tue 3 Nov 2026 at 9:05".
NSString* VisitWhen(double seconds) {
  NSDate* d = [NSDate dateWithTimeIntervalSince1970:seconds];
  NSCalendar* cal = NSCalendar.currentCalendar;
  if ([cal isDateInToday:d]) return [@"Visited today at " stringByAppendingString:VisitTime(seconds)];
  if ([cal isDateInYesterday:d]) return [@"Visited yesterday at " stringByAppendingString:VisitTime(seconds)];
  static NSDateFormatter *f, *fy;
  if (!f) {
    f = [[NSDateFormatter alloc] init];
    [f setLocalizedDateFormatFromTemplate:@"EEEdMMM"];
    fy = [[NSDateFormatter alloc] init];
    [fy setLocalizedDateFormatFromTemplate:@"EEEdMMMyyyy"];
  }
  const BOOL thisYear = [cal component:NSCalendarUnitYear fromDate:d] == [cal component:NSCalendarUnitYear fromDate:NSDate.date];
  return [NSString stringWithFormat:@"Visited %@ at %@", [thisYear ? f : fy stringFromDate:d], VisitTime(seconds)];
}

}  // namespace

// The scrim: a dark radial gradient; a click closes the panel.
@interface TsubasaScrim : NSView
@property(copy) void (^onClick)(void);
@property BOOL clear;  // draws nothing (from anywhere: the other app stays as it is)
@end

@implementation TsubasaScrim
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)drawRect:(NSRect)dirty {
  if (self.clear) return;
  NSGradient* g = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithWhite:0 alpha:0.10], 0.0,
                                                                 [NSColor colorWithWhite:0 alpha:0.28], 0.6,
                                                                 [NSColor colorWithWhite:0 alpha:0.42], 1.0, nil];
  [g drawInRect:self.bounds relativeCenterPosition:NSMakePoint(0, 0.25)];
}
- (void)mouseDown:(NSEvent*)event {
  if (self.onClick) self.onClick();
}
@end

// The panel's text field: no bezel, large, and its own field editor caret.
@interface TsubasaPanelField : NSTextField
@end

@implementation TsubasaPanelField
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
@end

// A result row.
@interface TsubasaResultRow : TsubasaControl
@property uint32_t index;
@property(readonly) TsubasaFavicon* favicon;
@property(readonly) NSImageView* symbol;
@property(readonly) NSTextField* title;
@property(readonly) NSTextField* sub;
@property(readonly) TsubasaPassView* trailing;
@property(copy) NSString* iconURL;  // the page whose icon the row is waiting for
@end

@implementation TsubasaResultRow
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.cornerRadius = 10;
    self.pressScale = 0.985;
    _favicon = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(12, 11, 18, 18)];
    _symbol = [[NSImageView alloc] initWithFrame:NSMakeRect(12, 11, 18, 18)];
    _title = TsubasaLabel(@"", TsubasaFont(13.5, NSFontWeightMedium), NSColor.labelColor);
    _sub = TsubasaLabel(@"", TsubasaFont(12, NSFontWeightRegular), NSColor.secondaryLabelColor);
    _trailing = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
    for (NSView* v in @[ _favicon, _symbol, _title, _sub, _trailing ]) [self addSubview:v];
  }
  return self;
}
@end

// The results' document view (flipped, top-down).
@interface TsubasaFlipped : NSView
@end
@implementation TsubasaFlipped
- (BOOL)isFlipped {
  return YES;
}
@end


// A menu item's block.
@interface TsubasaPanelBlock : NSObject
@property(copy) void (^block)(void);
- (void)fire:(id)sender;
@end
@implementation TsubasaPanelBlock
- (void)fire:(id)sender {
  if (self.block) self.block();
}
@end

// A pinned site's name and address, in a popover by its tile.
@interface TsubasaPinEditor : NSView <NSTextFieldDelegate>
- (instancetype)initWithName:(NSString*)name url:(NSString*)url adding:(BOOL)adding;
@property(copy) void (^onDone)(NSString* name, NSString* url);
@end

@implementation TsubasaPinEditor {
  NSTextField* _name;
  NSTextField* _url;
}
- (instancetype)initWithName:(NSString*)name url:(NSString*)url adding:(BOOL)adding {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 300, 150)])) return nil;
  NSTextField* title = TsubasaLabel(adding ? @"Pin a site" : @"Edit pinned site", TsubasaFont(13, NSFontWeightSemibold), NSColor.labelColor);
  title.frame = NSMakeRect(16, 122, 268, 18);
  [self addSubview:title];
  _url = [[NSTextField alloc] initWithFrame:NSMakeRect(16, 84, 268, 26)];
  _url.placeholderString = @"Address (e.g. github.com)";
  _url.stringValue = url ?: @"";
  _url.bezelStyle = NSTextFieldRoundedBezel;
  _url.delegate = self;
  _name = [[NSTextField alloc] initWithFrame:NSMakeRect(16, 50, 268, 26)];
  _name.placeholderString = @"Name (from the address if empty)";
  _name.stringValue = name ?: @"";
  _name.bezelStyle = NSTextFieldRoundedBezel;
  _name.delegate = self;
  [self addSubview:_url];
  [self addSubview:_name];
  NSButton* save = [NSButton buttonWithTitle:adding ? @"Pin" : @"Save" target:self action:@selector(save:)];
  save.keyEquivalent = @"\r";
  save.frame = NSMakeRect(196, 12, 88, 28);
  [self addSubview:save];
  return self;
}
- (BOOL)isFlipped {
  return NO;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window) {
    NSTextField* first = _url.stringValue.length ? _name : _url;
    [self.window makeFirstResponder:first];
    [first.currentEditor selectAll:nil];
  }
}
- (void)viewWillMoveToWindow:(NSWindow*)window {
  // As every field in a popover: never left as a window's first responder.
  for (NSWindow* w : {self.window, self.window.parentWindow}) {
    NSResponder* r = w.firstResponder;
    for (NSTextField* f in @[ _name, _url ]) {
      if (r == f || (f.currentEditor && r == f.currentEditor)) [w makeFirstResponder:nil];
    }
  }
  [super viewWillMoveToWindow:window];
}
- (BOOL)control:(NSControl*)control textView:(NSTextView*)tv doCommandBySelector:(SEL)sel {
  if (sel == @selector(insertNewline:)) {
    [self save:nil];
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    if (self.onDone) self.onDone(@"", @"");
    return YES;
  }
  return NO;
}
- (void)save:(id)sender {
  NSString* url = [_url.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (!url.length) {
    NSBeep();
    return;
  }
  if (self.onDone) self.onDone(_name.stringValue, url);
}
@end

@implementation TsubasaPanel {
  __weak NSView* _root;
  __weak id<TsubasaViewsHost> _host;
  NSVisualEffectView* _blur;
  TsubasaScrim* _scrim;
  NSView* _panel;  // glass
  TsubasaPassView* _content;
  TsubasaPanelField* _field;
  NSTextField* _ghost;     // the completion, dim after the typed text (Tab or → takes it)
  NSString* _completion;
  BOOL _watching;
  __weak NSWindow* _watched;
  TsubasaPassView* _chip;  // "This page", or the site being searched
  NSString* _chipSite;     // the site the chip last showed (it pops in only when that changes)
  TsubasaSegments* _scopes;  // All / Pages / Commands / History
  CAGradientLayer* _shade;  // the dark tint, fading towards the bottom
  NSImageView* _glass;      // the magnifying glass before the field
  NSView* _selection;       // glides to the selected row
  BOOL _selectionPlaced;
  TsubasaTab _previewTab;  // the page whose picture was last asked for
  TsubasaControl* _moveButton;  // the page preview's "Move to…" (⌘M pops its menu under it)
  TsubasaTab _moveTab;
  uint32_t _moveSpace;
  NSBox* _rule;
  TsubasaPassView* _pins;
  NSMutableArray<TsubasaControl*>* _pinTiles;
  NSString* _pinsKey;  // what the pin row shows
  NSScrollView* _scroll;
  TsubasaFlipped* _list;
  NSMutableArray<TsubasaResultRow*>* _rows;
  NSMutableArray<NSTextField*>* _groupLabels;
  TsubasaPassView* _preview;
  TsubasaPassView* _footer;
  TsubasaPanelInfo _info;
  std::vector<TsubasaPanelRow> _rowInfo;
  BOOL _settingText;
  uint32_t _lastSel;
  TsubasaLook _look;
  NSUInteger _token;
  id _scopeTarget;
  BOOL _anywhere;  // in a window of its own over another app (moveToRoot:anywhere:)
}

@synthesize shown = _shown;

- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _root = root;
  _host = host;
  _rows = [NSMutableArray array];
  _groupLabels = [NSMutableArray array];
  _pinTiles = [NSMutableArray array];

  // A faint blur over the pages: strongest in the middle, fading towards the
  // edges (a radial mask).
  _blur = [[NSVisualEffectView alloc] initWithFrame:root.bounds];
  _blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  _blur.material = NSVisualEffectMaterialFullScreenUI;
  _blur.state = NSVisualEffectStateActive;
  _blur.wantsLayer = YES;
  _blur.alphaValue = 0;
  _blur.hidden = YES;
  [root addSubview:_blur];

  _scrim = [[TsubasaScrim alloc] initWithFrame:root.bounds];
  _scrim.wantsLayer = YES;
  _scrim.alphaValue = 0;
  _scrim.hidden = YES;
  __weak TsubasaPanel* weak = self;
  _scrim.onClick = ^{
    TsubasaPanel* me = weak;
    if (!me) return;
    tsubasa_core_panel_close(me->_host.core);
    [me->_host wake];
  };
  [root addSubview:_scrim];

  _panel = TsubasaMakeGlass(kRadius, YES);
  if (@available(macOS 26, *)) {
    // Clear glass refracts what's behind it most; the tint below keeps it dark.
    if ([_panel isKindOfClass:NSGlassEffectView.class]) static_cast<NSGlassEffectView*>(_panel).style = NSGlassEffectViewStyleClear;
  }
  _panel.wantsLayer = YES;
  _panel.hidden = YES;
  _panel.alphaValue = 0;
  _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  [root addSubview:_panel];
  _content = static_cast<TsubasaPassView*>(TsubasaGlassContent(_panel));
  _content.wantsLayer = YES;
  _shade = [CAGradientLayer layer];
  _shade.colors = @[
    (id)[NSColor colorWithWhite:0.03 alpha:0.86].CGColor, (id)[NSColor colorWithWhite:0.03 alpha:0.72].CGColor,
    (id)[NSColor colorWithWhite:0.03 alpha:0.22].CGColor
  ];
  _shade.locations = @[ @0, @0.55, @1 ];
  _shade.cornerRadius = kRadius;
  _shade.cornerCurve = kCACornerCurveContinuous;
  _shade.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
  [_content.layer insertSublayer:_shade atIndex:0];

  _glass = TsubasaSymbolView(@"magnifyingglass", 19, NSFontWeightMedium, White(0.55));
  [_content addSubview:_glass];

  _field = [[TsubasaPanelField alloc] initWithFrame:NSZeroRect];
  _field.accessibilityLabel = @"Search or address";
  _field.bezeled = NO;
  _field.bordered = NO;
  _field.drawsBackground = NO;
  _field.focusRingType = NSFocusRingTypeNone;
  _field.font = TsubasaFont(22, NSFontWeightRegular);
  _field.textColor = White(0.96);
  _field.placeholderString = @"Search pages, commands, or type an address";
  _field.delegate = self;
  _field.cell.scrollable = YES;
  _field.cell.wraps = NO;
  _field.cell.usesSingleLineMode = YES;
  [_content addSubview:_field];
  _ghost = TsubasaLabel(@"", _field.font, White(0.36));
  _ghost.hidden = YES;
  [_content addSubview:_ghost positioned:NSWindowBelow relativeTo:_field];

  _chip = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _chip.wantsLayer = YES;
  _chip.layer.cornerRadius = 8;
  _chip.layer.cornerCurve = kCACornerCurveContinuous;
  [_content addSubview:_chip];

  _scopes = [[TsubasaSegments alloc] initWithLabels:@[ @"All", @"Pages", @"Commands", @"History", @"Bookmarks" ] height:32 width:0];
  _scopes.onPick = ^(NSInteger scope) {
    TsubasaPanel* me = weak;
    if (!me) return;
    tsubasa_core_panel_scope(me->_host.core, static_cast<uint32_t>(scope));
    [me->_host wake];
  };
  [_content addSubview:_scopes];

  _rule = [[NSBox alloc] initWithFrame:NSZeroRect];
  _rule.boxType = NSBoxCustom;
  _rule.borderWidth = 0;
  _rule.fillColor = White(0.08);
  [_content addSubview:_rule];

  _pins = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  [_content addSubview:_pins];

  _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _scroll.scrollerStyle = NSScrollerStyleOverlay;
  _scroll.verticalScrollElasticity = NSScrollElasticityAllowed;
  _list = [[TsubasaFlipped alloc] initWithFrame:NSZeroRect];
  _scroll.documentView = _list;
  // History loads older pages as the list nears its end.
  _scroll.contentView.postsBoundsChangedNotifications = YES;
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(listScrolled:)
                                             name:NSViewBoundsDidChangeNotification
                                           object:_scroll.contentView];
  _selection = [[NSView alloc] initWithFrame:NSZeroRect];
  _selection.wantsLayer = YES;
  _selection.layer.cornerRadius = 12;
  _selection.layer.cornerCurve = kCACornerCurveContinuous;
  _selection.layer.backgroundColor = White(0.11).CGColor;
  _selection.layer.borderWidth = 0.5;
  _selection.layer.borderColor = White(0.10).CGColor;
  [_list addSubview:_selection];
  [_content addSubview:_scroll];

  _preview = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _preview.wantsLayer = YES;
  _preview.layer.cornerRadius = 20;
  _preview.layer.cornerCurve = kCACornerCurveContinuous;
  [_content addSubview:_preview];

  _footer = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  [_content addSubview:_footer];
  return self;
}

- (NSTextField*)field {
  return _field;
}

- (NSView*)root {
  return _root;
}

- (void)moveToRoot:(NSView*)root anywhere:(BOOL)anywhere {
  if (!root) return;
  _root = root;
  _anywhere = anywhere;
  _scrim.clear = anywhere;
  [_scrim setNeedsDisplay:YES];
  // The blur: of the pages under it in Tsubasa's window; from anywhere, of the other apps' windows
  // behind (the same radial fade from the middle).
  _blur.blendingMode = anywhere ? NSVisualEffectBlendingModeBehindWindow : NSVisualEffectBlendingModeWithinWindow;
  _blur.alphaValue = 0;
  for (NSView* v in @[ _blur, _scrim, _panel ]) {
    [v removeFromSuperview];
    [root addSubview:v];
  }
  _blur.hidden = YES;
  _scrim.hidden = YES;
  _panel.hidden = YES;
  [self updateBlurMask];
}

- (void)showMoveMenu {
  if (!_shown || !_moveButton || !_moveTab || !_moveButton.window) return;
  NSMenu* menu = TsubasaMoveMenu(_host, _moveTab, _moveSpace);
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(_moveButton.bounds) + 4) inView:_moveButton];
}

- (void)listScrolled:(NSNotification*)note {
  if (!_shown || _info.scope != 3) return;
  const NSRect seen = _scroll.contentView.documentVisibleRect;
  if (NSMaxY(seen) > _list.frame.size.height - 400 && tsubasa_core_panel_more(_host.core)) [_host wake];
}

// The completion goes right after the typed text, while the caret is at its end.
- (BOOL)caretAtEnd {
  NSText* editor = [_field currentEditor];
  const NSRange r = editor ? editor.selectedRange : NSMakeRange(_field.stringValue.length, 0);
  return r.length == 0 && r.location == _field.stringValue.length;
}

- (void)placeGhost {
  NSString* text = _field.stringValue;
  if (!_completion.length || !text.length || self.composing || ![self caretAtEnd]) {
    _ghost.hidden = YES;
    return;
  }
  _ghost.stringValue = _completion;
  const NSRect title = [_field.cell titleRectForBounds:_field.bounds];
  const CGFloat tw = [text sizeWithAttributes:@{NSFontAttributeName : _field.font}].width;
  const CGFloat x = NSMinX(_field.frame) + NSMinX(title) + tw + 2;  // the field editor's line padding
  const CGFloat room = NSMaxX(_field.frame) - x;
  if (room < 24) {
    _ghost.hidden = YES;
    return;
  }
  _ghost.frame = NSMakeRect(x, NSMinY(_field.frame), room, NSHeight(_field.frame));
  _ghost.hidden = NO;
}

- (BOOL)takeCompletion {
  if (!_shown || ![self fieldHasKeys] || self.composing || ![self caretAtEnd]) return NO;
  return tsubasa_core_panel_complete(_host.core) != 0;
}

- (BOOL)composing {
  NSText* editor = [_field currentEditor];
  return [editor conformsToProtocol:@protocol(NSTextInputClient)] &&
         [static_cast<id<NSTextInputClient>>(editor) hasMarkedText];
}

- (BOOL)containsView:(NSView*)view {
  return _shown && view && ([view isDescendantOf:_panel] || view == _scrim);
}

// --- Showing ---

- (void)show:(const TsubasaLook&)look {
  if (_shown) return;
  _shown = YES;
  _look = look;
  const NSUInteger token = ++_token;
  TsubasaSetGlassTint(_panel, [NSColor colorWithWhite:0.02 alpha:0.32]);
  _selectionPlaced = NO;
  _previewTab = 0;
  [self reload:look];
  // Keep views in front: the bar may have been re-added since.
  for (NSView* v in @[ _blur, _scrim, _panel ]) {
    [v removeFromSuperview];
    [_root addSubview:v];
    v.hidden = NO;
  }
  [self layoutIn:_root.bounds];
  [self updateBlurMask];
  // Appear: fade, scale up from .975 and drop 8 pt into place, 0.22 s.
  CALayer* layer = _panel.layer;
  const CGSize size = layer.bounds.size;
  CASpringAnimation* t = [CASpringAnimation animationWithKeyPath:@"transform"];
  t.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(size, 0.975, -8)];
  t.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  t.stiffness = 420;
  t.damping = 34;
  t.duration = t.settlingDuration;
  layer.transform = CATransform3DIdentity;
  [layer addAnimation:t forKey:@"appear"];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.22;
    self->_panel.animator.alphaValue = 1;
    self->_scrim.animator.alphaValue = 1;
    self->_blur.animator.alphaValue = 1;
  }];
  (void)token;
  [_field.window makeFirstResponder:_field];
  [[_field currentEditor] selectAll:nil];
  // While the panel is up its field keeps the keyboard: a page that loads behind it (Chrome
  // focusing a tab whose contents were swapped, a page woken) mustn't take it.
  if (!_watching && _field.window) {
    _watched = _field.window;
    [_watched addObserver:self forKeyPath:@"firstResponder" options:0 context:nullptr];
    _watching = YES;
  }
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object change:(NSDictionary*)change context:(void*)context {
  if (object != _watched) {
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    return;
  }
  if (!_shown || [self fieldHasKeys]) return;
  // Look again once this change settles (the panel may be closing on purpose).
  __weak TsubasaPanel* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaPanel* me = weak;
    if (!me || !me->_shown || [me fieldHasKeys] || !me->_field.window) return;
    // Another of Tsubasa's own fields (the preview's rename, a popover) may have it on purpose.
    NSResponder* r = me->_field.window.firstResponder;
    if ([r isKindOfClass:NSWindow.class]) return;  // a popover of the panel's (a pin's editor) has the keys
    if (NSApp.keyWindow && NSApp.keyWindow != me->_field.window) return;
    if ([r isKindOfClass:NSView.class] && [static_cast<NSView*>(r) isDescendantOf:me->_panel]) return;
    if ([r isKindOfClass:NSTextView.class] && static_cast<NSTextView*>(r).isFieldEditor) {
      id d = static_cast<NSTextView*>(r).delegate;
      if ([d isKindOfClass:NSView.class] && [static_cast<NSView*>(d) isDescendantOf:me->_panel]) return;
    }
    [me->_field.window makeFirstResponder:me->_field];
    NSText* editor = [me->_field currentEditor];
    editor.selectedRange = NSMakeRange(me->_field.stringValue.length, 0);
  });
}

- (BOOL)fieldHasKeys {
  NSResponder* r = _field.window.firstResponder;
  return r == _field || (r && r == [_field currentEditor]);
}

- (void)stopWatching {
  if (!_watching) return;
  [_watched removeObserver:self forKeyPath:@"firstResponder"];
  _watched = nil;
  _watching = NO;
}

- (void)dealloc {
  [self stopWatching];
}

- (void)hide {
  if (!_shown) return;
  _shown = NO;
  [self stopWatching];
  const NSUInteger token = ++_token;
  CALayer* layer = _panel.layer;
  CABasicAnimation* t = [CABasicAnimation animationWithKeyPath:@"transform"];
  t.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  t.toValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(layer.bounds.size, 0.975, -8)];
  t.duration = 0.16;
  t.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
  t.fillMode = kCAFillModeForwards;
  t.removedOnCompletion = NO;
  [layer addAnimation:t forKey:@"appear"];
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.16;
        self->_panel.animator.alphaValue = 0;
        self->_scrim.animator.alphaValue = 0;
        self->_blur.animator.alphaValue = 0;
      }
      completionHandler:^{
        if (token != self->_token) return;
        self->_panel.hidden = YES;
        self->_scrim.hidden = YES;
        self->_blur.hidden = YES;
        [self->_panel.layer removeAnimationForKey:@"appear"];
      }];
  if (_field.window.firstResponder == [_field currentEditor] || _field.window.firstResponder == _field) {
    [_field.window makeFirstResponder:nil];
  }
}

- (void)updateBlurMask {
  const NSSize size = _root.bounds.size;
  if (size.width < 1 || size.height < 1) return;
  _blur.maskImage = [NSImage imageWithSize:size
                                   flipped:NO
                            drawingHandler:^BOOL(NSRect rect) {
                              NSGradient* g = [[NSGradient alloc]
                                  initWithColorsAndLocations:[NSColor colorWithWhite:0 alpha:0.9], 0.0,
                                                             [NSColor colorWithWhite:0 alpha:0.45], 0.55,
                                                             [NSColor colorWithWhite:0 alpha:0.0], 1.0, nil];
                              [g drawInRect:rect relativeCenterPosition:NSMakePoint(0, 0.1)];
                              return YES;
                            }];
}

// --- Contents ---

// The caret moved (←, a click in the text): the completion shows only with it at the end.
- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)sel {
  if (control == _field) {
    __weak TsubasaPanel* weak = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weak placeGhost]; });
  }
  return NO;
}

- (void)controlTextDidChange:(NSNotification*)note {
  if (_settingText) return;
  tsubasa_core_panel_set_query(_host.core, _field.stringValue.UTF8String);
  [_host wake];
}

- (void)reload:(const TsubasaLook&)themed {
  const TsubasaLook look = DarkLook(themed);
  _look = look;
  TsubasaCore* core = _host.core;
  tsubasa_core_panel_info(core, &_info);
  NSString* query = Str(_info.query);
  // The core's query follows the field; it only differs on opening (⌘L puts
  // the page's address in).
  if (![query isEqualToString:_field.stringValue] && !self.composing) {
    // A completion taken (Tab, →): the caret goes after it, to type on.
    const BOOL completed = _field.stringValue.length && [query hasPrefix:_field.stringValue];
    _settingText = YES;
    _field.stringValue = query;
    _settingText = NO;
    if (completed) [_field currentEditor].selectedRange = NSMakeRange(query.length, 0);
  }
  _completion = Str(tsubasa_core_panel_completion(core));
  _rowInfo.resize(400);
  _rowInfo.resize(tsubasa_core_panel_rows(core, _rowInfo.data(), 400));
  [_scopes select:_info.scope animated:_shown];
  _scopes.hidden = _info.addr != 0;
  _field.placeholderString = _info.addr ? @"Type an address, or search" : @"Search pages, commands, or type an address";
  _field.placeholderAttributedString = [[NSAttributedString alloc]
      initWithString:_field.placeholderString
          attributes:@{NSForegroundColorAttributeName : White(0.38), NSFontAttributeName : _field.font}];
  [self buildChip];
  [self buildPins];
  [self buildRows];
  [self buildPreview];
  [self buildFooter];
  if (_shown) [self layoutIn:_root.bounds];
}

- (void)buildChip {
  for (NSView* v in [_chip.subviews copy]) [v removeFromSuperview];
  // Searching one site (Tab on its name): its chip, and the field asks for the words.
  if (const char* site = tsubasa_core_panel_site(_host.core)) {
    NSString* name = @(site);
    _chip.hidden = NO;
    _chip.layer.backgroundColor = TsubasaColor(_look.accent, 0.22).CGColor;
    NSImageView* glass = TsubasaSymbolView(@"magnifyingglass", 10.5, NSFontWeightBold, TsubasaColor(_look.accent, 1));
    glass.frame = NSMakeRect(7, 0, 14, 24);
    NSTextField* l = TsubasaLabel(name, TsubasaFont(12.5, NSFontWeightSemibold), TsubasaColor(_look.accent, 1));
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(25, (24 - lh) / 2, std::min<CGFloat>(200, TsubasaTextWidth(l)), lh);
    [_chip addSubview:glass];
    [_chip addSubview:l];
    _chip.frameSize = NSMakeSize(NSMaxX(l.frame) + 10, 24);
    _field.placeholderString = [NSString stringWithFormat:@"Search %@", name];
    if (![name isEqualToString:_chipSite]) {
      _chipSite = name;
      // It pops in once, about its own centre (the view's layer scales from its corner).
      CASpringAnimation* pop = [CASpringAnimation animationWithKeyPath:@"transform"];
      pop.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(_chip.frame.size, 0.7, 0)];
      pop.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
      pop.stiffness = 520;
      pop.damping = 24;
      pop.duration = pop.settlingDuration;
      [_chip.layer addAnimation:pop forKey:@"pop"];
    }
    return;
  }
  _chipSite = nil;
  _field.placeholderString = @"Search pages, commands, or type an address";
  _chip.hidden = _info.addr == 0;
  if (!_info.addr) return;
  TsubasaPageInfo pages[256];
  const uint32_t n = tsubasa_core_pages(_host.core, 1, pages, 256);
  NSString* domain = @"";
  NSString* letter = @"";
  TsubasaRgb rgb{};
  for (uint32_t i = 0; i < n; ++i) {
    if (pages[i].id == _info.addr) {
      domain = Str(pages[i].domain);
      letter = Str(pages[i].fav_letter);
      rgb = pages[i].fav_rgb;
    }
  }
  _chip.layer.backgroundColor = TsubasaColor(_look.accent, 0.16).CGColor;
  TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(7, 5, 14, 14)];
  [fav setImage:[_host faviconForTab:_info.addr] letter:letter rgb:rgb];
  NSTextField* l = TsubasaLabel(domain.length ? [@"This page · " stringByAppendingString:domain] : @"This page",
                             TsubasaFont(11.5, NSFontWeightSemibold), TsubasaColor(_look.accent, 1));
  const CGFloat lh = l.intrinsicContentSize.height;
  l.frame = NSMakeRect(26, (24 - lh) / 2, std::min<CGFloat>(200, TsubasaTextWidth(l)), lh);
  [_chip addSubview:fav];
  [_chip addSubview:l];
  _chip.frameSize = NSMakeSize(NSMaxX(l.frame) + 9, 24);
}

// The pinned sites (⌘1–9), as the person set them up: each a squircle with the site's own icon
// (from the browser; its letter on its colour until then) and its name. A click opens it (or goes to
// its page); right-click edits, removes or moves one; "+" adds one (the focused page's site to start).
- (void)buildPins {
  _pins.hidden = !_info.show_pins;
  TsubasaPin pins[9];
  const uint32_t n = tsubasa_core_pins(_host.core, pins, 9);
  NSMutableString* key = [NSMutableString string];
  for (uint32_t i = 0; i < n; ++i) [key appendFormat:@"%s\t%s\n", pins[i].name, pins[i].url];
  if ([key isEqualToString:_pinsKey] && _pinTiles.count) return;
  _pinsKey = key;
  for (TsubasaControl* t in _pinTiles) [t removeFromSuperview];
  [_pinTiles removeAllObjects];
  __weak TsubasaPanel* weak = self;
  for (uint32_t i = 0; i <= n && i < 9; ++i) {
    const BOOL add = i == n;
    TsubasaControl* tile = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    tile.cornerRadius = 14;
    tile.hoverFill = White(0.07);
    tile.pressScale = 0.92;
    NSView* well = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 44, 44)];
    well.wantsLayer = YES;
    well.layer.cornerRadius = 13;
    well.layer.cornerCurve = kCACornerCurveContinuous;
    well.layer.backgroundColor = White(add ? 0.04 : 0.1).CGColor;
    well.layer.borderWidth = 1;
    well.layer.borderColor = White(add ? 0.14 : 0.08).CGColor;
    NSString* title;
    if (add) {
      NSImageView* plus = TsubasaSymbolView(@"plus", 15, NSFontWeightMedium, White(0.55));
      plus.frame = well.bounds;
      [well addSubview:plus];
      title = @"Add";
      tile.toolTip = @"Pin a site to ⌘T (⌘1–9)";
    } else {
      NSString* url = @(pins[i].url);
      NSString* name = @(pins[i].name);
      title = name;
      tile.toolTip = [NSString stringWithFormat:@"%@ — ⌘%u\n%@", name, i + 1, url];
      // Its letter on its colour, until (or unless) the browser has its icon.
      TsubasaFavicon* letter = [[TsubasaFavicon alloc] initWithFrame:NSInsetRect(well.bounds, 9, 9)];
      [letter setImage:nil letter:name.length ? [name substringToIndex:1].uppercaseString : @"?" rgb:pins[i].rgb];
      [well addSubview:letter];
      NSImageView* icon = [[NSImageView alloc] initWithFrame:NSInsetRect(well.bounds, 10, 10)];
      icon.imageScaling = NSImageScaleProportionallyUpOrDown;
      [well addSubview:icon];
      __weak NSImageView* weakIcon = icon;
      __weak TsubasaFavicon* weakLetter = letter;
      void (^show)(NSImage*) = ^(NSImage* image) {
        if (!image) return;
        weakIcon.image = image;
        weakLetter.hidden = YES;
      };
      if (NSImage* cached = [_host iconForSite:url done:show]) show(cached);
      // The number, small, in the corner.
      NSTextField* digit = TsubasaLabel([NSString stringWithFormat:@"%u", i + 1], TsubasaMono(9, NSFontWeightSemibold), White(0.4));
      digit.frame = NSMakeRect(0, 0, 12, 12);
      digit.alignment = NSTextAlignmentCenter;
      digit.identifier = @"digit";
      [tile addSubview:digit];
      const uint32_t index = i, count = n;
      tile.menuProvider = ^NSMenu* {
        TsubasaPanel* me = weak;
        return me ? [me menuForPin:index count:count] : nil;
      };
    }
    NSTextField* label = TsubasaLabel(title, TsubasaFont(11, NSFontWeightMedium), White(add ? 0.45 : 0.68));
    label.alignment = NSTextAlignmentCenter;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [tile addSubview:well positioned:NSWindowBelow relativeTo:nil];
    [tile addSubview:label];
    const uint32_t index = i;
    __weak TsubasaControl* weakTile = tile;
    tile.action = ^(TsubasaControl*) {
      TsubasaPanel* me = weak;
      if (!me) return;
      if (add) {
        [me editPin:index anchor:weakTile];
        return;
      }
      char k[2] = {static_cast<char>('1' + index), 0};
      tsubasa_core_key(me->_host.core, 8, 8, k);
      [me->_host wake];
    };
    [_pins addSubview:tile];
    [_pinTiles addObject:tile];
  }
  if (_shown) [self layoutIn:_root.bounds];
}

- (NSMenu*)menuForPin:(uint32_t)index count:(uint32_t)count {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  __weak TsubasaPanel* weak = self;
  TsubasaControl* tile = index < _pinTiles.count ? _pinTiles[index] : nil;
  __weak TsubasaControl* weakTile = tile;
  auto item = ^(NSString* title, NSString* symbol, void (^act)(TsubasaPanel*)) {
    NSMenuItem* it = [[NSMenuItem alloc] initWithTitle:title action:@selector(fire:) keyEquivalent:@""];
    TsubasaPanelBlock* target = [[TsubasaPanelBlock alloc] init];
    target.block = ^{
      if (TsubasaPanel* me = weak) act(me);
    };
    it.target = target;
    it.representedObject = target;
    it.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    [menu addItem:it];
    return it;
  };
  item(@"Edit…", @"pencil", ^(TsubasaPanel* me) {
    [me editPin:index anchor:weakTile];
  });
  NSMenuItem* left = item(@"Move Left", @"arrow.left", ^(TsubasaPanel* me) {
    tsubasa_core_pin_move(me->_host.core, index, index - 1);
    [me pinsChanged];
  });
  NSMenuItem* right = item(@"Move Right", @"arrow.right", ^(TsubasaPanel* me) {
    tsubasa_core_pin_move(me->_host.core, index, index + 1);
    [me pinsChanged];
  });
  left.enabled = index > 0;
  right.enabled = index + 1 < count;
  menu.autoenablesItems = NO;
  [menu addItem:NSMenuItem.separatorItem];
  item(@"Remove", @"minus.circle", ^(TsubasaPanel* me) {
    tsubasa_core_pin_remove(me->_host.core, index);
    [me pinsChanged];
  });
  return menu;
}

- (void)pinsChanged {
  [_host wake];
  [self buildPins];
}

// Add (index = their count) or edit a pin: a popover with its name and address, by its tile. A new
// one starts from the focused page.
- (void)editPin:(uint32_t)index anchor:(NSView*)anchor {
  TsubasaPin pins[9];
  const uint32_t n = tsubasa_core_pins(_host.core, pins, 9);
  NSString* name = @"", *url = @"";
  if (index < n) {
    name = @(pins[index].name);
    url = @(pins[index].url);
  } else {
    std::vector<TsubasaPageInfo> pages(256);
    pages.resize(tsubasa_core_pages(_host.core, 0, pages.data(), 256));
    for (const TsubasaPageInfo& p : pages) {
      if (!(p.flags & kTsubasaPageFocused)) continue;
      NSString* u = p.url ? @(p.url) : @"";
      NSURL* parsed = [NSURL URLWithString:u];
      if (parsed.host.length && [@[ @"http", @"https" ] containsObject:parsed.scheme ?: @""]) {
        url = [NSString stringWithFormat:@"%@://%@", parsed.scheme, parsed.host];
        name = p.title ? @(p.title) : @"";
        if (name.length > 24) name = @"";
      }
    }
  }
  TsubasaPinEditor* editor = [[TsubasaPinEditor alloc] initWithName:name url:url adding:index >= n];
  NSPopover* popover = [[NSPopover alloc] init];
  popover.behavior = NSPopoverBehaviorTransient;
  popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  __weak NSPopover* weakPopover = popover;
  __weak TsubasaPanel* weak = self;
  editor.onDone = ^(NSString* newName, NSString* newURL) {
    TsubasaPanel* me = weak;
    if (me && newURL.length) {
      tsubasa_core_pin_set(me->_host.core, index, newName.UTF8String, newURL.UTF8String);
      [me pinsChanged];
    }
    [weakPopover close];
  };
  NSViewController* vc = [[NSViewController alloc] init];
  vc.view = editor;
  popover.contentViewController = vc;
  if (anchor.window) {
    [popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSRectEdgeMaxY];
  }
}

- (void)buildRows {
  for (NSTextField* l in _groupLabels) [l removeFromSuperview];
  [_groupLabels removeAllObjects];
  __weak TsubasaPanel* weak = self;
  while (_rows.count < _rowInfo.size()) {
    TsubasaResultRow* row = [[TsubasaResultRow alloc] initWithFrame:NSZeroRect];
    row.index = static_cast<uint32_t>(_rows.count);
    row.onHover = ^(TsubasaControl* c, BOOL hovered) {
      TsubasaPanel* me = weak;
      if (!me || !hovered) return;
      tsubasa_core_panel_select(me->_host.core, static_cast<TsubasaResultRow*>(c).index);
      [me->_host wake];
    };
    row.action = ^(TsubasaControl* c) {
      TsubasaPanel* me = weak;
      if (!me) return;
      const BOOL cmd = (NSEvent.modifierFlags & NSEventModifierFlagCommand) != 0;
      tsubasa_core_panel_choose(me->_host.core, static_cast<TsubasaResultRow*>(c).index, cmd);
      [me->_host wake];
    };
    [_list addSubview:row];
    [_rows addObject:row];
  }
  for (NSUInteger i = 0; i < _rows.count; ++i) {
    TsubasaResultRow* row = _rows[i];
    row.hidden = i >= _rowInfo.size();
    if (row.hidden) continue;
    const TsubasaPanelRow& r = _rowInfo[i];
    if (r.group) {
      NSTextField* g = TsubasaLabel(Str(r.group), TsubasaFont(12, NSFontWeightSemibold), White(0.42));
      [_list addSubview:g];
      [_groupLabels addObject:g];
    }
    // A site by its name (the top hit for "github") shows the site's icon too.
    const BOOL page = r.kind == kTsubasaRowPage || r.kind == kTsubasaRowPin || r.kind == kTsubasaRowHistory ||
                      r.kind == kTsubasaRowArchived || (r.kind == kTsubasaRowUrl && Str(r.fav_letter).length);
    row.favicon.hidden = !page;
    row.symbol.hidden = page;
    row.iconURL = nil;
    if (page) {
      NSImage* icon = nil;
      NSString* letter = Str(r.fav_letter);
      const TsubasaRgb rgb = r.fav_rgb;
      if (r.kind == kTsubasaRowPage) {
        icon = [_host faviconForTab:r.page];
      } else if (NSString* url = Str(r.detail); url.length) {
        // A page from history, a pinned site, an archived page: its icon as the browser kept it
        // (its letter until it comes).
        row.iconURL = url;
        __weak TsubasaResultRow* weakRow = row;
        icon = [_host iconForSite:url
                             done:^(NSImage* image) {
                               TsubasaResultRow* rw = weakRow;
                               if (rw && [rw.iconURL isEqualToString:url]) [rw.favicon setImage:image letter:letter rgb:rgb];
                             }];
      }
      [row.favicon setImage:icon letter:letter rgb:rgb];
    } else {
      row.symbol.image = TsubasaSymbol(RowSymbol(r.kind), 13, NSFontWeightMedium);
      row.symbol.contentTintColor = White(0.7);
    }
    NSString* title = Str(r.title);
    if (r.kind == kTsubasaRowCalc) title = [NSString stringWithFormat:@"%@ = %@", title, CalcText(r.value)];
    row.title.stringValue = title;
    NSString* sub = Str(r.sub);
    if (r.kind == kTsubasaRowCommand) sub = Str(r.detail);
    if (r.asleep) sub = [sub stringByAppendingString:@" · asleep"];
    if (r.kind == kTsubasaRowHistory && r.value > 0) sub = [NSString stringWithFormat:@"%@ · %@", sub, VisitTime(r.value)];
    row.sub.stringValue = sub;
    row.fill = nil;  // the gliding selection shows it
    row.hoverFill = nil;  // hover selects instead
    row.title.textColor = White(0.95);
    row.sub.textColor = White(0.48);
    for (NSView* v in [row.trailing.subviews copy]) [v removeFromSuperview];
    NSView* trailing = nil;
    if (r.keys && *r.keys && i == _info.sel) {
      // A command's shortcut, on the selected row only (the preview shows it large).
      trailing = TsubasaKeycaps(Str(r.keys), _look, 18);
    } else if (r.other_space && r.space_name) {
      NSTextField* s = TsubasaLabel(Str(r.space_name), TsubasaFont(11, NSFontWeightMedium), TsubasaColor(r.space_rgb, 1));
      s.frameSize = NSMakeSize(TsubasaTextWidth(s), s.intrinsicContentSize.height);
      trailing = s;
    } else if (r.focused) {
      NSTextField* s = TsubasaLabel(@"Focused", TsubasaFont(11, NSFontWeightMedium), White(0.38));
      s.frameSize = NSMakeSize(TsubasaTextWidth(s), s.intrinsicContentSize.height);
      trailing = s;
    }
    if (trailing) {
      [row.trailing addSubview:trailing];
      row.trailing.frameSize = trailing.frame.size;
    } else {
      row.trailing.frameSize = NSZeroSize;
    }
  }
  if (_info.sel != _lastSel) {
    _lastSel = _info.sel;
    // The typing stays in the field: VoiceOver says the row the arrows came to.
    if (_shown && _info.sel < _rows.count && NSWorkspace.sharedWorkspace.voiceOverEnabled) {
      NSString* said = _rows[_info.sel].accessibilityLabel;
      if (said.length && _list.window) {
        NSAccessibilityPostNotificationWithUserInfo(_list.window, NSAccessibilityAnnouncementRequestedNotification,
                                                    @{NSAccessibilityAnnouncementKey : said, NSAccessibilityPriorityKey : @(NSAccessibilityPriorityHigh)});
      }
    }
    [self scrollSelectionVisible];
  }
}

// The selection highlight glides to the selected row (placed at once on opening).
- (void)placeSelection {
  if (_info.sel >= _rowInfo.size() || _info.sel >= _rows.count) {
    _selection.hidden = YES;
    return;
  }
  _selection.hidden = NO;
  const NSRect to = _rows[_info.sel].frame;
  if (NSEqualRects(_selection.frame, to)) return;
  if (!_selectionPlaced || !_shown) {
    _selection.frame = to;
    _selectionPlaced = YES;
    return;
  }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.16;
    ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1];
    ctx.allowsImplicitAnimation = YES;
    self->_selection.animator.frame = to;
  }];
}

- (void)scrollSelectionVisible {
  if (_info.sel < _rows.count && !_rows[_info.sel].hidden) {
    [_list scrollRectToVisible:NSInsetRect(_rows[_info.sel].frame, 0, -6)];
  }
}

- (void)buildPreview {
  for (NSView* v in [_preview.subviews copy]) [v removeFromSuperview];
  _preview.layer.backgroundColor = White(0.05).CGColor;
  _preview.layer.borderWidth = 0.5;
  _preview.layer.borderColor = White(0.07).CGColor;
  // ⌘L with the address untouched: the site card.
  if (_info.addr && !_rowInfo.empty() && _rowInfo[0].group && !strcmp(_rowInfo[0].group, "This page")) {
    [self buildSiteCard];
    return;
  }
  _moveButton = nil;
  _moveTab = 0;
  if (_info.sel >= _rowInfo.size()) return;
  const TsubasaPanelRow r = _rowInfo[_info.sel];
  const uint32_t row = _info.sel;
  const CGFloat W = kPreviewW - 32;
  id<TsubasaViewsHost> host = _host;
  __weak TsubasaPanel* weak = self;
  CGFloat y = 16;

  // A row of actions at the bottom of the card; each closes or refreshes as it should.
  NSMutableArray<TsubasaControl*>* actions = [NSMutableArray array];
  // `keys`: its shortcut while the panel is open, shown after the name in small keycaps.
  auto action = ^(NSString* symbol, NSString* name, NSString* keys, BOOL primary, void (^act)(void)) {
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    c.cornerRadius = 12;
    c.pressScale = 0.95;
    c.fill = primary ? TsubasaColor(self->_look.accent, 0.9) : White(0.08);
    c.hoverFill = primary ? TsubasaColor(self->_look.accent, 1) : White(0.15);
    NSImageView* icon = TsubasaSymbolView(symbol, 12, NSFontWeightSemibold, White(0.95));
    NSTextField* l = TsubasaLabel(name, TsubasaFont(12, NSFontWeightSemibold), White(0.95));
    const CGFloat lw = TsubasaTextWidth(l), lh = l.intrinsicContentSize.height;
    icon.frame = NSMakeRect(10, 7, 16, 16);
    l.frame = NSMakeRect(30, (30 - lh) / 2, lw, lh);
    CGFloat w = 30 + lw + 10;
    if (keys.length) {
      NSView* caps = TsubasaKeycaps(keys, self->_look, 16);
      caps.frameOrigin = NSMakePoint(w - 3, 7);
      caps.alphaValue = primary ? 0.95 : 0.8;
      [c addSubview:caps];
      w += caps.frame.size.width + 4;
    }
    c.frameSize = NSMakeSize(w, 30);
    [c addSubview:icon];
    [c addSubview:l];
    c.action = ^(TsubasaControl*) {
      act();
    };
    [actions addObject:c];
  };
  auto choose = ^(BOOL newPage) {
    TsubasaPanel* me = weak;
    if (!me) return;
    tsubasa_core_panel_choose(me->_host.core, row, newPage ? 1 : 0);
    [me->_host wake];
  };

  if (r.kind == kTsubasaRowCalc) {
    NSTextField* v = TsubasaLabel(CalcText(r.value), TsubasaFont(40, NSFontWeightSemibold), White(0.96));
    v.frame = NSMakeRect(16, y + 8, W, 50);
    NSTextField* e = TsubasaLabel(Str(r.title), TsubasaMono(13, NSFontWeightRegular), White(0.5));
    e.frame = NSMakeRect(16, y + 62, W, 18);
    [_preview addSubview:v];
    [_preview addSubview:e];
    NSString* text = CalcText(r.value);
    action(@"doc.on.doc", @"Copy", @"↵", YES, ^{
      [NSPasteboard.generalPasteboard clearContents];
      [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
      TsubasaPanel* me = weak;
      if (!me) return;
      tsubasa_core_panel_close(me->_host.core);
      [me->_host wake];
    });
  } else if (r.kind == kTsubasaRowCommand) {
    NSImageView* s = TsubasaSymbolView(RowSymbol(r.kind), 24, NSFontWeightMedium, White(0.75));
    s.frame = NSMakeRect(16, y, 44, 44);
    [_preview addSubview:s];
    y += 56;
    y = [self previewText:Str(r.title) detail:Str(r.detail) at:y width:W mono:NO];
    if (r.keys && *r.keys) {
      NSView* caps = TsubasaKeycaps(Str(r.keys), _look, 26);
      caps.frameOrigin = NSMakePoint(16, y + 4);
      [_preview addSubview:caps];
    }
    action(@"return", @"Run", @"↵", YES, ^{
      choose(NO);
    });
  } else if (r.kind == kTsubasaRowPage) {
    // The page itself: its last picture (or a fresh one), then what to do with it.
    // The picture takes what the text and the actions leave (two action rows' worth kept).
    const CGFloat shotH = std::clamp<CGFloat>(_preview.frame.size.height - 10 - 160 - 78, 80, 170);
    NSImageView* shot = [[NSImageView alloc] initWithFrame:NSMakeRect(10, 10, kPreviewW - 20, shotH)];
    shot.wantsLayer = YES;
    shot.layer.cornerRadius = 14;
    shot.layer.cornerCurve = kCACornerCurveContinuous;
    shot.layer.masksToBounds = YES;
    shot.layer.backgroundColor = White(0.06).CGColor;
    shot.imageScaling = NSImageScaleProportionallyUpOrDown;
    shot.imageAlignment = NSImageAlignTop;
    NSImage* picture = [host sleepPictureForTab:r.page] ?: [host snapshotForTab:r.page];
    shot.image = picture;
    if (!picture) {
      TsubasaFavicon* f = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect((kPreviewW - 20 - 40) / 2, (shotH - 40) / 2, 40, 40)];
      [f setImage:[host faviconForTab:r.page] letter:Str(r.fav_letter) rgb:r.fav_rgb];
      [shot addSubview:f];
    }
    if (!r.asleep && r.page != _previewTab) {
      // A fresh picture when the selection comes to this page (not on every keystroke).
      _previewTab = r.page;
      const TsubasaTab tab = r.page;
      __weak NSImageView* weakShot = shot;
      [host refreshSnapshotOfTab:tab
                            done:^(NSImage* image) {
                              if (image) weakShot.image = image;
                            }];
    }
    [_preview addSubview:shot];
    y = 10 + shotH + 12;
    y = [self previewText:Str(r.title) detail:Str(r.detail) at:y width:W mono:YES];
    // Where it is and how it's doing.
    TsubasaPageInfo pages[256];
    const uint32_t n = tsubasa_core_pages(host.core, 1, pages, 256);
    BOOL pinned = NO;
    NSMutableArray<NSString*>* facts = [NSMutableArray array];
    for (uint32_t i = 0; i < n; ++i) {
      if (pages[i].id != r.page) continue;
      pinned = (pages[i].flags & kTsubasaPagePinned) != 0;
      if (r.focused) {
        [facts addObject:@"Focused"];
      } else if (pages[i].idle_s >= 1) {
        const float m = pages[i].idle_s / 60;
        [facts addObject:m < 1 ? @"Used just now"
                         : m < 60 ? [NSString stringWithFormat:@"Used %d min ago", static_cast<int>(m)]
                                  : [NSString stringWithFormat:@"Used %d h ago", static_cast<int>(m / 60)]];
      }
      if (r.asleep) {
        [facts addObject:@"Asleep"];
      } else if (pages[i].mem_mb) {
        [facts addObject:[NSString stringWithFormat:@"%u MB", pages[i].mem_mb]];
      }
    }
    if (r.space_name) [facts insertObject:[@"In " stringByAppendingString:Str(r.space_name)] atIndex:0];
    if (facts.count) {
      NSTextField* f = TsubasaLabel([facts componentsJoinedByString:@" · "], TsubasaFont(11.5, NSFontWeightMedium),
                                 r.space_name ? TsubasaColor(r.space_rgb, 1) : White(0.5));
      f.frame = NSMakeRect(16, y, W, 16);
      [_preview addSubview:f];
    }
    const TsubasaTab tab = r.page;
    action(@"arrow.right", r.asleep ? @"Wake" : @"Go", @"↵", YES, ^{
      choose(NO);
    });
    action(pinned ? @"pin.slash" : @"pin", pinned ? @"Unpin" : @"Pin", Str(_info.preview_keys[0]), NO, ^{
      TsubasaPanel* me = weak;
      if (!me) return;
      tsubasa_core_page_do(me->_host.core, tab, 0);
      [me->_host wake];
    });
    if (!r.asleep && !r.focused) {
      action(@"moon.zzz", @"Sleep", Str(_info.preview_keys[1]), NO, ^{
        TsubasaPanel* me = weak;
        if (!me) return;
        tsubasa_core_sleep(me->_host.core, tab);
        [me->_host wake];
      });
    }
    action(@"xmark", @"Close", Str(_info.preview_keys[2]), NO, ^{
      TsubasaPanel* me = weak;
      if (!me) return;
      tsubasa_core_page(me->_host.core, tab, 3);
      [me->_host wake];
    });
    action(@"rectangle.stack", @"Move to…", Str(_info.preview_keys[4]), NO, ^{
      [weak showMoveMenu];
    });
    _moveButton = actions.lastObject;
    _moveTab = tab;
    _moveSpace = r.space;
  } else {
    // A link, a search, a history page, a pinned site, an archived page.
    const BOOL site = r.kind == kTsubasaRowPin || r.kind == kTsubasaRowHistory || r.kind == kTsubasaRowArchived || r.kind == kTsubasaRowUrl;
    if (site) {
      TsubasaFavicon* f = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(16, y, 44, 44)];
      NSString* letter = Str(r.fav_letter).length ? Str(r.fav_letter) : @"·";
      const TsubasaRgb rgb = r.fav_rgb;
      __weak TsubasaFavicon* weakF = f;
      NSImage* icon = [Str(r.detail) hasPrefix:@"http"] ? [_host iconForSite:Str(r.detail)
                                                                          done:^(NSImage* image) {
                                                                            [weakF setImage:image letter:letter rgb:rgb];
                                                                          }]
                                                          : nil;
      [f setImage:icon letter:letter rgb:rgb];
      [_preview addSubview:f];
    } else {
      NSImageView* s = TsubasaSymbolView(RowSymbol(r.kind), 24, NSFontWeightMedium, White(0.75));
      s.frame = NSMakeRect(16, y, 44, 44);
      [_preview addSubview:s];
    }
    y += 56;
    NSString* detail = Str(r.detail).length ? Str(r.detail) : Str(r.sub);
    y = [self previewText:Str(r.title) detail:detail at:y width:W mono:site];
    if (r.kind == kTsubasaRowArchived && r.space_name) {
      NSTextField* f = TsubasaLabel([@"Archived from " stringByAppendingString:Str(r.space_name)],
                                 TsubasaFont(11.5, NSFontWeightMedium), TsubasaColor(r.space_rgb, 1));
      f.frame = NSMakeRect(16, y, W, 16);
      [_preview addSubview:f];
    }
    if (r.kind == kTsubasaRowHistory && r.value > 0) {
      // When it was last visited, and how often.
      NSString* when = VisitWhen(r.value);
      if (r.index > 1) when = [when stringByAppendingFormat:@" · %u visits", r.index];
      NSTextField* f = TsubasaLabel(when, TsubasaFont(11.5, NSFontWeightMedium), White(0.5));
      f.frame = NSMakeRect(16, y, W, 16);
      [_preview addSubview:f];
    }
    const BOOL search = r.kind == kTsubasaRowSearch || r.kind == kTsubasaRowSuggest;
    action(search ? @"magnifyingglass" : @"arrow.up.right", r.kind == kTsubasaRowArchived ? @"Restore" : search ? @"Search" : @"Open", @"↵", YES, ^{
      choose(NO);
    });
    // ⌘L opens in its page, so a new page is the other way there; ⌘T always opens a new page.
    if (r.kind != kTsubasaRowArchived && _info.addr) {
      action(@"plus.square.on.square", @"New page", @"⌘ ↵", NO, ^{
        choose(YES);
      });
    }
    // A link or a page from history: a look in Peek, above the strip.
    if (!search) {
      action(@"macwindow.on.rectangle", @"Peek", Str(_info.preview_keys[3]), NO, ^{
        TsubasaPanel* me = weak;
        if (!me) return;
        tsubasa_core_panel_peek(me->_host.core, row);
        [me->_host wake];
      });
    }
    if (r.kind == kTsubasaRowHistory) {
      action(@"trash", _info.scope == 4 ? @"Remove" : @"Delete", Str(_info.preview_keys[2]), NO, ^{
        TsubasaPanel* me = weak;
        if (!me) return;
        tsubasa_core_panel_delete(me->_host.core, row);
        [me->_host wake];
      });
    }
  }

  // The actions, along the bottom, wrapping if they must.
  const CGFloat H = _preview.frame.size.height;
  CGFloat ax = 12, rows = 1;
  for (TsubasaControl* c in actions) {
    if (ax + c.frame.size.width > kPreviewW - 12 && ax > 12) {
      ax = 12;
      ++rows;
    }
    ax += c.frame.size.width + 6;
  }
  CGFloat ay = H - 12 - rows * 30 - (rows - 1) * 6;
  for (NSView* v in _preview.subviews) {
    if (NSMaxY(v.frame) > ay - 4 && NSMinY(v.frame) > 40) v.hidden = YES;  // no room: the actions win
  }
  ax = 12;
  for (TsubasaControl* c in actions) {
    if (ax + c.frame.size.width > kPreviewW - 12 && ax > 12) {
      ax = 12;
      ay += 36;
    }
    c.frameOrigin = NSMakePoint(ax, ay);
    ax += c.frame.size.width + 6;
    [_preview addSubview:c];
  }
}

// A preview's title (up to three lines) and detail (up to four); returns where the next part goes.
- (CGFloat)previewText:(NSString*)titleText detail:(NSString*)detailText at:(CGFloat)y width:(CGFloat)W mono:(BOOL)mono {
  NSTextField* title = [NSTextField wrappingLabelWithString:titleText];
  title.font = TsubasaFont(16, NSFontWeightSemibold);
  title.textColor = White(0.96);
  title.maximumNumberOfLines = 3;
  title.preferredMaxLayoutWidth = W;
  const CGFloat th = std::min<CGFloat>(66, title.intrinsicContentSize.height);
  title.frame = NSMakeRect(16, y, W, th);
  [_preview addSubview:title];
  y += th + 6;
  if (detailText.length) {
    NSTextField* d = [NSTextField wrappingLabelWithString:detailText];
    d.font = mono ? TsubasaMono(11.5, NSFontWeightRegular) : TsubasaFont(12.5, NSFontWeightRegular);
    d.textColor = White(0.55);
    d.maximumNumberOfLines = mono ? 2 : 4;
    d.preferredMaxLayoutWidth = W;
    const CGFloat dh = std::min<CGFloat>(mono ? 34 : 80, d.intrinsicContentSize.height);
    d.frame = NSMakeRect(16, y, W, dh);
    [_preview addSubview:d];
    y += dh + 10;
  }
  return y;
}

// The page's site: its connection, zoom and permissions, changed in place.
- (void)buildSiteCard {
  const TsubasaTab tab = _info.addr;
  id<TsubasaViewsHost> host = _host;
  NSDictionary* info = [host siteInfoForTab:tab];
  const CGFloat W = kPreviewW - 32;
  TsubasaPageInfo pages[256];
  const uint32_t n = tsubasa_core_pages(host.core, 1, pages, 256);
  NSString* domain = @"";
  NSString* letter = @"";
  TsubasaRgb rgb{};
  for (uint32_t i = 0; i < n; ++i) {
    if (pages[i].id == tab) {
      domain = Str(pages[i].domain);
      letter = Str(pages[i].fav_letter);
      rgb = pages[i].fav_rgb;
    }
  }
  CGFloat y = 18;
  TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(16, y, 32, 32)];
  [fav setImage:[host faviconForTab:tab] letter:letter rgb:rgb];
  NSTextField* name = TsubasaLabel(domain.length ? domain : @"This page", TsubasaFont(15, NSFontWeightSemibold), NSColor.labelColor);
  name.frame = NSMakeRect(58, y, W - 42, 18);
  const int secure = [info[@"secure"] intValue];
  NSString* sec = !info ? @"" : secure == 1 ? @"Secure connection" : secure == 2 ? @"Tsubasa’s own page" : @"Not secure";
  NSImageView* lock = TsubasaSymbolView(secure == 1 ? @"lock.fill" : secure == 2 ? @"info.circle" : @"exclamationmark.triangle",
                                     10, NSFontWeightSemibold,
                                     secure == 0 && info ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor);
  lock.frame = NSMakeRect(58, y + 20, 12, 14);
  lock.hidden = !info;
  NSTextField* secLabel = TsubasaLabel(sec, TsubasaFont(11.5, NSFontWeightRegular), NSColor.secondaryLabelColor);
  secLabel.frame = NSMakeRect(74, y + 20, W - 58, 15);
  for (NSView* v in @[ fav, name, lock, secLabel ]) [_preview addSubview:v];
  y += 52;
  if (!info) return;
  __weak TsubasaPanel* weak = self;
  auto rebuild = ^{
    TsubasaPanel* me = weak;
    if (!me) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      [me buildPreview];
    });
  };
  // Zoom: − 100% +, and Reset when it isn't 100%.
  NSTextField* zl = TsubasaLabel(@"Zoom", TsubasaFont(12.5, NSFontWeightMedium), NSColor.labelColor);
  zl.frame = NSMakeRect(16, y + 5, 80, 16);
  [_preview addSubview:zl];
  const int zoom = [info[@"zoom"] intValue] ?: 100;
  CGFloat x = 16 + W;
  auto button = ^TsubasaControl*(NSString* symbolOrText, BOOL symbol, CGFloat w, void (^act)(void)) {
    TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, y, w, 26)];
    c.cornerRadius = 8;
    c.fill = [NSColor.labelColor colorWithAlphaComponent:0.07];
    c.hoverFill = [NSColor.labelColor colorWithAlphaComponent:0.14];
    NSView* content;
    if (symbol) {
      content = TsubasaSymbolView(symbolOrText, 11, NSFontWeightSemibold, NSColor.labelColor);
      content.frame = c.bounds;
    } else {
      NSTextField* l = TsubasaLabel(symbolOrText, TsubasaFont(11.5, NSFontWeightMedium), NSColor.labelColor);
      l.alignment = NSTextAlignmentCenter;
      l.frame = NSMakeRect(0, 5, w, 16);
      content = l;
    }
    [c addSubview:content];
    c.action = ^(TsubasaControl*) {
      act();
    };
    return c;
  };
  TsubasaControl* plus = button(@"plus", YES, 28, ^{
    [host site:tab zoom:1];
    rebuild();
  });
  NSTextField* pct = TsubasaLabel([NSString stringWithFormat:@"%d%%", zoom], TsubasaMono(12, NSFontWeightMedium), NSColor.labelColor);
  pct.alignment = NSTextAlignmentCenter;
  TsubasaControl* minus = button(@"minus", YES, 28, ^{
    [host site:tab zoom:-1];
    rebuild();
  });
  x -= 28;
  plus.frameOrigin = NSMakePoint(x, y);
  x -= 48;
  pct.frame = NSMakeRect(x, y + 5, 48, 16);
  x -= 28;
  minus.frameOrigin = NSMakePoint(x, y);
  for (NSView* v in @[ minus, pct, plus ]) [_preview addSubview:v];
  if (zoom != 100) {
    TsubasaControl* reset = button(@"Reset", NO, 50, ^{
      [host site:tab zoom:0];
      rebuild();
    });
    reset.frameOrigin = NSMakePoint(x - 56, y);
    [_preview addSubview:reset];
  }
  y += 38;
  NSArray<NSDictionary*>* perms = info[@"permissions"];
  if (perms.count) {
    NSTextField* h = TsubasaLabel(@"PERMISSIONS", TsubasaFont(10.5, NSFontWeightSemibold), NSColor.tertiaryLabelColor);
    h.frame = NSMakeRect(16, y, W, 14);
    [_preview addSubview:h];
    y += 20;
  }
  for (NSDictionary* p in perms) {
    NSTextField* l = TsubasaLabel(p[@"name"] ?: @"", TsubasaFont(12, NSFontWeightRegular), NSColor.labelColor);
    l.frame = NSMakeRect(16, y + 4, 92, 16);
    TsubasaSegments* seg = [[TsubasaSegments alloc] initWithLabels:@[ @"Ask", @"Allow", @"Block" ] height:26 width:W - 96];
    [seg select:[p[@"setting"] intValue] animated:NO];
    NSString* key = p[@"key"];
    seg.onPick = ^(NSInteger i) {
      [host site:tab permission:key setting:static_cast<int>(i)];
    };
    seg.frameOrigin = NSMakePoint(16 + 96, y);
    [_preview addSubview:l];
    [_preview addSubview:seg];
    y += 32;
  }
}

- (void)buildFooter {
  for (NSView* v in [_footer.subviews copy]) [v removeFromSuperview];
  // Only what you wouldn't guess (no ↑↓, ↵ or esc).
  // ⌘↵ only means something in ⌘L (⌘T opens every link in a new page anyway).
  // A completion after the text: ⇥ (or →) takes it.
  NSArray<NSString*>* tab = _completion.length ? @[ @"⇥", @"complete" ] : @[ @"⇥", @"next scope" ];
  NSArray<NSArray<NSString*>*>* hints = _info.addr ? (_completion.length ? @[ tab, @[ @"⌘ ↵", @"in a new page" ] ] : @[ @[ @"⌘ ↵", @"in a new page" ] ])
                                                   : @[ tab, @[ @"⌘ 1–9", @"pinned sites" ] ];
  // From anywhere: where links and searches open.
  if (_info.anywhere) {
    const BOOL mini = _info.anywhere == 1;
    hints = @[ @[ @"↵", mini ? @"mini window" : @"browser" ], @[ @"⌘ ↵", mini ? @"browser" : @"mini window" ],
               @[ @"⌃ 1–9", @"a space" ], @[ @"⌘ 1–9", @"pinned sites" ] ];
  }
  CGFloat x = 20;
  for (NSArray<NSString*>* h in hints) {
    NSView* caps = TsubasaKeycaps(h[0], _look, 16);
    caps.frameOrigin = NSMakePoint(x, (kFooterH - 16) / 2 - 2);
    caps.alphaValue = 0.8;
    NSTextField* l = TsubasaLabel(h[1], TsubasaFont(11, NSFontWeightRegular), White(0.36));
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(NSMaxX(caps.frame) + 5, (kFooterH - lh) / 2 - 2, TsubasaTextWidth(l), lh);
    [_footer addSubview:caps];
    [_footer addSubview:l];
    x = NSMaxX(l.frame) + 18;
  }
}

- (void)layoutIn:(NSRect)bounds {
  const CGFloat W = bounds.size.width, H = bounds.size.height;
  _blur.frame = bounds;
  _scrim.frame = bounds;
  const CGFloat pw = std::min<CGFloat>(W - 24, 840);
  const CGFloat top = std::min<CGFloat>(H * 0.13, 116);
  // Height: what the rows need, up to the window less a margin.
  CGFloat listH = 10;
  for (NSUInteger i = 0; i < _rowInfo.size(); ++i) listH += kRowH + (_rowInfo[i].group ? kGroupH : 0);
  listH = std::max<CGFloat>(listH, 340);
  const CGFloat fixed = kInputH + 1 + (_info.show_pins ? kPinsH : 0) + kFooterH;
  const CGFloat ph = std::min<CGFloat>(H - top - 24, fixed + std::min<CGFloat>(listH, 420));
  const NSRect frame = NSMakeRect(round((W - pw) / 2), top, pw, std::max<CGFloat>(ph, 180));
  if (!NSEqualRects(_panel.frame, frame)) _panel.frame = frame;
  const CGFloat w = frame.size.width, h = frame.size.height;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _shade.frame = CGRectMake(0, 0, w, h);
  [CATransaction commit];

  // The input row: [glass] [chip] field [scopes].
  _glass.frame = NSMakeRect(22, (kInputH - 24) / 2, 24, 24);
  CGFloat x = 56;
  if (!_chip.hidden) {
    _chip.frameOrigin = NSMakePoint(x, (kInputH - 24) / 2);
    x = NSMaxX(_chip.frame) + 10;
  }
  const NSSize ss = _scopes.frame.size;
  _scopes.frameOrigin = NSMakePoint(w - 16 - ss.width, (kInputH - ss.height) / 2);
  const CGFloat fieldRight = _scopes.hidden ? w - 24 : NSMinX(_scopes.frame) - 12;
  const CGFloat fh = _field.intrinsicContentSize.height;
  _field.frame = NSMakeRect(x, (kInputH - fh) / 2, std::max<CGFloat>(40, fieldRight - x), fh);
  [self placeGhost];
  _rule.frame = NSMakeRect(20, kInputH, w - 40, 1);
  CGFloat y = kInputH + 1;

  // The pinned sites (⌘1–9): the tiles share the row's width.
  if (_info.show_pins) {
    _pins.frame = NSMakeRect(12, y, w - 24, kPinsH);
    const CGFloat tw = (w - 24) / std::max<NSUInteger>(1, _pinTiles.count);
    for (NSUInteger i = 0; i < _pinTiles.count; ++i) {
      TsubasaControl* t = _pinTiles[i];
      t.frame = NSMakeRect(i * tw + 2, 4, tw - 4, kPinsH - 8);
      for (NSView* v in t.subviews) {
        if ([v.identifier isEqualToString:@"digit"]) {
          v.frameOrigin = NSMakePoint((tw - 4) / 2 + 18, 4);
        } else if ([v isKindOfClass:NSTextField.class]) {
          v.frame = NSMakeRect(2, 52, tw - 8, 15);
        } else {
          v.frameOrigin = NSMakePoint(round((tw - 4 - 44) / 2), 6);
        }
      }
    }
    y += kPinsH;
  }

  // Results beside the preview.
  const BOOL preview = w >= 640;
  _preview.hidden = !preview;
  const CGFloat bodyH = std::max<CGFloat>(0, h - y - kFooterH);
  const CGFloat listW = preview ? w - kPreviewW - 22 : w - 20;
  _scroll.frame = NSMakeRect(10, y, listW, bodyH);
  const NSRect pf = NSMakeRect(w - kPreviewW - 12, y + 6, kPreviewW, std::max<CGFloat>(0, bodyH - 8));
  if (!NSEqualRects(_preview.frame, pf)) {
    _preview.frame = pf;
    [self buildPreview];  // its actions sit along its bottom
  }
  CGFloat ly = 4;
  NSUInteger g = 0;
  for (NSUInteger i = 0; i < _rows.count && i < _rowInfo.size(); ++i) {
    if (_rowInfo[i].group && g < _groupLabels.count) {
      _groupLabels[g++].frame = NSMakeRect(14, ly + 9, listW - 28, 16);
      ly += kGroupH;
    }
    TsubasaResultRow* row = _rows[i];
    row.frame = NSMakeRect(4, ly, listW - 8, kRowH);
    const CGFloat rw = listW - 8;
    const NSSize tsz = row.trailing.frame.size;
    row.trailing.frameOrigin = NSMakePoint(rw - 12 - tsz.width, (kRowH - tsz.height) / 2);
    const CGFloat textR = (tsz.width ? NSMinX(row.trailing.frame) - 10 : rw - 12);
    const CGFloat tw = TsubasaTextWidth(row.title);
    const CGFloat th = row.title.intrinsicContentSize.height;
    const CGFloat titleW = std::min<CGFloat>(tw, std::max<CGFloat>(0, textR - 44));
    row.title.frame = NSMakeRect(44, (kRowH - th) / 2, titleW, th);
    const CGFloat sx = NSMaxX(row.title.frame) + 8;
    const CGFloat sh = row.sub.intrinsicContentSize.height;
    row.sub.frame = NSMakeRect(sx, (kRowH - sh) / 2 + 0.5, std::max<CGFloat>(0, textR - sx), sh);
    row.favicon.frameOrigin = NSMakePoint(13, (kRowH - 18) / 2);
    row.symbol.frameOrigin = NSMakePoint(13, (kRowH - 18) / 2);
    ly += kRowH;
  }
  _list.frame = NSMakeRect(0, 0, listW, std::max(ly + 4, bodyH));
  [self placeSelection];
  _footer.frame = NSMakeRect(0, h - kFooterH, w, kFooterH);
}

@end
