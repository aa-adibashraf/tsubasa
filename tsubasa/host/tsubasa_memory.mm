// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Memory: what the person read, kept on this Mac for them. With it on (it's off until they turn it
// on, Settings › Memory), Tsubasa reads the text of the pages on the screen a few seconds after they
// settle, and takes a picture. From that come:
//
//   Rewind (tsubasa_rewind.mm)   the strip as it was, and finding a page by what it said;
//   What changed                 back on a page, what's new since the last time is lit, and the
//                                grip says how much;
//   The end of a feed            a line in a feed above the first post already seen.
//
// The page's side is memory/memory.js, in Tsubasa's isolated world; the store is the core's
// (memory.rs), encrypted with a key that's in the keychain. Never remembered: private windows, pages
// with a password or card field, sign-in and checkout pages, banks (by their names: a good guess,
// not a promise), agents' pages, and the sites the person says. Nothing leaves the Mac.

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Security/Security.h>

#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <sys/stat.h>

#include <algorithm>
#include <vector>

#import "tsubasa_views.h"
#import "tsubasa_window.h"

namespace {

NSString* const kOn = @"TsubasaMemoryOn";
NSString* const kChanges = @"TsubasaMemoryChanges";
NSString* const kFeeds = @"TsubasaMemoryFeeds";
NSString* const kDays = @"TsubasaMemoryDays";

constexpr NSTimeInterval kEvery = 1.5;  // a look at the pages on the screen
constexpr int kReadAt = 3;              // looks before a page is remembered (it has been read a little)
constexpr int kAgainEvery = 20;         // looks between a page's later pictures

// memory.js as linked in (section __memory, build.sh).
NSString* Library() {
  static NSString* text;
  if (text) return text;
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&Library), &info) || !info.dli_fbase) return nil;
  unsigned long size = 0;
  const uint8_t* bytes = getsectiondata(static_cast<const struct mach_header_64*>(info.dli_fbase), "__TSUBASA", "__memory", &size);
  return bytes && size ? text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] : nil;
}

NSString* Json(id v) {
  NSData* data = [NSJSONSerialization dataWithJSONObject:v ?: @{} options:NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"null";
}
NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : @"";
}
NSArray* List(id v) {
  return [v isKindOfClass:NSArray.class] ? v : @[];
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}

// The store's key: 32 random bytes in the keychain (this Mac only, never synced), made the first
// time. TSUBASA_MEMORY_KEY=<any text>: tests, which leave the keychain alone.
NSData* Key() {
  if (const char* test = getenv("TSUBASA_MEMORY_KEY")) {
    NSMutableData* k = [NSMutableData dataWithLength:32];
    memcpy(k.mutableBytes, test, std::min<size_t>(32, strlen(test)));
    return k;
  }
  NSDictionary* item = @{
    (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService : @"Tsubasa — Memory",
    (__bridge id)kSecAttrAccount : @"key",
  };
  NSMutableDictionary* get = [item mutableCopy];
  get[(__bridge id)kSecReturnData] = @YES;
  CFTypeRef out = nullptr;
  const OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)get, &out);
  NSData* have = st == errSecSuccess ? (__bridge_transfer NSData*)out : nil;
  if (have.length == 32) return have;
  // Locked, or the person said no: not now, rather than a new key (the store would start empty).
  if (st != errSecItemNotFound && st != errSecSuccess) return nil;
  NSMutableData* k = [NSMutableData dataWithLength:32];
  if (SecRandomCopyBytes(kSecRandomDefault, 32, k.mutableBytes) != errSecSuccess) return nil;
  NSMutableDictionary* add = [item mutableCopy];
  add[(__bridge id)kSecValueData] = k;
  add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
  add[(__bridge id)kSecAttrDescription] = @"The key to what Tsubasa remembers of the pages you read";
  return SecItemAdd((__bridge CFDictionaryRef)add, nullptr) == errSecSuccess ? k : nil;
}

NSData* Heic(NSImage* image) {
  CGImageRef cg = [image CGImageForProposedRect:nullptr context:nil hints:nil];
  if (!cg) return nil;
  NSMutableData* data = [NSMutableData data];
  CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.heic"), 1, nullptr);
  if (!to) return nil;
  CGImageDestinationAddImage(to, cg, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageDestinationLossyCompressionQuality : @0.5});
  const BOOL ok = CGImageDestinationFinalize(to);
  CFRelease(to);
  return ok ? data : nil;
}

NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host.lowercaseString ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

// A bank or a payment service, by its name.
BOOL Money(NSString* host) {
  static NSRegularExpression* names;
  if (!names) {
    names = [NSRegularExpression regularExpressionWithPattern:
        @"bank|banco|banque|creditunion|(^|\\.)(paypal|wise|revolut|monzo|chase|citi|wellsfargo|hsbc|barclays|natwest|lloyds|santander|bkash|nagad|venmo|coinbase|binance|kraken|fidelity|schwab|vanguard|robinhood)\\."
                                                      options:NSRegularExpressionCaseInsensitive error:nil];
  }
  return [names firstMatchInString:host options:0 range:NSMakeRange(0, host.length)] != nil;
}

// A page to sign in, pay or confirm on, by its address (memory.js's M.sensitive has the same words, and
// looks for the fields too): one in the strip that hasn't been opened yet is only known by it.
BOOL SignIn(NSString* url) {
  static NSRegularExpression* words;
  if (!words) {
    words = [NSRegularExpression regularExpressionWithPattern:
        @"(^|[/._-])(log-?in|sign-?in|sign-?up|oauth2?|authorize|2fa|otp|password|passwd|checkout|payments?|billing)([/._-]|$)"
                                                      options:NSRegularExpressionCaseInsensitive error:nil];
  }
  NSURL* u = [NSURL URLWithString:url];
  NSString* path = u.path ?: @"";
  return [words firstMatchInString:path options:0 range:NSMakeRange(0, path.length)] != nil || [HostOf(url) hasPrefix:@"accounts."] ||
         [HostOf(url) hasPrefix:@"login."] || [HostOf(url) hasPrefix:@"auth."];
}

BOOL OnSite(NSString* host, NSArray<NSString*>* sites) {
  for (NSString* s in sites) {
    if ([host isEqualToString:s] || [host hasSuffix:[@"." stringByAppendingString:s]]) return YES;
  }
  return NO;
}

}  // namespace

// "14:02", "yesterday, 21:04", "Friday, 09:10", "3 December".
NSString* TsubasaMemoryWhen(double at) {
  NSDate* d = [NSDate dateWithTimeIntervalSince1970:at];
  NSCalendar* cal = NSCalendar.currentCalendar;
  NSDateFormatter* f = [[NSDateFormatter alloc] init];
  f.timeStyle = NSDateFormatterShortStyle;
  f.dateStyle = NSDateFormatterNoStyle;
  NSString* time = [f stringFromDate:d];
  if ([cal isDateInToday:d]) return time;
  if ([cal isDateInYesterday:d]) return [@"yesterday, " stringByAppendingString:time];
  const NSInteger days = [cal components:NSCalendarUnitDay fromDate:d toDate:NSDate.date options:0].day;
  if (days < 6) {
    [f setLocalizedDateFormatFromTemplate:@"EEEE"];
    return [NSString stringWithFormat:@"%@, %@", [f stringFromDate:d], time];
  }
  [f setLocalizedDateFormatFromTemplate:@"dMMMM"];
  return [f stringFromDate:d];
}

// A page on the screen, since it opened at its address.
@interface TsubasaMemoryPage : NSObject
@property(copy) NSString* url;
@property double since;   // when it opened there
@property int looks;
@property BOOL busy;      // a script is out
@property BOOL skip;      // not to be remembered
@property long long visit;
@property double before;  // when it was last left, the time before this (0: never here)
@property int news;       // things new since then (not looked at yet)
@property BOOL compared, told, toldFeed;
@end
@implementation TsubasaMemoryPage
@end

@interface TsubasaMemoryKeeper : NSObject
@property(weak) id<TsubasaViewsHost> host;
@property(weak) id<TsubasaWindowDelegate> browser;
@property(copy) NSString* path;
@end

static TsubasaMemoryKeeper* gKeeper;

@implementation TsubasaMemoryKeeper {
  TsubasaMemory* _store;
  dispatch_queue_t _queue;  // the store's: one request at a time, off the main thread
  NSTimer* _timer;
  NSMutableDictionary<NSNumber*, TsubasaMemoryPage*>* _pages;
  NSArray<NSString*>* _never;
  NSString* _strip;      // the strip as last remembered
  NSString* _stripNow;   // and as it was at the last look (kept once it stays so)
  double _pruned;
}

