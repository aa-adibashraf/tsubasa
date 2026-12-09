// The shield's lists: downloaded into the profile's Shield folder, refreshed once a day, and
// loaded into the core's engine off the main thread (the browser asks the engine for every
// request; see tsubasa_core.h, "The shield").

#import <Foundation/Foundation.h>

#include "tsubasa_core.h"
#include "tsubasa_views.h"

namespace {

// Lists older than this are fetched again.
constexpr NSTimeInterval kStale = 24 * 3600;

dispatch_queue_t ShieldQueue() {
  static dispatch_queue_t q = dispatch_queue_create("tsubasa.shield", DISPATCH_QUEUE_SERIAL);
  return q;
}

void Load(NSString* dir, BOOL rebuild) {
  uint32_t dangerous = 0;
  const CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
  const uint32_t lists = tsubasa_shield_load(dir.fileSystemRepresentation, rebuild, &dangerous);
  if (lists && getenv("TSUBASA_DEBUG_SHIELD")) {
    fprintf(stderr, "tsubasa: shield loaded %u lists (%u dangerous sites) in %.0f ms%s\n", lists, dangerous,
            (CFAbsoluteTimeGetCurrent() - t) * 1000, rebuild ? ", rebuilt" : "");
  }
}

// Whether any list is missing or older than a day.
BOOL Stale(NSString* dir) {
  TsubasaShieldList lists[32];
  const uint32_t n = tsubasa_shield_lists(lists, 32);
  NSFileManager* fm = NSFileManager.defaultManager;
  for (uint32_t i = 0; i < n; ++i) {
    NSString* path = [dir stringByAppendingPathComponent:@(lists[i].file)];
    NSDate* when = [fm attributesOfItemAtPath:path error:nil].fileModificationDate;
    if (!when || -when.timeIntervalSinceNow > kStale) return YES;
  }
  return NO;
}

// Fetches every list (a session without cookies or a cache); each one that arrives replaces its
// file. Then the engine is built again from them.
void Refresh(NSString* dir) {
  static BOOL running = NO;
  if (running) return;
  running = YES;
  NSURLSessionConfiguration* config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  config.HTTPCookieStorage = nil;
  config.URLCache = nil;
  config.timeoutIntervalForRequest = 60;
  NSURLSession* session = [NSURLSession sessionWithConfiguration:config];
  dispatch_group_t group = dispatch_group_create();
  __block int fetched = 0;
  TsubasaShieldList lists[32];
  const uint32_t n = tsubasa_shield_lists(lists, 32);
  for (uint32_t i = 0; i < n; ++i) {
    NSURL* url = [NSURL URLWithString:@(lists[i].url)];
    NSString* path = [dir stringByAppendingPathComponent:@(lists[i].file)];
    dispatch_group_enter(group);
    [[session dataTaskWithURL:url
            completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
              const NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse*)response).statusCode : 0;
              // A real list, not an error page: a 200 with some lines in it.
              if (!error && status == 200 && data.length > 512) {
                if ([data writeToFile:path atomically:YES]) {
                  dispatch_async(ShieldQueue(), ^{ ++fetched; });
                }
              } else if (getenv("TSUBASA_DEBUG_SHIELD")) {
                fprintf(stderr, "tsubasa: shield list %s: %ld %s\n", url.absoluteString.UTF8String, (long)status,
                        error.localizedDescription.UTF8String ?: "");
              }
              dispatch_group_leave(group);
            }] resume];
  }
  dispatch_group_notify(group, ShieldQueue(), ^{
    [session finishTasksAndInvalidate];
    if (fetched) Load(dir, YES);
    running = NO;
  });
}

}  // namespace

void TsubasaStartShield(NSString* dir) {
  static NSString* started;
  if ([started isEqualToString:dir]) return;
  started = [dir copy];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  dispatch_async(ShieldQueue(), ^{
    Load(dir, NO);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (Stale(dir)) Refresh(dir);
    });
  });
  // A browser left open for days still gets fresh lists.
  static NSTimer* timer;
  [timer invalidate];
  timer = [NSTimer scheduledTimerWithTimeInterval:3 * 3600
                                          repeats:YES
                                            block:^(NSTimer*) {
                                              if (Stale(dir)) Refresh(dir);
                                            }];
}
