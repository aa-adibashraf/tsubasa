// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Downloads (tsubasa_downloads.h): the one engine (tsubasa_flights.mm) in the browser. It asks the
// page's cookies of the browser so a file behind a login comes down, takes large files over from
// Chrome's own downloader once it knows it can do better, and does what's asked of what has landed.
//
// A private window has none of this: its downloads are the browser's, and nothing of them is kept.

#import "tsubasa_downloads.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <vector>

#import "tsubasa_sky.h"
#import "tsubasa_window.h"

// Apple Intelligence's names (tsubasa_namer.swift), as in tsubasa_window.mm.
@interface TsubasaNamer : NSObject
@property(class, readonly) BOOL available;
+ (void)nameWithOriginal:(NSString*)original
               pageTitle:(NSString*)pageTitle
                 address:(NSString*)address
                    kind:(NSString*)kind
              completion:(void (^)(NSString* _Nullable name))completion;
@end

namespace {

constexpr long long kBrowserIds = 1ll << 40;
constexpr long long kTakeOver = 16'000'000;  // smaller ones are down before it's worth it

TsubasaFlights* gFlights;
__weak id<TsubasaViewsHost> gHost;
__weak id<TsubasaWindowDelegate> gBrowser;
NSArray<NSDictionary*>* gTheirs = @[];   // the browser's own, as it says them
NSMutableSet<NSNumber*>* gKnown;         // of those, the ones looked at for taking over
NSMutableSet<NSNumber*>* gStopped;       // of those, by hand
NSMutableSet<NSNumber*>* gFell;          // of those, the ones seen failing
NSMutableDictionary<NSNumber*, NSString*>* gRenamed;  // the names asked for, until the browser says them
NSMutableDictionary<NSString*, NSString*>* gMarks;  // the marks on their files, by KeyOf
NSHashTable* gWatchers;
id gToken;
NSString* gAgent;                        // the browser's User-Agent
int gWhenDone;
NSString* gBarKey;

NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : @"";
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}
long long Whole(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v longLongValue] : 0;
}
BOOL On(id v) {
  return [v isKindOfClass:NSNumber.class] && [v boolValue];
}
int State(NSDictionary* f) {
  return static_cast<int>(Whole(f[@"state"]));
}
BOOL Theirs(long long item) {
  return item >= kBrowserIds;
}
BOOL There(NSDictionary* f) {
  return TsubasaDownloadThere(f);
}
void Trash(NSDictionary* f) {
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    fprintf(stderr, "tsubasa: trash %s\n", Text(f[@"path"]).lastPathComponent.UTF8String);
    return;
  }
  [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:f[@"path"]] resultingItemURL:nil error:nil];
}
NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host.lowercaseString ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

std::vector<TsubasaPageInfo> Pages() {
  std::vector<TsubasaPageInfo> pages(512);
  TsubasaCore* core = gHost.core;
  pages.resize(core ? tsubasa_core_pages(core, 1, pages.data(), 512) : 0);
  return pages;
}
// The page in front.
TsubasaTab Front() {
  for (const TsubasaPageInfo& p : Pages()) {
    if (p.flags & kTsubasaPageFocused) return p.id;
  }
  return 0;
}
// Which logins a space's pages use (0: everybody's).
uint64_t LoginsOf(uint32_t space) {
  TsubasaCore* core = gHost.core;
  if (!core) return 0;
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(core, spaces, 64);
  return space < n && spaces[space].isolated ? tsubasa_core_space_partition(core, space) : 0;
}

// The space a page of these logins is in, or was.
uint32_t SpaceOf(NSString* page, uint64_t logins) {
  uint32_t space = 0;
  int best = 0;
  for (const TsubasaPageInfo& p : Pages()) {
    if (LoginsOf(p.space) != logins) continue;
    const int fits = 1 + ((p.flags & kTsubasaPageFocused) != 0) + 2 * (p.url && [page isEqualToString:@(p.url)]);
    if (fits <= best) continue;
    best = fits;
    space = p.space;
  }
  return space;
}

// One of the browser's own, on its way: not one that waits for the person.
BOOL Flies(NSDictionary* d) {
  return Whole(d[@"state"]) == 0 && !On(d[@"paused"]) && !Whole(d[@"held"]);
}
BOOL TheirsFly() {
  for (NSDictionary* d in gTheirs) {
    if (Flies(d)) return YES;
  }
  return NO;
}
BOOL OursFly() {
  for (NSDictionary* f in gFlights.flights) {
    if (State(f) == TsubasaFlightFlying || State(f) == TsubasaFlightWaiting) return YES;
  }
  return NO;
}

void Changed() {
  // The bar's ring and count, when they'd look different.
  double done = 0, count = 0;
  for (NSDictionary* f in gFlights.flights) {
    if (State(f) != TsubasaFlightFlying) continue;
    ++count;
    done += Number(f[@"size"]) > 0 ? Number(f[@"got"]) / Number(f[@"size"]) : 0.1;
  }
  NSString* key = [NSString stringWithFormat:@"%.0f|%.0f", count, count ? done / count * 50 : 0];
  if (![key isEqualToString:gBarKey]) {
    gBarKey = key;
    [gHost relist];
  }
  for (NSDictionary* w in gWatchers.allObjects) {
    if (dispatch_block_t run = w[@"run"]) run();
  }
}

NSString* PageScript() {
  static NSString* text;
  if (text) return text;
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&PageScript), &info) || !info.dli_fbase) return nil;
  unsigned long size = 0;
  const uint8_t* bytes = getsectiondata(static_cast<const struct mach_header_64*>(info.dli_fbase), "__TSUBASA", "__downloads", &size);
  return bytes && size ? text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] : nil;
}

// An agent's page: its session is the agent's, not to be closed under it.
BOOL Agents(TsubasaTab tab) {
  return tab == [gHost agentInUseTab] || (gHost.core && tsubasa_core_page_in_agent_space(gHost.core, tab));
}

// A page's cookies for an address. Every one asking a page shares its one session with it: whoever
// asks last closes it, and one that was cut off (by an agent's or a cutting's leaving) asks again.
void Cookies(NSString* url, TsubasaTab tab, int tries, void (^done)(NSString* cookies)) {
  static NSCountedSet<NSNumber*>* asking;
  if (!asking) asking = [NSCountedSet set];
  [asking addObject:@(tab)];
  [gBrowser tsubasaProtocol:@"Network.getCookies"
                     params:@{@"urls" : @[ url ]}
                        tab:tab
                       done:^(NSDictionary* result, NSString* error) {
                         [asking removeObject:@(tab)];
                         if (getenv("TSUBASA_TEST_OFFSCREEN")) fprintf(stderr, "tsubasa: cookies from page %llu: %s\n", (unsigned long long)tab, error.length ? error.UTF8String : "ok");
                         if (error.length && tries > 1) {
                           dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ Cookies(url, tab, tries - 1, done); });
                           return;
                         }
                         NSMutableArray* cookies = [NSMutableArray array];
                         for (NSDictionary* c in [result[@"cookies"] isKindOfClass:NSArray.class] ? result[@"cookies"] : @[]) {
                           NSString *name = Text(c[@"name"]), *value = Text(c[@"value"]);
                           [cookies addObject:name.length ? [NSString stringWithFormat:@"%@=%@", name, value] : value];
                         }
                         done([cookies componentsJoinedByString:@"; "]);
                         if (![asking containsObject:@(tab)] && !Agents(tab)) [gBrowser tsubasaProtocol:@"_detach" params:nil tab:tab done:^(NSDictionary*, NSString*) {}];
                       }];
}

