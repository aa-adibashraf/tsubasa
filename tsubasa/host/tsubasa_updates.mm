// Updates: Sparkle 2, when the app carries it (chromium/package.sh puts Sparkle.framework in
// Contents/Frameworks, and the feed's address, the public key and SUAutomaticallyUpdate in
// Info.plist). Loaded by name at run time, so the dev build (no Sparkle) and this library build
// without it.
//
// It checks the feed once a day. With updating automatically on (the default; Settings › About), a
// new version downloads in the background and installs when Tsubasa quits, without asking. Until
// then the bar shows Update and the app menu "Restart to Update", so a person who never quits still
// gets it on a click; their pages come back after the restart. With it off, Sparkle asks first.

#import <AppKit/AppKit.h>

#include "tsubasa_views.h"

@interface TsubasaUpdaterDelegate : NSObject
@end

namespace {

id g_updater;                     // SPUStandardUpdaterController
TsubasaUpdaterDelegate* g_delegate;  // the updater holds it weakly
NSString* g_ready;                // the version waiting to install, or nil
void (^g_install)(void);          // installs it now and relaunches

// Sends a no-result message by name (Sparkle isn't linked).
void Send(id target, NSString* name, id arg = nil) {
  SEL sel = NSSelectorFromString(name);
  if (![target respondsToSelector:sel]) return;
  using Fn = void (*)(id, SEL, id);
  reinterpret_cast<Fn>([target methodForSelector:sel])(target, sel, arg);
}

id Updater() {
  return [g_updater valueForKey:@"updater"];  // SPUUpdater
}

void SetMenuItems() {
  NSMenu* app = NSApp.mainMenu.itemArray.firstObject.submenu;
  if (!app) return;
  if (![app itemWithTitle:@"Check for Updates…"]) {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Check for Updates…" action:NSSelectorFromString(@"checkForUpdates:") keyEquivalent:@""];
    item.target = g_updater;
    // After "About Tsubasa" (and its separator, if any).
    [app insertItem:item atIndex:MIN((NSInteger)1, app.numberOfItems)];
  }
  NSMenuItem* check = [app itemWithTitle:@"Check for Updates…"];
  NSInteger at = [app indexOfItemWithTag:'tsUp'];
  if (g_ready && at < 0 && check) {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Restart to Update" action:@selector(restart:) keyEquivalent:@""];
    item.target = g_delegate;
    item.tag = 'tsUp';
    item.toolTip = [NSString stringWithFormat:@"Installs Tsubasa %@ and opens it again with your pages.", g_ready];
    [app insertItem:item atIndex:[app indexOfItem:check] + 1];
  }
}

}  // namespace

@implementation TsubasaUpdaterDelegate
// Sparkle downloaded an update and will install it when Tsubasa quits. Taking it over (YES) keeps
// Sparkle from bringing up its own window about it later; the bar and the menu say it instead.
- (BOOL)updater:(id)updater willInstallUpdateOnQuit:(id)item immediateInstallationBlock:(void (^)(void))install {
  NSString* version = nil;
  @try {
    version = [item valueForKey:@"displayVersionString"];
  } @catch (NSException*) {
  }
  g_ready = version.length ? version : @"";
  g_install = [install copy];
  if (getenv("TSUBASA_DEBUG_UPDATES")) fprintf(stderr, "tsubasa: update %s ready, installs on quit\n", g_ready.UTF8String);
  SetMenuItems();
  [NSNotificationCenter.defaultCenter postNotificationName:@"TsubasaBarItemsChanged" object:nil];
  // To try the restart: as if Restart to Update were chosen, a little later.
  if (getenv("TSUBASA_DEBUG_UPDATES") && getenv("TSUBASA_RESTART_WHEN_READY")) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ TsubasaRestartToUpdate(); });
  }
  return YES;
}
- (void)restart:(id)sender {
  TsubasaRestartToUpdate();
}
@end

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
  g_delegate = [[TsubasaUpdaterDelegate alloc] init];
  id controller = [cls alloc];
  using Init = id (*)(id, SEL, BOOL, id, id);
  g_updater = reinterpret_cast<Init>([controller methodForSelector:init])(controller, init, YES, g_delegate, nil);
  if (getenv("TSUBASA_DEBUG_UPDATES")) {
    fprintf(stderr, "tsubasa: updates from %s, automatic %d\n", [[main objectForInfoDictionaryKey:@"SUFeedURL"] UTF8String], TsubasaUpdatesAutomatic());
    // A check now rather than on the daily schedule (Sparkle skips the first launch's), to try it.
    if (getenv("TSUBASA_CHECK_UPDATES_NOW")) Send(Updater(), @"checkForUpdatesInBackground");
  }
  // Chrome builds its menus at launch; add ours once they're there.
  dispatch_async(dispatch_get_main_queue(), ^{ SetMenuItems(); });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SetMenuItems(); });
}

BOOL TsubasaUpdatesAvailable(void) {
  return g_updater != nil;
}

BOOL TsubasaUpdatesAutomatic(void) {
  id u = Updater();
  return u && [[u valueForKey:@"automaticallyDownloadsUpdates"] boolValue];
}

void TsubasaSetUpdatesAutomatic(BOOL on) {
  id u = Updater();
  if (!u) return;
  // Automatic installs need the daily check too.
  if (on) [u setValue:@YES forKey:@"automaticallyChecksForUpdates"];
  [u setValue:@(on) forKey:@"automaticallyDownloadsUpdates"];
}

void TsubasaCheckForUpdates(void) {
  Send(g_updater, @"checkForUpdates:");
}

NSString* TsubasaUpdateReady(void) {
  return g_ready;
}

void TsubasaRestartToUpdate(void) {
  if (g_install) g_install();
}
