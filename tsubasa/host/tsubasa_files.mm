// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's file picker: when a page asks for a file, a ⌘T-style panel opens instead of the
// system's open panel. It lists likely files (Downloads, Desktop, recently used), searches with
// Spotlight as you type, previews the selected file with Quick Look, and hands over to the
// system's open panel on ⌘↵ or its button. Saves stay the system's.
//
// Folders: a bar under the field has the places (Home, Desktop, Documents, Downloads, iCloud
// Drive, the disks); in a folder it's the path, each part a button. ↵ or → (or a double click)
// goes into the selected folder; ← or ⌫ in an empty field, or ⌘↑, goes up. Typing filters the
// folder (then Spotlight inside it); a typed path (/… or ~/…) lists that folder.

#import "tsubasa_views.h"

#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>

namespace {

const CGFloat kRadius = 34, kInputH = 62, kCrumbH = 34, kRowH = 44, kGroupH = 28, kFooterH = 54, kPreviewW = 300;
// A folder lists this many items at most (a row is a view each).
const NSUInteger kFolderMax = 600;

NSColor* White(CGFloat a) {
  return [NSColor colorWithWhite:1 alpha:a];
}

// "2 h ago", "yesterday", "3 Nov".
NSString* When(NSDate* date) {
  if (!date) return @"";
  const NSTimeInterval s = -date.timeIntervalSinceNow;
  if (s < 60) return @"just now";
  if (s < 3600) return [NSString stringWithFormat:@"%d min ago", static_cast<int>(s / 60)];
  if ([NSCalendar.currentCalendar isDateInToday:date]) return [NSString stringWithFormat:@"%d h ago", static_cast<int>(s / 3600)];
  if ([NSCalendar.currentCalendar isDateInYesterday:date]) return @"yesterday";
  static NSDateFormatter* f;
  if (!f) {
    f = [[NSDateFormatter alloc] init];
    [f setLocalizedDateFormatFromTemplate:@"dMMM"];
  }
  return [f stringFromDate:date];
}

}  // namespace

// One file in the list.
@interface TsubasaFileItem : NSObject
@property(strong) NSURL* url;
@property(copy) NSString* group;  // "Downloads", "Desktop", "Recent", "Results"
@property(strong) NSDate* date;   // last used or modified
@property BOOL folder;            // a folder to go into (not a file to pick)
@end
@implementation TsubasaFileItem
@end

// The dark backdrop: a click outside the panel cancels.
@interface TsubasaFilesScrim : NSView
@property(copy) void (^onClick)(void);
@end
@implementation TsubasaFilesScrim
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (void)mouseDown:(NSEvent*)event {
  if (self.onClick) self.onClick();
}
@end

// The list's document view (top-down).
@interface TsubasaFilesList : NSView
@end
@implementation TsubasaFilesList
- (BOOL)isFlipped {
  return YES;
}
@end

// A row: the file's icon, its name, where it is and when; in a multiple pick, a check.
@interface TsubasaFileRow : TsubasaControl
@property NSUInteger index;
@property(readonly) NSImageView* icon;
@property(readonly) NSTextField* name;
@property(readonly) NSTextField* sub;
@property(readonly) NSImageView* check;
@end
@implementation TsubasaFileRow
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.cornerRadius = 11;
    self.pressScale = 0.985;
    _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(12, 8, 28, 28)];
    _icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    _name = TsubasaLabel(@"", TsubasaFont(13.5, NSFontWeightMedium), White(0.95));
    _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _sub = TsubasaLabel(@"", TsubasaFont(11.5, NSFontWeightRegular), White(0.48));
    _check = [[NSImageView alloc] initWithFrame:NSZeroRect];
    for (NSView* v in @[ _icon, _name, _sub, _check ]) [self addSubview:v];
  }
  return self;
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  const CGFloat right = _check.hidden ? 12 : 40;
  _name.frame = NSMakeRect(50, 6, size.width - 50 - right, 18);
  _sub.frame = NSMakeRect(50, 24, size.width - 50 - right, 15);
  _check.frame = NSMakeRect(size.width - 32, (size.height - 20) / 2, 20, 20);
}
@end

@implementation TsubasaFilePicker {
  __weak NSView* _root;
  __weak id<TsubasaViewsHost> _host;
  NSVisualEffectView* _blur;
  TsubasaFilesScrim* _scrim;
  NSView* _panel;
  TsubasaPassView* _content;
  CAGradientLayer* _shade;
  NSImageView* _glass;
  NSTextField* _field;
  NSTextField* _kinds;  // what the page accepts
  NSScrollView* _scroll;
  TsubasaFilesList* _list;
  NSView* _selection;
  NSMutableArray<TsubasaFileRow*>* _rows;
  NSMutableArray<NSTextField*>* _groupLabels;
  TsubasaPassView* _preview;
  NSImageView* _thumb;
  NSTextField* _previewName;
  NSTextField* _previewInfo;
  TsubasaPassView* _footer;
  TsubasaControl* _systemButton;
  TsubasaControl* _openButton;
  NSTextField* _openLabel;
  NSTextField* _empty;
  TsubasaPassView* _crumbs;  // the places, or the folder's path
  // Where: nil, the likely files; else this folder (and its items, unfiltered).
  NSURL* _dir;
  NSArray<TsubasaFileItem*>* _dirItems;
  NSURL* _typedDir;  // a typed path's folder (listed without moving there)
  NSArray<NSArray*>* _places;
  // The request.
  NSSet<NSString*>* _extensions;  // lower case; empty: any file
  BOOL _multiple;
  void (^_done)(NSArray<NSURL*>* _Nullable files, BOOL useSystem);
  // What's listed.
  NSArray<TsubasaFileItem*>* _likely;  // Downloads, Desktop, recently used (no query)
  NSArray<TsubasaFileItem*>* _items;   // shown now
  NSMutableSet<NSURL*>* _checked;
  NSUInteger _sel;
  NSMetadataQuery* _query;    // Spotlight, for the typed text
  NSMetadataQuery* _recents;  // recently used files
  NSUInteger _thumbToken;
  BOOL _shown;
}

@synthesize shown = _shown;

- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _root = root;
  _host = host;
  _rows = [NSMutableArray array];
  _groupLabels = [NSMutableArray array];
  _checked = [NSMutableSet set];
  return self;
}

// Built on first use (most sessions never pick a file).
- (void)build {
  if (_panel) return;
  NSView* root = _root;
  _blur = [[NSVisualEffectView alloc] initWithFrame:root.bounds];
  _blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  _blur.material = NSVisualEffectMaterialFullScreenUI;
  _blur.state = NSVisualEffectStateActive;
  _blur.alphaValue = 0;
  _scrim = [[TsubasaFilesScrim alloc] initWithFrame:root.bounds];
  _scrim.wantsLayer = YES;
  _scrim.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.38].CGColor;
  _scrim.alphaValue = 0;
  __weak TsubasaFilePicker* weak = self;
  _scrim.onClick = ^{
    [weak finish:nil system:NO];
  };
  _panel = TsubasaMakeGlass(kRadius, YES);
  if (@available(macOS 26, *)) {
    if ([_panel isKindOfClass:NSGlassEffectView.class]) static_cast<NSGlassEffectView*>(_panel).style = NSGlassEffectViewStyleClear;
  }
  _panel.wantsLayer = YES;
  _panel.alphaValue = 0;
  _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  TsubasaSetGlassTint(_panel, [NSColor colorWithWhite:0.02 alpha:0.32]);
  _content = static_cast<TsubasaPassView*>(TsubasaGlassContent(_panel));
  _content.wantsLayer = YES;
  _shade = [CAGradientLayer layer];
  _shade.colors = @[
    (id)[NSColor colorWithWhite:0.03 alpha:0.86].CGColor, (id)[NSColor colorWithWhite:0.03 alpha:0.72].CGColor,
    (id)[NSColor colorWithWhite:0.03 alpha:0.30].CGColor
  ];
  _shade.locations = @[ @0, @0.55, @1 ];
  _shade.cornerRadius = kRadius;
  _shade.cornerCurve = kCACornerCurveContinuous;
  _shade.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
  [_content.layer insertSublayer:_shade atIndex:0];

  _glass = TsubasaSymbolView(@"doc.text.magnifyingglass", 19, NSFontWeightMedium, White(0.55));
  _field = [[NSTextField alloc] initWithFrame:NSZeroRect];
  _field.bezeled = NO;
  _field.bordered = NO;
  _field.drawsBackground = NO;
  _field.focusRingType = NSFocusRingTypeNone;
  _field.font = TsubasaFont(22, NSFontWeightRegular);
  _field.textColor = White(0.96);
  _field.cell.scrollable = YES;
  _field.usesSingleLineMode = YES;
  _field.delegate = self;
  _kinds = TsubasaLabel(@"", TsubasaFont(12, NSFontWeightSemibold), White(0.5));
  _kinds.alignment = NSTextAlignmentRight;
  _kinds.lineBreakMode = NSLineBreakByTruncatingTail;

  _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _scroll.scrollerStyle = NSScrollerStyleOverlay;
  _list = [[TsubasaFilesList alloc] initWithFrame:NSZeroRect];
  _scroll.documentView = _list;
  _selection = [[NSView alloc] initWithFrame:NSZeroRect];
  _selection.wantsLayer = YES;
  _selection.layer.cornerRadius = 11;
  _selection.layer.cornerCurve = kCACornerCurveContinuous;
  _selection.layer.backgroundColor = White(0.11).CGColor;
  _selection.layer.borderWidth = 0.5;
  _selection.layer.borderColor = White(0.10).CGColor;
  [_list addSubview:_selection];
  _empty = TsubasaLabel(@"", TsubasaFont(13, NSFontWeightMedium), White(0.45));
  _empty.alignment = NSTextAlignmentCenter;
  [_list addSubview:_empty];

  _preview = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _preview.wantsLayer = YES;
  _preview.layer.cornerRadius = 20;
  _preview.layer.cornerCurve = kCACornerCurveContinuous;
  _preview.layer.backgroundColor = White(0.05).CGColor;
  _preview.layer.borderWidth = 0.5;
  _preview.layer.borderColor = White(0.07).CGColor;
  _thumb = [[NSImageView alloc] initWithFrame:NSZeroRect];
  _thumb.imageScaling = NSImageScaleProportionallyUpOrDown;
  _thumb.wantsLayer = YES;
  _thumb.layer.cornerRadius = 12;
  _thumb.layer.masksToBounds = YES;
  _previewName = [NSTextField wrappingLabelWithString:@""];
  _previewName.font = TsubasaFont(15, NSFontWeightSemibold);
  _previewName.textColor = White(0.96);
  _previewName.maximumNumberOfLines = 3;
  _previewInfo = [NSTextField wrappingLabelWithString:@""];
  _previewInfo.font = TsubasaFont(12, NSFontWeightRegular);
  _previewInfo.textColor = White(0.55);
  _previewInfo.maximumNumberOfLines = 6;
  for (NSView* v in @[ _thumb, _previewName, _previewInfo ]) [_preview addSubview:v];

  _footer = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  _systemButton = [self footerButton:@"macwindow" title:@"Use the system picker" keys:@"⌘ ↵" primary:NO action:^{
    [weak finish:nil system:YES];
  }];
  _openButton = [self footerButton:@"arrow.up.doc" title:@"Open" keys:@"↵" primary:YES action:^{
    [weak openChosen];
  }];
  _openLabel = _openButton.subviews[1];
  [_footer addSubview:_systemButton];
  [_footer addSubview:_openButton];

  _crumbs = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];

  for (NSView* v in @[ _glass, _field, _kinds, _crumbs, _scroll, _preview, _footer ]) [_content addSubview:v];
}

// --- Folders ---

