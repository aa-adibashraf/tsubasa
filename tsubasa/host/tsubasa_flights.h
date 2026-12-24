// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's own downloads. A flight is one file on its way: it comes down over several connections
// at once (its wings' feathers, in the sky view), each with a part of the file, and a part that's
// done takes half of the largest one left. It carries on where it was after a pause, a dropped line,
// a sleep or a crash. The network and the files are all here; what's shown is tsubasa_downloads.mm.
//
// Everything below is called on the main thread, and calls back there.

#ifndef TSUBASA_FLIGHTS_H_
#define TSUBASA_FLIGHTS_H_

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(int, TsubasaFlightState) {
  TsubasaFlightWaiting = 0,  // its turn, its time, or the hours downloads may run
  TsubasaFlightFlying = 1,
  TsubasaFlightPaused = 2,
  TsubasaFlightLanded = 3,
  TsubasaFlightFailed = 4,
};

@interface TsubasaFlights : NSObject

// The list is kept in `folder` (Tsubasa Downloads.sqlite). nil when it can't be opened.
- (nullable instancetype)initWithFolder:(NSString*)folder;

// Every flight, the newest first. Kept: @"id", @"url", @"mirrors", @"page" and @"title" (where it was
// found), @"name", @"path" (once it has landed), @"kind", @"mime", @"size" (-1: not known), @"state",
// @"error" and @"why", @"added", @"landed", @"spent" (seconds in the air), @"order", @"at" (not
// before), @"wings", @"limit" (its own; 0: none), @"sum" ([algorithm, hex] it should have), @"sumOk",
// @"space", @"partition", @"by" (the agent that asked for it), @"was" (its name before Apple Intelligence's), @"mark" (TsubasaMarkOf). While it flies: @"got",
// @"speed" and @"left" (seconds; -1: not known), @"note" (what it's waiting on), @"flying"
// (connections now), and @"feathers" ([[from, to, got, live]…], fractions of the file).
@property(readonly) NSArray<NSDictionary<NSString*, id>*>* flights;
- (nullable NSDictionary<NSString*, id>*)flight:(long long)flight;
// All of them together: bytes a second now, and every half second of the last minute.
@property(readonly) double speed;
@property(readonly) NSArray<NSNumber*>* speeds;
@property(readonly) BOOL online;

// Runs when any of that changed (four times a second at most). Until its token is let go.
- (id)watch:(dispatch_block_t)changed;

// Adds flights: @"url", and any of @"name", @"folder", @"page", @"title", @"space", @"partition",
// @"mirrors", @"at", @"wings", @"limit", @"sum", @"by", @"paused" (BOOL), @"now" (BOOL: doesn't wait its
// turn). Their ids.
- (NSArray<NSNumber*>*)add:(NSArray<NSDictionary<NSString*, id>*>*)files;
// Tries to take a file over from the browser: nothing shows until the server has answered as it should
// (it can send parts, it's that kind of file, at least `atLeast` bytes), and has sent the beginning of
// what the browser has so far (`like`: its half, on the disk); then `took` gets the flight, one like any
// other. Otherwise it gets nil and nothing is left of it.
- (void)take:(NSDictionary<NSString*, id>*)file like:(nullable NSString*)like atLeast:(long long)atLeast took:(void (^)(NSDictionary<NSString*, id>* _Nullable flight))took;
// A file that came down some other way (the browser's own), for the list.
- (long long)note:(NSDictionary<NSString*, id>*)file;

- (void)pause:(NSArray<NSNumber*>*)flights;
- (void)resume:(NSArray<NSNumber*>*)flights;  // and tries a failed one again; not one stopped as dangerous
- (void)dare:(long long)flight;               // that one, once the person has said so
- (void)now:(long long)flight;                // without waiting its turn
- (void)again:(long long)flight;              // from the start
- (void)remove:(NSArray<NSNumber*>*)flights;  // from the list; what's come of one still flying goes too
- (void)place:(long long)flight before:(long long)other;  // in the queue (0: last)
// Changes one of @"at", @"wings", @"limit", @"sum", @"mirrors", @"url" (a fresh address for the same
// file), @"login" (@{@"user", @"password"}: never kept).
- (void)set:(NSString*)key to:(nullable id)value flight:(long long)flight;
// Keeps a file whose checksum was wrong.
- (void)keepAnyway:(long long)flight;
// Renames a landed file; what it's called then (a number added if that's taken), nil if it can't be.
- (void)rename:(long long)flight to:(NSString*)name done:(nullable void (^)(NSString* _Nullable name))done;
// A landed file's checksum ("sha256", "sha1", "md5", "sha512"), read off the disk.
- (void)sum:(NSString*)algorithm of:(long long)flight done:(void (^)(NSString* _Nullable hex))done;

// The settings, kept with the list: @"wings" (connections a file), @"most" (files at once), @"limit"
// (bytes a second for all; 0: none), @"slow" (BOOL) and @"slowLimit", @"hours" (BOOL) with @"from" and
// @"to" (minutes into the day), @"hotspot" (BOOL: wait while on one), @"carryOn" (BOOL: after a
// launch), @"folder", @"rules" ([{match, folder}]), and the views' own.
@property(readonly) NSDictionary<NSString*, id>* settings;
- (void)setSetting:(NSString*)key to:(nullable id)value;
- (NSString*)folderFor:(NSDictionary<NSString*, id>*)file;

// What a page's server should be sent for `url` on a flight's behalf: @"Cookie", @"User-Agent",
// @"Referer". Asked whenever a flight takes off; not answered in 3 s, it goes without.
@property(copy, nullable) void (^papers)(NSString* url, NSDictionary<NSString*, id>* flight, void (^done)(NSDictionary<NSString*, NSString*>* _Nullable headers));
// One took off (it has a name and a size), landed, or failed.
@property(copy, nullable) void (^tookOff)(NSDictionary<NSString*, id>* flight);
@property(copy, nullable) void (^landed)(NSDictionary<NSString*, id>* flight);
@property(copy, nullable) void (^failed)(NSDictionary<NSString*, id>* flight);
// Nothing flies or waits its turn any more: the last one landed or failed (not: was paused).
@property(copy, nullable) dispatch_block_t allDone;

// Everything as it stands, on the disk before this returns: for quitting, as a slow disk takes its time.
- (void)save;
// Lets go of everything (tests).
- (void)close;
@end

// Each file it brings down has a mark of its own (an extended attribute), which goes with it when it's
// renamed: another file can have its place since. The one at `path` (@"": none).
NSString* TsubasaMarkOf(NSString* path);
// Gives a file one (nil: it can't have one there).
NSString* _Nullable TsubasaMark(NSString* path);
// The core's word (tsubasa_downloads_call's ops that need no list).
id _Nullable TsubasaDownloadsThink(NSString* op, NSDictionary<NSString*, id>* args);
// "1.4 GB"; "12.1 MB/s"; "2 min left".
NSString* TsubasaBytes(double bytes);
NSString* TsubasaSpeed(double perSecond);
NSString* TsubasaTimeLeft(double seconds);

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_FLIGHTS_H_