- (instancetype)init {
  if ((self = [super init])) {
    _queue = dispatch_queue_create("tsubasa.memory", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    _pages = [NSMutableDictionary dictionary];
    _never = @[];
  }
  return self;
}

- (BOOL)on {
  return _store != nullptr;
}

- (void)start {
  if (_store || !self.path) return;
  NSData* key = Key();
  if (!key) return;
  _store = tsubasa_memory_open(self.path.fileSystemRepresentation, static_cast<const uint8_t*>(key.bytes));
  if (!_store) return;
  // Only the person's own account reads it.
  for (NSString* end in @[ @"", @"-wal", @"-shm" ]) chmod([self.path stringByAppendingString:end].fileSystemRepresentation, 0600);
  [self ask:@"never" args:nil picture:nil done:^(id list) { self->_never = List(list); }];
  __weak TsubasaMemoryKeeper* weak = self;
  _timer = [NSTimer timerWithTimeInterval:kEvery repeats:YES block:^(NSTimer*) { [weak look]; }];
  _timer.tolerance = 0.3;
  [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

// Off: what's in the pages goes, and what was kept stays until it's forgotten.
- (void)stop {
  [_timer invalidate];
  _timer = nil;
  for (NSNumber* tab in _pages) {
    [self.browser tsubasaRunScript:@"globalThis.__tsubasaMemory?.stop()" inTab:tab.unsignedLongLongValue done:^(id){}];
    [self.host setNews:0 forTab:tab.unsignedLongLongValue];
  }
  [_pages removeAllObjects];
  _strip = _stripNow = nil;
  TsubasaMemory* store = _store;
  _store = nullptr;
  if (store) dispatch_async(_queue, ^{ tsubasa_memory_close(store); });
}

- (void)ask:(NSString*)op args:(id)args picture:(NSData*)picture done:(void (^)(id answer))done {
  TsubasaMemory* store = _store;
  if (!store) {
    if (done) done(nil);
    return;
  }
  dispatch_async(_queue, ^{
    NSString* json = args ? Json(args) : @"null";
    char* out = tsubasa_memory_call(store, op.UTF8String, json.UTF8String, static_cast<const uint8_t*>(picture.bytes), picture.length);
    id answer = out ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:out length:strlen(out)] options:NSJSONReadingFragmentsAllowed error:nil] : nil;
    if (out) tsubasa_shield_free(out);
    if ([answer isKindOfClass:NSNull.class]) answer = nil;
    if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(answer); });
  });
}

- (void)picture:(long long)visit done:(void (^)(NSImage* image))done {
  TsubasaMemory* store = _store;
  if (!store || !visit) return done(nil);
  dispatch_async(_queue, ^{
    size_t n = 0;
    uint8_t* bytes = tsubasa_memory_picture(store, visit, &n);
    NSImage* image = bytes ? [[NSImage alloc] initWithData:[NSData dataWithBytes:bytes length:n]] : nil;
    tsubasa_memory_free(bytes, n);
    // Decoded here rather than as it's drawn.
    if (CGImageRef cg = [image CGImageForProposedRect:nullptr context:nil hints:nil]) {
      const size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
      CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
      CGContextRef c = CGBitmapContextCreate(nullptr, w, h, 8, 0, space, kCGImageAlphaPremultipliedFirst | static_cast<uint32_t>(kCGBitmapByteOrder32Little));
      CGColorSpaceRelease(space);
      if (c) {
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), cg);
        CGImageRef drawn = CGBitmapContextCreateImage(c);
        image = [[NSImage alloc] initWithCGImage:drawn size:NSMakeSize(w / 2.0, h / 2.0)];
        CGImageRelease(drawn);
        CGContextRelease(c);
      }
    }
    dispatch_async(dispatch_get_main_queue(), ^{ done(image); });
  });
}

- (BOOL)skips:(NSString*)url {
  NSString* host = HostOf(url);
  return !([url hasPrefix:@"http://"] || [url hasPrefix:@"https://"]) || !host.length || Money(host) || SignIn(url) || OnSite(host, _never);
}

// --- Each look ---

