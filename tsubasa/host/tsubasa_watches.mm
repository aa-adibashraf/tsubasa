// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Page watches: "tell me when this is back in stock". An agent sets one up once (`tsubasa watch`):
// a rule (a JavaScript expression over the page's document that gives the text or number to
// watch) and a condition. From then on Tsubasa checks it itself, with no agent and no tokens: the
// page fetched and parsed from a page of the same site (cheap), or loaded in the background when
// the site fills in with JavaScript. When the condition holds, a notification; when the rule finds
// nothing any more (the site changed), it says it can't tell rather than guessing. Vague asks
// ("judge") are weighed by the on-device model (macOS 26+), only when the value has changed.
//
// Checks run while Tsubasa is open: one at a time, each watch every 30 minutes or so (jittered,
// slower after a quiet day), not offline or in Low Power Mode. Kept in <user data>/Watches.json.

#import <AppKit/AppKit.h>
#import <Network/Network.h>
#import <UserNotifications/UserNotifications.h>

#include <algorithm>
#include <cmath>

#import "tsubasa_views.h"

// The on-device model (tsubasa_namer.swift): does `value` meet what the person asked? 1 yes, 0
// no, nil when the model can't say.
@interface TsubasaJudge : NSObject
+ (BOOL)available;
+ (void)judgeWithWhat:(NSString*)what value:(NSString*)value completion:(void (^)(NSNumber* _Nullable))completion;
@end