// The browser's cookies for an address, from any page with the right logins, and its User-Agent: a
// server that knows the person should know Tsubasa's downloads too.
void Papers(NSString* url, NSDictionary* flight, void (^done)(NSDictionary*)) {
  NSMutableDictionary* headers = [NSMutableDictionary dictionary];
  if (gAgent) headers[@"User-Agent"] = gAgent;
  NSString* page = Text(flight[@"page"]);
  // The page's address as a browser gives it away: whole to its own site, only the site to others,
  // nothing from https to http.
  if (NSURL* from = page.length ? [NSURL URLWithString:page] : nil; from.host) {
    NSURL* to = [NSURL URLWithString:url];
    const BOOL same = [HostOf(page) isEqualToString:HostOf(url)];
    if (![from.scheme isEqualToString:@"https"] || [to.scheme isEqualToString:@"https"]) {
      headers[@"Referer"] = same ? [page componentsSeparatedByString:@"#"].firstObject : [NSString stringWithFormat:@"%@://%@/", from.scheme, from.port ? [NSString stringWithFormat:@"%@:%@", from.host, from.port] : from.host];
    }
  }
  id<TsubasaWindowDelegate> browser = gBrowser;
  const uint64_t logins = static_cast<uint64_t>(Whole(flight[@"partition"]));
  TsubasaTab tab = 0;
  int best = 0;
  for (const TsubasaPageInfo& p : Pages()) {
    // Not one that's asleep (it has nobody to ask); an agent's only if there's no other.
    if ((p.flags & (kTsubasaPageAsleep | kTsubasaPageClosing)) || LoginsOf(p.space) != logins) continue;
    const int fits = Agents(p.id) ? 1 : (p.flags & kTsubasaPageFocused) ? 3 : 2;
    if (fits <= best) continue;
    best = fits;
    tab = p.id;
  }
  if (!tab || ![browser respondsToSelector:@selector(tsubasaProtocol:params:tab:done:)]) return done(headers);
  Cookies(url, tab, 2, ^(NSString* cookies) {
    if (cookies.length) headers[@"Cookie"] = cookies;
    done(headers);
  });
}

// --- When something lands ---

void Named(NSDictionary* f) {
  TsubasaSettings s;
  TsubasaCore* core = gHost.core;
  if (!core) return;
  tsubasa_core_settings(core, &s);
  if (!s.ai_names || !NSClassFromString(@"TsubasaNamer") || !TsubasaNamer.available) return;
  if (On(f[@"named"]) && !f[@"chrome"]) return;  // the person's own word
  if (Text(f[@"by"]).length) return;              // an agent has been told where it is
  NSString* original = Text(f[@"name"]);
  UTType* type = original.pathExtension.length ? [UTType typeWithFilenameExtension:original.pathExtension] : nil;
  const long long fid = Whole(f[@"id"]);
  [TsubasaNamer nameWithOriginal:original pageTitle:Text(f[@"title"]) address:Text(f[@"url"]) kind:type.localizedDescription ?: Text(f[@"mime"]) completion:^(NSString* name) {
    if (!name.length) return;
    NSString* ext = original.pathExtension;
    NSString* renamed = ext.length ? [name stringByAppendingPathExtension:ext] : name;
    if ([renamed caseInsensitiveCompare:original] == NSOrderedSame) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      // Not if it was renamed, moved or opened meanwhile.
      if ([Text([gFlights flight:fid][@"name"]) isEqualToString:original]) [gFlights rename:fid to:renamed done:nil];
    });
  }];
}

void Tell(NSDictionary* f) {
  if (NSApp.active || TsubasaIsOff(@"notify") || Number(f[@"spent"]) <= 5) return;
  TsubasaNotifyDownload(Whole(f[@"id"]), [NSString stringWithFormat:@"%@ has landed", Text(f[@"name"])],
                        [NSString stringWithFormat:@"%@, in %@.", TsubasaBytes(Number(f[@"size"])), Text(f[@"path"]).stringByDeletingLastPathComponent.lastPathComponent]);
}

void Landed(NSDictionary* f) {
  if (On(gFlights.settings[@"unpack"]) && [Text(f[@"kind"]) isEqualToString:@"archive"]) {
    TsubasaDownloadsUnpack(Text(f[@"path"]));
  } else {
    Named(f);
  }
  Tell(f);
}

// Everything has landed, the browser's own too.
void WhenDone() {
  const int what = gWhenDone;
  if (!what || TheirsFly() || OursFly()) return;
  gWhenDone = 0;
  // A minute's grace: somebody may be back.
  NSAlert* a = [[NSAlert alloc] init];
  a.messageText = what == 1 ? @"Everything has landed. The Mac goes to sleep in a minute." : @"Everything has landed. Tsubasa quits in a minute.";
  a.informativeText = @"As you asked, when the downloads were done.";
  [a addButtonWithTitle:@"Stay awake"];
  [a addButtonWithTitle:what == 1 ? @"Sleep now" : @"Quit now"];
  auto go = ^{
    if (what == 2) return [NSApp terminate:nil];
    [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/pmset"] arguments:@[ @"sleepnow" ] error:nil terminationHandler:nil];
  };
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    int landed = 0;
    for (NSDictionary* f in TsubasaDownloadItems()) landed += State(f) == TsubasaFlightLanded;
    fprintf(stderr, "tsubasa: downloads done: %s (%d landed)\n", what == 1 ? "sleep" : "quit", landed);
    return;
  }
  NSWindow* window = gHost.window;
  if (!window) return go();
  __block BOOL answered = NO;
  [a beginSheetModalForWindow:window completionHandler:^(NSModalResponse r) {
    if (answered) return;
    answered = YES;
    if (r == NSAlertSecondButtonReturn) go();
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (answered) return;
    answered = YES;
    [window endSheet:a.window];
    if (!TheirsFly() && !OursFly()) return go();
    gWhenDone = what;  // more is coming down: when that's done
  });
}

// --- The browser's own downloads ---

NSString* KeyOf(NSDictionary* d) {
  return [NSString stringWithFormat:@"%@|%lld", d[@"id"], Whole(d[@"began"])];  // its ids begin again once its history is cleared
}

// One of theirs has just landed: its file gets a mark, to know it by from now on. Another can have its
// place later.
void Mark(NSDictionary* d) {
  NSString* path = Text(d[@"path"]);
  struct stat st;
  if (!path.length || lstat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_size != Whole(d[@"size"])) return;
  NSString* mark = TsubasaMark(path);
  if (!mark) return;
  gMarks[KeyOf(d)] = mark;
  while (gMarks.count > 600) [gMarks removeObjectForKey:[gMarks.allKeys sortedArrayUsingComparator:^(NSString* x, NSString* y) { return [x compare:y options:NSNumericSearch]; }].firstObject];
  [gFlights setSetting:@"browserMarks" to:[gMarks copy]];
}

// One of theirs, said the way the engine says its own.
NSDictionary* Ours(NSDictionary* d) {
  const long long state = Whole(d[@"state"]), held = Whole(d[@"held"]);
  const double progress = Number(d[@"progress"]), began = Number(d[@"began"]), ended = Number(d[@"ended"]);
  NSString *name = Text(d[@"name"]), *path = state == 1 ? Text(d[@"path"]) : @"";
  // Just renamed: the file has its new name a moment before the browser says so.
  if (NSString* to = path.length ? gRenamed[d[@"id"] ?: @0] : nil; to && access(path.fileSystemRepresentation, F_OK)) {
    NSString* moved = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:to];
    if (!access(moved.fileSystemRepresentation, F_OK)) {
      name = to;
      path = moved;
    }
  }
  NSMutableDictionary* f = [@{
    @"id" : @(kBrowserIds + Whole(d[@"id"])), @"browser" : d[@"id"] ?: @0, @"name" : name, @"url" : Text(d[@"url"]), @"mime" : Text(d[@"mime"]),
    @"title" : Text(d[@"page"]), @"page" : Text(d[@"from"]), @"partition" : d[@"partition"] ?: @0, @"path" : path,
    @"state" : @(state == 1 ? TsubasaFlightLanded : state == 2 || held ? TsubasaFlightFailed : On(d[@"paused"]) ? TsubasaFlightPaused : TsubasaFlightFlying),
    @"kind" : Text(TsubasaDownloadsThink(@"kind", @{@"name" : name, @"mime" : Text(d[@"mime"])})),
    @"size" : d[@"size"] ?: @-1, @"got" : d[@"got"] ?: @0, @"speed" : d[@"speed"] ?: @0, @"left" : d[@"left"] ?: @-1,
    @"added" : @(began), @"landed" : @(ended), @"spent" : @(ended > began ? ended - began : 0),
  } mutableCopy];
  // All in one line, from the beginning.
  if (Number(d[@"size"]) > 0) f[@"feathers"] = @[ @[ @0, @1, @(Number(d[@"got"]) / Number(d[@"size"])), @YES ] ];
  // (A host that says only how far it is.)
  if (state == 0 && !d[@"got"]) f[@"note"] = progress >= 0 ? [NSString stringWithFormat:@"%.0f%%", progress * 100] : @"On its way";
  if (held) {
    f[@"why"] = @"held";
    f[@"error"] = held == 2 ? @"Held back: its connection wasn’t secure, so it could have been changed on the way. Keep it if you trust where it’s from."
                            : @"Held back: a file of this kind can harm the Mac. Keep it if you trust where it’s from.";
  } else if (state == 2) {
    NSString* why = Text(d[@"why"]);
    f[@"why"] = @"browser";
    f[@"error"] = why.length ? why : @"Cancelled.";
    f[@"resumes"] = @(On(d[@"resumes"]));
    // Over and done with, but for one the person hasn't seen fail yet.
    if (!why.length || ![gFell containsObject:d[@"id"]]) f[@"over"] = @YES;
  }
  if (d[@"was"]) f[@"was"] = d[@"was"];
  if (NSString* mark = gMarks[KeyOf(d)]; mark && state == 1) f[@"mark"] = mark;
  return f;
}