// Home, Desktop, Documents, Downloads, iCloud Drive (if it's on), then the disks: [name,
// symbol, url] each, read once per pick.
- (NSArray<NSArray*>*)places {
  if (_places) return _places;
  _places = [self findPlaces];
  return _places;
}
- (NSArray<NSArray*>*)findPlaces {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSMutableArray<NSArray*>* places = [NSMutableArray array];
  if (NSString* test = [self testDir]) {
    [places addObject:@[ @"Test", @"folder", [NSURL fileURLWithPath:test isDirectory:YES] ]];
    return places;
  }
  [places addObject:@[ @"Home", @"house", fm.homeDirectoryForCurrentUser ]];
  for (NSArray* d in @[ @[ @(NSDesktopDirectory), @"Desktop", @"menubar.dock.rectangle" ], @[ @(NSDocumentDirectory), @"Documents", @"doc" ],
                        @[ @(NSDownloadsDirectory), @"Downloads", @"arrow.down.circle" ] ]) {
    NSURL* u = [fm URLsForDirectory:static_cast<NSSearchPathDirectory>([d[0] integerValue]) inDomains:NSUserDomainMask].firstObject;
    if (u) [places addObject:@[ d[1], d[2], u ]];
  }
  NSURL* icloud = [fm.homeDirectoryForCurrentUser URLByAppendingPathComponent:@"Library/Mobile Documents/com~apple~CloudDocs" isDirectory:YES];
  if ([fm fileExistsAtPath:icloud.path]) [places addObject:@[ @"iCloud Drive", @"icloud", icloud ]];
  for (NSURL* v in [fm mountedVolumeURLsIncludingResourceValuesForKeys:@[ NSURLVolumeLocalizedNameKey ]
                                                                options:NSVolumeEnumerationSkipHiddenVolumes]) {
    NSString* name = nil;
    [v getResourceValue:&name forKey:NSURLVolumeLocalizedNameKey error:nil];
    [places addObject:@[ name ?: v.lastPathComponent ?: @"Disk", [v.path isEqualToString:@"/"] ? @"internaldrive" : @"externaldrive", v ]];
  }
  return places;
}

// A folder's display name (iCloud Drive's real folder, a disk's name).
- (NSString*)nameOf:(NSURL*)url {
  for (NSArray* p in [self places]) {
    if ([[p[2] URLByStandardizingPath].path isEqualToString:url.URLByStandardizingPath.path]) return p[0];
  }
  NSString* name = nil;
  [url getResourceValue:&name forKey:NSURLLocalizedNameKey error:nil];
  return name ?: url.lastPathComponent;
}

- (BOOL)isFolder:(NSURL*)url {
  NSNumber *dir = nil, *package = nil;
  [url getResourceValue:&dir forKey:NSURLIsDirectoryKey error:nil];
  [url getResourceValue:&package forKey:NSURLIsPackageKey error:nil];
  return dir.boolValue && !package.boolValue;
}

// A folder's items: its folders, then the files the page takes, each by name.
- (NSArray<TsubasaFileItem*>*)itemsIn:(NSURL*)dir {
  NSArray<NSURL*>* all = [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir
                                                     includingPropertiesForKeys:@[ NSURLIsDirectoryKey, NSURLIsPackageKey, NSURLContentModificationDateKey ]
                                                                        options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                          error:nil];
  NSMutableArray<TsubasaFileItem*>* folders = [NSMutableArray array];
  NSMutableArray<TsubasaFileItem*>* files = [NSMutableArray array];
  for (NSURL* u in all) {
    const BOOL folder = [self isFolder:u];
    if (!folder && ![self accepts:u]) continue;
    TsubasaFileItem* it = [[TsubasaFileItem alloc] init];
    it.url = u;
    it.folder = folder;
    it.group = folder ? @"Folders" : @"Files";
    NSDate* changed = nil;
    [u getResourceValue:&changed forKey:NSURLContentModificationDateKey error:nil];
    it.date = changed;
    [folder ? folders : files addObject:it];
  }
  NSComparator byName = ^NSComparisonResult(TsubasaFileItem* a, TsubasaFileItem* b) {
    return [a.url.lastPathComponent localizedStandardCompare:b.url.lastPathComponent];
  };
  [folders sortUsingComparator:byName];
  [files sortUsingComparator:byName];
  NSArray* items = [folders arrayByAddingObjectsFromArray:files];
  return items.count > kFolderMax ? [items subarrayWithRange:NSMakeRange(0, kFolderMax)] : items;
}

// Into a folder (nil: back to the likely files). The field empties; the folder we came out of is
// selected when going up.
- (void)goTo:(nullable NSURL*)dir {
  NSURL* from = _dir;
  [_query stopQuery];
  _query = nil;
  _typedDir = nil;
  _dir = dir;
  _field.stringValue = @"";
  if (!dir) {
    [self showItems:_likely];
  } else {
    _dirItems = [self itemsIn:dir];
    _items = @[];
    [self showItems:_dirItems];
    for (NSUInteger i = 0; from && i < _items.count; ++i) {
      if ([_items[i].url.URLByStandardizingPath.path isEqualToString:from.URLByStandardizingPath.path]) [self select:i];
    }
  }
  [self layoutCrumbs];
}

- (void)goUp {
  if (!_dir) return;
  NSURL* up = _dir.URLByDeletingLastPathComponent;
  [self goTo:[up.path isEqualToString:_dir.path] ? nil : up];
}

- (BOOL)enterSelected {
  if (_sel >= _items.count || !_items[_sel].folder) return NO;
  [self goTo:_items[_sel].url];
  return YES;
}

// A chip in the bar: an icon (maybe) and a name; `on`: where the list is now.
- (TsubasaControl*)chip:(NSString*)title symbol:(nullable NSString*)symbol on:(BOOL)on action:(void (^)(void))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  c.cornerRadius = 12;
  c.pressScale = 0.95;
  c.fill = on ? White(0.14) : nil;
  c.hoverFill = White(on ? 0.18 : 0.09);
  CGFloat x = 10;
  if (symbol) {
    NSImageView* icon = TsubasaSymbolView(symbol, 11, NSFontWeightSemibold, White(on ? 0.9 : 0.6));
    icon.frame = NSMakeRect(9, 4, 16, 16);
    [c addSubview:icon];
    x = 28;
  }
  NSTextField* l = TsubasaLabel(title, TsubasaFont(12, NSFontWeightSemibold), White(on ? 0.95 : 0.62));
  l.lineBreakMode = NSLineBreakByTruncatingMiddle;
  const CGFloat lw = std::min<CGFloat>(180, TsubasaTextWidth(l));
  l.frame = NSMakeRect(x, (24 - l.intrinsicContentSize.height) / 2, lw, l.intrinsicContentSize.height);
  [c addSubview:l];
  c.frameSize = NSMakeSize(x + lw + 10, 24);
  c.toolTip = title;
  c.action = ^(TsubasaControl*) {
    act();
  };
  return c;
}

