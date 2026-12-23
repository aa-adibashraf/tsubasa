// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Watches for a test showing on the person's screen: every 15 ms, the windows on screen of any
// process whose path contains one of the arguments, and prints each that touches a display other
// than "Tsubasa Bench". Runs until SIGTERM/SIGINT, then prints "clean" or how many it saw (exit 1).
//
//   clang -fobjc-arc -framework AppKit -o offscreen-watch offscreen-watch.m
//   offscreen-watch out/Release/Tsubasa.app host/test_host

#import <AppKit/AppKit.h>
#include <libproc.h>
#include <signal.h>

static volatile sig_atomic_t gStop;
static void Stop(int sig) { gStop = 1; }

int main(int argc, const char* argv[]) {
  signal(SIGTERM, Stop);
  signal(SIGINT, Stop);
  NSMutableSet* seen = [NSMutableSet set];
  NSMutableDictionary* mine = [NSMutableDictionary dictionary];
  NSUInteger windows = 0;
  NSMutableSet* all = [NSMutableSet set];
  while (!gStop) {
    @autoreleasepool {
      // The displays that aren't the bench's (by its vendor id: tsubasa-display.m).
      CGDirectDisplayID ids[16];
      uint32_t n = 0;
      CGGetActiveDisplayList(16, ids, &n);
      NSArray* list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
      for (NSDictionary* w in list) {
        NSNumber* pid = w[(id)kCGWindowOwnerPID];
        if (!mine[pid]) {
          char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
          proc_pidpath(pid.intValue, path, sizeof path);
          BOOL is = NO;
          for (int i = 1; i < argc; ++i) is |= strstr(path, argv[i]) != NULL;
          mine[pid] = @(is);
        }
        if (![mine[pid] boolValue] || [w[(id)kCGWindowAlpha] doubleValue] == 0) continue;
        CGRect r;
        CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r);
        [all addObject:w[(id)kCGWindowNumber]];
        for (uint32_t i = 0; i < n; ++i) {
          if (CGDisplayVendorNumber(ids[i]) == 0x5245) continue;
          const CGRect over = CGRectIntersection(r, CGDisplayBounds(ids[i]));
          if (CGRectIsEmpty(over) || [seen containsObject:w[(id)kCGWindowNumber]]) continue;
          [seen addObject:w[(id)kCGWindowNumber]];
          printf("ON SCREEN: pid %d window %d \"%s\" %.0fx%.0f at %.0f,%.0f layer %d\n", pid.intValue, [w[(id)kCGWindowNumber] intValue],
                 [w[(id)kCGWindowName] UTF8String] ?: "", r.size.width, r.size.height, r.origin.x, r.origin.y, [w[(id)kCGWindowLayer] intValue]);
          fflush(stdout);
        }
      }
      windows = all.count;
    }
    usleep(15000);
  }
  if (seen.count) printf("offscreen-watch: %lu of %lu windows showed on the person's screen\n", (unsigned long)seen.count, (unsigned long)windows);
  else printf("offscreen-watch: clean (%lu windows, all on the bench display)\n", (unsigned long)windows);
  return seen.count ? 1 : 0;
}