NSDictionary* TheirOwn(NSNumber* bid) {
  for (NSDictionary* d in gTheirs) {
    if ([d[@"id"] isEqual:bid]) return d;
  }
  return nil;
}

// A large file the browser has been at for a moment: Tsubasa asks the server for it as the browser did,
// and only if it's the same file, and the server sends parts, does the browser's own stop.
void TakeOver(NSNumber* bid) {
  NSDictionary* d = TheirOwn(bid);
  // Not one it holds back: that's for the person to say. Nor one they chose a place for.
  if (!gFlights || !d || !Flies(d) || On(d[@"asked"]) || TsubasaIsOff(@"takeOver") || [gHost agentInUseTab]) return;
  NSString *url = Text(d[@"url"]), *name = Text(d[@"name"]), *half = Text(d[@"half"]), *folder = Text(d[@"path"]).stringByDeletingLastPathComponent;
  const double size = Number(d[@"size"]);
  if (![url hasPrefix:@"http"] || !half.length || !folder.length || access(half.fileSystemRepresentation, R_OK)) return;
  if (size > 0 && (size < kTakeOver || Number(d[@"got"]) > 0.6 * size)) return;  // small, or nearly there
  const uint64_t logins = static_cast<uint64_t>(Whole(d[@"partition"]));
  NSString* page = Text(d[@"from"]);
  NSMutableDictionary* f = [@{@"url" : url, @"name" : name, @"mime" : Text(d[@"mime"]), @"title" : Text(d[@"page"]), @"page" : page, @"space" : @(SpaceOf(page, logins)), @"partition" : @(logins), @"chrome" : bid} mutableCopy];
  if (![folder isEqualToString:[gFlights folderFor:f]]) f[@"folder"] = folder;
  [gFlights take:f like:half atLeast:kTakeOver took:^(NSDictionary* flight) {
    if (!flight) return;
    // Finished, stopped or paused meanwhile.
    if (!TheirOwn(bid) || !Flies(TheirOwn(bid))) {
      [gFlights remove:@[ flight[@"id"] ]];
      return;
    }
    if (getenv("TSUBASA_TEST_OFFSCREEN")) fprintf(stderr, "tsubasa: took over %s\n", name.UTF8String);
    [gHost download:bid.unsignedIntValue action:2];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [gHost download:bid.unsignedIntValue action:3]; });
  }];
}

}  // namespace

// --- What the window uses ---

void TsubasaStartDownloads(NSString* folder, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> browser) {
  if (gFlights) return;
  gHost = host;
  gBrowser = browser;
  gFlights = [[TsubasaFlights alloc] initWithFolder:folder];
  if (!gFlights) return;
  NSDictionary* marks = gFlights.settings[@"browserMarks"];
  gMarks = [marks isKindOfClass:NSDictionary.class] ? [marks mutableCopy] : [NSMutableDictionary dictionary];
  if (!gWatchers) gWatchers = [NSHashTable hashTableWithOptions:NSHashTableWeakMemory | NSHashTableObjectPointerPersonality];
  gFlights.papers = ^(NSString* url, NSDictionary* flight, void (^done)(NSDictionary<NSString*, NSString*>*)) { Papers(url, flight, done); };
  gFlights.landed = ^(NSDictionary* f) { Landed(f); };
  gFlights.failed = ^(NSDictionary* f) {
    if (!NSApp.active && !TsubasaIsOff(@"notify")) TsubasaNotifyDownload(Whole(f[@"id"]), [NSString stringWithFormat:@"%@ couldn’t be downloaded", Text(f[@"name"])], Text(f[@"error"]));
  };
  gFlights.tookOff = ^(NSDictionary* f) { [gHost downloadTookOff:Text(f[@"name"])]; };
  gFlights.allDone = ^{ WhenDone(); };
  gToken = [gFlights watch:^{ Changed(); }];
}

TsubasaFlights* TsubasaTheFlights(void) {
  return gFlights;
}
id<TsubasaViewsHost> TsubasaDownloadsHost(void) {
  return gHost;
}
BOOL TsubasaDownloadsOn(id<TsubasaViewsHost> host) {
  return gFlights && gHost == host;
}
void TsubasaSaveDownloads(void) {
  [gFlights save];
}

// What's set for what lands holds for the browser's own too.
void TheirsLanded(NSDictionary* d) {
  Mark(d);
  NSDictionary* f = Ours(d);
  if (On(gFlights.settings[@"unpack"]) && [f[@"kind"] isEqual:@"archive"] && There(f)) TsubasaDownloadsUnpack(f[@"path"]);
  Tell(f);
}

void TsubasaBrowserDownloads(id<TsubasaViewsHost> host, NSArray<NSDictionary<NSString*, id>*>* downloads) {
  if (gHost != host || !gFlights) return;
  const BOOL first = gKnown == nil;
  if (first) {
    gKnown = [NSMutableSet set];
    gFell = [NSMutableSet set];
  }
  NSMutableSet *flew = [NSMutableSet set], *here = [NSMutableSet set];
  for (NSDictionary* d in gTheirs) {
    if (!d[@"id"]) continue;
    if (Whole(d[@"state"]) == 0) [here addObject:d[@"id"]];
    if (Flies(d)) [flew addObject:d[@"id"]];
  }
  gTheirs = [downloads copy] ?: @[];
  BOOL done = NO;
  for (NSDictionary* d in gTheirs) {
    NSNumber* bid = [d[@"id"] isKindOfClass:NSNumber.class] ? d[@"id"] : nil;
    if (!bid) continue;
    const long long state = Whole(d[@"state"]);
    if ([gRenamed[bid] isEqualToString:Text(d[@"name"])]) [gRenamed removeObjectForKey:bid];
    const BOOL known = [gKnown containsObject:bid];
    [gKnown addObject:bid];
    if (state == 0) [gFell removeObject:bid];
    // (A small one can be down before it was ever seen on its way.)
    const BOOL now = [here containsObject:bid] || (!first && !known);
    if (state == 1 && now) TheirsLanded(d);
    if (state == 2 && now && Text(d[@"why"]).length) {
      [gFell addObject:bid];
      if (!NSApp.active && !TsubasaIsOff(@"notify")) TsubasaNotifyDownload(kBrowserIds + bid.longLongValue, [NSString stringWithFormat:@"%@ couldn’t be downloaded", Text(d[@"name"])], Text(d[@"why"]));
    }
    // The last thing in the air was one of these. (Stopped by hand, somebody's here.)
    done |= !Flies(d) && [flew containsObject:bid] && ![gStopped containsObject:bid];
    if (known || state != 0) continue;
    if (!gAgent && [gBrowser respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) {
      if (const TsubasaTab tab = Front()) {
        [gBrowser tsubasaRunScript:@"navigator.userAgent" inTab:tab done:^(id agent) { gAgent = Text(agent).length ? agent : nil; }];
      }
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ TakeOver(bid); });
  }
  Changed();
  if (done) WhenDone();
}