- (void)look {
  id<TsubasaViewsHost> host = self.host;
  if (!_store || !host.window.isVisible || host.window.isMiniaturized || !(host.window.occlusionState & NSWindowOcclusionStateVisible)) {
    if (!getenv("TSUBASA_TEST_OFFSCREEN")) return;
  }
  const double now = NSDate.date.timeIntervalSince1970;
  if (now - _pruned > 6 * 3600) {
    _pruned = now;
    [self ask:@"prune" args:@{@"before" : @(now - TsubasaMemoryDays() * 86400.0)} picture:nil done:nil];
  }
  std::vector<TsubasaPageInfo> pages(256);
  pages.resize(tsubasa_core_pages(host.core, 0, pages.data(), 256));
  NSString* space = @"";
  TsubasaSpaceInfo spaces[64];
  const uint32_t n = tsubasa_core_spaces(host.core, spaces, 64);
  for (uint32_t i = 0; i < n; ++i) {
    if (spaces[i].current && spaces[i].name) space = @(spaces[i].name);
  }
  if ([space isEqualToString:@"Agents"]) return;
  const TsubasaTab agent = [host agentInUseTab];
  NSMutableSet<NSNumber*>* here = [NSMutableSet set];
  for (const TsubasaPageInfo& p : pages) {
    [here addObject:@(p.id)];
    if (!(p.flags & kTsubasaPageVisible) || (p.flags & (kTsubasaPageAsleep | kTsubasaPageClosing)) || p.loading >= 0 || p.id == agent) continue;
    [self lookAt:p.id url:p.url ? @(p.url) : @"" focused:(p.flags & kTsubasaPageFocused) != 0 space:space now:now];
  }
  for (NSNumber* tab in _pages.allKeys) {
    if (![here containsObject:tab]) [_pages removeObjectForKey:tab];
  }
  [self rememberStrip:pages space:space now:now];
}

// The strip, when it changed and stayed so for a look: the pages around the one in front.
- (void)rememberStrip:(const std::vector<TsubasaPageInfo>&)pages space:(NSString*)space now:(double)now {
  NSMutableArray* all = [NSMutableArray array];
  NSUInteger front = 0;
  const CGFloat W = std::max<CGFloat>(1, self.host.window.contentView.bounds.size.width);
  for (const TsubasaPageInfo& p : pages) {
    if (p.flags & (kTsubasaPageClosing | kTsubasaPagePeek | kTsubasaPageMini | kTsubasaPageFolded)) continue;
    NSString* url = p.url ? @(p.url) : @"";
    if (![url hasPrefix:@"http"]) continue;
    const BOOL focus = (p.flags & kTsubasaPageFocused) != 0;
    if (focus) front = all.count;
    NSNumber* w = @(round(std::clamp<CGFloat>(p.rect.w / W, 0.2, 1) * 100) / 100);
    if (_pages[@(p.id)].skip || [self skips:url]) {
      [all addObject:@{@"hidden" : @YES, @"w" : w, @"focus" : @(focus)}];
    } else {
      [all addObject:@{@"url" : url, @"title" : p.title ? @(p.title) : @"", @"w" : w, @"focus" : @(focus)}];
    }
  }
  if (!all.count) return;
  const NSUInteger from = front > 6 ? front - 6 : 0;
  NSArray* near = [all subarrayWithRange:NSMakeRange(from, std::min<NSUInteger>(13, all.count - from))];
  // A title counting ("(3) Inbox") isn't another strip.
  NSMutableString* sign = [NSMutableString stringWithString:space];
  for (NSDictionary* p in near) [sign appendFormat:@"|%@ %@ %@", p[@"url"] ?: @"-", p[@"w"], p[@"focus"]];
  const BOOL settled = [sign isEqualToString:_stripNow];
  _stripNow = sign;
  if (!settled || [sign isEqualToString:_strip]) return;
  _strip = sign;
  [self ask:@"moment" args:@{@"at" : @(now), @"space" : space, @"pages" : near} picture:nil done:nil];
}