// The bar: Recent and the places; in a folder, Recent then its path (the start dropped, "…",
// when it doesn't fit).
- (void)layoutCrumbs {
  for (NSView* v in [_crumbs.subviews copy]) [v removeFromSuperview];
  const CGFloat W = _crumbs.frame.size.width;
  __weak TsubasaFilePicker* weak = self;
  NSURL* shown = _typedDir ?: _dir;
  NSMutableArray<NSView*>* views = [NSMutableArray array];
  [views addObject:[self chip:@"Recent" symbol:@"clock" on:!shown action:^{
           [weak goTo:nil];
         }]];
  if (!shown) {
    for (NSArray* p in [self places]) {
      NSURL* u = p[2];
      [views addObject:[self chip:p[0] symbol:p[1] on:NO action:^{
               [weak goTo:u];
             }]];
    }
  } else {
    // The path, from its disk (or its place: iCloud Drive, not ~/Library/Mobile Documents).
    NSMutableArray<NSURL*>* path = [NSMutableArray array];
    NSMutableSet<NSString*>* placeSet = [NSMutableSet set];
    for (NSArray* p in [self places]) [placeSet addObject:[p[2] URLByStandardizingPath].path];
    for (NSURL* u = shown.URLByStandardizingPath;; u = u.URLByDeletingLastPathComponent) {
      [path insertObject:u atIndex:0];
      // Stop at iCloud Drive or a disk: what's above them isn't somewhere people go.
      const BOOL place = [placeSet containsObject:u.path] && ![u.path isEqualToString:NSHomeDirectory()];
      if (place || [u.path isEqualToString:@"/"] || path.count > 40) break;
    }
    for (NSURL* u in path) {
      const BOOL last = u == path.lastObject;
      [views addObject:[self chip:[self nameOf:u] symbol:nil on:last action:^{
               [weak goTo:u];
             }]];
    }
  }
  // Right to left: whatever fits; Recent always.
  const CGFloat gap = 4, chevron = 12;
  const BOOL crumbs = shown != nil;
  CGFloat need = 0;
  for (NSView* v in views) need += v.frame.size.width + (crumbs ? chevron : gap);
  NSUInteger first = 1;
  while (need > W - 30 && first < views.count - 1) {
    need -= views[first].frame.size.width + (crumbs ? chevron : gap);
    ++first;
  }
  CGFloat x = 0;
  for (NSUInteger i = 0; i < views.count; ++i) {
    if (i > 0 && i < first) continue;
    NSView* v = views[i];
    v.frameOrigin = NSMakePoint(x, (kCrumbH - 24) / 2);
    [_crumbs addSubview:v];
    x += v.frame.size.width;
    if (i + 1 < views.count) {
      if (crumbs) {
        NSString* sep = (i == 0 && first > 1) ? @"ellipsis" : @"chevron.right";
        NSImageView* c = TsubasaSymbolView(sep, 8, NSFontWeightBold, White(0.3));
        c.frame = NSMakeRect(x, (kCrumbH - 12) / 2, chevron, 12);
        [_crumbs addSubview:c];
        x += chevron;
      } else {
        x += gap;
      }
    }
  }
}

- (TsubasaControl*)footerButton:(NSString*)symbol title:(NSString*)title keys:(NSString*)keys primary:(BOOL)primary action:(void (^)(void))act {
  TsubasaControl* c = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  c.cornerRadius = 15;
  c.pressScale = 0.95;
  TsubasaLook look;
  memset(&look, 0, sizeof(look));
  look.accent = TsubasaRgb{0.36f, 0.51f, 1.0f};
  c.fill = primary ? TsubasaColor(look.accent, 0.9) : White(0.08);
  c.hoverFill = primary ? TsubasaColor(look.accent, 1) : White(0.15);
  NSImageView* icon = TsubasaSymbolView(symbol, 12, NSFontWeightSemibold, White(0.95));
  NSTextField* l = TsubasaLabel(title, TsubasaFont(12.5, NSFontWeightSemibold), White(0.95));
  [c addSubview:icon];
  [c addSubview:l];
  NSView* caps = TsubasaKeycaps(keys, look, 17);
  caps.alphaValue = primary ? 0.95 : 0.8;
  [c addSubview:caps];
  c.action = ^(TsubasaControl*) {
    act();
  };
  [self sizeButton:c];
  return c;
}

- (void)sizeButton:(TsubasaControl*)c {
  NSImageView* icon = c.subviews[0];
  NSTextField* l = c.subviews[1];
  NSView* caps = c.subviews[2];
  const CGFloat lw = TsubasaTextWidth(l), lh = l.intrinsicContentSize.height;
  icon.frame = NSMakeRect(11, 7, 16, 16);
  l.frame = NSMakeRect(32, (30 - lh) / 2, lw, lh);
  caps.frameOrigin = NSMakePoint(32 + lw + 7, 6.5);
  c.frameSize = NSMakeSize(NSMaxX(caps.frame) + 8, 30);
}

// --- Showing ---

