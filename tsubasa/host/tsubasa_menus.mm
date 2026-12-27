// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Native right-click menus: a page's (from its dock item or its grip) and the
// tab bar's.

#import "tsubasa_views.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <vector>

// A menu item that runs a block (kept alive by the item).
@interface TsubasaMenuAction : NSObject
@property(copy) void (^block)(void);
- (void)fire:(id)sender;
@end

@implementation TsubasaMenuAction
- (void)fire:(id)sender {
  if (self.block) self.block();
}
@end

namespace {

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

NSMenuItem* Item(NSString* title, NSString* symbol, void (^block)(void)) {
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:@selector(fire:) keyEquivalent:@""];
  TsubasaMenuAction* a = [[TsubasaMenuAction alloc] init];
  a.block = block;
  item.target = a;
  item.representedObject = a;  // keeps the target alive
  if (symbol) item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  return item;
}

}  // namespace

void TsubasaOpenPasswordsApp(void) {
  NSURL* app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.Passwords"];
  if (app) [NSWorkspace.sharedWorkspace openApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
}

// --- Folders ---

// The folder's name now (the current space's folders), or nil.
static NSString* FolderName(TsubasaCore* core, TsubasaId folder) {
  TsubasaFoldInfo folds[64];
  const uint32_t n = tsubasa_core_folds(core, folds, 64);
  for (uint32_t i = 0; i < n; ++i) {
    if (folds[i].id == folder) return Str(folds[i].name);
  }
  return nil;
}

// A popover's field that hands the keyboard back when it goes (a field editor left as Chrome
// window's first responder breaks saving its state).
@interface TsubasaNameField : NSView <NSTextFieldDelegate>
@property(readonly) NSTextField* field;
@property(copy) void (^onDone)(NSString* _Nullable name);  // nil: cancelled
@end

@implementation TsubasaNameField
- (instancetype)initWithName:(NSString*)name prompt:(NSString*)prompt {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 260, 76)])) return nil;
  NSTextField* title = TsubasaLabel(prompt, TsubasaFont(12, NSFontWeightSemibold), NSColor.secondaryLabelColor);
  title.frame = NSMakeRect(14, 50, 232, 16);
  [self addSubview:title];
  _field = [[NSTextField alloc] initWithFrame:NSMakeRect(14, 14, 232, 26)];
  _field.stringValue = name ?: @"";
  _field.font = TsubasaFont(14, NSFontWeightMedium);
  _field.bezelStyle = NSTextFieldRoundedBezel;
  _field.delegate = self;
  [self addSubview:_field];
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window) {
    [self.window makeFirstResponder:_field];
    [_field.currentEditor selectAll:nil];
  }
}
- (void)viewWillMoveToWindow:(NSWindow*)window {
  for (NSWindow* w : {self.window, self.window.parentWindow}) {
    NSResponder* r = w.firstResponder;
    if (r == _field || (_field.currentEditor && r == _field.currentEditor)) [w makeFirstResponder:nil];
  }
  [super viewWillMoveToWindow:window];
}
- (BOOL)control:(NSControl*)control textView:(NSTextView*)tv doCommandBySelector:(SEL)sel {
  if (sel == @selector(insertNewline:)) {
    if (self.onDone) self.onDone(_field.stringValue);
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    if (self.onDone) self.onDone(nil);
    return YES;
  }
  return NO;
}
@end

void TsubasaRenameFolder(id<TsubasaViewsHost> host, TsubasaId folder, NSView* _Nullable anchor) {
  NSString* name = FolderName(host.core, folder);
  if (!name) return;
  __weak id<TsubasaViewsHost> weak = host;
  if (anchor.window) {
    // A popover by the folder's label: type, ↵.
    NSPopover* popover = [[NSPopover alloc] init];
    popover.behavior = NSPopoverBehaviorTransient;
    TsubasaNameField* v = [[TsubasaNameField alloc] initWithName:name prompt:@"Folder name"];
    __weak NSPopover* weakPopover = popover;
    v.onDone = ^(NSString* n) {
      if (n.length) {
        tsubasa_core_folder_rename(weak.core, folder, n.UTF8String);
        [weak wake];
      }
      [weakPopover close];
    };
    NSViewController* vc = [[NSViewController alloc] init];
    vc.view = v;
    popover.contentViewController = vc;
    [popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSRectEdgeMaxY];
    return;
  }
  // No label to point at (a menu): a sheet on the window.
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Name this folder";
  alert.informativeText = @"Its pages stay together on the strip and in the tab bar.";
  [alert addButtonWithTitle:@"Save"];
  [alert addButtonWithTitle:@"Cancel"];
  NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  field.stringValue = name;
  alert.accessoryView = field;
  alert.window.initialFirstResponder = field;
  NSWindow* window = host.window;
  void (^done)(NSModalResponse) = ^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn && field.stringValue.length) {
      tsubasa_core_folder_rename(weak.core, folder, field.stringValue.UTF8String);
    }
    [weak wake];
    [weak focusPageBeforeKey];
  };
  if (window) {
    [alert beginSheetModalForWindow:window completionHandler:done];
    [field selectText:nil];
  } else {
    done([alert runModal]);
  }
}