- (void)lookAt:(TsubasaTab)tab url:(NSString*)url focused:(BOOL)focused space:(NSString*)space now:(double)now {
  id<TsubasaWindowDelegate> browser = self.browser;
  if (![browser respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) return;
  TsubasaMemoryPage* page = _pages[@(tab)];
  if (!page || ![page.url isEqualToString:url]) {
    if (page.news) [self.host setNews:0 forTab:tab];
    page = [[TsubasaMemoryPage alloc] init];
    page.url = url;
    page.since = now;
    page.skip = [self skips:url];
    _pages[@(tab)] = page;
  }
  if (page.skip || page.busy) return;
  page.busy = YES;
  __weak TsubasaMemoryKeeper* weak = self;
  const BOOL feeds = TsubasaMemoryFeedsOn();
  NSString* ask = [NSString stringWithFormat:@"(() => { const M = globalThis.__tsubasaMemory; if (!M) return 'need'; if (document.readyState === 'loading') return 'wait';"
                                             @"return { sensitive: M.sensitive(), feed: %@, left: M.left() }; })()", feeds ? @"M.feed()" : @"null"];
  void (^answer)(id) = ^(id r) {
    TsubasaMemoryKeeper* me = weak;
    page.busy = NO;
    if (!me || me->_pages[@(tab)] != page || ![r isKindOfClass:NSDictionary.class]) return;
    [me page:page tab:tab said:r focused:focused space:space];
  };
  [browser tsubasaRunScript:ask inTab:tab done:^(id r) {
    TsubasaMemoryKeeper* me = weak;
    NSString* library = [r isEqual:@"need"] ? Library() : nil;
    if (!me || !library) return answer(r);
    [me.browser tsubasaRunScript:[library stringByAppendingFormat:@"\n;%@", ask] inTab:tab done:answer];
  }];
}

- (void)page:(TsubasaMemoryPage*)page tab:(TsubasaTab)tab said:(NSDictionary*)said focused:(BOOL)focused space:(NSString*)space {
  __weak TsubasaMemoryKeeper* weak = self;
  id<TsubasaWindowDelegate> browser = self.browser;
  if ([said[@"sensitive"] boolValue]) {
    page.skip = YES;
    [browser tsubasaRunScript:@"globalThis.__tsubasaMemory?.stop()" inTab:tab done:^(id){}];
    [self.host setNews:0 forTab:tab];
    // Begun before the field showed (a sign-in that opens over the page): it goes.
    if (page.visit) [self ask:@"forget" args:@{@"visit" : @(page.visit)} picture:nil done:nil];
    return;
  }
  const int look = ++page.looks;

  // What's new since the last time: at first, and again a few times (pages go on drawing).
  if (TsubasaMemoryChangesOn()) {
    if (look == 1) {
      [self ask:@"before" args:@{@"url" : page.url, @"at" : @(page.since)} picture:nil done:^(NSDictionary* was) {
        TsubasaMemoryKeeper* me = weak;
        if (!me || ![was isKindOfClass:NSDictionary.class] || me->_pages[@(tab)] != page) return;
        page.before = Number(was[@"last"]);
        [me compare:page tab:tab marks:List(was[@"marks"])];
      }];
    } else if (page.compared && look <= 6) {
      [self compare:page tab:tab marks:nil];
    } else if (page.news != (int)Number(said[@"left"])) {
      page.news = (int)Number(said[@"left"]);
      [self.host setNews:page.news forTab:tab];
    }
  }

  // A feed: what was seen of it is kept, and what it has is looked up.
  NSDictionary* feed = [said[@"feed"] isKindOfClass:NSDictionary.class] ? said[@"feed"] : nil;
  NSString* name = Text(feed[@"feed"]);
  if (name.length) {
    NSArray *ask = List(feed[@"ask"]), *seen = List(feed[@"seen"]);
    if (ask.count) {
      [self ask:@"feed" args:@{@"feed" : name, @"items" : ask} picture:nil done:^(NSDictionary* had) {
        TsubasaMemoryKeeper* me = weak;
        NSArray* when = List(had[@"seen"]);
        if (!me || when.count != ask.count) return;
        // Not what was seen since the page opened: that's this time.
        NSMutableArray* before = [NSMutableArray arrayWithCapacity:when.count];
        double last = 0;
        for (NSNumber* t in when) {
          const double at = Number(t);
          [before addObject:at < page.since ? @(at) : @0];
          if (at < page.since) last = std::max(last, at);
        }
        NSString* label = last ? TsubasaMemoryWhen(last) : @"";
        [me.browser tsubasaRunScript:[NSString stringWithFormat:@"globalThis.__tsubasaMemory?.known(%@, %@, %@)", Json(ask), Json(before), Json(label)]
                               inTab:tab
                                done:^(id told) {
                                  // All of it was there the last time. (Not on a page only just reloaded.)
                                  if (page.toldFeed || ![told isEqual:@"none"]) return;
                                  page.toldFeed = YES;
                                  if (page.since - last > 600) [weak.host boostToast:[@"Nothing new since " stringByAppendingString:label] symbol:@"checkmark" tab:tab];
                                }];
      }];
    }
    if (seen.count) [self ask:@"seen" args:@{@"feed" : name, @"items" : seen, @"at" : @(NSDate.date.timeIntervalSince1970)} picture:nil done:nil];
  }

  // Remembering it: once it has been on the screen a few seconds, then now and then.
  if (look == kReadAt || (look > kReadAt && focused && (look - kReadAt) % kAgainEvery == 0)) {
    [browser tsubasaRunScript:@"globalThis.__tsubasaMemory?.read()" inTab:tab done:^(id r) {
      TsubasaMemoryKeeper* me = weak;
      if (!me || ![r isKindOfClass:NSDictionary.class] || me->_pages[@(tab)] != page || page.skip) return;
      NSMutableDictionary* visit = [NSMutableDictionary dictionaryWithDictionary:r];
      visit[@"url"] = page.url;
      visit[@"space"] = space;
      visit[@"at"] = @(NSDate.date.timeIntervalSince1970);
      if (page.visit) visit[@"id"] = @(page.visit);
      [me.host pictureOfTab:tab size:NSMakeSize(560, 620) done:^(NSImage* image) {
        TsubasaMemoryKeeper* me2 = weak;
        if (!me2) return;
        // Made smaller off the main thread: it's tens of milliseconds, several frames' worth.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
          NSData* small = image ? Heic(image) : nil;
          dispatch_async(dispatch_get_main_queue(), ^{
            TsubasaMemoryKeeper* me3 = weak;
            // Gone, or not to be remembered after all, while it was made.
            if (!me3 || me3->_pages[@(tab)] != page || page.skip) return;
            [me3 ask:@"visit" args:visit picture:small done:^(NSDictionary* kept) {
              page.visit = (long long)Number([kept isKindOfClass:NSDictionary.class] ? kept[@"id"] : nil);
            }];
          });
        });
      }];
    }];
  }
}