- (void)pickWithExtensions:(NSArray<NSString*>*)extensions
                  multiple:(BOOL)multiple
                     title:(NSString*)title
                      done:(void (^)(NSArray<NSURL*>* _Nullable files, BOOL useSystem))done {
  // A page asking again while one is open: the old one is cancelled.
  if (_shown) [self finish:nil system:NO];
  [self build];
  NSMutableSet* exts = [NSMutableSet set];
  for (NSString* e in extensions) {
    NSString* x = [e.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@". *"]];
    if (x.length) [exts addObject:x];
  }
  _extensions = exts;
  _multiple = multiple;
  _done = [done copy];
  [_checked removeAllObjects];
  _sel = 0;
  _items = @[];
  _dir = nil;
  _typedDir = nil;
  _dirItems = nil;
  _places = nil;
  _field.stringValue = @"";
  _field.placeholderString = title.length ? title : (multiple ? @"Choose files" : @"Choose a file");
  _kinds.stringValue = [self kindsText];
  _shown = YES;
  NSView* root = _root;
  for (NSView* v in @[ _blur, _scrim, _panel ]) {
    [v removeFromSuperview];
    [root addSubview:v];
  }
  [self gatherLikely];
  [self layoutIn:root.bounds];
  [self layoutCrumbs];
  CALayer* layer = _panel.layer;
  CASpringAnimation* t = [CASpringAnimation animationWithKeyPath:@"transform"];
  t.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(layer.bounds.size, 0.975, -8)];
  t.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  t.stiffness = 420;
  t.damping = 34;
  t.duration = t.settlingDuration;
  [layer addAnimation:t forKey:@"appear"];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.22;
    self->_panel.animator.alphaValue = 1;
    self->_scrim.animator.alphaValue = 1;
    self->_blur.animator.alphaValue = 1;
  }];
  [_field.window makeFirstResponder:_field];
  // Tests (TSUBASA_TEST_PICK_FIRST): what it was asked for, then the first file is opened.
  if (getenv("TSUBASA_TEST_PICK_FIRST")) {
    NSLog(@"tsubasa picker: asked for %@ (%@), %lu likely", [self kindsText], multiple ? @"several" : @"one",
          static_cast<unsigned long>(_items.count));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      [self openChosen];
    });
  }
}

- (NSString*)kindsText {
  if (!_extensions.count) return _multiple ? @"Any files" : @"Any file";
  NSArray* sorted = [_extensions.allObjects sortedArrayUsingSelector:@selector(compare:)];
  NSMutableArray* shown = [NSMutableArray array];
  for (NSString* e in sorted) {
    if (shown.count == 5) {
      [shown addObject:@"…"];
      break;
    }
    [shown addObject:[@"." stringByAppendingString:e]];
  }
  return [shown componentsJoinedByString:@" "];
}

- (void)cancel {
  [self finish:nil system:NO];
}

- (void)useSystem {
  [self finish:nil system:YES];
}

// Closes and answers the page: files, nothing (cancelled), or the system's panel.
- (void)finish:(NSArray<NSURL*>*)files system:(BOOL)system {
  if (!_shown) return;
  _shown = NO;
  [_query stopQuery];
  _query = nil;
  [_recents stopQuery];
  _recents = nil;
  void (^done)(NSArray<NSURL*>*, BOOL) = _done;
  _done = nil;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.16;
        self->_panel.animator.alphaValue = 0;
        self->_scrim.animator.alphaValue = 0;
        self->_blur.animator.alphaValue = 0;
      }
      completionHandler:^{
        if (self->_shown) return;
        for (NSView* v in @[ self->_blur, self->_scrim, self->_panel ]) [v removeFromSuperview];
      }];
  [_host focusPageBeforeKey];
  if (done) done(files, system);
}

- (void)openChosen {
  // A folder: into it (unless files are already checked in a multiple pick).
  if (!(_multiple && _checked.count) && [self enterSelected]) return;
  NSMutableArray<NSURL*>* files = [NSMutableArray array];
  if (_multiple && _checked.count) {
    // In the list's order.
    for (TsubasaFileItem* it in _items) {
      if ([_checked containsObject:it.url]) [files addObject:it.url];
    }
  } else if (_sel < _items.count) {
    [files addObject:_items[_sel].url];
  }
  if (!files.count) {
    NSBeep();
    return;
  }
  [self finish:files system:NO];
}

// --- What's listed ---

- (BOOL)accepts:(NSURL*)url {
  NSNumber* dir = nil;
  [url getResourceValue:&dir forKey:NSURLIsDirectoryKey error:nil];
  if (dir.boolValue) {
    // A package (an app, a bundle) is one file; a plain folder isn't.
    NSNumber* package = nil;
    [url getResourceValue:&package forKey:NSURLIsPackageKey error:nil];
    if (!package.boolValue) return NO;
  }
  if ([url.lastPathComponent hasPrefix:@"."]) return NO;
  return !_extensions.count || [_extensions containsObject:url.pathExtension.lowercaseString];
}

// The newest files of a folder (by when they were added or changed).
- (NSArray<TsubasaFileItem*>*)newestIn:(NSURL*)folder group:(NSString*)group limit:(NSUInteger)limit {
  NSArray<NSURL*>* all = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder
                                                     includingPropertiesForKeys:@[ NSURLContentModificationDateKey, NSURLAddedToDirectoryDateKey, NSURLIsDirectoryKey ]
                                                                        options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                          error:nil];
  NSMutableArray<TsubasaFileItem*>* items = [NSMutableArray array];
  for (NSURL* u in all) {
    if (![self accepts:u]) continue;
    NSDate *added = nil, *changed = nil;
    [u getResourceValue:&added forKey:NSURLAddedToDirectoryDateKey error:nil];
    [u getResourceValue:&changed forKey:NSURLContentModificationDateKey error:nil];
    TsubasaFileItem* it = [[TsubasaFileItem alloc] init];
    it.url = u;
    it.group = group;
    // When it last changed (a download's is when it finished); when it was put here otherwise.
    it.date = changed ?: added;
    [items addObject:it];
  }
  [items sortUsingComparator:^NSComparisonResult(TsubasaFileItem* a, TsubasaFileItem* b) {
    return [b.date compare:a.date];
  }];
  return items.count > limit ? [items subarrayWithRange:NSMakeRange(0, limit)] : items;
}

// TSUBASA_FILES_DIR (tests): that folder stands in for Downloads and Desktop, and Spotlight is off.
- (NSString*)testDir {
  const char* d = getenv("TSUBASA_FILES_DIR");
  return d ? @(d) : nil;
}