namespace {

NSString* const kWatchCategory = @"tsubasa.watch";

// "30m", "2h", "45" (minutes), "1d" → seconds; 0 when it isn't a duration.
double Seconds(NSString* s) {
  s = [s.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if ([s hasPrefix:@"every "]) s = [s substringFromIndex:6];
  if (!s.length) return 0;
  const double n = s.doubleValue;
  if (n <= 0) return 0;
  const unichar unit = [s characterAtIndex:s.length - 1];
  switch (unit) {
    case 's': return n;
    case 'h': return n * 3600;
    case 'd': return n * 86400;
    default: return n * 60;
  }
}

// The first number in a value ("৳4,999.00" → 4999, "1.299,00 €" → 1299).
BOOL NumberIn(NSString* s, double* out) {
  NSRegularExpression* re = [NSRegularExpression regularExpressionWithPattern:@"\\d[\\d,. ]*" options:0 error:nil];
  NSTextCheckingResult* m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
  if (!m) return NO;
  NSString* raw = [[s substringWithRange:m.range] stringByReplacingOccurrencesOfString:@" " withString:@""];
  // The last separator followed by 1–2 digits is the decimal one; the rest group thousands.
  NSRange last = [raw rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".,"] options:NSBackwardsSearch];
  NSString* whole = raw, *frac = @"";
  if (last.location != NSNotFound && raw.length - NSMaxRange(last) > 0 && raw.length - NSMaxRange(last) <= 2) {
    whole = [raw substringToIndex:last.location];
    frac = [raw substringFromIndex:NSMaxRange(last)];
  }
  whole = [[whole stringByReplacingOccurrencesOfString:@"," withString:@""] stringByReplacingOccurrencesOfString:@"." withString:@""];
  if (!whole.length) return NO;
  *out = [[NSString stringWithFormat:@"%@.%@", whole, frac.length ? frac : @"0"] doubleValue];
  return YES;
}

NSString* Fold(NSString* s) {
  return [[s stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// The condition's word and its operand: "is In stock" → ("is", "In stock").
NSString* Verb(NSString* when, NSString** operand) {
  NSString* w = [when stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  const NSRange sp = [w rangeOfString:@" "];
  NSString* verb = (sp.location == NSNotFound ? w : [w substringToIndex:sp.location]).lowercaseString;
  if (operand) {
    NSString* rest = sp.location == NSNotFound ? @"" : [[w substringFromIndex:sp.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (rest.length >= 2 && ([rest hasPrefix:@"\""] || [rest hasPrefix:@"'"] || [rest hasPrefix:@"“"]) ) rest = [rest substringWithRange:NSMakeRange(1, rest.length - 2)];
    *operand = rest;
  }
  return verb;
}

// Whether the condition holds for `value` (`judge` is decided elsewhere).
BOOL Holds(NSString* when, NSString* value, NSString* baseline) {
  NSString* operand = nil;
  NSString* verb = Verb(when, &operand);
  if ([verb isEqualToString:@"changes"]) return ![Fold(value) isEqualToString:Fold(baseline)];
  if ([verb isEqualToString:@"is"]) return [Fold(value) isEqualToString:Fold(operand)];
  if ([verb isEqualToString:@"isnt"]) return ![Fold(value) isEqualToString:Fold(operand)];
  if ([verb isEqualToString:@"contains"]) return [Fold(value) containsString:Fold(operand)];
  if ([verb isEqualToString:@"lacks"]) return ![Fold(value) containsString:Fold(operand)];
  double v = 0, n = 0;
  if (!NumberIn(value, &v) || !NumberIn(operand, &n)) return NO;
  if ([verb isEqualToString:@"below"]) return v < n;
  if ([verb isEqualToString:@"above"]) return v > n;
  return NO;
}

NSString* Ago(double t) {
  const double s = NSDate.date.timeIntervalSince1970 - t;
  if (s < 90) return @"just now";
  if (s < 3600) return [NSString stringWithFormat:@"%d min ago", static_cast<int>(s / 60)];
  if (s < 86400) return [NSString stringWithFormat:@"%d h ago", static_cast<int>(s / 3600)];
  return [NSString stringWithFormat:@"%d d ago", static_cast<int>(s / 86400)];
}

NSString* Every(double s) {
  if (s >= 86400 && fmod(s, 86400) == 0) return [NSString stringWithFormat:@"%gd", s / 86400];
  if (s >= 3600 && fmod(s, 3600) == 0) return [NSString stringWithFormat:@"%gh", s / 3600];
  return [NSString stringWithFormat:@"%gm", round(s / 60)];
}

NSString* Host(NSDictionary* w) {
  NSString* h = [NSURL URLWithString:w[@"url"]].host ?: @"The site";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

NSString* Short(NSString* s) {
  return s.length > 120 ? [[s substringToIndex:119] stringByAppendingString:@"…"] : s ?: @"";
}

}  // namespace

@interface TsubasaWatches : NSObject <UNUserNotificationCenterDelegate>
@property(weak) id<TsubasaViewsHost> host;
@end

@implementation TsubasaWatches {
  NSString* _path;
  NSMutableArray<NSMutableDictionary*>* _all;
  NSTimer* _timer;
  BOOL _checking;
  BOOL _online;
  nw_path_monitor_t _monitor;
  BOOL _asked;  // notifications asked for (once a run)
}

- (instancetype)initWithDir:(NSString*)dir {
  if ((self = [super init])) {
    _path = [dir stringByAppendingPathComponent:@"Watches.json"];
    _all = [NSMutableArray array];
    NSData* d = [NSData dataWithContentsOfFile:_path];
    NSArray* read = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([read isKindOfClass:NSArray.class]) {
      for (NSDictionary* w in read) {
        if ([w isKindOfClass:NSDictionary.class]) [_all addObject:[w mutableCopy]];
      }
    }
    _online = YES;
    _monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(_monitor, dispatch_get_main_queue());
    __weak TsubasaWatches* weak = self;
    nw_path_monitor_set_update_handler(_monitor, ^(nw_path_t path) {
      TsubasaWatches* me = weak;
      if (me) me->_online = nw_path_get_status(path) == nw_path_status_satisfied;
    });
    nw_path_monitor_start(_monitor);
    // A minute's tick (loose: macOS may group it with other wakeups); the first check a minute in.
    _timer = [NSTimer scheduledTimerWithTimeInterval:getenv("TSUBASA_TEST_WATCH") ? 5 : 60
                                              repeats:YES
                                                block:^(NSTimer*) { [weak tick]; }];
    _timer.tolerance = 15;
    if (_all.count && !getenv("TSUBASA_TEST_WATCH")) [self listenForClicks];
  }
  return self;
}

- (void)save {
  NSData* d = [NSJSONSerialization dataWithJSONObject:_all options:NSJSONWritingPrettyPrinted error:nil];
  [d writeToFile:_path atomically:YES];
  TsubasaAgentChatWatchesChanged();
  [_host watchesChanged];
}

- (NSMutableDictionary*)find:(NSString*)wid {
  for (NSMutableDictionary* w in _all) {
    if ([w[@"id"] isEqualToString:wid]) return w;
  }
  return nil;
}

// When the next check is due: the watch's interval, ±15 %, doubled after a day without change
// (to at most 4×).
- (void)schedule:(NSMutableDictionary*)w {
  double every = [w[@"every"] doubleValue];
  const double quiet = NSDate.date.timeIntervalSince1970 - [w[@"changed"] doubleValue];
  if (quiet > 86400) every *= std::min(4.0, 1.0 + floor(quiet / 86400));
  if (getenv("TSUBASA_TEST_WATCH")) every = std::min(every, 8.0);
  const double jitter = 0.85 + 0.3 * (arc4random_uniform(1000) / 1000.0);
  w[@"next"] = @(NSDate.date.timeIntervalSince1970 + every * jitter);
}

// --- Checks ---

- (void)tick {
  if (_checking || !_online || NSProcessInfo.processInfo.lowPowerModeEnabled) return;
  const double now = NSDate.date.timeIntervalSince1970;
  NSMutableDictionary* due = nil;
  for (NSMutableDictionary* w in _all) {
    if (![w[@"state"] isEqualToString:@"watching"]) continue;
    if ([w[@"next"] doubleValue] <= now && (!due || [w[@"next"] doubleValue] < [due[@"next"] doubleValue])) due = w;
  }
  if (due) [self check:due];
}

- (void)check:(NSMutableDictionary*)w {
  _checking = YES;
  __weak TsubasaWatches* weak = self;
  NSString* wid = w[@"id"];
  TsubasaAgentWatchCheck(w[@"url"], w[@"rule"], w[@"mode"], ^(NSString* value, NSString* error) {
    TsubasaWatches* me = weak;
    if (!me) return;
    me->_checking = NO;
    NSMutableDictionary* x = [me find:wid];  // removed meanwhile?
    if (!x || ![x[@"state"] isEqualToString:@"watching"]) return;
    if (getenv("TSUBASA_TEST_WATCH")) fprintf(stderr, "tsubasa: watch %s: %s %s\n", wid.UTF8String, value.UTF8String ?: "-", error.UTF8String ?: "");
    [me checked:x value:value error:error];
  });
}

- (void)checked:(NSMutableDictionary*)w value:(NSString*)value error:(NSString*)error {
  const double now = NSDate.date.timeIntervalSince1970;
  w[@"checked"] = @(now);
  w[@"checks"] = @([w[@"checks"] intValue] + 1);
  if (error || !value.length) {
    // The fetched page may not have it (it fills in with JavaScript, or a sign-in page came
    // back): the page itself next time; three misses in a row and it's broken.
    if ([w[@"mode"] isEqualToString:@"fetch"] && [w[@"misses"] intValue] == 0) w[@"mode"] = @"page";
    w[@"misses"] = @([w[@"misses"] intValue] + 1);
    w[@"error"] = error ?: @"the rule found nothing";
    if ([w[@"misses"] intValue] >= 3) {
      w[@"state"] = @"broken";
      [self notify:w title:[NSString stringWithFormat:@"Can't tell any more: %@", w[@"what"]]
              body:[NSString stringWithFormat:@"%@ changed, and Tsubasa can't find what it was watching. Ask an agent to watch it again.", Host(w)]];
    } else {
      [self schedule:w];
    }
    [self save];
    return;
  }
  w[@"misses"] = @0;
  [w removeObjectForKey:@"error"];
  NSString* before = w[@"now"] ?: w[@"value"];
  if (![Fold(value) isEqualToString:Fold(before)]) w[@"changed"] = @(now);
  w[@"now"] = value;
  NSString* when = w[@"when"];
  if ([Verb(when, nil) isEqualToString:@"judge"]) {
    // The model only when the value is new to it.
    if ([Fold(value) isEqualToString:Fold(w[@"judged"] ?: @"")] || ![TsubasaJudge available]) {
      if (![TsubasaJudge available] && ![Fold(value) isEqualToString:Fold(w[@"value"])]) return [self fire:w];
      [self schedule:w];
      return [self save];
    }
    w[@"judged"] = value;
    NSString* wid = w[@"id"];
    __weak TsubasaWatches* weak = self;
    _checking = YES;
    [TsubasaJudge judgeWithWhat:w[@"what"] value:value completion:^(NSNumber* yes) {
      TsubasaWatches* me = weak;
      if (!me) return;
      me->_checking = NO;
      NSMutableDictionary* x = [me find:wid];
      if (!x || ![x[@"state"] isEqualToString:@"watching"]) return;
      if (yes.boolValue) return [me fire:x];
      [me schedule:x];
      [me save];
    }];
    return;
  }
  if (Holds(when, value, w[@"value"])) return [self fire:w];
  [self schedule:w];
  [self save];
}

- (void)fire:(NSMutableDictionary*)w {
  w[@"state"] = @"fired";
  w[@"fired"] = @(NSDate.date.timeIntervalSince1970);
  [self save];
  NSString* title = [w[@"title"] length] ? w[@"title"] : Host(w);
  [self notify:w title:w[@"what"] body:[NSString stringWithFormat:@"%@ now says “%@”", title, Short(w[@"now"])]];
}

// --- Notifications ---

- (void)listenForClicks {
  UNUserNotificationCenter* center = UNUserNotificationCenter.currentNotificationCenter;
  // Chrome's own notifications are shown from a helper; the browser process's center is ours.
  if (!center.delegate) center.delegate = self;
}

// Asked when the first watch is made (the person asked for one), not at launch.
- (void)askForNotifications {
  if (_asked || getenv("TSUBASA_TEST_WATCH")) return;
  _asked = YES;
  [self listenForClicks];
  [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                                                                     completionHandler:^(BOOL, NSError*) {}];
}

// A download that landed or failed while the person was elsewhere (tsubasa_downloads.mm). macOS asks
// whether Tsubasa may the first time there's something to say.
- (void)notifyDownload:(long long)download title:(NSString*)title body:(NSString*)body {
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    fprintf(stderr, "tsubasa: download notify: %s — %s\n", title.UTF8String, body.UTF8String);
    return;
  }
  [self listenForClicks];
  UNMutableNotificationContent* c = [[UNMutableNotificationContent alloc] init];
  c.title = title;
  c.body = body;
  c.userInfo = @{@"tsubasaDownload" : @(download)};
  UNNotificationRequest* r = [UNNotificationRequest requestWithIdentifier:[NSString stringWithFormat:@"tsubasa.download.%lld", download] content:c trigger:nil];
  UNUserNotificationCenter* center = UNUserNotificationCenter.currentNotificationCenter;
  [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                        completionHandler:^(BOOL may, NSError*) {
                          if (may) [center addNotificationRequest:r withCompletionHandler:nil];
                        }];
}

- (void)notify:(NSDictionary*)w title:(NSString*)title body:(NSString*)body {
  if (getenv("TSUBASA_TEST_WATCH")) {
    // Tests: logged, not shown (no permission prompt on the person's screen).
    fprintf(stderr, "tsubasa: watch notify: %s — %s\n", title.UTF8String, body.UTF8String);
    return;
  }
  [self listenForClicks];
  UNMutableNotificationContent* c = [[UNMutableNotificationContent alloc] init];
  c.title = title;
  c.body = body;
  c.sound = UNNotificationSound.defaultSound;
  c.categoryIdentifier = kWatchCategory;
  c.userInfo = @{@"tsubasaWatch" : w[@"id"] ?: @""};
  UNNotificationRequest* r = [UNNotificationRequest requestWithIdentifier:[@"tsubasa.watch." stringByAppendingString:w[@"id"]] content:c trigger:nil];
  [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:r withCompletionHandler:nil];
}

- (void)userNotificationCenter:(UNUserNotificationCenter*)center
       willPresentNotification:(UNNotification*)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))done {
  done(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionList);
}

- (void)userNotificationCenter:(UNUserNotificationCenter*)center
    didReceiveNotificationResponse:(UNNotificationResponse*)response
             withCompletionHandler:(void (^)(void))done {
  NSString* wid = response.notification.request.content.userInfo[@"tsubasaWatch"];
  NSNumber* download = response.notification.request.content.userInfo[@"tsubasaDownload"];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (wid.length) {
      [NSApp activateIgnoringOtherApps:YES];
      [self open:wid];
    } else if (download) {
      TsubasaDownloadNotified(download.longLongValue);
    }
  });
  done();
}

// The watch's page: the tab if it's open (not an agent's), else a new one.
- (void)open:(NSString*)wid {
  NSDictionary* w = [self find:wid];
  id<TsubasaViewsHost> host = _host;
  if (!w || !host) return;
  TsubasaCore* core = host.core;
  std::vector<TsubasaSpaceInfo> spaces(64);
  spaces.resize(tsubasa_core_spaces(core, spaces.data(), 64));
  std::vector<TsubasaPageInfo> pages(1024);
  pages.resize(tsubasa_core_pages(core, 1, pages.data(), 1024));
  for (const TsubasaPageInfo& p : pages) {
    const BOOL agents = p.space < spaces.size() && spaces[p.space].name && !strcmp(spaces[p.space].name, "Agents");
    if (agents || !p.url || ![@(p.url) isEqualToString:w[@"url"]]) continue;
    tsubasa_core_go(core, p.id);
    [host wake];
    return;
  }
  tsubasa_core_open(core, [w[@"url"] UTF8String]);
  [host wake];
}

// --- For the agent and the list ---

- (NSString*)add:(NSDictionary*)in answer:(NSString**)answer {
  NSMutableDictionary* w = [in mutableCopy];
  // One watch per page and rule: a new one replaces it.
  for (NSMutableDictionary* old in [_all copy]) {
    if ([old[@"url"] isEqualToString:w[@"url"]] && [old[@"rule"] isEqualToString:w[@"rule"]]) [_all removeObject:old];
  }
  NSString* wid = nil;
  do {
    wid = [NSString stringWithFormat:@"w%u", 1 + arc4random_uniform(999)];
  } while ([self find:wid]);
  const double now = NSDate.date.timeIntervalSince1970;
  w[@"id"] = wid;
  w[@"every"] = @(std::max(300.0, Seconds(in[@"every"]) ?: 1800.0));
  w[@"state"] = @"watching";
  w[@"made"] = @(now);
  w[@"changed"] = @(now);
  w[@"now"] = in[@"value"];
  [self schedule:w];
  [_all addObject:w];
  [self save];
  [self askForNotifications];
  NSString* how = [w[@"mode"] isEqualToString:@"fetch"] ? @"by fetching the page (cheap: no page opens)"
                                                        : @"by loading the page in the background (it fills in with JavaScript)";
  NSString* judge = [Verb(w[@"when"], nil) isEqualToString:@"judge"] && ![TsubasaJudge available]
                        ? @" The on-device model isn't available on this Mac, so any change will count."
                        : @"";
  *answer = [NSString stringWithFormat:@"watching (%@): it says “%@” now; Tsubasa checks every %@ %@ and tells the person when it %@. "
                                       @"No agent is needed from here.%@",
                                       wid, Short(w[@"value"]), Every([w[@"every"] doubleValue]), how,
                                       Verb(w[@"when"], nil).length && [Verb(w[@"when"], nil) isEqualToString:@"judge"] ? @"has happened (the on-device model reads it when it changes)"
                                       : [w[@"when"] isEqualToString:@"changes"] ? @"changes" : w[@"when"], judge];
  return wid;
}

- (NSString*)list {
  if (!_all.count) return @"no watches";
  NSMutableArray* lines = [NSMutableArray array];
  for (NSDictionary* w in _all) {
    [lines addObject:[NSString stringWithFormat:@"%@ %@ · %@ · when %@ · %@ · “%@”%@", w[@"id"], w[@"what"], w[@"url"], w[@"when"], w[@"state"],
                                                Short(w[@"now"]), w[@"checked"] ? [@" · checked " stringByAppendingString:Ago([w[@"checked"] doubleValue])] : @""]];
  }
  return [lines componentsJoinedByString:@"\n"];
}

- (BOOL)remove:(NSString*)wid {
  NSMutableDictionary* w = [self find:wid];
  if (!w) return NO;
  [_all removeObject:w];
  [self save];
  return YES;
}

- (void)again:(NSString*)wid {
  NSMutableDictionary* w = [self find:wid];
  if (!w) return;
  // From what it says now: "changes" means a change from here.
  if (w[@"now"]) w[@"value"] = w[@"now"];
  w[@"state"] = @"watching";
  w[@"misses"] = @0;
  w[@"changed"] = @(NSDate.date.timeIntervalSince1970);
  [w removeObjectForKey:@"fired"];
  [w removeObjectForKey:@"judged"];
  [self schedule:w];
  [self save];
}

- (NSArray<NSDictionary*>*)rows {
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* w in _all) {
    NSMutableDictionary* r = [w mutableCopy];
    NSString* state = w[@"state"];
    if ([state isEqualToString:@"fired"]) {
      r[@"status"] = [NSString stringWithFormat:@"Happened %@ · now “%@”", Ago([w[@"fired"] doubleValue]), Short(w[@"now"])];
    } else if ([state isEqualToString:@"broken"]) {
      r[@"status"] = @"Can't tell any more: the page changed";
    } else {
      r[@"status"] = [NSString stringWithFormat:@"Says “%@” · %@", Short(w[@"now"]),
                                                w[@"checked"] ? [@"checked " stringByAppendingString:Ago([w[@"checked"] doubleValue])] : @"first check soon"];
    }
    r[@"site"] = Host(w);
    [out addObject:r];
  }
  return out;
}

@end

static TsubasaWatches* g_watches;

void TsubasaWatchesStart(id<TsubasaViewsHost> host, NSString* dir) {
  if (g_watches || !dir) return;
  g_watches = [[TsubasaWatches alloc] initWithDir:dir];
  g_watches.host = host;
}

void TsubasaNotifyDownload(long long item, NSString* title, NSString* body) {
  [g_watches notifyDownload:item title:title body:body];
}

NSString* TsubasaWatchProblem(NSString* when, NSString* every) {
  NSString* operand = nil;
  NSString* verb = Verb(when ?: @"", &operand);
  NSArray* verbs = @[ @"changes", @"is", @"isnt", @"contains", @"lacks", @"below", @"above", @"judge" ];
  if (![verbs containsObject:verb]) return [NSString stringWithFormat:@"unknown condition “%@”: changes, is <text>, isnt <text>, contains <text>, lacks <text>, below <n>, above <n>, judge", when];
  double n = 0;
  if (([verb isEqualToString:@"below"] || [verb isEqualToString:@"above"]) && !NumberIn(operand, &n)) return @"below/above need a number";
  if ([@[ @"is", @"isnt", @"contains", @"lacks" ] containsObject:verb] && !operand.length) return [verb stringByAppendingString:@" needs the text to compare"];
  if (every.length && !Seconds(every)) return @"every: a duration like 30m, 2h, 1d";
  return nil;
}

NSString* TsubasaWatchAdd(NSDictionary* watch, NSString** answer) {
  if (!g_watches) {
    if (answer) *answer = @"watches aren't running";
    return nil;
  }
  NSString* a = nil;
  NSString* wid = [g_watches add:watch answer:&a];
  if (answer) *answer = a;
  return wid;
}

NSString* TsubasaWatchesList(void) {
  return g_watches ? [g_watches list] : @"no watches";
}

BOOL TsubasaWatchRemove(NSString* wid) {
  return g_watches && wid && [g_watches remove:wid];
}

void TsubasaWatchAgain(NSString* wid) {
  [g_watches again:wid];
}

void TsubasaWatchOpen(NSString* wid) {
  [g_watches open:wid];
}

NSArray<NSDictionary*>* TsubasaWatchRows(void) {
  return g_watches ? [g_watches rows] : @[];
}

NSArray<NSDictionary*>* TsubasaWatchesOn(NSString* url) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* w in TsubasaWatchRows()) {
    if ([w[@"url"] isEqualToString:url]) [out addObject:w];
  }
  return out;
}