- (void)compare:(TsubasaMemoryPage*)page tab:(TsubasaTab)tab marks:(NSArray*)marks {
  __weak TsubasaMemoryKeeper* weak = self;
  [self.browser tsubasaRunScript:[NSString stringWithFormat:@"globalThis.__tsubasaMemory?.compare(%@)", marks ? Json(marks) : @"null"]
                           inTab:tab
                            done:^(id r) {
                              TsubasaMemoryKeeper* me = weak;
                              if (!me || me->_pages[@(tab)] != page || ![r isKindOfClass:NSDictionary.class]) return;
                              page.compared = YES;
                              const int news = (int)Number(r[@"new"]);
                              if (news != page.news) {
                                page.news = news;
                                [me.host setNews:news forTab:tab];
                              }
                              // Said once, and not for a page only just reloaded.
                              if (news && !page.told && page.since - page.before > 120) {
                                page.told = YES;
                                [me.host boostToast:[NSString stringWithFormat:@"%d new since %@", news, TsubasaMemoryWhen(page.before)] symbol:@"sparkle" tab:tab];
                              }
                            }];
}

- (void)nextIn:(TsubasaTab)tab {
  __weak TsubasaMemoryKeeper* weak = self;
  [self.browser tsubasaRunScript:@"globalThis.__tsubasaMemory?.next()" inTab:tab done:^(id r) {
    const int of = [r isKindOfClass:NSDictionary.class] ? (int)Number(r[@"of"]) : 0;
    if (!of) [weak.host boostToast:@"Nothing new on this page" symbol:@"checkmark" tab:tab];
  }];
}

- (void)forget:(NSDictionary*)what done:(void (^)(void))done {
  // What's open is remembered afresh: a visit that went mustn't be gone on with.
  for (TsubasaMemoryPage* p in _pages.allValues) p.visit = 0;
  _strip = nil;
  [self ask:@"forget" args:what picture:nil done:^(id) {
    if (done) done();
  }];
}