void TsubasaBrowserRenames(uint32_t download, NSString* name) {
  if (!gRenamed) gRenamed = [NSMutableDictionary dictionary];
  gRenamed[@(download)] = name;
}

// The folder and the rules, for the browser's own too.
NSString* TsubasaFolderForDownload(NSDictionary<NSString*, NSString*>* file) {
  if (!gFlights || (!Text(gFlights.settings[@"folder"]).length && ![gFlights.settings[@"rules"] count])) return nil;
  NSString* folder = [gFlights folderFor:@{@"url" : Text(file[@"url"]), @"page" : Text(file[@"from"]), @"mime" : Text(file[@"mime"]), @"name" : Text(file[@"name"])}];
  // One on a disk that's away: the browser's own, sooner than nowhere.
  return [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil] && !access(folder.fileSystemRepresentation, W_OK) ? folder : nil;
}

// The page menu's Download Link. A plain http file from a secure page is the browser's: it holds it back
// until the person has said.
BOOL TsubasaDownloadLink(id<TsubasaViewsHost> host, NSString* url, TsubasaTab tab, BOOL start) {
  if (!TsubasaDownloadsOn(host) || ![url hasPrefix:@"http"]) return NO;
  NSMutableDictionary* f = TsubasaDownloadFrom(url, tab);
  if ([Text(f[@"page"]) hasPrefix:@"https:"] && ![url hasPrefix:@"https:"]) return NO;
  if (!start) return YES;
  f[@"now"] = @YES;
  [gFlights add:@[ f ]];
  return YES;
}

BOOL TsubasaIsOff(NSString* setting) {
  id v = gFlights.settings[setting];
  return [v isKindOfClass:NSNumber.class] && ![v boolValue];
}
id TsubasaDownloadsSetting(NSString* key) {
  return gFlights.settings[key];
}
void TsubasaSetDownloadsSetting(NSString* key, id value) {
  [gFlights setSetting:key to:value];
}

// What the bar's button shows: how many are in the air, and how far along (0–1).
NSUInteger TsubasaDownloadsInTheAir(double* progress) {
  double done = 0;
  NSUInteger count = 0;
  for (NSDictionary* f in TsubasaDownloadItems()) {
    if (State(f) != TsubasaFlightFlying) continue;
    ++count;
    done += Number(f[@"size"]) > 0 ? Number(f[@"got"]) / Number(f[@"size"]) : 0.1;
  }
  if (progress) *progress = count ? done / count : 0;
  return count;
}

void TsubasaDownloadNotified(long long item) {
  if (There(TsubasaDownloadItem(item))) return TsubasaDownloadsDo(@"show", @[ @(item) ]);
  [NSApp activateIgnoringOtherApps:YES];
  [gHost showDownloads:item];
}

// --- The list ---

// (One that was saved over has often lost its mark: that's the person's work by now.)
BOOL TsubasaDownloadSure(NSDictionary<NSString*, id>* f) {
  if (State(f) != TsubasaFlightLanded || !There(f)) return NO;
  if (Text(f[@"mark"]).length) return [TsubasaMarkOf(f[@"path"]) isEqualToString:f[@"mark"]];
  return static_cast<long long>([NSFileManager.defaultManager attributesOfItemAtPath:f[@"path"] error:nil].fileSize) == Whole(f[@"size"]);
}
BOOL TsubasaDownloadThere(NSDictionary<NSString*, id>* f) {
  NSString* path = Text(f[@"path"]);
  if (!path.length || access(path.fileSystemRepresentation, F_OK)) return NO;
  NSString *mark = Text(f[@"mark"]), *its = mark.length ? TsubasaMarkOf(path) : @"";
  return !its.length || [its isEqualToString:mark];
}

NSArray<NSDictionary<NSString*, id>*>* TsubasaDownloadItems(void) {
  NSMutableArray* all = [gFlights.flights mutableCopy] ?: [NSMutableArray array];
  for (NSDictionary* d in gTheirs) [all addObject:Ours(d)];
  [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    const double x = Number(a[State(a) == TsubasaFlightLanded || a[@"over"] ? @"landed" : @"added"]), y = Number(b[State(b) == TsubasaFlightLanded || b[@"over"] ? @"landed" : @"added"]);
    return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
  }];
  return all;
}
NSDictionary<NSString*, id>* TsubasaDownloadItem(long long item) {
  if (!Theirs(item)) return [gFlights flight:item];
  NSDictionary* d = TheirOwn(@(item - kBrowserIds));
  return d ? Ours(d) : nil;
}
id TsubasaWatchDownloads(dispatch_block_t changed) {
  if (!gWatchers) return nil;
  NSMutableDictionary* token = [NSMutableDictionary dictionaryWithObject:[changed copy] forKey:@"run"];
  [gWatchers addObject:token];
  return token;
}

NSDictionary<NSString*, id>* TsubasaDownloadsLog(void) {
  double files = 0, bytes = 0, spent = 0, best = 0;
  NSMutableDictionary<NSString*, NSNumber*>* kinds = [NSMutableDictionary dictionary];
  for (NSDictionary* f in TsubasaDownloadItems()) {
    if (State(f) != TsubasaFlightLanded) continue;
    const double size = std::max(0.0, Number(f[@"size"])), took = Number(f[@"spent"]);
    ++files;
    bytes += size;
    spent += took;
    // Over in a blink says nothing about how fast it was.
    if (took >= 1) best = std::max(best, size / took);
    NSString* kind = Text(f[@"kind"]).length ? f[@"kind"] : @"other";
    kinds[kind] = @(kinds[kind].doubleValue + size);
  }
  return @{@"files" : @(files), @"bytes" : @(bytes), @"spent" : @(spent), @"best" : @(best), @"kinds" : kinds};
}

NSString* TsubasaDownloadSpecies(double bytes) {
  if (bytes < 0) return @"a bird nobody has weighed";
  if (bytes < 1e6) return @"a goldcrest";
  if (bytes < 1e7) return @"a wren";
  if (bytes < 1e8) return @"a swallow";
  if (bytes < 1e9) return @"a gull";
  if (bytes < 1e10) return @"a heron";
  return @"an albatross";
}

NSString* TsubasaDownloadDetail(NSDictionary<NSString*, id>* f) {
  const double size = Number(f[@"size"]), got = Number(f[@"got"]);
  NSString *site = HostOf(Text(f[@"page"]).length ? f[@"page"] : Text(f[@"url"])), *note = Text(f[@"note"]);
  NSMutableArray* parts = [NSMutableArray array];
  switch (State(f)) {
    case TsubasaFlightFlying:
      if (note.length) {
        [parts addObject:note];
        break;
      }
      [parts addObject:size > 0 ? [NSString stringWithFormat:@"%@ of %@", TsubasaBytes(got), TsubasaBytes(size)] : TsubasaBytes(got)];
      [parts addObject:TsubasaSpeed(Number(f[@"speed"]))];
      if (Number(f[@"left"]) >= 0) [parts addObject:TsubasaTimeLeft(Number(f[@"left"]))];
      return [parts componentsJoinedByString:@"  ·  "];
    case TsubasaFlightWaiting:
      [parts addObject:note.length ? note : @"Waits its turn"];
      if (got > 0 && size > 0) [parts addObject:[NSString stringWithFormat:@"%.0f%% here", got / size * 100]];
      break;
    case TsubasaFlightPaused:
      [parts addObject:@"Paused"];
      if (size > 0) [parts addObject:[NSString stringWithFormat:@"%@ of %@", TsubasaBytes(got), TsubasaBytes(size)]];
      break;
    case TsubasaFlightFailed: return Text(f[@"error"]);
    default:
      if (size >= 0) [parts addObject:TsubasaBytes(size)];
      break;
  }
  if (site.length) [parts addObject:site];
  if (Text(f[@"by"]).length) [parts addObject:[@"for " stringByAppendingString:f[@"by"]]];
  if (State(f) == TsubasaFlightLanded) {
    if (Text(f[@"was"]).length) [parts addObject:[@"was " stringByAppendingString:f[@"was"]]];
    if (Text(f[@"path"]).length && !There(f)) [parts addObject:@"moved or deleted since"];
  }
  return [parts componentsJoinedByString:@"  ·  "];
}