- (void)gatherLikely {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSMutableArray<TsubasaFileItem*>* likely = [NSMutableArray array];
  if (NSString* test = [self testDir]) {
    [likely addObjectsFromArray:[self newestIn:[NSURL fileURLWithPath:test] group:@"Downloads" limit:30]];
  } else {
    NSURL* downloads = [fm URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL* desktop = [fm URLsForDirectory:NSDesktopDirectory inDomains:NSUserDomainMask].firstObject;
    if (downloads) [likely addObjectsFromArray:[self newestIn:downloads group:@"Downloads" limit:12]];
    if (desktop) [likely addObjectsFromArray:[self newestIn:desktop group:@"Desktop" limit:8]];
    // Recently used anywhere in the home folder (Spotlight), added when it answers.
    _recents = [[NSMetadataQuery alloc] init];
    _recents.searchScopes = @[ NSMetadataQueryUserHomeScope ];
    _recents.predicate = [NSPredicate predicateWithFormat:@"kMDItemLastUsedDate >= %@ AND kMDItemContentTypeTree != 'public.folder'",
                                                          [NSDate dateWithTimeIntervalSinceNow:-30 * 86400]];
    _recents.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:(NSString*)kMDItemLastUsedDate ascending:NO] ];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(recentsGathered:)
                                               name:NSMetadataQueryDidFinishGatheringNotification
                                             object:_recents];
    [_recents startQuery];
  }
  _likely = likely;
  [self showItems:likely];
}

- (void)recentsGathered:(NSNotification*)note {
  NSMetadataQuery* q = note.object;
  [NSNotificationCenter.defaultCenter removeObserver:self name:NSMetadataQueryDidFinishGatheringNotification object:q];
  if (q != _recents) return;
  [q disableUpdates];
  NSMutableSet<NSURL*>* have = [NSMutableSet set];
  for (TsubasaFileItem* it in _likely) [have addObject:it.url.URLByStandardizingPath];
  NSMutableArray<TsubasaFileItem*>* recent = [NSMutableArray array];
  for (NSUInteger i = 0; i < q.resultCount && recent.count < 20; ++i) {
    NSMetadataItem* m = [q resultAtIndex:i];
    NSString* path = [m valueForAttribute:(NSString*)kMDItemPath];
    if (!path) continue;
    NSURL* u = [NSURL fileURLWithPath:path].URLByStandardizingPath;
    if ([have containsObject:u] || [path containsString:@"/Library/"] || ![self accepts:u]) continue;
    TsubasaFileItem* it = [[TsubasaFileItem alloc] init];
    it.url = u;
    it.group = @"Recently used";
    it.date = [m valueForAttribute:(NSString*)kMDItemLastUsedDate];
    [recent addObject:it];
  }
  [q stopQuery];
  _recents = nil;
  _likely = [_likely arrayByAddingObjectsFromArray:recent];
  if (!_field.stringValue.length && !_dir) [self showItems:_likely];
}

- (void)controlTextDidChange:(NSNotification*)note {
  NSString* text = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  [_query stopQuery];
  _query = nil;
  // A path: its folder's items that start with what follows the last slash.
  if ([text hasPrefix:@"/"] || [text hasPrefix:@"~"]) {
    NSString* full = text.stringByExpandingTildeInPath;
    const BOOL slash = [text hasSuffix:@"/"];
    NSString* folder = slash ? full : full.stringByDeletingLastPathComponent;
    NSString* rest = slash ? @"" : full.lastPathComponent;
    BOOL isDir = NO;
    if ([NSFileManager.defaultManager fileExistsAtPath:folder isDirectory:&isDir] && isDir) {
      NSURL* dir = [NSURL fileURLWithPath:folder isDirectory:YES];
      NSMutableArray<TsubasaFileItem*>* now = [NSMutableArray array];
      for (TsubasaFileItem* it in [self itemsIn:dir]) {
        if (!rest.length || [it.url.lastPathComponent rangeOfString:rest options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
          [now addObject:it];
        }
      }
      _typedDir = dir;
      [self showItems:now];
      [self layoutCrumbs];
      return;
    }
  }
  if (_typedDir) {
    _typedDir = nil;
    [self layoutCrumbs];
  }
  NSArray<TsubasaFileItem*>* base = _dir ? _dirItems : _likely;
  if (!text.length) {
    [self showItems:base];
    return;
  }
  // At once: the listed files that match; then Spotlight's answers below them (in this folder
  // and those inside it, when in one).
  NSMutableArray<TsubasaFileItem*>* now = [NSMutableArray array];
  for (TsubasaFileItem* it in base) {
    if ([it.url.lastPathComponent rangeOfString:text options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) {
      [now addObject:it];
    }
  }
  [self showItems:now];
  if ([self testDir]) return;
  _query = [[NSMetadataQuery alloc] init];
  _query.searchScopes = @[ _dir ?: (id)NSMetadataQueryUserHomeScope ];
  _query.predicate = [NSPredicate predicateWithFormat:@"kMDItemDisplayName LIKE[cd] %@", [NSString stringWithFormat:@"*%@*", text]];
  _query.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:(NSString*)kMDItemLastUsedDate ascending:NO] ];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(searchGathered:)
                                             name:NSMetadataQueryDidFinishGatheringNotification
                                           object:_query];
  [_query startQuery];
}

- (void)searchGathered:(NSNotification*)note {
  NSMetadataQuery* q = note.object;
  [NSNotificationCenter.defaultCenter removeObserver:self name:NSMetadataQueryDidFinishGatheringNotification object:q];
  if (q != _query) return;
  [q disableUpdates];
  NSMutableArray<TsubasaFileItem*>* items = [_items mutableCopy];
  NSMutableSet<NSURL*>* have = [NSMutableSet set];
  for (TsubasaFileItem* it in items) [have addObject:it.url.URLByStandardizingPath];
  for (NSUInteger i = 0; i < q.resultCount && items.count < 60; ++i) {
    NSMetadataItem* m = [q resultAtIndex:i];
    NSString* path = [m valueForAttribute:(NSString*)kMDItemPath];
    if (!path || [path containsString:@"/Library/"]) continue;
    NSURL* u = [NSURL fileURLWithPath:path].URLByStandardizingPath;
    if ([have containsObject:u] || ![self accepts:u]) continue;
    [have addObject:u];
    TsubasaFileItem* it = [[TsubasaFileItem alloc] init];
    it.url = u;
    it.group = _dir ? [NSString stringWithFormat:@"Inside %@", [self nameOf:_dir]] : @"Spotlight";
    it.date = [m valueForAttribute:(NSString*)kMDItemLastUsedDate] ?: [m valueForAttribute:(NSString*)kMDItemContentModificationDate];
    [items addObject:it];
  }
  [q stopQuery];
  _query = nil;
  [self showItems:items];
}