- (void)never:(NSString*)site add:(BOOL)add done:(void (^)(void))done {
  __weak TsubasaMemoryKeeper* weak = self;
  [self ask:@"never" args:@{add ? @"add" : @"remove" : site} picture:nil done:^(id list) {
    TsubasaMemoryKeeper* me = weak;
    if (!me) return;
    me->_never = List(list);
    for (NSNumber* tab in me->_pages.allKeys) {
      if (!OnSite(HostOf(me->_pages[tab].url), @[ site ])) continue;
      [me.browser tsubasaRunScript:@"globalThis.__tsubasaMemory?.stop()" inTab:tab.unsignedLongLongValue done:^(id){}];
      [me.host setNews:0 forTab:tab.unsignedLongLongValue];
      [me->_pages removeObjectForKey:tab];
    }
    if (add) return [me forget:@{@"site" : site} done:done];
    if (done) done();
  }];
}

- (NSArray<NSString*>*)neverSites {
  return _never;
}
@end

// --- What the rest of Tsubasa uses ---

static BOOL Setting(NSString* key, BOOL otherwise) {
  id v = [NSUserDefaults.standardUserDefaults objectForKey:key];
  return [v isKindOfClass:NSNumber.class] ? [v boolValue] : otherwise;
}

// TSUBASA_MEMORY=1 or 0: tests, instead of the person's setting (which stays as it is).
BOOL TsubasaMemoryOn(void) {
  if (const char* test = getenv("TSUBASA_MEMORY")) return atoi(test) != 0;
  return Setting(kOn, NO);
}
BOOL TsubasaMemoryChangesOn(void) {
  return Setting(kChanges, YES);
}
BOOL TsubasaMemoryFeedsOn(void) {
  return Setting(kFeeds, YES);
}
int TsubasaMemoryDays(void) {
  const int days = (int)[NSUserDefaults.standardUserDefaults integerForKey:kDays];
  return days > 0 ? days : 90;
}
void TsubasaSetMemoryDays(int days) {
  [NSUserDefaults.standardUserDefaults setInteger:days forKey:kDays];
  [gKeeper ask:@"prune" args:@{@"before" : @(NSDate.date.timeIntervalSince1970 - days * 86400.0)} picture:nil done:nil];
}
void TsubasaSetMemoryChanges(BOOL on) {
  [NSUserDefaults.standardUserDefaults setBool:on forKey:kChanges];
  if (gKeeper.on) [gKeeper stop], [gKeeper start];
}
void TsubasaSetMemoryFeeds(BOOL on) {
  [NSUserDefaults.standardUserDefaults setBool:on forKey:kFeeds];
  if (gKeeper.on) [gKeeper stop], [gKeeper start];
}

void TsubasaStartMemory(NSString* folder, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> browser) {
  if (gKeeper) return;
  gKeeper = [[TsubasaMemoryKeeper alloc] init];
  gKeeper.host = host;
  gKeeper.browser = browser;
  gKeeper.path = [folder stringByAppendingPathComponent:@"Tsubasa Memory.sqlite"];
  if (TsubasaMemoryOn()) [gKeeper start];
}

BOOL TsubasaSetMemoryOn(BOOL on) {
  if (!getenv("TSUBASA_MEMORY")) [NSUserDefaults.standardUserDefaults setBool:on forKey:kOn];
  if (on) [gKeeper start];
  else [gKeeper stop];
  return gKeeper.on == on;
}

BOOL TsubasaMemoryRunning(void) {
  return gKeeper.on;
}

void TsubasaMemoryAsk(NSString* op, NSDictionary* args, void (^done)(id answer)) {
  if (!gKeeper) return done(nil);
  [gKeeper ask:op args:args picture:nil done:done];
}
void TsubasaMemoryPicture(long long visit, void (^done)(NSImage* image)) {
  if (!gKeeper) return done(nil);
  [gKeeper picture:visit done:done];
}
void TsubasaMemoryNext(TsubasaTab tab) {
  [gKeeper nextIn:tab];
}
void TsubasaMemoryForget(NSDictionary* what, void (^done)(void)) {
  [gKeeper forget:what done:done];
}
NSArray<NSString*>* TsubasaMemoryNeverSites(void) {
  return gKeeper.neverSites ?: @[];
}
void TsubasaMemoryNever(NSString* site, BOOL add, void (^done)(void)) {
  [gKeeper never:site add:add done:done];
}
// Whether a page's address can be remembered: 1 yes, 0 the person said never, -1 Tsubasa won't.
int TsubasaMemorySite(NSString* url) {
  NSString* host = HostOf(url);
  if (![url hasPrefix:@"http"] || !host.length || Money(host)) return -1;
  return OnSite(host, gKeeper.neverSites) ? 0 : 1;
}