// --- What can be done with them ---

void TsubasaDownloadsUnpack(NSString* path) {
  if (!path.length) return;
  // Archive Utility: what it unpacks keeps the mark that it's from the web.
  NSURL* app = [NSURL fileURLWithPath:@"/System/Library/CoreServices/Applications/Archive Utility.app"];
  if (getenv("TSUBASA_TEST_OFFSCREEN")) {
    fprintf(stderr, "tsubasa: unpack %s\n", path.lastPathComponent.UTF8String);
    return;
  }
  NSWorkspaceOpenConfiguration* c = [NSWorkspaceOpenConfiguration configuration];
  c.activates = NO;
  [NSWorkspace.sharedWorkspace openURLs:@[ [NSURL fileURLWithPath:path] ] withApplicationAtURL:app configuration:c completionHandler:nil];
}

void TsubasaRenameDownload(long long item, NSString* name) {
  if (!Theirs(item)) {
    return [gFlights rename:item to:name done:^(NSString* named) {
      if (!named) NSBeep();
    }];
  }
  id<TsubasaWindowDelegate> browser = gBrowser;
  if (!There(TsubasaDownloadItem(item)) || [name containsString:@"/"]) return NSBeep();
  TsubasaBrowserRenames(static_cast<uint32_t>(item - kBrowserIds), name);
  [browser tsubasaRenameDownload:static_cast<uint32_t>(item - kBrowserIds) to:name];
}