// --- The list ---

- (void)showItems:(NSArray<TsubasaFileItem*>*)items {
  NSURL* was = _sel < _items.count ? _items[_sel].url : nil;
  _items = items;
  _sel = 0;
  for (NSUInteger i = 0; was && i < items.count; ++i) {
    if ([items[i].url isEqual:was]) _sel = i;
  }
  for (NSTextField* l in _groupLabels) [l removeFromSuperview];
  [_groupLabels removeAllObjects];
  __weak TsubasaFilePicker* weak = self;
  while (_rows.count < items.count) {
    TsubasaFileRow* row = [[TsubasaFileRow alloc] initWithFrame:NSZeroRect];
    row.index = _rows.count;
    row.onHover = ^(TsubasaControl* c, BOOL hovered) {
      if (hovered) [weak select:static_cast<TsubasaFileRow*>(c).index];
    };
    row.action = ^(TsubasaControl* c) {
      TsubasaFilePicker* me = weak;
      if (!me) return;
      const NSUInteger i = static_cast<TsubasaFileRow*>(c).index;
      [me select:i];
      const BOOL folder = i < me->_items.count && me->_items[i].folder;
      if (folder) {
        if (NSApp.currentEvent.clickCount >= 2) [me enterSelected];
      } else if (me->_multiple) {
        [me toggle:i];
      } else if (NSApp.currentEvent.clickCount >= 2) {
        [me openChosen];
      }
    };
    [_list addSubview:row];
    [_rows addObject:row];
  }
  CGFloat y = 6;
  NSString* group = nil;
  const CGFloat w = _scroll.contentView.bounds.size.width;
  for (NSUInteger i = 0; i < _rows.count; ++i) {
    TsubasaFileRow* row = _rows[i];
    row.hidden = i >= items.count;
    if (row.hidden) continue;
    TsubasaFileItem* it = items[i];
    if (![it.group isEqualToString:group]) {
      group = it.group;
      NSTextField* g = TsubasaLabel(group, TsubasaFont(12, NSFontWeightSemibold), White(0.42));
      g.frame = NSMakeRect(18, y + 8, w - 36, 16);
      [_list addSubview:g];
      [_groupLabels addObject:g];
      y += kGroupH;
    }
    row.icon.image = [NSWorkspace.sharedWorkspace iconForFile:it.url.path];
    row.name.stringValue = it.folder ? [self nameOf:it.url] : it.url.lastPathComponent;
    NSString* folder = it.url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath;
    // When first; the folder only where the group (or the bar) doesn't say it.
    const BOOL named = [it.group isEqualToString:@"Downloads"] || [it.group isEqualToString:@"Desktop"] ||
                       [it.group isEqualToString:@"Files"] || it.folder;
    NSString* when = When(it.date);
    row.sub.stringValue = it.folder ? (when.length ? [NSString stringWithFormat:@"Folder · %@", when] : @"Folder")
                          : named   ? when
                          : when.length ? [NSString stringWithFormat:@"%@ · %@", when, folder]
                                        : folder;
    row.check.hidden = !_multiple || it.folder;
    [self updateCheck:i];
    row.frame = NSMakeRect(8, y, w - 16, kRowH);
    y += kRowH;
  }
  _empty.hidden = items.count > 0;
  _empty.stringValue = _field.stringValue.length ? @"Nothing found. ⌘↵ opens the system picker."
                       : _dir                    ? @"Nothing here the page can take."
                                                 : @"No files here yet. ⌘↵ opens the system picker.";
  _empty.frame = NSMakeRect(0, 60, w, 20);
  _list.frame = NSMakeRect(0, 0, w, std::max<CGFloat>(y + 6, _scroll.contentView.bounds.size.height));
  [self placeSelection:NO];
  [self updatePreview];
  [self updateOpen];
}

- (void)updateCheck:(NSUInteger)i {
  if (i >= _rows.count || i >= _items.count) return;
  const BOOL on = [_checked containsObject:_items[i].url];
  _rows[i].check.image = TsubasaSymbol(on ? @"checkmark.circle.fill" : @"circle", 16, NSFontWeightMedium);
  _rows[i].check.contentTintColor = on ? [NSColor colorWithRed:0.36 green:0.51 blue:1 alpha:1] : White(0.35);
}

- (void)toggle:(NSUInteger)i {
  if (!_multiple || i >= _items.count || _items[i].folder) return;
  NSURL* u = _items[i].url;
  if ([_checked containsObject:u]) {
    [_checked removeObject:u];
  } else {
    [_checked addObject:u];
  }
  [self updateCheck:i];
  [self updateOpen];
}

- (void)updateOpen {
  _openLabel.stringValue = _multiple && _checked.count > 1 ? [NSString stringWithFormat:@"Open %lu", static_cast<unsigned long>(_checked.count)] : @"Open";
  [self sizeButton:_openButton];
  _openButton.enabled = _items.count > 0 || _checked.count > 0;
  _openButton.alphaValue = _openButton.enabled ? 1 : 0.5;
  [self layoutFooter];
}

- (void)select:(NSUInteger)i {
  if (i >= _items.count || i == _sel) return;
  _sel = i;
  [self placeSelection:YES];
  [self updatePreview];
}

- (void)placeSelection:(BOOL)animated {
  if (_sel >= _items.count) {
    _selection.hidden = YES;
    return;
  }
  _selection.hidden = NO;
  const NSRect to = _rows[_sel].frame;
  if (!animated) {
    _selection.frame = to;
  } else {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.16;
      ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1];
      ctx.allowsImplicitAnimation = YES;
      self->_selection.animator.frame = to;
    }];
  }
  [_list scrollRectToVisible:NSInsetRect(to, 0, -6)];
}