NSMenu* TsubasaFolderMenu(id<TsubasaViewsHost> host, TsubasaId folder, NSView* _Nullable anchor) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  __weak id<TsubasaViewsHost> weak = host;
  __weak NSView* weakAnchor = anchor;
  [menu addItem:Item(@"Rename Folder…", @"pencil", ^{
          dispatch_async(dispatch_get_main_queue(), ^{
            if (id<TsubasaViewsHost> h = weak) TsubasaRenameFolder(h, folder, weakAnchor);
          });
        })];
  [menu addItem:Item(@"Fold or Open", @"rectangle.compress.vertical", ^{
          tsubasa_core_toggle_folder(weak.core, folder);
          [weak wake];
        })];
  // Colour: the folder colours, each with its swatch as this space's mode shows it.
  TsubasaFolderColour colours[16];
  const uint32_t n = host.core ? tsubasa_core_folder_colours(host.core, folder, colours, 16) : 0;
  if (n) {
    NSMenu* sub = [[NSMenu alloc] initWithTitle:@"Colour"];
    for (uint32_t i = 0; i < n; i++) {
      const float hue = colours[i].hue;
      NSMenuItem* item = Item(@(colours[i].name), nil, ^{
        tsubasa_core_folder_set_hue(weak.core, folder, hue);
        [weak wake];
      });
      NSColor* c = TsubasaColor(colours[i].rgb, 1);
      item.image = [NSImage imageWithSize:NSMakeSize(12, 12)
                                  flipped:NO
                           drawingHandler:^BOOL(NSRect r) {
                             [c setFill];
                             [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 1, 1)] fill];
                             return YES;
                           }];
      item.state = colours[i].current ? NSControlStateValueOn : NSControlStateValueOff;
      [sub addItem:item];
    }
    NSMenuItem* colour = [[NSMenuItem alloc] initWithTitle:@"Colour" action:nil keyEquivalent:@""];
    colour.image = [NSImage imageWithSystemSymbolName:@"paintpalette" accessibilityDescription:nil];
    colour.submenu = sub;
    [menu addItem:colour];
  }
  return menu;
}

// --- Several pages at once (picked in the tab bar with ⌘ or ⇧) ---

void TsubasaPagesDo(id<TsubasaViewsHost> host, NSArray<NSNumber*>* tabs, int what, uint32_t space) {
  TsubasaCore* core = host.core;
  if (!core || !tabs.count) return;
  switch (what) {
    case 0: {  // into a new folder, in strip order, where the first one is
      const TsubasaTab first = tabs.firstObject.unsignedLongLongValue;
      tsubasa_core_page_do(core, first, 1);
      std::vector<TsubasaPageInfo> pages(512);
      pages.resize(tsubasa_core_pages(core, 1, pages.data(), 512));
      TsubasaId folder = 0;
      for (const TsubasaPageInfo& p : pages) {
        if (p.id == first) folder = p.folder;
      }
      if (!folder) break;
      TsubasaTab after = first;
      for (NSNumber* t in tabs) {
        if (t.unsignedLongLongValue == first) continue;
        tsubasa_core_folder_add(core, folder, t.unsignedLongLongValue);
        after = t.unsignedLongLongValue;
      }
      (void)after;
      break;
    }
    case 1:
      for (NSNumber* t in tabs) tsubasa_core_sleep(core, t.unsignedLongLongValue);
      break;
    case 2:
      for (NSNumber* t in tabs) tsubasa_core_page_do(core, t.unsignedLongLongValue, 3);
      break;
    case 3:
      for (NSNumber* t in tabs) tsubasa_core_page(core, t.unsignedLongLongValue, 3);
      break;
    case 4:
      for (NSNumber* t in tabs) tsubasa_core_page_move(core, t.unsignedLongLongValue, space);
      break;
    case 5:
      for (NSNumber* t in tabs) tsubasa_core_page_do(core, t.unsignedLongLongValue, 0);
      break;
  }
  [host wake];
}

NSMenu* TsubasaSpacesMenu(id<TsubasaViewsHost> host, void (^pick)(uint32_t space)) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  std::vector<TsubasaSpaceInfo> spaces(64);
  spaces.resize(tsubasa_core_spaces(host.core, spaces.data(), 64));
  for (size_t i = 0; i < spaces.size(); ++i) {
    if (spaces[i].current) continue;
    const uint32_t si = static_cast<uint32_t>(i);
    [menu addItem:Item(Str(spaces[i].name), nil, ^{ pick(si); })];
  }
  return menu;
}

