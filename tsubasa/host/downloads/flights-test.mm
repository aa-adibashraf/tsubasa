// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The downloads' engine on its own, for test.mjs: a line of JSON in is a call ([name, args…]), and
// what it says comes out a line each: ["ids", […]], ["flights", […]], ["landed", {…}] and so on.
#import <Foundation/Foundation.h>

#import "tsubasa_flights.h"
#include "tsubasa_core.h"

static void Say(NSString* what, id v) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:@[ what, v ?: NSNull.null ] options:0 error:nil];
  fwrite(d.bytes, 1, d.length, stdout);
  fputc('\n', stdout);
  fflush(stdout);
}

int main(int argc, char** argv) {
  @autoreleasepool {
    TsubasaFlights* f = [[TsubasaFlights alloc] initWithFolder:@(argv[1])];
    if (!f) return 2;
    f.papers = ^(NSString* url, NSDictionary* flight, void (^done)(NSDictionary<NSString*, NSString*>*)) {
      NSString* host = [NSURL URLWithString:url].host;
      done(@{@"Cookie" : [@"for=" stringByAppendingString:host], @"User-Agent" : @"Tsubasa-Test", @"Referer" : flight[@"page"] ?: @""});
    };
    f.tookOff = ^(NSDictionary* x) { Say(@"tookOff", x); };
    f.landed = ^(NSDictionary* x) { Say(@"landed", x); };
    f.failed = ^(NSDictionary* x) { Say(@"failed", x); };
    f.allDone = ^{ Say(@"allDone", nil); };
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      char* line = nullptr;
      size_t size = 0;
      while (getline(&line, &size, stdin) > 0) {
        NSArray* c = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:strlen(line)] options:0 error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
          NSString* op = c[0];
          id a = c.count > 1 ? c[1] : nil, b = c.count > 2 ? c[2] : nil, d = c.count > 3 ? c[3] : nil;
          if (b == NSNull.null) b = nil;
          if (d == NSNull.null) d = nil;
          if ([op isEqual:@"add"]) Say(@"ids", [f add:a]);
          else if ([op isEqual:@"take"]) [f take:a like:d atLeast:[b longLongValue] took:^(NSDictionary* x) { Say(@"took", x); }];
          else if ([op isEqual:@"note"]) Say(@"ids", @[ @([f note:a]) ]);
          else if ([op isEqual:@"pause"]) [f pause:a];
          else if ([op isEqual:@"resume"]) [f resume:a];
          else if ([op isEqual:@"dare"]) [f dare:[a longLongValue]];
          else if ([op isEqual:@"shield"]) tsubasa_shield_load([a fileSystemRepresentation], 1, nullptr);
          else if ([op isEqual:@"now"]) [f now:[a longLongValue]];
          else if ([op isEqual:@"again"]) [f again:[a longLongValue]];
          else if ([op isEqual:@"remove"]) [f remove:a];
          else if ([op isEqual:@"place"]) [f place:[a longLongValue] before:[b longLongValue]];
          else if ([op isEqual:@"set"]) [f set:a to:b flight:[d longLongValue]];
          else if ([op isEqual:@"keep"]) [f keepAnyway:[a longLongValue]];
          else if ([op isEqual:@"rename"]) [f rename:[a longLongValue] to:b done:^(NSString* name) { Say(@"renamed", name); }];
          else if ([op isEqual:@"sum"]) [f sum:a of:[b longLongValue] done:^(NSString* hex) { Say(@"sum", hex); }];
          else if ([op isEqual:@"setting"]) [f setSetting:a to:b];
          else if ([op isEqual:@"settings"]) Say(@"settings", f.settings);
          else if ([op isEqual:@"flights"]) Say(@"flights", @{@"all" : f.flights, @"speed" : @(f.speed), @"speeds" : f.speeds});
          else if ([op isEqual:@"quit"]) {
            [f save];
            exit(0);
          }
        });
      }
      exit(0);
    });
    dispatch_main();
  }
}