void TsubasaDownloadsDo(NSString* what, NSArray<NSNumber*>* items) {
  if (items.count > 1 && [@[ @"again", @"trash", @"remove" ] containsObject:what]) {
    // Of several, those it's meant for.
    NSMutableArray* some = [NSMutableArray array];
    BOOL landed = NO;
    for (NSNumber* n in items) landed |= State(TsubasaDownloadItem(n.longLongValue)) == TsubasaFlightLanded;
    for (NSNumber* n in items) {
      NSDictionary* f = TsubasaDownloadItem(n.longLongValue);
      const int state = State(f);
      const BOOL over = state == TsubasaFlightLanded || (state == TsubasaFlightFailed && Number(f[@"got"]) <= 0);
      const BOOL yes = [what isEqualToString:@"trash"]    ? state == TsubasaFlightLanded
                       : [what isEqualToString:@"remove"] ? !landed || over  // what's still coming isn't cleared away with the rest
                                                          : state != TsubasaFlightFlying && state != TsubasaFlightWaiting && (!landed || over);
      if (yes) [some addObject:n];
    }
    items = some;
  }
  NSMutableArray<NSNumber*>*ours = [NSMutableArray array], *theirs = [NSMutableArray array];
  for (NSNumber* n in items) [Theirs(n.longLongValue) ? theirs : ours addObject:n];
  // The browser's own are asked of the browser.
  for (NSNumber* n in theirs) {
    const uint32_t bid = static_cast<uint32_t>(n.longLongValue - kBrowserIds);
    if (!gStopped) gStopped = [NSMutableSet set];
    if ([what isEqualToString:@"cancel"] || [what isEqualToString:@"remove"]) [gStopped addObject:@(bid)];
    NSDictionary* f = TsubasaDownloadItem(n.longLongValue);
    if ([what isEqualToString:@"open"]) [gHost download:bid action:0];
    else if ([what isEqualToString:@"show"]) [gHost download:bid action:1];
    else if ([what isEqualToString:@"cancel"]) [gHost download:bid action:2];
    else if ([what isEqualToString:@"remove"]) [gHost download:bid action:3];
    else if ([what isEqualToString:@"pause"]) [gHost download:bid action:4];
    else if ([what isEqualToString:@"dare"] && [f[@"why"] isEqual:@"held"]) [gHost download:bid action:6];
    else if ([what isEqualToString:@"resume"] && (State(f) == TsubasaFlightPaused || On(f[@"resumes"]))) [gHost download:bid action:5];
    else if ([what isEqualToString:@"unpack"]) TsubasaDownloadsUnpack(There(f) ? Text(f[@"path"]) : @"");
    else if ([what isEqualToString:@"trash"]) {
      if (TsubasaDownloadSure(f)) {
        Trash(f);
        [gHost download:bid action:3];
      } else {
        NSBeep();
      }
    } else if ([what isEqualToString:@"again"] || [what isEqualToString:@"resume"]) {
      // Again, with Tsubasa's own.
      if (![Text(f[@"url"]) hasPrefix:@"http"] || [f[@"why"] isEqual:@"held"]) continue;
      NSString* page = Text(f[@"page"]);
      const uint64_t logins = static_cast<uint64_t>(Whole(f[@"partition"]));
      [gFlights add:@[ @{@"url" : f[@"url"], @"title" : Text(f[@"title"]), @"page" : page, @"space" : @(SpaceOf(page, logins)), @"partition" : @(logins), @"now" : @(theirs.count == 1)} ]];
      if (State(f) != TsubasaFlightLanded) [gHost download:bid action:3];
    }
  }
  if ([what isEqualToString:@"copy"]) {
    NSMutableArray* urls = [NSMutableArray array];
    for (NSNumber* n in items) [urls addObject:Text(TsubasaDownloadItem(n.longLongValue)[@"url"])];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:[urls componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
    return;
  }
  if ([what isEqualToString:@"page"]) {
    NSString* page = Text(TsubasaDownloadItem(items.firstObject.longLongValue)[@"page"]);
    if (page.length) [gHost openText:page inTab:0];
    return;
  }
  if (!ours.count) return;
  if ([what isEqualToString:@"open"] || [what isEqualToString:@"show"]) {
    NSMutableArray<NSURL*>* files = [NSMutableArray array];
    for (NSNumber* n in ours) {
      NSDictionary* f = [gFlights flight:n.longLongValue];
      if (There(f)) [files addObject:[NSURL fileURLWithPath:f[@"path"]]];
    }
    if (!files.count) return NSBeep();
    if (getenv("TSUBASA_TEST_OFFSCREEN")) {
      fprintf(stderr, "tsubasa: %s %s\n", what.UTF8String, files.firstObject.lastPathComponent.UTF8String);
    } else if ([what isEqualToString:@"show"]) {
      [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:files];
    } else {
      for (NSURL* u in files) [NSWorkspace.sharedWorkspace openURL:u];
    }
  } else if ([what isEqualToString:@"pause"]) {
    [gFlights pause:ours];
  } else if ([what isEqualToString:@"resume"]) {
    [gFlights resume:ours];
  } else if ([what isEqualToString:@"dare"]) {
    if (items.count == 1) [gFlights dare:ours.firstObject.longLongValue];
  } else if ([what isEqualToString:@"now"]) {
    for (NSNumber* n in ours) [gFlights now:n.longLongValue];
  } else if ([what isEqualToString:@"next"] || [what isEqualToString:@"last"]) {
    long long first = 0;
    double order = 1e18;
    for (NSDictionary* f in gFlights.flights) {
      if (State(f) != TsubasaFlightWaiting || [ours containsObject:f[@"id"]] || Number(f[@"order"]) >= order) continue;
      order = Number(f[@"order"]);
      first = Whole(f[@"id"]);
    }
    for (NSNumber* n in ours) [gFlights place:n.longLongValue before:[what isEqualToString:@"next"] ? first : 0];
  } else if ([what isEqualToString:@"again"]) {
    for (NSNumber* n in ours) [gFlights again:n.longLongValue];
  } else if ([what isEqualToString:@"cancel"] || [what isEqualToString:@"remove"]) {
    [gFlights remove:ours];
  } else if ([what isEqualToString:@"trash"]) {
    NSMutableArray* gone = [NSMutableArray array];
    for (NSNumber* n in ours) {
      NSDictionary* f = [gFlights flight:n.longLongValue];
      if (State(f) != TsubasaFlightLanded) continue;
      if (TsubasaDownloadSure(f)) Trash(f);
      else if (There(f)) continue;  // changed since: left where it is
      [gone addObject:n];
    }
    if (gone.count < ours.count) NSBeep();
    [gFlights remove:gone];
  } else if ([what isEqualToString:@"unpack"]) {
    for (NSNumber* n in ours) TsubasaDownloadsUnpack(Text([gFlights flight:n.longLongValue][@"path"]));
  }
}

NSMenu* TsubasaDownloadMenu(NSArray<NSNumber*>* items, TsubasaDownloadsAsk ask) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  menu.autoenablesItems = NO;
  NSDictionary* f = TsubasaDownloadItem(items.firstObject.longLongValue);
  if (!f) return menu;
  const BOOL one = items.count == 1, theirs = Theirs(Whole(f[@"id"]));
  BOOL landed = NO, moving = NO, stopped = NO, waiting = NO, there = NO, sure = NO, held = one && [f[@"why"] isEqual:@"held"];
  for (NSNumber* n in items) {
    NSDictionary* x = TsubasaDownloadItem(n.longLongValue);
    landed |= State(x) == TsubasaFlightLanded;
    there |= State(x) == TsubasaFlightLanded && There(x);
    sure |= TsubasaDownloadSure(x);
    waiting |= State(x) == TsubasaFlightWaiting;
    moving |= State(x) == TsubasaFlightFlying || State(x) == TsubasaFlightWaiting;
    stopped |= State(x) == TsubasaFlightPaused || (State(x) == TsubasaFlightFailed && ![x[@"why"] isEqual:@"held"]);
  }
  auto add = ^(NSString* title, NSString* symbol, NSString* what) {
    [menu addItem:TsubasaMenuItem(title, symbol, ^{ TsubasaDownloadsDo(what, items); })];
  };
  auto asks = ^(NSString* title, NSString* symbol, NSString* what) {
    [menu addItem:TsubasaMenuItem(title, symbol, ^{ ask(what, items); })];
  };
  auto line = ^{
    if (menu.numberOfItems && !menu.itemArray.lastObject.separatorItem) [menu addItem:NSMenuItem.separatorItem];
  };
  if (there) {
    add(@"Open", @"arrow.up.forward.app", @"open");
    add(@"Show in Finder", @"folder", @"show");
    if ([Text(f[@"kind"]) isEqualToString:@"archive"]) add(@"Unpack", @"archivebox", @"unpack");
    if (one) asks(@"Rename…", @"character.cursor.ibeam", @"rename");
  }
  if (moving) add(@"Pause", @"pause.fill", @"pause");
  if (one && [f[@"why"] isEqual:@"danger"]) add(@"Get it anyway", @"exclamationmark.shield", @"dare");
  else if (held) add(@"Keep it", @"checkmark.shield", @"dare");
  else if (stopped) add(State(f) == TsubasaFlightFailed ? @"Try again" : @"Resume", @"play.fill", @"resume");
  if (one && State(f) == TsubasaFlightFailed && [f[@"why"] isEqual:@"sum"]) {
    [menu addItem:TsubasaMenuItem(@"Keep it anyway", @"checkmark.shield", ^{ [gFlights keepAnyway:Whole(f[@"id"])]; })];
  }
  if (waiting) {
    add(@"Start now", @"bolt.fill", @"now");
    add(@"Next in line", @"arrow.up.to.line", @"next");
    add(@"Last in line", @"arrow.down.to.line", @"last");
  }
  if (!theirs && (moving || stopped)) {
    line();
    asks(@"Limit its speed…", @"tortoise", @"limit");
    asks(@"Start at a time…", @"clock", @"at");
    if (one) {
      NSMenuItem* wings = [[NSMenuItem alloc] initWithTitle:@"Connections" action:nil keyEquivalent:@""];
      wings.image = [NSImage imageWithSystemSymbolName:@"point.3.connected.trianglepath.dotted" accessibilityDescription:nil];
      NSMenu* counts = [[NSMenu alloc] initWithTitle:@""];
      const long long own = Whole(f[@"wings"]);
      for (NSNumber* n in @[ @0, @1, @2, @4, @6, @8, @12, @16 ]) {
        NSMenuItem* i = TsubasaMenuItem(n.intValue ? n.stringValue : [NSString stringWithFormat:@"As usual (%@)", gFlights.settings[@"wings"]], nil, ^{ [gFlights set:@"wings" to:n flight:Whole(f[@"id"])]; });
        i.state = own == n.longLongValue ? NSControlStateValueOn : NSControlStateValueOff;
        [counts addItem:i];
      }
      wings.submenu = counts;
      [menu addItem:wings];
      asks(@"Check it against a checksum…", @"checkmark.seal", @"sum");
      asks(@"Add a mirror…", @"arrow.triangle.branch", @"mirror");
      asks(@"Give it a new address…", @"link.badge.plus", @"url");
      asks(@"Sign in to its server…", @"key", @"login");
    }
  }
  line();
  if (one && Text(f[@"page"]).length) add(@"Go to its page", @"safari", @"page");
  add(items.count > 1 ? @"Copy addresses" : @"Copy address", @"link", @"copy");
  if ((landed || stopped) && !(one && [f[@"why"] isEqual:@"danger"])) add(@"Download again", @"arrow.clockwise", @"again");
  line();
  if (landed) {
    add(@"Remove from the list", @"minus.circle", @"remove");
    if (sure) add(@"Move to Trash", @"trash", @"trash");
  } else {
    add(held ? @"Throw it away" : @"Cancel", @"xmark", theirs && moving ? @"cancel" : @"remove");
  }
  return menu;
}

NSMenu* TsubasaDownloadsSpeedMenu(TsubasaDownloadsAsk ask) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  const double now = Number(gFlights.settings[@"limit"]);
  BOOL listed = now == 0;
  for (NSNumber* n in @[ @0, @500000, @1000000, @2000000, @5000000, @10000000, @25000000 ]) {
    NSMenuItem* i = TsubasaMenuItem(n.intValue ? TsubasaSpeed(n.doubleValue) : @"As fast as it goes", n.intValue ? nil : @"hare", ^{ [gFlights setSetting:@"limit" to:n]; });
    i.state = n.doubleValue == now ? NSControlStateValueOn : NSControlStateValueOff;
    listed |= n.doubleValue == now;
    [menu addItem:i];
  }
  NSMenuItem* own = TsubasaMenuItem(listed ? @"Another limit…" : [NSString stringWithFormat:@"Another limit… (%@)", TsubasaSpeed(now)], @"tortoise", ^{ ask(@"allLimit", @[]); });
  own.state = listed ? NSControlStateValueOff : NSControlStateValueOn;
  [menu addItem:own];
  [menu addItem:NSMenuItem.separatorItem];
  const BOOL hours = On(gFlights.settings[@"hours"]);
  const long long from = Whole(gFlights.settings[@"from"]), to = Whole(gFlights.settings[@"to"]);
  NSMenuItem* night = TsubasaMenuItem([NSString stringWithFormat:@"Only between %02lld:%02lld and %02lld:%02lld", from / 60, from % 60, to / 60, to % 60], @"moon.stars", ^{ [gFlights setSetting:@"hours" to:@(!hours)]; });
  night.state = hours ? NSControlStateValueOn : NSControlStateValueOff;
  [menu addItem:night];
  [menu addItem:NSMenuItem.separatorItem];
  NSMenuItem* most = [[NSMenuItem alloc] initWithTitle:@"Files at once" action:nil keyEquivalent:@""];
  NSMenu* counts = [[NSMenu alloc] initWithTitle:@""];
  for (NSNumber* n in @[ @1, @2, @3, @5, @8, @12, @20 ]) {
    NSMenuItem* i = TsubasaMenuItem(n.stringValue, nil, ^{ [gFlights setSetting:@"most" to:n]; });
    i.state = [gFlights.settings[@"most"] isEqual:n] ? NSControlStateValueOn : NSControlStateValueOff;
    [counts addItem:i];
  }
  most.submenu = counts;
  [menu addItem:most];
  return menu;
}

