// Updates: Sparkle 2, when the app carries it (chromium/package.sh puts Sparkle.framework in
// Contents/Frameworks and the feed's address and public key in Info.plist). Loaded by name at run
// time, so the dev build (no Sparkle) and this library build without it. It checks once a day
// and offers what it finds; the app menu gets "Check for Updates…".

#import <AppKit/AppKit.h>

#include "tsubasa_views.h"

namespace {

id g_updater;  // SPUStandardUpdaterController

void AddMenuItem() {
  NSMenu* app = NSApp.mainMenu.itemArray.firstObject.submenu;
  if (!app || [app itemWithTitle:@"Check for Updates…"]) return;
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Check for Updates…" action:NSSelectorFromString(@"checkForUpdates:") keyEquivalent:@""];
  item.target = g_updater;
  // After "About Tsubasa" (and its separator, if any).
  [app insertItem:item atIndex:MIN((NSInteger)1, app.numberOfItems)];
}

}  // namespace

void TsubasaStartUpdates(void) {
  if (g_updater) return;
  NSBundle* main = NSBundle.mainBundle;
  if (![main objectForInfoDictionaryKey:@"SUFeedURL"]) return;
  NSString* path = [main.privateFrameworksPath stringByAppendingPathComponent:@"Sparkle.framework"];
  NSBundle* sparkle = [NSBundle bundleWithPath:path];
  NSError* error = nil;
  if (!sparkle || ![sparkle loadAndReturnError:&error]) {
    if (getenv("TSUBASA_DEBUG_UPDATES")) fprintf(stderr, "tsubasa: no Sparkle (%s)\n", error.localizedDescription.UTF8String ?: "not in the app");
    return;
  }
  Class cls = NSClassFromString(@"SPUStandardUpdaterController");
  SEL init = NSSelectorFromString(@"initWithStartingUpdater:updaterDelegate:userDriverDelegate:");
  if (!cls || ![cls instancesRespondToSelector:init]) return;
  id controller = [cls alloc];
  using Init = id (*)(id, SEL, BOOL, id, id);
  g_updater = reinterpret_cast<Init>([controller methodForSelector:init])(controller, init, YES, nil, nil);
  if (getenv("TSUBASA_DEBUG_UPDATES")) fprintf(stderr, "tsubasa: updates from %s\n", [[main objectForInfoDictionaryKey:@"SUFeedURL"] UTF8String]);
  // Chrome builds its menus at launch; add ours once they're there.
  dispatch_async(dispatch_get_main_queue(), ^{ AddMenuItem(); });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ AddMenuItem(); });
}