NSMenu* TsubasaPagesMenu(id<TsubasaViewsHost> host, NSArray<NSNumber*>* tabs, void (^done)(void)) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  __weak id<TsubasaViewsHost> weak = host;
  const NSUInteger n = tabs.count;
  NSString* pages = [NSString stringWithFormat:@"%lu page%@", (unsigned long)n, n == 1 ? @"" : @"s"];
  auto act = ^(int what, uint32_t space) {
    return ^{
      id<TsubasaViewsHost> h = weak;
      if (h) TsubasaPagesDo(h, tabs, what, space);
      if (done) done();
    };
  };
  [menu addItem:Item([NSString stringWithFormat:@"Put %@ in a new folder", pages], @"folder.badge.plus", act(0, 0))];
  [menu addItem:Item(@"Pin or unpin", @"pin", act(5, 0))];
  [menu addItem:Item([NSString stringWithFormat:@"Sleep %@", pages], @"moon.zzz", act(1, 0))];
  std::vector<TsubasaSpaceInfo> spaces(64);
  spaces.resize(tsubasa_core_spaces(host.core, spaces.data(), 64));
  if (spaces.size() > 1) {
    NSMenuItem* move = [[NSMenuItem alloc] initWithTitle:@"Move to space" action:nil keyEquivalent:@""];
    move.image = [NSImage imageWithSystemSymbolName:@"square.stack" accessibilityDescription:nil];
    NSMenu* sub = [[NSMenu alloc] initWithTitle:@""];
    for (size_t i = 0; i < spaces.size(); ++i) {
      if (spaces[i].current) continue;
      [sub addItem:Item(Str(spaces[i].name), nil, act(4, static_cast<uint32_t>(i)))];
    }
    move.submenu = sub;
    [menu addItem:move];
  }
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:Item([NSString stringWithFormat:@"Archive %@", pages], @"archivebox", act(2, 0))];
  [menu addItem:Item([NSString stringWithFormat:@"Close %@", pages], @"xmark", act(3, 0))];
  return menu;
}