int TsubasaDownloadsWhenDone(void) {
  return gWhenDone;
}
void TsubasaSetDownloadsWhenDone(int what) {
  gWhenDone = what;
  Changed();
}
NSMenu* TsubasaDownloadsDoneMenu(void) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  NSMenuItem* head = [NSMenuItem sectionHeaderWithTitle:@"When everything has landed"];
  [menu addItem:head];
  NSArray* names = @[ @"Nothing", @"Sleep the Mac", @"Quit Tsubasa" ];
  NSArray* symbols = @[ @"sun.max", @"moon.zzz", @"power" ];
  for (int i = 0; i < 3; ++i) {
    NSMenuItem* item = TsubasaMenuItem(names[static_cast<NSUInteger>(i)], symbols[static_cast<NSUInteger>(i)], ^{ TsubasaSetDownloadsWhenDone(i); });
    item.state = gWhenDone == i ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:item];
  }
  return menu;
}

// --- Files on a page ---

NSMutableDictionary<NSString*, id>* TsubasaDownloadFrom(NSString* url, TsubasaTab tab) {
  NSMutableDictionary* f = [@{@"url" : url} mutableCopy];
  if (!tab) tab = Front();
  uint32_t space = 0;
  BOOL found = NO;
  for (const TsubasaPageInfo& p : Pages()) {
    if (p.id != tab) continue;
    space = p.space;
    found = YES;
    if (p.url && !strncmp(p.url, "http", 4)) f[@"page"] = @(p.url);
    if (p.title) f[@"title"] = @(p.title);
  }
  if (found) {
    f[@"space"] = @(space);
    f[@"partition"] = @(LoginsOf(space));
  }
  return f;
}

void TsubasaPageClick(NSString* selector) {
  const TsubasaTab tab = Front();
  NSString* script = [NSString stringWithFormat:@"(() => { const r = document.querySelector('%@').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2] })()", selector];
  [gBrowser tsubasaRunScript:script inTab:tab done:^(id at) {
    if (![at isKindOfClass:NSArray.class] || [at count] != 2) return;
    for (NSString* type in @[ @"mousePressed", @"mouseReleased" ]) {
      [gBrowser tsubasaProtocol:@"Input.dispatchMouseEvent" params:@{@"type" : type, @"x" : at[0], @"y" : at[1], @"button" : @"right", @"clickCount" : @1} tab:tab done:^(NSDictionary*, NSString* error) {
        if (error.length) fprintf(stderr, "tsubasa: right click: %s\n", error.UTF8String);
      }];
    }
  }];
}

void TsubasaFilesOnPage(TsubasaTab tab, void (^done)(NSArray<NSDictionary<NSString*, id>*>*)) {
  NSString* script = PageScript();
  if (!script || !gBrowser) return done(@[]);
  [gBrowser tsubasaRunScript:script inTab:tab done:^(id found) {
    NSMutableArray* files = [NSMutableArray array];
    for (NSDictionary* x in [found isKindOfClass:NSArray.class] ? found : @[]) {
      if (![x isKindOfClass:NSDictionary.class] || !Text(x[@"u"]).length) continue;
      NSMutableDictionary* f = [x mutableCopy];
      NSString* name = Text(TsubasaDownloadsThink(@"clean", @{@"name" : Text(x[@"n"])}));
      if (!name.length) name = Text(TsubasaDownloadsThink(@"name", @{@"url" : x[@"u"], @"disposition" : @"", @"mime" : @""}));
      f[@"n"] = name;
      NSString* kind = Text(TsubasaDownloadsThink(@"kind", @{@"name" : name, @"mime" : @""}));
      f[@"k"] = [kind isEqualToString:@"other"] && Text(x[@"k"]).length ? x[@"k"] : kind;
      [files addObject:f];
    }
    done(files);
  }];
}

// --- Agents (`tsubasa downloads …`) ---

namespace {

NSMutableDictionary<NSString*, NSArray<NSNumber*>*>* gAsked;  // what each agent added last: `wait` alone is for those

// d12: Tsubasa's own; b7: the browser's.
NSString* NameOf(long long item) {
  return Theirs(item) ? [NSString stringWithFormat:@"b%lld", item - kBrowserIds] : [NSString stringWithFormat:@"d%lld", item];
}
long long ItemCalled(NSString* name) {
  if ([name rangeOfString:@"^[db][0-9]{1,9}$" options:NSRegularExpressionSearch].location == NSNotFound) return 0;
  const long long n = [name substringFromIndex:1].longLongValue, item = [name hasPrefix:@"b"] ? kBrowserIds + n : n;
  return TsubasaDownloadItem(item) ? item : 0;
}
BOOL Coming(NSDictionary* f) {
  return State(f) == TsubasaFlightFlying || State(f) == TsubasaFlightWaiting;
}
// Stopped as dangerous, or held back: whether it's kept is only the person's to say.
BOOL TheirSay(NSDictionary* f) {
  return State(f) == TsubasaFlightFailed && [@[ @"held", @"danger" ] containsObject:Text(f[@"why"])];
}
BOOL AgentsOwn(NSDictionary* f) {
  return Text(f[@"by"]).length > 0;
}

// "d12 43% ubuntu.iso · 2.1 GB of 5 GB · 31 MB/s · 2 min left"
NSString* Line(NSDictionary* f) {
  const double size = Number(f[@"size"]), got = Number(f[@"got"]);
  NSString *how = @"", *more = [TsubasaDownloadDetail(f) stringByReplacingOccurrencesOfString:@"  ·  " withString:@" · "];
  switch (State(f)) {
    case TsubasaFlightFlying:
      how = size > 0 ? [NSString stringWithFormat:@"%.0f%%", floor(got / size * 100)] : @"on its way";
      if (got <= 0 && !Text(f[@"note"]).length) more = @"just begun";
      break;
    case TsubasaFlightWaiting: how = @"waiting"; break;
    case TsubasaFlightPaused:
      how = @"paused";
      more = size > 0 ? [NSString stringWithFormat:@"%@ of %@", TsubasaBytes(got), TsubasaBytes(size)] : @"";
      break;
    case TsubasaFlightLanded:
      how = @"landed";
      more = [NSString stringWithFormat:@"%@ · %@", TsubasaBytes(size), There(f) ? f[@"path"] : @"moved or deleted since"];
      break;
    default:
      how = TheirSay(f) ? @"held back" : f[@"over"] ? @"stopped" : @"failed";
      if (TheirSay(f)) more = [more stringByAppendingString:@" (only the person can keep it, in Downloads)"];
      break;
  }
  return [NSString stringWithFormat:@"%@ %@ %@%@%@", NameOf(Whole(f[@"id"])), how, Text(f[@"name"]), more.length ? [@" · " stringByAppendingString:more] : @"", AgentsOwn(f) ? @"" : @" (the person's)"];
}
NSString* Lines(NSArray<NSNumber*>* items) {
  NSMutableArray* lines = [NSMutableArray array];
  for (NSNumber* n in items) {
    NSDictionary* f = TsubasaDownloadItem(n.longLongValue);
    [lines addObject:f ? Line(f) : [NameOf(n.longLongValue) stringByAppendingString:@" is gone (cancelled, or cleared away)"]];
  }
  return [lines componentsJoinedByString:@"\n"];
}

// Looks again until it's `over`, or for `secs` at most.
void Until(CFTimeInterval end, BOOL (^over)(void), dispatch_block_t then) {
  if (over() || CACurrentMediaTime() > end) return then();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ Until(end, over, then); });
}
BOOL None(NSArray<NSNumber*>* items, BOOL (^is)(NSDictionary* f)) {
  for (NSNumber* n in items) {
    NSDictionary* f = TsubasaDownloadItem(n.longLongValue);
    if (f && is(f)) return NO;
  }
  return YES;
}