// The selected file: a Quick Look picture, its name, kind, size and date.
- (void)updatePreview {
  const NSUInteger token = ++_thumbToken;
  if (_sel >= _items.count) {
    _thumb.image = nil;
    _previewName.stringValue = @"";
    _previewInfo.stringValue = @"";
    return;
  }
  NSURL* url = _items[_sel].url;
  _thumb.image = [NSWorkspace.sharedWorkspace iconForFile:url.path];
  _previewName.stringValue = url.lastPathComponent;
  NSMutableArray* info = [NSMutableArray array];
  UTType* type = nil;
  [url getResourceValue:&type forKey:NSURLContentTypeKey error:nil];
  if (type.localizedDescription) [info addObject:type.localizedDescription];
  NSNumber* size = nil;
  [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
  if (size) [info addObject:[NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile]];
  if (_items[_sel].date) [info addObject:When(_items[_sel].date)];
  [info addObject:url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath];
  _previewInfo.stringValue = [info componentsJoinedByString:@"\n"];
  [self layoutPreview];
  const CGFloat scale = _root.window.backingScaleFactor ?: 2;
  QLThumbnailGenerationRequest* req =
      [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:url
                                                        size:CGSizeMake(kPreviewW - 32, 200)
                                                       scale:scale
                                        representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
  __weak TsubasaFilePicker* weak = self;
  [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:req
                                                          completionHandler:^(QLThumbnailRepresentation* rep, NSError*) {
                                                            NSImage* image = rep.NSImage;
                                                            if (!image) return;
                                                            dispatch_async(dispatch_get_main_queue(), ^{
                                                              TsubasaFilePicker* me = weak;
                                                              if (me && me->_thumbToken == token) me->_thumb.image = image;
                                                            });
                                                          }];
}

// --- Keys (the field's) ---

// ↑ ↓ move; ↵ opens (⌘↵: the system picker); ⇥ checks a file in a multiple pick; esc cancels.
- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)sel {
  if (sel == @selector(moveDown:) || sel == @selector(moveUp:)) {
    if (_items.count) [self select:(_sel + (sel == @selector(moveDown:) ? 1 : _items.count - 1)) % _items.count];
    return YES;
  }
  if (sel == @selector(insertNewline:) || sel == @selector(insertNewlineIgnoringFieldEditor:)) {
    if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagCommand) {
      [self finish:nil system:YES];
    } else {
      [self openChosen];
    }
    return YES;
  }
  if (sel == @selector(insertTab:) && _multiple) {
    [self toggle:_sel];
    return YES;
  }
  // Folders: → or ⌘↓ in, ← or ⌫ (an empty field) or ⌘↑ out.
  const BOOL empty = !_field.stringValue.length;
  if ((sel == @selector(moveRight:) && empty) || sel == @selector(moveToEndOfDocument:)) {
    if ([self enterSelected] || sel == @selector(moveToEndOfDocument:)) return YES;
  }
  if (((sel == @selector(moveLeft:) || sel == @selector(deleteBackward:)) && empty && _dir) || sel == @selector(moveToBeginningOfDocument:)) {
    [self goUp];
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    [self finish:nil system:NO];
    return YES;
  }
  return NO;
}

- (BOOL)containsView:(NSView*)view {
  return _shown && view && ([view isDescendantOf:_panel] || view == _scrim);
}

// --- Layout ---

- (void)layoutIn:(NSRect)bounds {
  if (!_shown) return;
  const CGFloat W = bounds.size.width, H = bounds.size.height;
  _blur.frame = bounds;
  _scrim.frame = bounds;
  const CGFloat pw = std::min<CGFloat>(W - 24, 860);
  const CGFloat top = std::min<CGFloat>(H * 0.13, 116);
  const CGFloat ph = std::min<CGFloat>(H - top - 24, 540);
  const NSRect frame = NSMakeRect(round((W - pw) / 2), top, pw, ph);
  if (!NSEqualRects(_panel.frame, frame)) _panel.frame = frame;
  const CGFloat w = frame.size.width, h = frame.size.height;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _shade.frame = CGRectMake(0, 0, w, h);
  [CATransaction commit];
  _glass.frame = NSMakeRect(22, (kInputH - 24) / 2, 24, 24);
  const CGFloat kw = std::min<CGFloat>(220, TsubasaTextWidth(_kinds));
  _kinds.frame = NSMakeRect(w - 24 - kw, (kInputH - 16) / 2, kw, 16);
  const CGFloat fh = _field.intrinsicContentSize.height;
  _field.frame = NSMakeRect(56, (kInputH - fh) / 2, NSMinX(_kinds.frame) - 12 - 56, fh);
  _crumbs.frame = NSMakeRect(14, kInputH - 6, w - 28, kCrumbH);
  [self layoutCrumbs];
  const CGFloat bodyY = kInputH + kCrumbH - 4, bodyH = h - bodyY - kFooterH;
  _scroll.frame = NSMakeRect(8, bodyY, w - kPreviewW - 24, bodyH);
  _preview.frame = NSMakeRect(w - kPreviewW - 12, bodyY + 6, kPreviewW, bodyH - 6);
  _footer.frame = NSMakeRect(0, h - kFooterH, w, kFooterH);
  [self layoutPreview];
  [self layoutFooter];
  [self showItems:_items];
}

- (void)layoutPreview {
  const CGFloat W = kPreviewW - 32;
  const CGFloat th = std::clamp<CGFloat>(_preview.frame.size.height - 170, 80, 200);
  _thumb.frame = NSMakeRect(16, 16, W, th);
  _previewName.preferredMaxLayoutWidth = W;
  const CGFloat nh = std::min<CGFloat>(60, _previewName.intrinsicContentSize.height);
  _previewName.frame = NSMakeRect(16, 16 + th + 14, W, nh);
  _previewInfo.preferredMaxLayoutWidth = W;
  _previewInfo.frame = NSMakeRect(16, NSMaxY(_previewName.frame) + 6, W, std::min<CGFloat>(96, _previewInfo.intrinsicContentSize.height));
}

- (void)layoutFooter {
  const CGFloat w = _footer.frame.size.width;
  _systemButton.frameOrigin = NSMakePoint(16, (kFooterH - 30) / 2 - 4);
  _openButton.frameOrigin = NSMakePoint(w - 16 - _openButton.frame.size.width, (kFooterH - 30) / 2 - 4);
}

@end