NSMenu* TsubasaPageMenu(id<TsubasaViewsHost> host, TsubasaTab tab) {
  TsubasaCore* core = host.core;
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(core, 1, pages.data(), 256));
  const TsubasaPageInfo* page = nullptr;
  for (const TsubasaPageInfo& p : pages) {
    if (p.id == tab) page = &p;
  }
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  if (!page) return menu;
  const BOOL pinned = (page->flags & kTsubasaPagePinned) != 0;
  const BOOL asleep = (page->flags & kTsubasaPageAsleep) != 0;
  NSString* url = page->url ? @(page->url) : @"";
  const TsubasaId folder = page->folder;
  const uint32_t width = page->width;
  const uint32_t space = page->space;
  __weak id<TsubasaViewsHost> weak = host;
  auto wake = ^{
    [weak wake];
  };
  [menu addItem:Item(pinned ? @"Unpin page" : @"Pin page", pinned ? @"pin.slash" : @"pin", ^{
          tsubasa_core_page_do(weak.core, tab, 0);
          wake();
        })];
  [menu addItem:Item(@"Reload", @"arrow.clockwise", ^{
          tsubasa_core_page(weak.core, tab, 2);
          wake();
        })];
  [menu addItem:Item(@"Duplicate page", @"plus.square.on.square", ^{
          [weak duplicateTab:tab];
        })];
  [menu addItem:Item(@"Rename page…", @"character.cursor.ibeam", ^{
          [weak renameTab:tab];
        })];
  NSMenuItem* sleep = Item(@"Sleep page", @"moon.zzz", ^{
    tsubasa_core_sleep(weak.core, tab);
    wake();
  });
  sleep.enabled = !asleep;
  [menu addItem:sleep];
  [menu addItem:Item(@"Copy address", @"link", ^{
          [NSPasteboard.generalPasteboard clearContents];
          [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
        })];
  // Without the trackers sites add (⇧⌘C does this for the focused page).
  {
    const char* clean = nullptr;
    if (tsubasa_core_clean_link(host.core, url.UTF8String, &clean) > 0 && clean) {
      NSString* cleaned = @(clean);
      [menu addItem:Item(@"Copy clean link", @"checkmark.shield", ^{
              [NSPasteboard.generalPasteboard clearContents];
              [NSPasteboard.generalPasteboard setString:cleaned forType:NSPasteboardTypeString];
            })];
    }
  }
  // The page: its bookmark, Reader, printing.
  if (const int marked = [host bookmarkStateForTab:tab]; marked >= 0) {
    [menu addItem:Item(marked ? @"Remove bookmark" : @"Bookmark", marked ? @"bookmark.slash" : @"bookmark", ^{
            [weak toggleBookmarkForTab:tab];
          })];
  }
  if ([url hasPrefix:@"http"]) {
    [menu addItem:Item(@"Reader", @"doc.plaintext", ^{
            [weak toggleReaderForTab:tab];
          })];
    [menu addItem:Item(@"Print…", @"printer", ^{
            [weak printTab:tab];
          })];
  }
  // Agents: share this page with them (or stop), unless they may use every page anyway.
  {
    TsubasaSettings st;
    tsubasa_core_settings(host.core, &st);
    if (st.agent_pages != 2 && [url hasPrefix:@"http"]) {
      const BOOL shared = [host tabSharedWithAgents:tab];
      [menu addItem:Item(shared ? @"Stop letting agents use this page" : @"Let agents use this page", shared ? @"lock" : @"sparkle", ^{
              [weak shareTab:tab withAgents:!shared];
            })];
    }
  }
  // Page watches: one set up by an agent ("Tell me when …"), or stopped.
  if ([url hasPrefix:@"http"]) {
    [menu addItem:Item(@"Watch this page…", @"eye", ^{
            [weak watchTab:tab];
          })];
    for (NSDictionary* w in TsubasaWatchesOn(url)) {
      NSString* what = w[@"what"];
      if (what.length > 40) what = [[what substringToIndex:39] stringByAppendingString:@"…"];
      NSString* wid = w[@"id"];
      [menu addItem:Item([NSString stringWithFormat:@"Stop watching: %@", what], @"eye.slash", ^{
              TsubasaWatchRemove(wid);
            })];
    }
  }
  if (TsubasaCanCut(host, url)) {
    [menu addItem:Item(@"Cut out a piece…", @"scissors", ^{ TsubasaCutOut(tab, nil); })];
  }
  if (TsubasaDownloadsOn(host) && [url hasPrefix:@"http"] && !asleep) {
    [menu addItem:Item(@"Get files from this page…", @"square.and.arrow.down.on.square", ^{ [weak showPageFiles:tab]; })];
  }
  // Boosts: the person's own changes to this site (tsubasa_boosts.mm).
  if ([url hasPrefix:@"http"]) {
    NSMenuItem* boosts = [[NSMenuItem alloc] initWithTitle:@"Boosts" action:nil keyEquivalent:@""];
    boosts.image = [NSImage imageWithSystemSymbolName:@"wand.and.stars" accessibilityDescription:nil];
    boosts.submenu = TsubasaBoostsMenu(host, tab, url);
    [menu addItem:boosts];
  }
  // Translation on this Mac (Apple's Translation).
  if (TsubasaCanTranslate() && [url hasPrefix:@"http"]) {
    const BOOL translated = [host tabTranslated:tab];
    NSString* lang = [NSLocale.currentLocale localizedStringForLanguageCode:[NSLocale.preferredLanguages.firstObject componentsSeparatedByString:@"-"].firstObject ?: @"en"] ?: @"your language";
    [menu addItem:Item(translated ? @"Show original" : [NSString stringWithFormat:@"Translate to %@", lang], @"translate", ^{
            [weak translateTab:tab original:translated];
          })];
  }
  [menu addItem:NSMenuItem.separatorItem];

  // Width.
  NSMenuItem* widthItem = [[NSMenuItem alloc] initWithTitle:@"Width" action:nil keyEquivalent:@""];
  widthItem.image = [NSImage imageWithSystemSymbolName:@"arrow.left.and.right" accessibilityDescription:nil];
  NSMenu* widths = [[NSMenu alloc] initWithTitle:@"Width"];
  NSArray* names = @[ @"⅓", @"½", @"⅔", @"Full" ];
  for (uint32_t w = 0; w < 4; ++w) {
    NSMenuItem* it = Item(names[w], nil, ^{
      tsubasa_core_page_width(weak.core, tab, w);
      wake();
    });
    it.state = w == width ? NSControlStateValueOn : NSControlStateValueOff;
    [widths addItem:it];
  }
  [widths addItem:NSMenuItem.separatorItem];
  NSMenuItem* fit = Item(@"Fit the site", nil, ^{
    [weak fitTab:tab done:nil];
  });
  fit.state = width >= 20000 ? NSControlStateValueOn : NSControlStateValueOff;
  fit.toolTip = @"As wide as the site is built for. Double-click the page's edge to do the same.";
  [widths addItem:fit];
  widthItem.submenu = widths;
  [menu addItem:widthItem];

  // Move to space.
  NSMenuItem* moveItem = [[NSMenuItem alloc] initWithTitle:@"Move to space" action:nil keyEquivalent:@""];
  moveItem.image = [NSImage imageWithSystemSymbolName:@"rectangle.stack" accessibilityDescription:nil];
  NSMenu* spaces = [[NSMenu alloc] initWithTitle:@"Move to space"];
  TsubasaSpaceInfo infos[16];
  const uint32_t n = tsubasa_core_spaces(core, infos, 16);
  for (uint32_t i = 0; i < n; ++i) {
    NSMenuItem* it = Item(infos[i].name ? @(infos[i].name) : @"", nil, ^{
      tsubasa_core_page_move(weak.core, tab, i);
      wake();
    });
    it.enabled = i != space;
    it.state = i == space ? NSControlStateValueOn : NSControlStateValueOff;
    [spaces addItem:it];
  }
  [spaces addItem:NSMenuItem.separatorItem];
  [spaces addItem:Item(@"New space", @"plus", ^{
            TsubasaCore* c = weak.core;
            const uint32_t to = tsubasa_core_new_space(c, nullptr);
            tsubasa_core_page_move(c, tab, to);
            wake();
          })];
  moveItem.submenu = spaces;
  [menu addItem:moveItem];
  // Always open this site in a space (a link rule; Settings › Spaces lists them).
  NSString* site = Str(tsubasa_core_link_rule_site(core, page->url));
  if (site.length) {
    TsubasaLinkRule rules[64];
    const uint32_t nr = tsubasa_core_link_rules(core, rules, 64);
    int64_t ruled = -1;  // the space this site's rule names
    for (uint32_t r = 0; r < nr; ++r) {
      if ([Str(rules[r].pattern) isEqualToString:site]) ruled = rules[r].space;
    }
    NSMenuItem* always = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Always open %@ in", site]
                                                    action:nil
                                             keyEquivalent:@""];
    always.image = [NSImage imageWithSystemSymbolName:@"arrow.triangle.branch" accessibilityDescription:nil];
    NSMenu* where = [[NSMenu alloc] initWithTitle:@""];
    for (uint32_t i = 0; i < n; ++i) {
      NSMenuItem* it = Item(infos[i].name ? @(infos[i].name) : @"", nil, ^{
        tsubasa_core_link_rule_add(weak.core, site.UTF8String, i);
        wake();
      });
      it.state = ruled == i ? NSControlStateValueOn : NSControlStateValueOff;
      [where addItem:it];
    }
    always.submenu = where;
    [menu addItem:always];
  }
  // Along the strip (⌘⇧⌥← / →, shown as the items' keys).
  NSMenuItem* left = Item(@"Move left", @"arrow.left", ^{
    tsubasa_core_page_shift(weak.core, tab, -1);
    wake();
  });
  left.keyEquivalent = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
  left.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption;
  NSMenuItem* right = Item(@"Move right", @"arrow.right", ^{
    tsubasa_core_page_shift(weak.core, tab, 1);
    wake();
  });
  right.keyEquivalent = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
  right.keyEquivalentModifierMask = left.keyEquivalentModifierMask;
  // Only where there's room to go (the first and last of its kind can't).
  std::vector<TsubasaId> here;
  for (const TsubasaPageInfo& p : pages) {
    if (p.space == space && !(p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini))) here.push_back(p.id);
  }
  const auto at = std::find(here.begin(), here.end(), tab);
  left.enabled = at != here.begin();
  right.enabled = at != here.end() && at + 1 != here.end();
  [menu addItem:left];
  [menu addItem:right];
  [menu addItem:NSMenuItem.separatorItem];
  NSMenuItem* dev = [[NSMenuItem alloc] initWithTitle:@"Developer" action:nil keyEquivalent:@""];
  dev.image = [NSImage imageWithSystemSymbolName:@"chevron.left.forwardslash.chevron.right" accessibilityDescription:nil];
  dev.submenu = TsubasaDeveloperMenu(host, tab);
  [menu addItem:dev];
  if (folder) {
    [menu addItem:Item(@"Rename Folder…", @"pencil", ^{
            dispatch_async(dispatch_get_main_queue(), ^{
              if (id<TsubasaViewsHost> h = weak) TsubasaRenameFolder(h, folder, nil);
            });
          })];
    [menu addItem:Item(@"Take Out of Folder", @"folder.badge.minus", ^{
            tsubasa_core_page_do(weak.core, tab, 2);
            wake();
          })];
  } else if (!pinned) {
    [menu addItem:Item(@"New Folder with Page…", @"folder.badge.plus", ^{
            id<TsubasaViewsHost> h = weak;
            if (!h) return;
            tsubasa_core_page_do(h.core, tab, 1);
            wake();
            // Named straight away.
            std::vector<TsubasaPageInfo> now(256);
            now.resize(tsubasa_core_pages(h.core, 1, now.data(), 256));
            for (const TsubasaPageInfo& p : now) {
              if (p.id != tab || !p.folder) continue;
              const TsubasaId made = p.folder;
              dispatch_async(dispatch_get_main_queue(), ^{
                if (id<TsubasaViewsHost> hh = weak) TsubasaRenameFolder(hh, made, nil);
              });
            }
          })];
  }
  if (!pinned) {
    // Into one of this space's folders.
    TsubasaFoldInfo folds[64];
    const uint32_t nf = tsubasa_core_folds(core, folds, 64);
    NSMenu* into = [[NSMenu alloc] initWithTitle:@"Add to Folder"];
    for (uint32_t i = 0; i < nf; ++i) {
      if (folds[i].id == folder) continue;
      const TsubasaId fid = folds[i].id;
      NSMenuItem* item = Item(Str(folds[i].name), @"folder", ^{
        tsubasa_core_folder_add(weak.core, fid, tab);
        wake();
      });
      [into addItem:item];
    }
    if (into.numberOfItems) {
      NSMenuItem* parent = [[NSMenuItem alloc] initWithTitle:folder ? @"Move to Folder" : @"Add to Folder" action:nil keyEquivalent:@""];
      parent.image = [NSImage imageWithSystemSymbolName:@"folder.badge.plus" accessibilityDescription:nil];
      parent.submenu = into;
      [menu addItem:parent];
    }
  }
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:Item(@"Archive page", @"archivebox", ^{
          tsubasa_core_page_do(weak.core, tab, 3);
          wake();
        })];
  [menu addItem:Item(@"Close page", @"xmark", ^{
          tsubasa_core_page(weak.core, tab, 3);
          wake();
        })];
  return menu;
}