NSString* ListFor(NSString* words) {
  NSMutableArray *coming = [NSMutableArray array], *rest = [NSMutableArray array];
  for (NSDictionary* f in TsubasaDownloadItems()) {
    NSString* all = [@[ Text(f[@"name"]), Text(f[@"was"]), Text(f[@"url"]), Text(f[@"title"]), Text(f[@"page"]) ] componentsJoinedByString:@"\n"];
    if (words.length && [all rangeOfString:words options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
    [Coming(f) || State(f) == TsubasaFlightPaused || TheirSay(f) ? coming : rest addObject:Line(f)];
  }
  [coming addObjectsFromArray:rest];
  if (!coming.count) return words.length ? @"no download matches" : @"no downloads yet (tsubasa downloads add <ref | url>)";
  const NSUInteger most = 30;
  if (coming.count > most) {
    NSString* more = [NSString stringWithFormat:@"and %lu older (tsubasa downloads <words> finds one)", static_cast<unsigned long>(coming.count - most)];
    [coming removeObjectsInRange:NSMakeRange(most, coming.count - most)];
    [coming addObject:more];
  }
  return [coming componentsJoinedByString:@"\n"];
}

}  // namespace

void TsubasaAgentDownloads(NSArray<NSString*>* args, NSString* agent, void (^ok)(NSString*), void (^fail)(NSString*)) {
  if (!gFlights) return fail(@"downloads aren't ready yet");
  NSString* what = args.firstObject ?: @"";
  if (![@[ @"wait", @"pause", @"resume", @"cancel" ] containsObject:what]) return ok(ListFor([args componentsJoinedByString:@" "]));

  const BOOL wait = [what isEqualToString:@"wait"], pause = [what isEqualToString:@"pause"], cancel = [what isEqualToString:@"cancel"];
  NSMutableArray<NSNumber*>* items = [NSMutableArray array];
  BOOL all = NO;
  double secs = 600;
  for (NSString* a in [args subarrayWithRange:NSMakeRange(1, args.count - 1)]) {
    if (!wait && [a isEqualToString:@"all"]) {
      all = YES;
    } else if (wait && [a rangeOfString:@"^[0-9]+$" options:NSRegularExpressionSearch].location != NSNotFound) {
      secs = std::min(1500.0, a.doubleValue);  // (the command gives up on an answer after half an hour)
    } else if (const long long item = ItemCalled(a)) {
      if (![items containsObject:@(item)]) [items addObject:@(item)];
    } else {
      return fail([a stringByAppendingString:@": no such download (tsubasa downloads)"]);
    }
  }

  if (wait) {
    if (!items.count) [items addObjectsFromArray:gAsked[agent] ?: @[]];
    if (!items.count) return fail(@"downloads wait <d1>… [seconds]");
    return Until(CACurrentMediaTime() + secs, ^BOOL { return None(items, ^(NSDictionary* f) { return Coming(f); }); }, ^{
      BOOL landed = YES;
      for (NSNumber* n in items) landed &= State(TsubasaDownloadItem(n.longLongValue)) == TsubasaFlightLanded;
      NSString* lines = Lines(items);
      if (landed) return ok(lines);
      fail(None(items, ^(NSDictionary* f) { return Coming(f); }) ? lines : [lines stringByAppendingString:@"\nnot here yet: it goes on by itself (tsubasa downloads wait again, or later)"]);
    });
  }

  if (all) {
    [items removeAllObjects];
    for (NSDictionary* f in TsubasaDownloadItems()) {
      const BOOL its = cancel ? AgentsOwn(f) && (Coming(f) || State(f) == TsubasaFlightPaused) : pause ? Coming(f) : State(f) == TsubasaFlightPaused;
      if (its) [items addObject:f[@"id"]];
    }
    if (!items.count) return ok(cancel ? @"nothing of yours is on its way" : pause ? @"nothing is on its way" : @"nothing is paused");
  }
  if (!items.count) return fail([NSString stringWithFormat:@"downloads %@ <d1>… | all", what]);
  NSMutableArray<NSString*>* gone = [NSMutableArray array];
  for (NSNumber* n in items) {
    NSDictionary* f = TsubasaDownloadItem(n.longLongValue);
    NSString* line = Line(f);
    if (cancel) {
      if (!AgentsOwn(f)) return fail([line stringByAppendingString:@"\nthat's the person's own: only they cancel it"]);
      if (State(f) == TsubasaFlightLanded) return fail([line stringByAppendingString:@"\nit has landed already"]);
      [gone addObject:[NSString stringWithFormat:@"cancelled %@", Text(f[@"name"])]];
    } else if (pause) {
      if (!Coming(f) && State(f) != TsubasaFlightPaused) return fail([line stringByAppendingString:@"\nit isn't on its way"]);
    } else if (TheirSay(f)) {
      return fail(line);
    } else if (!Coming(f) && State(f) != TsubasaFlightPaused && (State(f) != TsubasaFlightFailed || (Theirs(n.longLongValue) && (f[@"over"] || !On(f[@"resumes"]))))) {
      return fail([line stringByAppendingString:State(f) == TsubasaFlightLanded ? @"\nit has landed already" : @"\nit can't go on: tsubasa downloads add <its address>"]);
    }
  }
  TsubasaDownloadsDo(what, items);
  Until(CACurrentMediaTime() + 2, ^BOOL {
    return None(items, ^BOOL(NSDictionary* f) { return cancel || (pause ? Coming(f) : State(f) == TsubasaFlightPaused); });
  }, ^{ ok(cancel ? [gone componentsJoinedByString:@"\n"] : Lines(items)); });
}

void TsubasaAgentAddDownloads(NSArray<NSString*>* urls, NSDictionary<NSString*, id>* how, TsubasaTab tab, NSString* agent, void (^ok)(NSString*), void (^fail)(NSString*)) {
  if (!gFlights) return fail(@"downloads aren't ready yet");
  NSMutableArray<NSNumber*>* items = [NSMutableArray array];
  NSMutableArray<NSDictionary*>* files = [NSMutableArray array];
  for (NSString* url in urls) {
    // Asked for again while it's on its way: the same one.
    NSNumber* same = nil;
    for (NSDictionary* f in gFlights.flights) {
      if ((Coming(f) || State(f) == TsubasaFlightPaused) && [Text(f[@"url"]) isEqualToString:url]) same = f[@"id"];
    }
    if (same) {
      if (![items containsObject:same]) [items addObject:same];
      continue;
    }
    NSMutableDictionary* f = tab ? TsubasaDownloadFrom(url, tab) : [@{@"url" : url, @"space" : @(gHost.core ? tsubasa_core_agent_space(gHost.core) : 0), @"partition" : @0} mutableCopy];
    [f addEntriesFromDictionary:how];
    f[@"by"] = agent;
    [files addObject:f];
  }
  NSArray<NSNumber*>* added = files.count ? [gFlights add:files] : @[];
  if (added.count < files.count) return fail(@"that isn't an address a file can come from (http and https only)");
  [items addObjectsFromArray:added];
  if (!gAsked) gAsked = [NSMutableDictionary dictionary];
  gAsked[agent] = [items copy];
  // The server's first answer says what it is, and whether it can be had at all.
  Until(CACurrentMediaTime() + 5, ^BOOL {
    return None(items, ^BOOL(NSDictionary* f) { return State(f) == TsubasaFlightFlying ? Number(f[@"got"]) <= 0 : State(f) == TsubasaFlightWaiting && Number(f[@"at"]) <= 0; });
  }, ^{
    BOOL fell = YES;
    for (NSNumber* n in items) fell &= State(TsubasaDownloadItem(n.longLongValue)) == TsubasaFlightFailed;
    fell ? fail(Lines(items)) : ok(Lines(items));
  });
}