// --- Developer ---

NSColor* TsubasaDeveloperColor(void) {
  return [NSColor colorWithSRGBRed:1.0 green:0.62 blue:0.2 alpha:1];
}

// Development servers answering on this Mac now (common ports; a refused connect is instant).
static std::vector<int> LocalPorts(void) {
  static const int kPorts[] = {3000, 3001, 3002, 4000, 4200, 4321, 5000, 5173, 5174, 6006, 8000, 8080, 8081, 8787, 8888, 9000};
  std::vector<int> open;
  for (int port : kPorts) {
    const int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) continue;
    sockaddr_in a = {};
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(s, reinterpret_cast<sockaddr*>(&a), sizeof a) == 0) open.push_back(port);
    close(s);
  }
  return open;
}

NSMenu* TsubasaDeveloperMenu(id<TsubasaViewsHost> host, TsubasaTab tab) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Developer"];
  __weak id<TsubasaViewsHost> weak = host;
  auto act = ^(uint32_t action) {
    return ^{
      [weak developer:tab action:action];
    };
  };
  NSString* url = @"";
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(host.core, 1, pages.data(), 256));
  for (const TsubasaPageInfo& p : pages) {
    if (p.id == tab && p.url) url = @(p.url);
  }
  NSDictionary* st = [host developerStateForTab:tab];
  const BOOL open = [host devToolsOpenForTab:tab];
  auto keyed = ^NSMenuItem*(NSMenuItem* it, NSString* key, NSEventModifierFlags mods) {
    it.keyEquivalent = key;
    it.keyEquivalentModifierMask = mods;
    return it;
  };
  const NSEventModifierFlags optCmd = NSEventModifierFlagOption | NSEventModifierFlagCommand;
  [menu addItem:keyed(Item(open ? @"Hide Developer Tools" : @"Developer Tools", @"chevron.left.forwardslash.chevron.right", act(0)),
                      @"i", optCmd)];
  [menu addItem:keyed(Item(@"Console", @"terminal", act(1)), @"j", optCmd)];
  [menu addItem:keyed(Item(@"Inspect Element", @"cursorarrow.rays", act(2)), @"c", optCmd)];
  // Servers running on this Mac (a dev server, an API): open one in this page.
  {
    NSArray* servers = TsubasaLocalServers(nil);
    NSMenuItem* local = [[NSMenuItem alloc] initWithTitle:@"Local Servers" action:nil keyEquivalent:@""];
    local.image = [NSImage imageWithSystemSymbolName:@"server.rack" accessibilityDescription:nil];
    NSMenu* sub = [[NSMenu alloc] initWithTitle:@""];
    for (NSDictionary* sv in servers) {
      NSString* address = sv[@"url"];
      NSString* title = [NSString stringWithFormat:@"localhost:%@ · %@%@", sv[@"port"], sv[@"name"],
                                                   [sv[@"title"] length] ? [@" — " stringByAppendingString:sv[@"title"]] : @""];
      [sub addItem:Item(title, nil, ^{
             [weak openText:address inTab:tab];
           })];
    }
    if (!servers.count) {
      NSMenuItem* none = [[NSMenuItem alloc] initWithTitle:@"None running" action:nil keyEquivalent:@""];
      none.enabled = NO;
      [sub addItem:none];
    }
    local.submenu = sub;
    [menu addItem:local];
  }
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:keyed(Item(@"Reload Without Cache", @"arrow.clockwise.circle", act(4)), @"r",
                      NSEventModifierFlagCommand | NSEventModifierFlagShift)];
  NSMenuItem* cache = Item(@"Disable Cache", @"externaldrive.badge.xmark", act([st[@"cacheOff"] boolValue] ? 11 : 10));
  cache.state = [st[@"cacheOff"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  [menu addItem:cache];
  // Network throttling.
  NSMenuItem* net = [[NSMenuItem alloc] initWithTitle:@"Network" action:nil keyEquivalent:@""];
  net.image = [NSImage imageWithSystemSymbolName:@"network" accessibilityDescription:nil];
  NSMenu* nets = [[NSMenu alloc] initWithTitle:@"Network"];
  NSArray* netNames = @[ @"No Throttling", @"Fast 4G", @"Slow 4G", @"3G", @"Offline" ];
  const NSInteger netNow = [st[@"network"] integerValue];
  for (uint32_t i = 0; i < netNames.count; ++i) {
    NSMenuItem* it = Item(netNames[i], nil, act(20 + i));
    it.state = (NSInteger)i == netNow ? NSControlStateValueOn : NSControlStateValueOff;
    [nets addItem:it];
    if (i == 0) [nets addItem:NSMenuItem.separatorItem];
  }
  net.submenu = nets;
  [menu addItem:net];
  // Emulation.
  NSMenuItem* look = [[NSMenuItem alloc] initWithTitle:@"Appearance" action:nil keyEquivalent:@""];
  look.image = [NSImage imageWithSystemSymbolName:@"circle.lefthalf.filled" accessibilityDescription:nil];
  NSMenu* looks = [[NSMenu alloc] initWithTitle:@"Appearance"];
  NSArray* schemeNames = @[ @"System", @"Light", @"Dark" ];
  const NSInteger schemeNow = [st[@"scheme"] integerValue];
  for (uint32_t i = 0; i < schemeNames.count; ++i) {
    NSMenuItem* it = Item(schemeNames[i], nil, act(30 + i));
    it.state = (NSInteger)i == schemeNow ? NSControlStateValueOn : NSControlStateValueOff;
    [looks addItem:it];
  }
  [looks addItem:NSMenuItem.separatorItem];
  const BOOL reduce = [st[@"reduceMotion"] boolValue];
  NSMenuItem* motion = Item(@"Reduce Motion", nil, act(reduce ? 40 : 41));
  motion.state = reduce ? NSControlStateValueOn : NSControlStateValueOff;
  [looks addItem:motion];
  look.submenu = looks;
  [menu addItem:look];
  // Responsive widths: the page's own width, in points (the page's right edge drags too).
  NSMenuItem* sizes = [[NSMenuItem alloc] initWithTitle:@"Responsive Width" action:nil keyEquivalent:@""];
  sizes.image = [NSImage imageWithSystemSymbolName:@"iphone.and.arrow.forward" accessibilityDescription:nil];
  NSMenu* sizeMenu = [[NSMenu alloc] initWithTitle:@"Responsive Width"];
  const struct {
    NSString* name;
    float points;
  } kSizes[] = {{@"Phone · 375", 375}, {@"Large phone · 430", 430}, {@"Tablet · 768", 768}, {@"Laptop · 1024", 1024}, {@"Desktop · 1280", 1280}};
  for (const auto& sz : kSizes) {
    const float pts = sz.points;
    [sizeMenu addItem:Item(sz.name, nil, ^{
                TsubasaCore* c = weak.core;
                if (!c) return;
                tsubasa_core_page_drag_width(c, tab, pts);
                [weak wake];
              })];
  }
  sizes.submenu = sizeMenu;
  [menu addItem:sizes];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:Item(@"Copy Address", @"link", ^{
          [NSPasteboard.generalPasteboard clearContents];
          [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
        })];
  [menu addItem:Item(@"Copy as cURL", @"terminal", ^{
          NSString* quoted = [url stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
          [NSPasteboard.generalPasteboard clearContents];
          [NSPasteboard.generalPasteboard setString:[NSString stringWithFormat:@"curl '%@' --compressed", quoted]
                                            forType:NSPasteboardTypeString];
        })];
  [menu addItem:keyed(Item(@"View Source", @"doc.plaintext", act(5)), @"u", optCmd)];
  // Local servers.
  NSMenuItem* local = [[NSMenuItem alloc] initWithTitle:@"Open localhost" action:nil keyEquivalent:@""];
  local.image = [NSImage imageWithSystemSymbolName:@"server.rack" accessibilityDescription:nil];
  NSMenu* locals = [[NSMenu alloc] initWithTitle:@"Open localhost"];
  for (int port : LocalPorts()) {
    NSString* addr = [NSString stringWithFormat:@"http://localhost:%d", port];
    [locals addItem:Item([NSString stringWithFormat:@"localhost:%d", port], nil, ^{
              TsubasaCore* c = weak.core;
              if (!c) return;
              tsubasa_core_open(c, addr.UTF8String);
              [weak wake];
            })];
  }
  if (!locals.numberOfItems) {
    NSMenuItem* none = [[NSMenuItem alloc] initWithTitle:@"No servers on common ports" action:nil keyEquivalent:@""];
    none.enabled = NO;
    [locals addItem:none];
  }
  local.submenu = locals;
  [menu addItem:local];
  return menu;
}

NSMenu* TsubasaMoveMenu(id<TsubasaViewsHost> host, TsubasaTab tab, uint32_t space) {
  NSMenu* spaces = [[NSMenu alloc] initWithTitle:@"Move to"];
  __weak id<TsubasaViewsHost> weak = host;
  TsubasaSpaceInfo infos[16];
  const uint32_t n = tsubasa_core_spaces(host.core, infos, 16);
  for (uint32_t i = 0; i < n; ++i) {
    NSMenuItem* it = Item(infos[i].name ? @(infos[i].name) : @"", nil, ^{
      tsubasa_core_page_move(weak.core, tab, i);
      [weak wake];
    });
    it.enabled = i != space;
    it.state = i == space ? NSControlStateValueOn : NSControlStateValueOff;
    [spaces addItem:it];
  }
  [spaces addItem:NSMenuItem.separatorItem];
  [spaces addItem:Item(@"New space", @"plus", ^{
            TsubasaCore* c = weak.core;
            const uint32_t to = tsubasa_core_new_space(c, nullptr);
            tsubasa_core_page_move(c, tab, to);
            [weak wake];
          })];
  return spaces;
}

void TsubasaDeleteSpace(id<TsubasaViewsHost> host, uint32_t space) {
  TsubasaCore* core = host.core;
  TsubasaSpaceInfo spaces[32];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 32);
  if (space >= n || n < 2) {
    NSBeep();
    return;
  }
  const TsubasaSpaceInfo& s = spaces[space];
  NSString* name = Str(s.name);
  const uint32_t pages = s.pages;
  const uint64_t partition = s.isolated ? tsubasa_core_space_partition(core, space) : 0;
  const uint64_t gone = tsubasa_core_space_partition(core, space);
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = [NSString stringWithFormat:@"Delete %@?", name];
  // Where its pages go: another space (the first, unless it's this one) or closed.
  NSPopUpButton* where = nil;
  NSButton* logins = nil;
  NSView* accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 0)];
  CGFloat h = 0;
  if (pages) {
    alert.informativeText = pages == 1 ? @"Its page can move to another space or close. Closed pages stay in the Archive (⌘T)."
                                       : [NSString stringWithFormat:@"Its %u pages can move to another space or close. Closed pages stay in the Archive (⌘T).", pages];
    where = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 280, 26) pullsDown:NO];
    for (uint32_t i = 0; i < n; ++i) {
      if (i == space) continue;
      [where addItemWithTitle:[NSString stringWithFormat:@"Move %@ to %@", pages == 1 ? @"its page" : @"its pages", Str(spaces[i].name)]];
      where.lastItem.tag = i;
    }
    [where.menu addItem:NSMenuItem.separatorItem];
    [where addItemWithTitle:pages == 1 ? @"Close its page" : [NSString stringWithFormat:@"Close its %u pages", pages]];
    where.lastItem.tag = -1;
    h = 26;
  } else {
    alert.informativeText = @"It has no pages.";
  }
  if (partition) {
    logins = [NSButton checkboxWithTitle:@"Also clear its own logins and site data" target:nil action:nil];
    logins.state = NSControlStateValueOn;
    [logins sizeToFit];
    logins.frameOrigin = NSMakePoint(0, 0);
    if (where) where.frameOrigin = NSMakePoint(0, NSMaxY(logins.frame) + 8);
    h = where ? NSMaxY(where.frame) : NSMaxY(logins.frame);
  }
  if (where) [accessory addSubview:where];
  if (logins) [accessory addSubview:logins];
  if (h > 0) {
    accessory.frameSize = NSMakeSize(280, h);
    alert.accessoryView = accessory;
  }
  [alert addButtonWithTitle:@"Delete Space"];
  [alert addButtonWithTitle:@"Cancel"];
  alert.buttons.firstObject.hasDestructiveAction = YES;
  __weak id<TsubasaViewsHost> weak = host;
  void (^done)(NSModalResponse) = ^(NSModalResponse r) {
    id<TsubasaViewsHost> h = weak;
    if (!h) return;
    if (r == NSAlertFirstButtonReturn) {
      const NSInteger tag = where ? where.selectedItem.tag : -1;
      if (tsubasa_core_delete_space(h.core, space, tag < 0 ? UINT32_MAX : static_cast<uint32_t>(tag))) {
        TsubasaCuttingsSpaceGone(gone);
        if (partition && logins.state == NSControlStateValueOn) [h clearPartition:partition];
      }
      [h wake];
    }
    [h focusPageBeforeKey];
  };
  // Tests: TSUBASA_TEST_DELETE_SPACE answers at once (a destination's index, or "close").
  if (const char* answer = getenv("TSUBASA_TEST_DELETE_SPACE")) {
    if (where && strcmp(answer, "close") != 0) {
      [where selectItemWithTag:atoi(answer)];
    } else if (where) {
      [where selectItemWithTag:-1];
    }
    done(NSAlertFirstButtonReturn);
    return;
  }
  if (NSWindow* window = host.window) {
    [alert beginSheetModalForWindow:window completionHandler:done];
  } else {
    done([alert runModal]);
  }
}

NSMenuItem* TsubasaMenuItem(NSString* title, NSString* symbol, void (^block)(void)) {
  return Item(title, symbol, block);
}

NSMenu* TsubasaBandMenu(id<TsubasaViewsHost> host) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  TsubasaLook look;
  tsubasa_core_look(host.core, &look);
  __weak id<TsubasaViewsHost> weak = host;
  [menu addItem:Item(look.bar_top ? @"Tab bar at the bottom" : @"Tab bar at the top",
                     look.bar_top ? @"dock.arrow.down.rectangle" : @"dock.arrow.up.rectangle", ^{
                       tsubasa_core_set(weak.core, 4, look.bar_top ? 0 : 1);
                       [weak wake];
                     })];
  [menu addItem:Item(@"New space", @"plus.rectangle.on.rectangle", ^{
          tsubasa_core_new_space(weak.core, nullptr);
          [weak wake];
        })];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:Item(@"Settings…", @"gearshape", ^{
          [weak showSettings:1];
        })];
  return menu;
}
