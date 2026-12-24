// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The downloads themselves (tsubasa_flights.h). Everything about a flight is changed on one queue,
// _q; the main thread sees copies. A connection has a session of its own: in one session, HTTP/2 would
// send them all down one line, and a server that holds each line to a speed would hold the file to it.
//
// A file comes down as <name>.tsubasa beside where it's going, each byte written where it belongs, and
// is moved to its own name once it's whole (and its checksum is right). What has arrived is on the
// list every few seconds, after it's on the disk: a crash loses seconds, never the file.

#import "tsubasa_flights.h"

#import <CommonCrypto/CommonDigest.h>
#import <CoreServices/CoreServices.h>
#import <Network/Network.h>

#include <fcntl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <vector>

#include "tsubasa_core.h"

namespace {

constexpr uint64_t kNoEnd = 1ull << 60;     // where a part ends when the server won't say how long the file is
constexpr double kTick = 0.25;
constexpr double kStall = 25;               // seconds without a byte before a connection is made again
constexpr int kGiveUp = 9;                  // tries in a row that bring nothing (the waits add up to about 5 minutes)
constexpr double kSaveEvery = 3;
NSString* const kPartial = @"tsubasa";

double Now() {
  return NSDate.date.timeIntervalSince1970;
}
NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : @"";
}
double Number(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
}
long long Whole(id v) {
  return [v isKindOfClass:NSNumber.class] ? [v longLongValue] : 0;
}
NSArray* List(id v) {
  return [v isKindOfClass:NSArray.class] ? v : @[];
}
BOOL On(id v) {
  return [v isKindOfClass:NSNumber.class] && [v boolValue];
}
NSString* Json(id v) {
  NSData* data = v ? [NSJSONSerialization dataWithJSONObject:v options:NSJSONWritingFragmentsAllowed error:nil] : nil;
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"null";
}
id Ask(TsubasaDownloads* list, NSString* op, NSDictionary* args) {
  char* out = tsubasa_downloads_call(list, op.UTF8String, Json(args ?: @{}).UTF8String);
  if (!out) return nil;
  NSData* data = [NSData dataWithBytes:out length:strlen(out)];
  tsubasa_shield_free(out);
  id v = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];
  return v == NSNull.null ? nil : v;
}
// What a server sends in a header is UTF-8 as often as not; NSURLSession reads it as Latin-1.
NSString* Header(NSHTTPURLResponse* r, NSString* name) {
  NSString* v = [r valueForHTTPHeaderField:name];
  if (!v) return @"";
  NSData* raw = [v dataUsingEncoding:NSISOLatin1StringEncoding];
  return (raw ? [[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding] : nil) ?: v;
}
NSURL* Link(NSString* text) {
  NSURL* u = [NSURL URLWithString:text];
  NSString* scheme = u.scheme.lowercaseString;
  return u.host.length && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) ? u : nil;
}
NSString* Sentence(NSError* e) {
  switch (e.code) {
    case NSURLErrorCannotFindHost:
    case NSURLErrorDNSLookupFailed: return @"There’s no server at that address.";
    case NSURLErrorCannotConnectToHost: return @"The server isn’t answering.";
    case NSURLErrorTimedOut: return @"The server took too long to answer.";
    case NSURLErrorHTTPTooManyRedirects: return @"The address goes round in circles.";
    case NSURLErrorServerCertificateUntrusted:
    case NSURLErrorServerCertificateHasBadDate:
    case NSURLErrorServerCertificateHasUnknownRoot:
    case NSURLErrorServerCertificateNotYetValid: return @"The server’s certificate can’t be trusted, so this isn’t safe to get.";
    case NSURLErrorSecureConnectionFailed: return @"No secure connection could be made.";
    default: return e.localizedDescription ?: @"The connection was lost.";
  }
}
BOOL Hopeless(NSError* e) {
  switch (e.code) {
    case NSURLErrorServerCertificateUntrusted:
    case NSURLErrorServerCertificateHasBadDate:
    case NSURLErrorServerCertificateHasUnknownRoot:
    case NSURLErrorServerCertificateNotYetValid:
    case NSURLErrorHTTPTooManyRedirects:
    case NSURLErrorUnsupportedURL:
    case NSURLErrorBadURL: return YES;
    default: return NO;
  }
}
NSString* Refused(NSInteger status) {
  switch (status) {
    case 401: return @"The server wants a name and a password.";
    case 403: return @"The server refused. The link may have expired, or need you signed in.";
    case 404: return @"The server has no such file.";
    case 410: return @"The file isn’t there any more.";
    case 429: return @"The server says that’s too many requests.";
    case 451: return @"The server can’t send this here, for legal reasons.";
    default: return [NSString stringWithFormat:status >= 500 ? @"The server is having trouble (%ld)." : @"The server refused (%ld).", (long)status];
  }
}

NSString* SumOf(int fd, NSString* algorithm, BOOL (^stop)(void)) {
  std::vector<uint8_t> buffer(1 << 20);
  uint8_t out[CC_SHA512_DIGEST_LENGTH];
  int size = 0;
  auto run = [&](auto* c, auto init, auto update, auto final, int length) {
    init(c);
    off_t at = 0;
    for (ssize_t n; (n = pread(fd, buffer.data(), buffer.size(), at)) != 0; at += n) {
      if (n < 0 || (stop && stop())) return;
      update(c, buffer.data(), static_cast<CC_LONG>(n));
    }
    final(out, c);
    size = length;
  };
  CC_SHA256_CTX a;
  CC_SHA512_CTX b;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // the sums sites still publish
  CC_SHA1_CTX c;
  CC_MD5_CTX d;
  if ([algorithm isEqualToString:@"sha256"]) run(&a, CC_SHA256_Init, CC_SHA256_Update, CC_SHA256_Final, CC_SHA256_DIGEST_LENGTH);
  else if ([algorithm isEqualToString:@"sha512"]) run(&b, CC_SHA512_Init, CC_SHA512_Update, CC_SHA512_Final, CC_SHA512_DIGEST_LENGTH);
  else if ([algorithm isEqualToString:@"sha1"]) run(&c, CC_SHA1_Init, CC_SHA1_Update, CC_SHA1_Final, CC_SHA1_DIGEST_LENGTH);
  else if ([algorithm isEqualToString:@"md5"]) run(&d, CC_MD5_Init, CC_MD5_Update, CC_MD5_Final, CC_MD5_DIGEST_LENGTH);
#pragma clang diagnostic pop
  if (!size) return nil;
  NSMutableString* hex = [NSMutableString string];
  for (int i = 0; i < size; ++i) [hex appendFormat:@"%02x", out[i]];
  return hex;
}

// The whole of where a server is: a name and a password for one are for no other.
NSString* Origin(NSString* scheme, NSString* host, NSInteger port) {
  const BOOL secure = [scheme.lowercaseString isEqualToString:@"https"];
  return [NSString stringWithFormat:@"%@://%@:%ld", secure ? @"https" : @"http", host.lowercaseString, (long)(port ?: secure ? 443 : 80)];
}
NSString* Origin(NSURL* u) {
  return Origin(u.scheme, u.host ?: @"", u.port.integerValue);
}

const char* const kMark = "tsubasa.download.mark";
constexpr size_t kTelling = 256 << 10;  // so much of a file tells which it is

NSString* MarkOf(int fd) {
  char mark[64] = {};
  return fgetxattr(fd, kMark, mark, sizeof(mark) - 1, 0, 0) > 0 ? @(mark) ?: @"" : @"";
}

// Moves `from` to `folder`/`name`, or the first "name (2)" that's free: never over a file.
NSString* MoveInto(NSString* folder, NSString* name, NSString* from) {
  for (int n = 1; n < 1000; ++n) {
    NSString* called = Text(Ask(nullptr, @"numbered", @{@"name" : name, @"n" : @(n)}));
    NSString* to = [folder stringByAppendingPathComponent:called.length ? called : name];
    if (!renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL)) return to;
    if (errno == ENOTSUP || errno == EINVAL) {
      // A disk that can't promise it (some network ones): look first.
      if (access(to.fileSystemRepresentation, F_OK) != 0 && !rename(from.fileSystemRepresentation, to.fileSystemRepresentation)) return to;
    } else if (errno != EEXIST) {
      return nil;
    }
  }
  return nil;
}

}  // namespace

NSString* TsubasaMarkOf(NSString* path) {
  char mark[64] = {};
  return path.length && getxattr(path.fileSystemRepresentation, kMark, mark, sizeof(mark) - 1, 0, XATTR_NOFOLLOW) > 0 ? @(mark) ?: @"" : @"";
}

NSString* TsubasaMark(NSString* path) {
  NSString* mark = NSUUID.UUID.UUIDString;
  return setxattr(path.fileSystemRepresentation, kMark, mark.UTF8String, strlen(mark.UTF8String), 0, XATTR_NOFOLLOW) ? nil : mark;
}

id TsubasaDownloadsThink(NSString* op, NSDictionary<NSString*, id>* args) {
  return Ask(nullptr, op, args);
}

NSString* TsubasaBytes(double bytes) {
  if (bytes < 1000) return [NSString stringWithFormat:@"%.0f bytes", std::max(0.0, bytes)];
  static const char* const units[] = {"KB", "MB", "GB", "TB"};
  int u = -1;
  do {
    bytes /= 1000;
    ++u;
  } while (bytes >= 999.5 && u < 3);
  return [NSString stringWithFormat:bytes < 10 && u > 0 ? @"%.1f %s" : @"%.0f %s", bytes, units[u]];
}
NSString* TsubasaSpeed(double perSecond) {
  return [TsubasaBytes(perSecond) stringByAppendingString:@"/s"];
}
NSString* TsubasaTimeLeft(double s) {
  if (s < 0) return @"";
  if (s < 5) return @"a few seconds left";
  if (s < 60) return [NSString stringWithFormat:@"%d s left", static_cast<int>(s / 5 + 0.5) * 5];
  if (s < 3570) return [NSString stringWithFormat:@"%d min left", std::max(1, static_cast<int>(s / 60 + 0.5))];
  if (s < 86400) {
    const int h = static_cast<int>(s / 3600), m = static_cast<int>(fmod(s, 3600) / 60);
    return m ? [NSString stringWithFormat:@"%d h %d min left", h, m] : [NSString stringWithFormat:@"%d h left", h];
  }
  return @"more than a day left";
}

@class TsubasaRun, TsubasaWing;

// Bytes from…to of a file, the first `got` of them here.
@interface TsubasaPart : NSObject {
 @public
  uint64_t from, to, got;
  __weak TsubasaWing* wing;
  int tries;
  double after;  // not again before
}
@end
@implementation TsubasaPart
@end

// A connection, on one part.
@interface TsubasaWing : NSObject <NSURLSessionDataDelegate> {
 @public
  __weak TsubasaFlights* owner;
  __weak TsubasaRun* run;
  TsubasaPart* part;
  NSURLSession* session;
  NSURLSessionDataTask* task;
  NSUInteger source;       // which of the file's addresses
  double since, heard;
  uint64_t bytes, ticked;  // all it brought, and since the last tick
  double speed;
  BOOL taken, held, over;  // its answer was good; waiting for the speed limit; done with
}
@end

// A flight the engine has in hand.
@interface TsubasaRun : NSObject {
 @public
  long long fid;
  NSMutableDictionary* d;  // what's kept
  NSMutableArray<TsubasaPart*>* parts;
  NSMutableArray<TsubasaWing*>* wings;
  int fd;
  BOOL known;    // its server has answered, this time: size, and whether it sends parts
  BOOL asking;   // for its papers
  BOOL checking; // landing: its checksum, its move
  BOOL now, dirty;
  NSUInteger most;     // connections its server puts up with
  int misses;          // connections in a row that brought nothing
  double opened;       // when it last took off
  double heard;        // when anything last came of it
  double budget;       // its own speed limit's
  double speed;
  uint64_t moved;
  NSMutableDictionary<NSString*, NSDictionary*>* papers;  // by host
  NSMutableIndexSet* bad;                                 // addresses that turned out wrong
  NSString* direct;                                       // where its address led
  NSMutableDictionary<NSString*, NSArray<NSString*>*>* logins;  // [name, password], by server; never kept
  NSString* lastError;
  BOOL whole;     // its server keeps it compressed: parts of that are no use, so all at once
  BOOL single;    // its parts can't be told to be of one file: one connection
  BOOL told;      // that it took off
  int restarts;   // from the start again, as its server can't go on from the middle
  long long atLeast;  // a file being taken over: what it must be, and be like
  NSString* like;
  void (^took)(NSDictionary<NSString*, id>* flight);
}
@end
@implementation TsubasaRun
- (instancetype)init {
  if ((self = [super init])) {
    fd = -1;
    parts = [NSMutableArray array];
    wings = [NSMutableArray array];
    papers = [NSMutableDictionary dictionary];
    logins = [NSMutableDictionary dictionary];
    bad = [NSMutableIndexSet indexSet];
    most = NSUIntegerMax;
  }
  return self;
}
- (int)state {
  return static_cast<int>(Number(d[@"state"]));
}
// By the shield, as dangerous.
- (BOOL)stopped {
  return self.state == TsubasaFlightFailed && [d[@"why"] isEqual:@"danger"];
}
- (long long)size {
  return d[@"size"] ? Whole(d[@"size"]) : -1;
}
- (uint64_t)got {
  uint64_t n = 0;
  for (TsubasaPart* p in parts) n += p->got;
  return n;
}
- (NSArray<NSString*>*)addresses {
  NSMutableArray* all = [NSMutableArray arrayWithObject:Text(d[@"url"])];
  for (id m in List(d[@"mirrors"])) {
    if (Link(Text(m))) [all addObject:m];
  }
  return all;
}
@end

@interface TsubasaFlights ()
- (void)wing:(TsubasaWing*)wing answered:(NSHTTPURLResponse*)response done:(void (^)(NSURLSessionResponseDisposition))done;
- (void)wing:(TsubasaWing*)wing brought:(NSData*)data;
- (void)wing:(TsubasaWing*)wing ended:(nullable NSError*)error;
- (void)wing:(TsubasaWing*)wing sentTo:(NSURLRequest*)request done:(void (^)(NSURLRequest*))done;
@end

@implementation TsubasaWing
- (void)URLSession:(NSURLSession*)s dataTask:(NSURLSessionDataTask*)t didReceiveResponse:(NSURLResponse*)response completionHandler:(void (^)(NSURLSessionResponseDisposition))done {
  if (!owner || over || ![response isKindOfClass:NSHTTPURLResponse.class]) return done(NSURLSessionResponseCancel);
  [owner wing:self answered:static_cast<NSHTTPURLResponse*>(response) done:done];
}
- (void)URLSession:(NSURLSession*)s dataTask:(NSURLSessionDataTask*)t didReceiveData:(NSData*)data {
  if (!over) [owner wing:self brought:data];
}
- (void)URLSession:(NSURLSession*)s task:(NSURLSessionTask*)t didCompleteWithError:(NSError*)error {
  if (!over) [owner wing:self ended:error];
}
- (void)URLSession:(NSURLSession*)s task:(NSURLSessionTask*)t willPerformHTTPRedirection:(NSHTTPURLResponse*)r newRequest:(NSURLRequest*)request completionHandler:(void (^)(NSURLRequest*))done {
  if (!owner || over) return done(nil);
  [owner wing:self sentTo:request done:done];
}
- (void)URLSession:(NSURLSession*)s task:(NSURLSessionTask*)t didReceiveChallenge:(NSURLAuthenticationChallenge*)c completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential*))done {
  NSString* how = c.protectionSpace.authenticationMethod;
  TsubasaRun* r = run;
  const BOOL name = [how isEqualToString:NSURLAuthenticationMethodHTTPBasic] || [how isEqualToString:NSURLAuthenticationMethodHTTPDigest];
  if (c.protectionSpace.isProxy) return done(NSURLSessionAuthChallengePerformDefaultHandling, nil);
  // The person's name and password go only to the server they were given for.
  NSArray<NSString*>* login = name && !c.previousFailureCount ? r->logins[Origin(c.protectionSpace.protocol, c.protectionSpace.host, c.protectionSpace.port)] : nil;
  if (login) {
    return done(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialWithUser:login[0] password:login[1] persistence:NSURLCredentialPersistenceNone]);
  }
  done(name ? NSURLSessionAuthChallengeRejectProtectionSpace : NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
@end

@implementation TsubasaFlights {
  dispatch_queue_t _q, _sums;
  NSOperationQueue* _ops;
  TsubasaDownloads* _list;
  // On _q.
  NSMutableDictionary<NSNumber*, TsubasaRun*>* _runs;
  NSMutableDictionary* _set;
  long long _last;
  dispatch_source_t _timer;
  double _pace;  // the timer's
  double _budget, _saved;
  nw_path_monitor_t _path;
  BOOL _on, _hot, _publishing, _closed, _busy;
  uint64_t _taken;  // pictures taken so far
  double _all;
  double _sampled;
  uint64_t _movedSample;
  NSMutableArray<NSNumber*>* _samples;
  id<NSObject> _awake;
  // On the main thread.
  NSHashTable* _watchers;
  NSArray<NSDictionary*>* _flights;
  uint64_t _shown;  // which pictures these are: an older one never replaces a newer
  NSDictionary* _settings;
  NSArray<NSNumber*>* _speeds;
  double _speed;
  BOOL _online;
}

- (instancetype)initWithFolder:(NSString*)folder {
  if (!(self = [super init])) return nil;
  [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
  _list = tsubasa_downloads_open([folder stringByAppendingPathComponent:@"Tsubasa Downloads.sqlite"].fileSystemRepresentation);
  if (!_list) return nil;
  _q = dispatch_queue_create("tsubasa.flights", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
  _sums = dispatch_queue_create("tsubasa.flights.sums", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_UTILITY, 0));
  _ops = [[NSOperationQueue alloc] init];
  _ops.underlyingQueue = _q;
  _ops.maxConcurrentOperationCount = 1;
  _runs = [NSMutableDictionary dictionary];
  _samples = [NSMutableArray array];
  _watchers = [NSHashTable hashTableWithOptions:NSHashTableWeakMemory | NSHashTableObjectPointerPersonality];
  _speeds = @[];
  _on = _online = YES;
  _set = [@{@"wings" : @6, @"most" : @3, @"limit" : @0, @"slow" : @NO, @"slowLimit" : @1000000, @"hours" : @NO, @"from" : @60, @"to" : @420,
            @"hotspot" : @NO, @"carryOn" : @YES} mutableCopy];
  NSDictionary* kept = Ask(_list, @"meta", @{@"key" : @"settings"});
  if ([kept isKindOfClass:NSDictionary.class]) [_set addEntriesFromDictionary:kept];
  _settings = [_set copy];
  _last = Whole(Ask(_list, @"meta", @{@"key" : @"last"}));
  for (NSDictionary* item in List(Ask(_list, @"all", nil))) {
    TsubasaRun* r = [[TsubasaRun alloc] init];
    r->d = [item mutableCopy];
    r->fid = Whole(item[@"id"]);
    _last = std::max(_last, r->fid);
    if (r.state != TsubasaFlightLanded) [self recall:r];
    // Flying when Tsubasa last went: it carries on, in its turn.
    if (r.state == TsubasaFlightFlying) r->d[@"state"] = @(On(_set[@"carryOn"]) ? TsubasaFlightWaiting : TsubasaFlightPaused);
    _runs[@(r->fid)] = r;
  }
  _flights = [self pictures];
  __weak TsubasaFlights* weak = self;
  _path = nw_path_monitor_create();
  nw_path_monitor_set_queue(_path, _q);
  nw_path_monitor_set_update_handler(_path, ^(nw_path_t path) {
    TsubasaFlights* me = weak;
    if (!me || me->_closed) return;
    const BOOL was = me->_on;
    me->_on = nw_path_get_status(path) == nw_path_status_satisfied || nw_path_get_status(path) == nw_path_status_satisfiable;
    me->_hot = nw_path_is_expensive(path);
    if (me->_on && !was) {
      // The line's back: at once, not when the last try's wait is up.
      for (TsubasaRun* r in me->_runs.allValues) {
        r->misses = 0;
        for (TsubasaPart* p in r->parts) p->after = 0, p->tries = 0;
      }
    }
    [me round];
  });
  nw_path_monitor_start(_path);
  dispatch_async(_q, ^{ [self round]; });
  return self;
}

- (void)dealloc {
  if (_list) tsubasa_downloads_close(_list);
}

// What came down of a flight before. (Whether that's still there is looked at when it goes on.)
- (void)recall:(TsubasaRun*)r {
  [r->parts removeAllObjects];
  uint64_t end = 0;
  if (Text(r->d[@"partial"]).length && r.size > 0 && On(r->d[@"ranges"])) {
    for (id v in List(r->d[@"parts"])) {
      NSArray* n = List(v);
      if (n.count != 3) break;
      TsubasaPart* p = [[TsubasaPart alloc] init];
      p->from = [n[0] unsignedLongLongValue], p->to = [n[1] unsignedLongLongValue], p->got = [n[2] unsignedLongLongValue];
      if (p->from != end || p->to < p->from || p->got > p->to - p->from) break;
      end = p->to;
      [r->parts addObject:p];
    }
    if (end != static_cast<uint64_t>(r.size)) [r->parts removeAllObjects];
  }
}

// Whether what's at `path` is what this one brought down: another can have its place since.
- (BOOL)mine:(NSString*)path run:(TsubasaRun*)r {
  struct stat st;
  if (!path.length || lstat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode)) return NO;
  NSString* mark = Text(r->d[@"mark"]);
  return !mark.length || [TsubasaMarkOf(path) isEqualToString:mark];
}

// Whether a flight can go on from what it has. NO: it has failed, and what it has may yet be back.
- (BOOL)find:(TsubasaRun*)r {
  NSString* partial = Text(r->d[@"partial"]);
  if (r->fd >= 0 || !r.got || !partial.length) return YES;
  NSString* folder = partial.stringByDeletingLastPathComponent;
  if (access(folder.fileSystemRepresentation, F_OK)) {
    [self fail:r why:@"folder" error:[NSString stringWithFormat:@"The folder %@ isn’t there now. If it’s on a disk that’s away, connect it and try again: it goes on from where it was.", folder.stringByAbbreviatingWithTildeInPath]];
    return NO;
  }
  uint64_t end = 0;
  for (TsubasaPart* p in r->parts) {
    if (p->got) end = std::max(end, p->from + p->got);
  }
  struct stat st;
  if ([self mine:partial run:r] && !lstat(partial.fileSystemRepresentation, &st) && static_cast<uint64_t>(st.st_size) >= end) return YES;
  // Deleted, moved, or something else now: from the start.
  [self clear:r];
  r->d[@"size"] = @-1;
  [r->d removeObjectsForKeys:@[ @"etag", @"modified" ]];
  r->dirty = YES;
  return YES;
}

// --- Main thread: what's seen, and asked for ---

- (NSArray*)flights {
  return _flights;
}
- (NSDictionary*)flight:(long long)flight {
  for (NSDictionary* f in _flights) {
    if (Whole(f[@"id"]) == flight) return f;
  }
  return nil;
}
- (NSDictionary*)settings {
  return _settings;
}
- (double)speed {
  return _speed;
}
- (NSArray*)speeds {
  return _speeds;
}
- (BOOL)online {
  return _online;
}

- (id)watch:(dispatch_block_t)changed {
  NSMutableDictionary* token = [NSMutableDictionary dictionaryWithObject:[changed copy] forKey:@"run"];
  [_watchers addObject:token];
  return token;
}

- (void)setSetting:(NSString*)key to:(id)value {
  NSMutableDictionary* s = [_settings mutableCopy];
  s[key] = value;
  _settings = [s copy];
  dispatch_async(_q, ^{
    self->_set[key] = value;
    Ask(self->_list, @"meta", @{@"key" : @"settings", @"value" : self->_set});
    if ([@[ @"wings", @"limit", @"slow", @"slowLimit" ] containsObject:key]) {
      for (TsubasaRun* r in self->_runs.allValues) [self trim:r];
    }
    self->_budget = 0;
    [self round];
  });
}

- (NSString*)folderFor:(NSDictionary*)file {
  return [self folderFor:file by:_settings];
}

- (NSArray<NSNumber*>*)add:(NSArray<NSDictionary*>*)files {
  NSMutableArray* ids = [NSMutableArray array];
  dispatch_sync(_q, ^{
    for (NSDictionary* f in files) {
      if (TsubasaRun* r = [self make:f]) [ids addObject:@(r->fid)];
    }
    [self round];
    self->_flights = [self pictures];
    self->_shown = ++self->_taken;
  });
  [self tell];
  return ids;
}

- (void)take:(NSDictionary*)file like:(NSString*)like atLeast:(long long)atLeast took:(void (^)(NSDictionary<NSString*, id>*))took {
  dispatch_async(_q, ^{
    NSMutableDictionary* f = [file mutableCopy];
    f[@"now"] = @YES;
    TsubasaRun* r = tsubasa_shield_danger(Text(file[@"url"]).UTF8String) ? nil : [self make:f];
    if (!r) return dispatch_async(dispatch_get_main_queue(), ^{ took(nil); });
    r->atLeast = std::max(1ll, atLeast);
    r->like = like;
    r->took = [took copy];
    [self round];
  });
}

- (long long)note:(NSDictionary*)file {
  __block long long fid = 0;
  dispatch_sync(_q, ^{
    TsubasaRun* r = [[TsubasaRun alloc] init];
    r->fid = fid = ++self->_last;
    r->d = [file mutableCopy];
    for (NSString* k in @[ @"url", @"page" ]) {
      if (r->d[k]) r->d[k] = [self bare:Text(r->d[k]) for:nil];
    }
    r->d[@"id"] = @(fid);
    r->d[@"state"] = @(TsubasaFlightLanded);
    if (!r->d[@"added"]) r->d[@"added"] = @(Now());
    if (!r->d[@"landed"]) r->d[@"landed"] = r->d[@"added"];
    r->d[@"kind"] = Text(Ask(nullptr, @"kind", @{@"name" : Text(file[@"name"]), @"mime" : Text(file[@"mime"])}));
    self->_runs[@(fid)] = r;
    r->dirty = YES;
    [self keep:YES];
    [self publish];
  });
  return fid;
}

- (void)pause:(NSArray<NSNumber*>*)flights {
  [self each:flights do:^(TsubasaRun* r) {
    if (r.state != TsubasaFlightFlying && r.state != TsubasaFlightWaiting) return;
    if (r->checking) return;
    [self ground:r];
    r->d[@"state"] = @(TsubasaFlightPaused);
    r->now = NO;
    self->_busy = NO;  // stopping the last one isn't "all done"
  }];
}

- (void)resume:(NSArray<NSNumber*>*)flights {
  [self each:flights do:^(TsubasaRun* r) {
    if ((r.state != TsubasaFlightPaused && r.state != TsubasaFlightFailed) || r.stopped) return;
    [self ready:r];
  }];
}

- (void)dare:(long long)flight {
  [self each:@[ @(flight) ] do:^(TsubasaRun* r) {
    if (!r.stopped) return;
    r->d[@"dared"] = @YES;
    [self ready:r];
  }];
}

- (void)now:(long long)flight {
  [self each:@[ @(flight) ] do:^(TsubasaRun* r) {
    if (r.state == TsubasaFlightFlying || r.state == TsubasaFlightLanded || r.stopped) return;
    [self ready:r];
    r->now = YES;
    [r->d removeObjectForKey:@"at"];
  }];
}

- (void)again:(long long)flight {
  [self each:@[ @(flight) ] do:^(TsubasaRun* r) {
    if (r->checking || r.stopped) return;
    [self ground:r];
    [self clear:r];
    [r->d removeObjectsForKeys:@[ @"path", @"landed", @"sumOk", @"was", @"spent", @"etag", @"modified" ]];
    [self ready:r];
  }];
}

- (void)remove:(NSArray<NSNumber*>*)flights {
  [self each:flights do:^(TsubasaRun* r) {
    [self ground:r];
    if (r.state != TsubasaFlightLanded) [self clear:r];
    r->checking = NO;
    self->_busy = NO;
    [self->_runs removeObjectForKey:@(r->fid)];
    Ask(self->_list, @"remove", @{@"ids" : @[ @(r->fid) ]});
  }];
}

- (void)place:(long long)flight before:(long long)other {
  dispatch_async(_q, ^{
    TsubasaRun* r = self->_runs[@(flight)];
    if (!r) return;
    NSMutableArray<TsubasaRun*>* line = [[self inOrder] mutableCopy];
    [line removeObject:r];
    TsubasaRun* o = other ? self->_runs[@(other)] : nil;
    const NSUInteger at = o ? [line indexOfObject:o] : NSNotFound;
    [line insertObject:r atIndex:at == NSNotFound ? line.count : at];
    double n = 0;
    for (TsubasaRun* x in line) {
      x->d[@"order"] = @(++n);
      x->dirty = YES;
    }
    [self round];
  });
}

- (void)set:(NSString*)key to:(id)value flight:(long long)flight {
  [self each:@[ @(flight) ] do:^(TsubasaRun* r) {
    if ([key isEqualToString:@"login"]) {
      r->logins[Origin(Link(Text(r->d[@"url"])))] = @[ Text(value[@"user"]), Text(value[@"password"]) ];
      return;
    }
    if ([key isEqualToString:@"url"]) {
      r->d[key] = [self bare:Text(value) for:r];
    } else if ([key isEqualToString:@"mirrors"]) {
      r->d[key] = [self bares:List(value) for:r];
    } else {
      r->d[key] = value;
    }
    if ([key isEqualToString:@"url"]) {
      // The same file from another address: what's here stays, and its size has to match.
      if (r.state == TsubasaFlightLanded) return;
      const BOOL flying = r.state == TsubasaFlightFlying;
      [self ground:r];
      [r->d removeObjectsForKeys:@[ @"etag", @"modified", @"dared" ]];
      [r->bad removeAllIndexes];
      if (const uint32_t danger = tsubasa_shield_danger(Text(r->d[@"url"]).UTF8String)) return [self stop:r danger:danger];
      if (r.stopped) {
        r->d[@"state"] = @(TsubasaFlightPaused);
        [r->d removeObjectsForKeys:@[ @"why", @"error" ]];
      }
      if (flying) r->d[@"state"] = @(TsubasaFlightWaiting), r->now = YES;
    } else if ([key isEqualToString:@"mirrors"]) {
      [r->bad removeAllIndexes];
    } else if ([key isEqualToString:@"wings"] || [key isEqualToString:@"limit"]) {
      [self trim:r];
    }
  }];
}

- (void)keepAnyway:(long long)flight {
  [self each:@[ @(flight) ] do:^(TsubasaRun* r) {
    if (r.state != TsubasaFlightFailed || ![r->d[@"why"] isEqual:@"sum"]) return;
    r->d[@"state"] = @(TsubasaFlightFlying);
    r->checking = YES;
    [self settle:r];
  }];
}

- (void)rename:(long long)flight to:(NSString*)name done:(void (^)(NSString*))done {
  dispatch_async(_q, ^{
    TsubasaRun* r = self->_runs[@(flight)];
    NSString* path = Text(r->d[@"path"]);
    NSString* to = Text(Ask(nullptr, @"clean", @{@"name" : name}));
    NSString* now = nil;
    if (r.state == TsubasaFlightLanded && to.length && [self mine:path run:r]) {
      now = [path.lastPathComponent isEqualToString:to] ? path : MoveInto(path.stringByDeletingLastPathComponent, to, path);
    }
    if (r && r.state != TsubasaFlightLanded && to.length) {
      // Not here yet: it's called that when it lands.
      r->d[@"name"] = to;
      r->d[@"named"] = @YES;
      r->dirty = YES;
      [self keep:YES];
      [self publish];
      if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(to); });
      return;
    }
    if (now) {
      if (!r->d[@"was"]) r->d[@"was"] = r->d[@"name"];
      r->d[@"name"] = now.lastPathComponent;
      r->d[@"path"] = now;
      if ([r->d[@"was"] isEqual:r->d[@"name"]]) [r->d removeObjectForKey:@"was"];
      r->dirty = YES;
      [self keep:YES];
      [self publish];
    }
    if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(now.lastPathComponent); });
  });
}

- (void)sum:(NSString*)algorithm of:(long long)flight done:(void (^)(NSString*))done {
  NSString* path = Text([self flight:flight][@"path"]);
  dispatch_async(_sums, ^{
    const int fd = path.length ? open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC) : -1;
    NSString* hex = fd >= 0 ? SumOf(fd, algorithm, nil) : nil;
    if (fd >= 0) close(fd);
    dispatch_async(dispatch_get_main_queue(), ^{ done(hex); });
  });
}

- (void)save {
  dispatch_sync(_q, ^{ [self keep:YES]; });
}

- (void)close {
  dispatch_sync(_q, ^{
    self->_closed = YES;
    for (TsubasaRun* r in self->_runs.allValues) [self ground:r];
    [self keep:YES];
    if (self->_timer) dispatch_source_cancel(self->_timer);
    self->_timer = nil;
    nw_path_monitor_cancel(self->_path);
    if (self->_awake) [NSProcessInfo.processInfo endActivity:self->_awake];
    self->_awake = nil;
  });
}

- (void)each:(NSArray<NSNumber*>*)flights do:(void (^)(TsubasaRun* r))change {
  dispatch_async(_q, ^{
    if (self->_closed) return;
    for (NSNumber* n in flights) {
      TsubasaRun* r = self->_runs[n];
      if (!r) continue;
      change(r);
      r->dirty = YES;
    }
    [self keep:YES];
    [self round];
  });
}

- (void)tell {
  for (NSDictionary* w in _watchers.allObjects) {
    if (dispatch_block_t run = w[@"run"]) run();
  }
}

// --- From here on, on _q ---

- (NSString*)folderFor:(NSDictionary*)f by:(NSDictionary*)settings {
  NSString* asked = Text(f[@"folder"]);
  if (!asked.length) {
    asked = Text(Ask(nullptr, @"folder", @{
      @"rules" : List(settings[@"rules"]), @"name" : Text(f[@"name"]), @"mime" : Text(f[@"mime"]), @"url" : Text(f[@"url"]), @"page" : Text(f[@"page"]), @"space" : @(Whole(f[@"space"])),
    }));
  }
  if (!asked.length) asked = Text(settings[@"folder"]);
  if (asked.length) return asked.stringByExpandingTildeInPath;
  return NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES).firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
}

// A link without the name and password it can have in it ("https://me:secret@…"): those are for its
// server, and not to be written down.
- (NSString*)bare:(NSString*)url for:(TsubasaRun*)r {
  NSURLComponents* c = [url containsString:@"@"] ? [NSURLComponents componentsWithString:url] : nil;
  if (!c.user.length && !c.password.length) return url;
  if (r && Link(url)) r->logins[Origin(Link(url))] = @[ c.user ?: @"", c.password ?: @"" ];
  c.user = c.password = nil;
  return c.string ?: @"";
}
- (NSArray<NSString*>*)bares:(NSArray*)urls for:(TsubasaRun*)r {
  NSMutableArray* all = [NSMutableArray array];
  for (id u in urls) {
    if (!tsubasa_shield_danger(Text(u).UTF8String)) [all addObject:[self bare:Text(u) for:r]];
  }
  return all;
}

- (TsubasaRun*)make:(NSDictionary*)f {
  NSString* url = Text(f[@"url"]);
  if (_closed || !Link(url)) return nil;
  TsubasaRun* r = [[TsubasaRun alloc] init];
  r->fid = ++_last;
  r->d = [NSMutableDictionary dictionary];
  for (NSString* k in @[ @"url", @"mirrors", @"page", @"title", @"space", @"partition", @"folder", @"at", @"wings", @"limit", @"sum", @"chrome", @"by" ]) {
    if (f[k] && f[k] != NSNull.null) r->d[k] = f[k];
  }
  r->d[@"url"] = url = [self bare:url for:r];
  if (r->d[@"mirrors"]) r->d[@"mirrors"] = [self bares:List(r->d[@"mirrors"]) for:r];
  if (r->d[@"page"]) r->d[@"page"] = [self bare:Text(r->d[@"page"]) for:nil];
  NSString* named = Text(Ask(nullptr, @"clean", @{@"name" : Text(f[@"name"])}));
  if (named.length) r->d[@"named"] = @YES;  // the person's (or the browser's) name stands
  r->d[@"name"] = named.length ? named : Text(Ask(nullptr, @"name", @{@"url" : url, @"disposition" : @"", @"mime" : @""}));
  r->d[@"mime"] = Text(f[@"mime"]);
  r->d[@"kind"] = Text(Ask(nullptr, @"kind", @{@"name" : r->d[@"name"], @"mime" : r->d[@"mime"]}));
  r->d[@"id"] = @(r->fid);
  r->d[@"size"] = @-1;
  r->d[@"added"] = @(Now());
  r->d[@"order"] = @(static_cast<double>(r->fid));
  double last = 0;
  for (TsubasaRun* x in _runs.allValues) last = std::max(last, Number(x->d[@"order"]));
  if (last >= r->fid) r->d[@"order"] = @(last + 1);
  r->d[@"state"] = @(On(f[@"paused"]) ? TsubasaFlightPaused : TsubasaFlightWaiting);
  r->now = On(f[@"now"]);
  r->dirty = YES;
  _runs[@(r->fid)] = r;
  // An address the shield's lists know for malware or phishing.
  if (const uint32_t danger = tsubasa_shield_danger(url.UTF8String)) [self stop:r danger:danger];
  return r;
}

- (void)stop:(TsubasaRun*)r danger:(uint32_t)danger {
  [self fail:r why:@"danger" error:danger == 1 ? @"The shield’s lists know this address for malware." : @"The shield’s lists know this address for phishing."];
}

- (void)ready:(TsubasaRun*)r {
  r->d[@"state"] = @(TsubasaFlightWaiting);
  [r->d removeObjectsForKeys:@[ @"error", @"why" ]];
  r->misses = r->restarts = 0;
  r->whole = r->single = r->told = NO;
  r->most = NSUIntegerMax;
  r->lastError = nil;
  [r->bad removeAllIndexes];
  [r->papers removeAllObjects];
  for (TsubasaPart* p in r->parts) p->tries = 0, p->after = 0;
}

- (NSArray<TsubasaRun*>*)inOrder {
  return [_runs.allValues sortedArrayUsingComparator:^NSComparisonResult(TsubasaRun* a, TsubasaRun* b) {
    const double x = Number(a->d[@"order"]), y = Number(b->d[@"order"]);
    return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
  }];
}

- (BOOL)within {
  if (!On(_set[@"hours"])) return YES;
  NSDateComponents* c = [NSCalendar.currentCalendar components:NSCalendarUnitHour | NSCalendarUnitMinute fromDate:NSDate.date];
  const NSInteger at = c.hour * 60 + c.minute, from = Whole(_set[@"from"]), to = Whole(_set[@"to"]);
  return from == to || (from < to ? at >= from && at < to : at >= from || at < to);
}

// Why a waiting flight isn't in the air (nil: nothing keeps it but its turn).
- (NSString*)keeps:(TsubasaRun*)r {
  const double at = Number(r->d[@"at"]);
  if (at > Now()) {
    NSDateFormatter* f = [[NSDateFormatter alloc] init];
    f.dateStyle = [NSCalendar.currentCalendar isDateInToday:[NSDate dateWithTimeIntervalSince1970:at]] ? NSDateFormatterNoStyle : NSDateFormatterMediumStyle;
    f.timeStyle = NSDateFormatterShortStyle;
    f.doesRelativeDateFormatting = YES;
    return [@"Leaves " stringByAppendingString:[(f.dateStyle ? @"" : @"at ") stringByAppendingString:[f stringFromDate:[NSDate dateWithTimeIntervalSince1970:at]]]];
  }
  if (r->now) return nil;
  if (![self within]) {
    const int from = static_cast<int>(Whole(_set[@"from"]));
    return [NSString stringWithFormat:@"Waits for %02d:%02d", from / 60, from % 60];
  }
  if (On(_set[@"hotspot"]) && _hot) return @"Waits while you’re on a hotspot";
  return nil;
}

// Looks at everything: who may take off, whose connections are missing, who has gone quiet.
- (void)round {
  if (_closed) return;
  NSUInteger flying = 0;
  NSArray<TsubasaRun*>* all = [self inOrder];
  for (TsubasaRun* r in all) {
    if (r.state == TsubasaFlightFlying && !r->took) ++flying;
  }
  const NSUInteger most = static_cast<NSUInteger>(std::clamp(Whole(_set[@"most"]), 1ll, 50ll));
  BOOL waiting = NO;
  for (TsubasaRun* r in all) {
    if (r.state == TsubasaFlightWaiting) {
      if ([self keeps:r] || (flying >= most && !r->now)) {
        waiting = YES;
        continue;
      }
      ++flying;
      r->d[@"state"] = @(TsubasaFlightFlying);
      r->opened = Now();
      r->known = NO;
      r->speed = 0;
      r->dirty = YES;
    } else if (r.state == TsubasaFlightFlying && !r->now && !r->took && !r->checking && [self keeps:r]) {
      // Its hours are over, or it's on a hotspot now.
      [self ground:r];
      r->d[@"state"] = @(TsubasaFlightWaiting);
      r->dirty = YES;
      --flying;
      waiting = YES;
      continue;
    }
    if (r.state == TsubasaFlightFlying) [self fly:r];
  }
  flying = 0;
  for (TsubasaRun* r in _runs.allValues) flying += r.state == TsubasaFlightFlying;
  if (flying && !_awake) {
    _awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityIdleSystemSleepDisabled | NSActivityBackground reason:@"Downloading"];
  } else if (!flying && _awake) {
    [NSProcessInfo.processInfo endActivity:_awake];
    _awake = nil;
  }
  if (!flying) {
    _all = 0;
    if (_busy && !waiting) {
      _busy = NO;
      dispatch_async(dispatch_get_main_queue(), ^{
        if (self.allDone) self.allDone();
      });
    }
  } else {
    _busy = YES;
  }
  [self pace:flying ? kTick : waiting ? 15 : 0];
  [self publish];
}

// The clock: quick while something flies, slow while something waits for its time, else none.
- (void)pace:(double)seconds {
  if (seconds == _pace) return;
  _pace = seconds;
  if (_timer) dispatch_source_cancel(_timer);
  _timer = nil;
  if (!seconds) return;
  _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
  dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), (uint64_t)(seconds * NSEC_PER_SEC), (uint64_t)(seconds * NSEC_PER_SEC / 10));
  __weak TsubasaFlights* weak = self;
  dispatch_source_set_event_handler(_timer, ^{ [weak tick]; });
  dispatch_resume(_timer);
  _sampled = Now();
}

- (void)tick {
  if (_pace > 1) return [self round];
  const double now = Now();
  // The person's limits: so many more bytes may come. One that has had too many waits its turn out.
  const double limit = [self limit];
  if (limit) _budget = std::min(_budget + limit * kTick, limit * kTick);
  uint64_t moved = 0;
  for (TsubasaRun* r in _runs.allValues) {
    if (r.state != TsubasaFlightFlying) continue;
    moved += r->moved;
    r->speed = [self smooth:r->speed with:r->moved / kTick];
    r->moved = 0;
    if (!r->checking) r->d[@"spent"] = @(Number(r->d[@"spent"]) + kTick);
    const double own = Number(r->d[@"limit"]);
    if (own) r->budget = std::min(r->budget + own * kTick, own * kTick);
    const BOOL may = (!limit || _budget > 0) && (!own || r->budget > 0);
    for (TsubasaWing* w in [r->wings copy]) {
      w->speed = [self smooth:w->speed with:w->ticked / kTick];
      w->ticked = 0;
      if (w->held && may) {
        w->held = NO;
        w->heard = now;
        [w->task resume];
      }
      if (!w->held && now - w->heard > kStall) [self drop:w error:nil];
    }
  }
  _movedSample += moved;
  _all = [self smooth:_all with:moved / kTick];
  if (now - _sampled >= 0.5) {
    [_samples addObject:@(_movedSample / (now - _sampled))];
    if (_samples.count > 120) [_samples removeObjectAtIndex:0];
    _movedSample = 0;
    _sampled = now;
  }
  if (now - _saved > kSaveEvery) [self keep:NO];
  [self round];
}

- (double)smooth:(double)was with:(double)now {
  // About two seconds' worth; from nothing, at once.
  return was < 1 ? now : was + (now - was) * 0.13;
}

- (double)limit {
  const double all = Number(_set[@"limit"]), slow = On(_set[@"slow"]) ? Number(_set[@"slowLimit"]) : 0;
  return all && slow ? std::min(all, slow) : all ?: slow;
}

// How many connections a flight may have.
- (NSUInteger)room:(TsubasaRun*)r {
  const long long n = Whole(r->d[@"wings"]) ?: Whole(_set[@"wings"]);
  double room = std::min<double>(std::clamp(n, 1ll, 16ll), r->most);
  // Held to a speed, fewer: what each has on the way when it's held still comes.
  const double all = [self limit], own = Number(r->d[@"limit"]), limit = all && own ? std::min(all, own) : all ?: own;
  if (limit) room = std::min(room, std::ceil(limit / 500000));
  return static_cast<NSUInteger>(std::max(1.0, room));
}

// Over a speed limit just now: nothing new sets out.
- (BOOL)over:(TsubasaRun*)r {
  return ([self limit] && _budget <= 0) || (Number(r->d[@"limit"]) && r->budget <= 0);
}

// Fewer connections were asked for: the ones with most still to do carry on.
- (void)trim:(TsubasaRun*)r {
  const NSUInteger room = [self room:r];
  while (r->wings.count > room) {
    TsubasaWing* least = r->wings.firstObject;
    for (TsubasaWing* w in r->wings) {
      if (w->part->to - w->part->from - w->part->got < least->part->to - least->part->from - least->part->got) least = w;
    }
    [self let:least];
  }
}

// Gets a flight's connections going.
- (void)fly:(TsubasaRun*)r {
  if (r->checking || r->asking) return;
  if (!_on && !r->wings.count) return;
  if (!r->papers[@""]) {
    // Its papers first: the cookies the browser would send, and who's asking.
    r->asking = YES;
    __weak TsubasaFlights* weak = self;
    [self papersFor:Text(r->d[@"url"]) run:r done:^{
      r->papers[@""] = @{};
      r->asking = NO;
      TsubasaFlights* me = weak;
      if (r.state == TsubasaFlightFlying && !me->_closed && me->_runs[@(r->fid)] == r) [me fly:r];
    }];
    return;
  }
  // Being looked at: the rest of its connections when it's known to be the browser's file.
  if (r->took && r->known) return;
  if (!r->known && !r->wings.count && ![self find:r]) return;
  const double now = Now();
  if (!r->parts.count) {
    TsubasaPart* p = [[TsubasaPart alloc] init];
    p->from = p->got = 0;
    p->to = kNoEnd;
    [r->parts addObject:p];
  }
  if (r->known && [self over:r]) return;
  if (!r->known) {
    // One goes ahead, to hear what the file is.
    if (r->wings.count) return;
    TsubasaPart* first = nil;
    for (TsubasaPart* p in r->parts) {
      if (p->got < p->to - p->from && (!first || p->after < first->after)) first = p;
    }
    if (!first) return [self check:r];
    if (first->after <= now) [self send:r on:first];
    return;
  }
  const NSUInteger room = [self room:r];
  auto idle = ^TsubasaPart* {
    for (TsubasaPart* p in r->parts) {
      if (!p->wing && p->got < p->to - p->from && p->after <= now) return p;
    }
    return nil;
  };
  while (r->wings.count < room) {
    TsubasaPart* p = idle();
    if (!p) break;
    [self send:r on:p];
  }
  if (r->wings.count >= room || r.size <= 0 || !On(r->d[@"ranges"])) return;
  // Parts waiting to be tried again count as somebody's.
  NSUInteger left = 0;
  for (TsubasaPart* p in r->parts) left += p->got < p->to - p->from;
  if (left >= room) return;
  NSMutableArray* had = [NSMutableArray array];
  for (TsubasaPart* p in r->parts) [had addObject:@[ @(p->from), @(p->to), @(p->got) ]];
  NSArray* now2 = List(Ask(nullptr, @"split", @{@"total" : @(r.size), @"parts" : had, @"want" : @(room)}));
  if (now2.count <= r->parts.count) return;
  NSMutableDictionary<NSNumber*, TsubasaPart*>* by = [NSMutableDictionary dictionary];
  for (TsubasaPart* p in r->parts) {
    if (p->to > p->from) by[@(p->from)] = p;
  }
  NSMutableArray* next = [NSMutableArray array];
  for (NSArray* n in now2) {
    TsubasaPart* p = by[n[0]];
    if (!p) {
      p = [[TsubasaPart alloc] init];
      p->from = [n[0] unsignedLongLongValue];
      p->got = [n[2] unsignedLongLongValue];
    }
    p->to = [n[1] unsignedLongLongValue];
    [next addObject:p];
  }
  [r->parts setArray:next];
  r->dirty = YES;
  while (r->wings.count < room) {
    TsubasaPart* p = idle();
    if (!p) break;
    [self send:r on:p];
  }
}

- (void)papersFor:(NSString*)url run:(TsubasaRun*)r done:(dispatch_block_t)done {
  NSString* host = [NSString stringWithFormat:@"%@://%@", Link(url).scheme, Link(url).host];
  if (r->papers[host]) return done();
  __block BOOL answered = NO;
  void (^answer)(NSDictionary*) = ^(NSDictionary* headers) {
    dispatch_async(self->_q, ^{
      if (answered) return;
      answered = YES;
      r->papers[host] = headers ?: @{};
      done();
    });
  };
  NSDictionary* f = [r->d copy];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!self.papers) return answer(nil);
    self.papers(url, f, answer);
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), _q, ^{ answer(nil); });
}

- (NSMutableURLRequest*)requestTo:(NSURL*)url run:(TsubasaRun*)r part:(TsubasaPart*)p {
  NSMutableURLRequest* q = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalAndRemoteCacheData timeoutInterval:30];
  q.HTTPShouldHandleCookies = NO;
  NSDictionary* papers = r->papers[[NSString stringWithFormat:@"%@://%@", url.scheme, url.host]];
  for (NSString* k in papers) [q setValue:papers[k] forHTTPHeaderField:k];
  // As it is on the server: a compressed answer has no parts, and no size.
  [q setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
  [q setValue:@"*/*" forHTTPHeaderField:@"Accept"];
  if (p && !r->whole) {
    const uint64_t at = p->from + p->got;
    [q setValue:p->to == kNoEnd || !r->known ? [NSString stringWithFormat:@"bytes=%llu-", at] : [NSString stringWithFormat:@"bytes=%llu-%llu", at, p->to - 1] forHTTPHeaderField:@"Range"];
  }
  return q;
}

// Whether another of its addresses may still do.
- (BOOL)others:(TsubasaRun*)r than:(NSUInteger)source {
  const NSUInteger n = r.addresses.count;
  for (NSUInteger i = 0; i < n; ++i) {
    if (i != source && ![r->bad containsIndex:i]) return YES;
  }
  return NO;
}

- (void)send:(TsubasaRun*)r on:(TsubasaPart*)p {
  NSArray<NSString*>* from = r.addresses;
  // Each address in turn, those that work.
  NSUInteger source = NSNotFound;
  if (r->bad.count >= from.count) [r->bad removeAllIndexes];
  std::vector<NSUInteger> uses(from.count, 0);
  for (TsubasaWing* w in r->wings) {
    if (w->source < uses.size()) ++uses[w->source];
  }
  for (NSUInteger i = 0; i < from.count; ++i) {
    if (![r->bad containsIndex:i] && (source == NSNotFound || uses[i] < uses[source])) source = i;
  }
  if (source == NSNotFound) source = 0;
  NSURL* url = Link(source == 0 && r->direct ? r->direct : from[source]);
  if (!url) return [self fail:r why:@"link" error:@"That isn’t a web address."];
  TsubasaWing* w = [[TsubasaWing alloc] init];
  w->owner = self;
  w->run = r;
  w->part = p;
  w->source = source;
  w->since = w->heard = Now();
  p->wing = w;
  NSURLSessionConfiguration* c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  c.HTTPCookieStorage = nil;
  c.HTTPShouldSetCookies = NO;
  c.URLCache = nil;
  c.URLCredentialStorage = nil;
  c.timeoutIntervalForRequest = 30;
  c.timeoutIntervalForResource = 30 * 86400;
  c.HTTPMaximumConnectionsPerHost = 1;
  w->session = [NSURLSession sessionWithConfiguration:c delegate:w delegateQueue:_ops];
  w->task = [w->session dataTaskWithRequest:[self requestTo:url run:r part:p]];
  [r->wings addObject:w];
  [w->task resume];
}

// A connection let go; its part is anybody's.
- (void)let:(TsubasaWing*)w {
  if (w->over) return;
  w->over = YES;
  if (w->part->wing == w) w->part->wing = nil;
  TsubasaRun* r = w->run;
  [r->wings removeObjectIdenticalTo:w];
  if (w->held) [w->task resume];  // a suspended task doesn't end
  [w->session invalidateAndCancel];
  w->session = nil;
}

// Down for now: every connection let go, the file closed.
- (void)ground:(TsubasaRun*)r {
  for (TsubasaWing* w in [r->wings copy]) [self let:w];
  [self flush:r];
  if (r->fd >= 0) close(r->fd);
  r->fd = -1;
  if (r.size < 0) {
    // Of a file whose size isn't known, a part is no use later.
    for (TsubasaPart* p in r->parts) p->got = 0;
  }
  r->known = NO;
  r->speed = 0;
  r->direct = nil;
  [r->papers removeAllObjects];
}

// What came down of it, gone.
- (void)clear:(TsubasaRun*)r {
  NSString* partial = Text(r->d[@"partial"]);
  if ([partial.pathExtension isEqualToString:kPartial] && [self mine:partial run:r]) unlink(partial.fileSystemRepresentation);
  [r->d removeObjectsForKeys:@[ @"partial", @"parts", @"ranges", @"mark" ]];
  [r->parts removeAllObjects];
}

- (void)fail:(TsubasaRun*)r why:(NSString*)why error:(NSString*)error {
  [self ground:r];
  if (r->took) return [self untake:r];
  r->checking = NO;
  r->now = NO;
  r->d[@"state"] = @(TsubasaFlightFailed);
  r->d[@"why"] = why;
  r->d[@"error"] = error;
  r->dirty = YES;
  [self keep:YES];
  NSDictionary* f = [self picture:r];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self.failed) self.failed(f);
  });
  // The next in line may go (once whatever this came from is done).
  dispatch_async(_q, ^{ [self round]; });
}

// It isn't for us: the browser goes on with it.
- (void)untake:(TsubasaRun*)r {
  void (^took)(NSDictionary*) = r->took;
  r->took = nil;
  [self ground:r];
  [self clear:r];
  [_runs removeObjectForKey:@(r->fid)];
  dispatch_async(dispatch_get_main_queue(), ^{ took(nil); });
  dispatch_async(_q, ^{ [self round]; });
}

// Whether what has come of it is how the browser's own begins (nil: can't be said yet).
- (NSNumber*)asTheirs:(TsubasaRun*)r {
  if (!r->like) return @YES;
  const uint64_t got = r->parts.firstObject->got;
  const int fd = open(r->like.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
  if (fd < 0) return @NO;
  std::vector<uint8_t> theirs(kTelling), ours(kTelling);
  const ssize_t n = pread(fd, theirs.data(), kTelling, 0);
  close(fd);
  if (n < 4096) return @NO;
  if (got < static_cast<uint64_t>(n)) return nil;
  return @(pread(r->fd, ours.data(), static_cast<size_t>(n), 0) == n && !memcmp(ours.data(), theirs.data(), static_cast<size_t>(n)));
}

// --- What a connection brings ---

- (void)wing:(TsubasaWing*)w sentTo:(NSURLRequest*)request done:(void (^)(NSURLRequest*))done {
  TsubasaRun* r = w->run;
  NSURL* to = Link(request.URL.absoluteString);
  if (!r || !to) return done(nil);
  if (!On(r->d[@"dared"]) && tsubasa_shield_danger(to.absoluteString.UTF8String)) {
    done(nil);
    return [self fail:r why:@"danger" error:@"The address leads to one the shield’s lists know is dangerous."];
  }
  // Another server gets papers of its own, never the first one's.
  [self papersFor:to.absoluteString run:r done:^{
    if (w->over) return done(nil);
    w->heard = Now();
    done([self requestTo:to run:r part:w->part]);
  }];
}

- (void)wing:(TsubasaWing*)w answered:(NSHTTPURLResponse*)response done:(void (^)(NSURLSessionResponseDisposition))done {
  TsubasaRun* r = w->run;
  TsubasaPart* p = w->part;
  w->heard = Now();
  const NSInteger status = response.statusCode;
  const uint64_t at = p->from + p->got;
  const BOOL first = !r->known;
  NSString* mime = response.MIMEType.lowercaseString ?: @"";

  NSString* encoding = Header(response, @"Content-Encoding").lowercaseString;
  const BOOL packed = encoding.length && ![encoding isEqualToString:@"identity"];

  // Content-Range: bytes 0-499/1234
  long long start = -1, total = -1;
  if (status == 206) {
    NSScanner* s = [NSScanner scannerWithString:Header(response, @"Content-Range").lowercaseString];
    long long end = 0;
    if ([s scanString:@"bytes" intoString:nil] && [s scanLongLong:&start] && [s scanString:@"-" intoString:nil] && [s scanLongLong:&end] && [s scanString:@"/" intoString:nil]) {
      if (![s scanLongLong:&total]) total = -1;
    }
  } else if (status == 200) {
    start = 0;
    total = packed ? -1 : response.expectedContentLength;
  }

  if (status == 416 && first && !r.got) {
    // Not even a first byte: an empty file ("bytes */0").
    if ([Header(response, @"Content-Range") hasSuffix:@"/0"]) {
      done(NSURLSessionResponseCancel);
      if (r->took) return [self untake:r];
      r->known = YES;
      p->to = 0;
      r->d[@"size"] = @0;
      [self let:w];
      if ([self open:r response:response]) [self check:r];
      return;
    }
  }
  if (status != 200 && status != 206) {
    done(NSURLSessionResponseCancel);
    return [self wing:w refused:response];
  }
  if (r->took && first && (status != 206 || packed || total < r->atLeast || ![self mime:mime fits:Text(r->d[@"mime"])])) {
    done(NSURLSessionResponseCancel);
    return [self untake:r];
  }

  if (status == 206 && packed) {
    done(NSURLSessionResponseCancel);
    if (r->whole) return [self wing:w refused:response];  // it wasn't asked for a part
    if (w->source && [self others:r than:w->source]) {
      [r->bad addIndex:w->source];
      [self let:w];
      return [self fly:r];
    }
    // It's kept compressed there, and a part of that is no use by itself: all in one go, unpacked on
    // its way here. How large it is then, nobody says.
    for (TsubasaWing* x in [r->wings copy]) [self let:x];
    [r->parts removeAllObjects];
    r->d[@"size"] = @-1;
    r->d[@"ranges"] = @NO;
    r->whole = YES;
    r->known = NO;
    return [self fly:r];
  }

  NSString *etag = Header(response, @"ETag"), *modified = Header(response, @"Last-Modified");
  const BOOL resuming = r.size >= 0 && (r.got > 0 || !first);
  if (resuming) {
    // It has to be the same file. (A server farm's machines can each have their own ETag for it.)
    const BOOL page = [mime isEqualToString:@"text/html"] && ![Text(r->d[@"mime"]) isEqualToString:@"text/html"];
    const BOOL sized = total < 0 || total == r.size;
    NSString *hadTag = Text(r->d[@"etag"]), *hadTime = Text(r->d[@"modified"]);
    const BOOL tags = hadTag.length && etag.length, times = hadTime.length && modified.length, timed = times && [hadTime isEqualToString:modified];
    const BOOL tagged = w->source || (tags ? [hadTag isEqualToString:etag] || timed : !times || timed);
    if (!page && sized && !tagged && !tags && !first) {
      // No tag, and another date on every answer: nothing says its parts are of one file.
      done(NSURLSessionResponseCancel);
      r->single = YES;
      return [self noParts:r after:w];
    }
    if (page || !sized || !tagged) {
      done(NSURLSessionResponseCancel);
      if (w->source && [self others:r than:w->source]) {
        // A mirror with something else: not from there.
        [r->bad addIndex:w->source];
        [self let:w];
        return [self fly:r];
      }
      if (page) return [self fail:r why:@"gone" error:@"The link has expired: the server sent a page instead. What’s here is kept; give it a new address to go on."];
      return [self fail:r why:@"changed" error:[NSString stringWithFormat:@"The file on the server isn’t the one this began with%@.", sized ? @"" : [NSString stringWithFormat:@" (%@, not %@)", TsubasaBytes(total), TsubasaBytes(r.size)]]];
    }
  }
  if (!resuming && at > 0) {
    // Asked for from the middle, and nothing's here to go before it.
    done(NSURLSessionResponseCancel);
    [self let:w];
    [r->parts removeAllObjects];
    return [self fly:r];
  }
  if (status == 200 && at > 0) {
    // It won't send a part after all.
    done(NSURLSessionResponseCancel);
    if (w->source && [self others:r than:w->source]) {
      [r->bad addIndex:w->source];
      [self let:w];
      return [self fly:r];
    }
    return [self noParts:r after:w];
  }
  if (status == 206 && start != static_cast<long long>(at)) {
    done(NSURLSessionResponseCancel);
    return [self wing:w refused:response];
  }

  if (first) {
    r->known = YES;
    if (w->source == 0) {
      r->d[@"etag"] = etag;
      r->d[@"modified"] = modified;
      r->direct = response.URL.absoluteString;
    }
    if (r.size < 0 || !resuming) r->d[@"size"] = @(total);
    // A server that sends it all when asked for "from 0 on" may still send parts: it says so.
    r->d[@"ranges"] = @(total > 0 && !r->single && (status == 206 || [Header(response, @"Accept-Ranges").lowercaseString isEqualToString:@"bytes"]));
    if (!resuming) {
      // From the start: one part, all of it (what an older try thought its size was doesn't count).
      p->from = p->got = 0;
      p->to = total >= 0 ? static_cast<uint64_t>(total) : kNoEnd;
      [r->parts setArray:@[ p ]];
    }
    if (![self open:r response:response]) return done(NSURLSessionResponseCancel);
    if (total > 0) {
      struct statfs fs;
      const uint64_t need = static_cast<uint64_t>(total) - r.got;
      if (!fstatfs(r->fd, &fs) && static_cast<uint64_t>(fs.f_bavail) * fs.f_bsize < need + (50 << 20)) {
        done(NSURLSessionResponseCancel);
        return [self fail:r why:@"space" error:[NSString stringWithFormat:@"There isn’t room for it: %@ to come, %@ free.", TsubasaBytes(need), TsubasaBytes(static_cast<double>(fs.f_bavail) * fs.f_bsize)]];
      }
    }
    [self keep:YES];
    NSDictionary* f = [self picture:r];
    if (!r->took && !resuming && !r->told) {
      r->told = YES;
      dispatch_async(dispatch_get_main_queue(), ^{
        if (self.tookOff) self.tookOff(f);
      });
    }
  }
  w->taken = YES;
  done(NSURLSessionResponseAllow);
  if (p->to == p->from) {
    [self let:w];
    return [self check:r];
  }
  if (first) [self fly:r];
}

- (BOOL)mime:(NSString*)a fits:(NSString*)b {
  if (!b.length || [a isEqualToString:b]) return YES;
  // Servers and browsers don't agree on what to call a plain file; they do on what's a page.
  return ![a isEqualToString:@"text/html"] && ![b isEqualToString:@"text/html"];
}

// Its name and place, and the file it comes down into.
- (BOOL)open:(TsubasaRun*)r response:(NSHTTPURLResponse*)response {
  NSString* partial = Text(r->d[@"partial"]);
  if (!partial.length || !r.got) {
    if (!On(r->d[@"named"])) {
      NSString* mime = response.MIMEType ?: @"";
      NSString* name = Text(Ask(nullptr, @"name", @{@"url" : Text(r->d[@"url"]), @"disposition" : Header(response, @"Content-Disposition"), @"mime" : mime}));
      // Where it led may have a better one than where it began.
      if (!Header(response, @"Content-Disposition").length && response.URL) {
        NSString* there = Text(Ask(nullptr, @"name", @{@"url" : response.URL.absoluteString, @"disposition" : @"", @"mime" : mime}));
        if (there.pathExtension.length && !Text(Ask(nullptr, @"name", @{@"url" : Text(r->d[@"url"]), @"disposition" : @"", @"mime" : @""})).pathExtension.length) name = there;
      }
      if (name.length) r->d[@"name"] = name;
      r->d[@"mime"] = mime;
    } else if (!Text(r->d[@"mime"]).length) {
      r->d[@"mime"] = response.MIMEType ?: @"";
    }
    r->d[@"kind"] = Text(Ask(nullptr, @"kind", @{@"name" : r->d[@"name"], @"mime" : Text(r->d[@"mime"])}));
    NSString* folder = [self folderFor:r->d by:_set];
    NSError* e = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&e]) {
      [self fail:r why:@"folder" error:[NSString stringWithFormat:@"The folder %@ can’t be used: %@", folder.stringByAbbreviatingWithTildeInPath, e.localizedDescription]];
      return NO;
    }
    r->d[@"into"] = folder;
    [self clearPartialOf:r];
    // A name nothing has: two files called the same can come down at once.
    for (int n = 1; n < 1000 && r->fd < 0; ++n) {
      partial = [[folder stringByAppendingPathComponent:Text(Ask(nullptr, @"numbered", @{@"name" : r->d[@"name"], @"n" : @(n)}))] stringByAppendingPathExtension:kPartial];
      r->fd = open(partial.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0644);
      if (r->fd < 0 && errno != EEXIST) break;
    }
    if (r->fd >= 0) {
      r->d[@"partial"] = partial;
      NSString* mark = NSUUID.UUID.UUIDString;
      if (!fsetxattr(r->fd, kMark, mark.UTF8String, strlen(mark.UTF8String), 0, 0)) r->d[@"mark"] = mark;
    }
  } else if (r->fd < 0) {
    r->fd = open(partial.fileSystemRepresentation, O_RDWR | O_CLOEXEC | O_NOFOLLOW);
    if (r->fd >= 0 && Text(r->d[@"mark"]).length && ![MarkOf(r->fd) isEqualToString:r->d[@"mark"]]) {
      // Another's, as of this moment.
      close(r->fd);
      r->fd = -1;
      errno = ENOENT;
    }
  }
  if (r->fd < 0) {
    [self fail:r why:@"folder" error:[NSString stringWithFormat:@"%@ can’t be written to: %s.", Text(r->d[@"into"]).stringByAbbreviatingWithTildeInPath, strerror(errno)]];
    return NO;
  }
  r->dirty = YES;
  return YES;
}

- (void)clearPartialOf:(TsubasaRun*)r {
  if (r->fd >= 0) close(r->fd);
  r->fd = -1;
  NSString* was = Text(r->d[@"partial"]);
  if ([was.pathExtension isEqualToString:kPartial] && [self mine:was run:r]) unlink(was.fileSystemRepresentation);
  [r->d removeObjectsForKeys:@[ @"partial", @"mark" ]];
}

// The server sends the file only whole: one connection, from the start.
- (void)noParts:(TsubasaRun*)r after:(TsubasaWing*)w {
  [self let:w];
  r->d[@"ranges"] = @NO;
  // One that began at the start and is on its way carries on, to the end of the file now.
  TsubasaWing* ahead = nil;
  for (TsubasaWing* x in r->wings) {
    if (!x->part->from && x->taken) ahead = x;
  }
  for (TsubasaWing* x in [r->wings copy]) {
    if (x != ahead) [self let:x];
  }
  TsubasaPart* p = ahead ? ahead->part : [[TsubasaPart alloc] init];
  if (!ahead) {
    p->from = p->got = 0;
    if (r->single) r->known = NO;  // and what's sent now is what it is
  }
  p->to = r.size >= 0 ? static_cast<uint64_t>(r.size) : kNoEnd;
  [r->parts setArray:@[ p ]];
  r->dirty = YES;
  [self fly:r];
}

- (void)wing:(TsubasaWing*)w refused:(NSHTTPURLResponse*)response {
  TsubasaRun* r = w->run;
  const NSInteger status = response.statusCode;
  TsubasaPart* p = w->part;
  const NSUInteger others = r->wings.count - 1;
  const BOOL shortcut = w->source == 0 && r->direct && ![r->direct isEqualToString:Text(r->d[@"url"])];
  [self let:w];
  if (r->took) return [self untake:r];
  double wait = Header(response, @"Retry-After").doubleValue;
  if ((w->source || (status >= 400 && status < 500 && status != 429)) && [self others:r than:w->source]) {
    // One of several addresses: the others can do it.
    [r->bad addIndex:w->source];
    return [self fly:r];
  }
  if (others) {
    // The rest are welcome: that's as many as it takes.
    r->most = std::max<NSUInteger>(1, others);
    p->after = Now() + std::clamp(wait, 0.5, 60.0);
    return;
  }
  if (shortcut && status >= 400 && status < 500 && status != 429) {
    // Where the address led was good for one time: by the address itself again.
    r->direct = nil;
    p->after = 0;
    if (++r->misses < 3) return [self fly:r];
  }
  if (status >= 400 && status < 500 && status != 429 && status != 408 && status != 425) {
    return [self fail:r why:status == 401 ? @"login" : @"gone" error:Refused(status)];
  }
  r->lastError = Refused(status >= 400 ? status : 502);
  [self miss:r part:p wait:wait];
}

// A try that brought nothing: again in a while, a longer one each time.
- (void)miss:(TsubasaRun*)r part:(TsubasaPart*)p wait:(double)wait {
  ++p->tries;
  // This part has had its tries, and nothing at all has come of the others' meanwhile.
  if (_on && ++r->misses > kGiveUp && p->tries > kGiveUp) {
    return [self fail:r why:@"net" error:r->lastError ?: @"The connection was lost, and trying again didn’t help."];
  }
  const double soon = std::min(60.0, std::pow(2.0, std::min(p->tries, 6) - 1));
  p->after = Now() + std::max(std::min(wait, 600.0), soon * (0.8 + 0.4 * arc4random_uniform(1000) / 1000.0));
}

- (void)wing:(TsubasaWing*)w brought:(NSData*)data {
  TsubasaRun* r = w->run;
  TsubasaPart* p = w->part;
  if (!w->taken || r->fd < 0) return;
  __block BOOL full = NO;
  __block int bad = 0;
  [data enumerateByteRangesUsingBlock:^(const void* bytes, NSRange range, BOOL* stop) {
    const uint64_t room = p->to - p->from - p->got;
    const uint64_t n = std::min<uint64_t>(room, range.length);
    uint64_t done = 0;
    while (done < n) {
      const ssize_t k = pwrite(r->fd, static_cast<const uint8_t*>(bytes) + done, n - done, static_cast<off_t>(p->from + p->got));
      if (k < 0 && errno == EINTR) continue;
      if (k <= 0) {
        bad = errno ?: EIO;
        *stop = YES;
        return;
      }
      done += static_cast<uint64_t>(k);
      p->got += static_cast<uint64_t>(k);
    }
    if (p->got == p->to - p->from) {
      full = YES;
      *stop = YES;
    }
  }];
  const uint64_t n = data.length;
  w->heard = r->heard = Now();
  w->bytes += n;
  w->ticked += n;
  r->moved += n;
  _budget -= n;
  r->budget -= n;
  r->misses = 0;
  p->tries = 0;
  r->dirty = YES;
  if (bad) {
    return [self fail:r why:bad == ENOSPC || bad == EDQUOT ? @"space" : @"folder"
                error:bad == ENOSPC || bad == EDQUOT ? (r.size > 0 && On(r->d[@"ranges"]) ? @"The disk is full. What’s here is kept: make some room and try again." : @"The disk is full. Make some room and try again.") : [NSString stringWithFormat:@"It couldn’t be written down: %s.", strerror(bad)]];
  }
  if (r->took) {
    // Enough to tell what it is? Then it's the browser's file, or it isn't for us.
    NSNumber* like = [self asTheirs:r];
    if (like && !like.boolValue) return [self untake:r];
    if (like) {
      void (^took)(NSDictionary*) = r->took;
      r->took = nil;
      [self keep:YES];
      NSDictionary* f = [self picture:r];
      dispatch_async(dispatch_get_main_queue(), ^{ took(f); });
      if (!full) [self fly:r];
      [self publish];
    }
  }
  if (full) {
    [self let:w];
    for (TsubasaPart* x in r->parts) {
      if (x->got < x->to - x->from) return [self fly:r];
    }
    return [self check:r];
  }
  // (Once: a connection suspended twice has to be resumed twice, and more can come while it's held.)
  if (w->held) return;
  if ([self over:r]) {
    w->held = YES;
    [w->task suspend];
  }
}

- (void)wing:(TsubasaWing*)w ended:(NSError*)error {
  TsubasaRun* r = w->run;
  TsubasaPart* p = w->part;
  if (!error && w->taken && p->to == kNoEnd) {
    // The end of a file whose size it never said.
    r->d[@"size"] = @(p->got);
    p->to = p->from + p->got;
    [self let:w];
    return [self check:r];
  }
  if (error && Hopeless(error)) {
    if ([self others:r than:w->source]) {
      [r->bad addIndex:w->source];
      [self let:w];
      return [self fly:r];
    }
    return [self fail:r why:@"net" error:Sentence(error)];
  }
  [self drop:w error:error];
}

// A line that dropped, or went quiet.
- (void)drop:(TsubasaWing*)w error:(NSError*)error {
  TsubasaRun* r = w->run;
  TsubasaPart* p = w->part;
  const BOOL brought = w->bytes > 0;
  [self let:w];
  if (r->took) return [self untake:r];
  r->lastError = error ? Sentence(error) : @"The server went quiet.";
  if (w->source && [self others:r than:w->source]) [r->bad addIndex:w->source];
  if (!On(r->d[@"ranges"]) && p->got) {
    // It can't be picked up in the middle: over again, but not for ever.
    if (_on && ++r->restarts > 3) {
      return [self fail:r why:@"net" error:@"The server stopped part-way four times, and it can’t go on from the middle. Try again later, or give it another address."];
    }
    p->got = 0;
    if (r.size < 0) p->to = kNoEnd;
    if (r->fd >= 0) ftruncate(r->fd, 0);
    ++p->tries;
  }
  if (brought) {
    // It's a line that drops, not a server that's gone: on with it.
    p->after = Now() + 0.25;
    return;
  }
  if (Now() - r->heard < 5) {
    // Cut before it brought anything, by a server that was sending the rest a moment ago: soon again.
    p->after = Now() + 0.5;
    return;
  }
  [self miss:r part:p wait:0];
}

// --- Landing ---

- (void)check:(TsubasaRun*)r {
  if (r->checking) return;
  for (TsubasaWing* w in [r->wings copy]) [self let:w];
  if (r->fd < 0 && ![self open:r response:nil]) return;
  r->checking = YES;
  r->dirty = YES;
  [self flush:r];
  struct stat st;
  if (r.size >= 0 && (fstat(r->fd, &st) || st.st_size != r.size)) {
    r->checking = NO;
    [self clear:r];
    return [self fail:r why:@"folder" error:@"What came down was changed by something else. Try it again."];
  }
  NSArray* sum = List(r->d[@"sum"]);
  if (sum.count != 2) return [self settle:r];
  const int fd = dup(r->fd);
  dispatch_async(_sums, ^{
    NSString* hex = SumOf(fd, sum[0], nil);
    close(fd);
    dispatch_async(self->_q, ^{
      if (!r->checking || self->_runs[@(r->fid)] != r) return;
      const BOOL right = [hex isEqualToString:sum[1]];
      r->d[@"sumOk"] = @(right);
      if (right) return [self settle:r];
      [self fail:r why:@"sum" error:@"It doesn’t match its checksum: it was damaged on the way, or it isn’t the file you were promised."];
    });
  });
  [self publish];
}

// Marks a file as from the web, by Tsubasa: Gatekeeper asks before it's opened the first time.
- (void)quarantine:(NSString*)path from:(NSURL*)from page:(NSURL*)page {
  NSMutableDictionary* q = [@{(__bridge id)kLSQuarantineAgentNameKey : @"Tsubasa", (__bridge id)kLSQuarantineTypeKey : (__bridge id)kLSQuarantineTypeWebDownload} mutableCopy];
  if (from) q[(__bridge id)kLSQuarantineDataURLKey] = from;
  if (page) q[(__bridge id)kLSQuarantineOriginURLKey] = page;
  [[NSURL fileURLWithPath:path] setResourceValue:q forKey:NSURLQuarantinePropertiesKey error:nil];
  // flags;time;app;event. The system leaves the app's name out when it can't tell who's writing.
  char had[512] = {};
  const char* const key = "com.apple.quarantine";
  const ssize_t n = getxattr(path.fileSystemRepresentation, key, had, sizeof(had) - 1, 0, 0);
  NSArray<NSString*>* parts = n > 0 ? [@(had) componentsSeparatedByString:@";"] : @[];
  if (parts.count >= 3 && parts[2].length) return;
  NSString* mark = [NSString stringWithFormat:@"%@;%08x;Tsubasa;%@", parts.count ? parts[0] : @"0081", static_cast<unsigned>(Now()), parts.count > 3 ? parts[3] : NSUUID.UUID.UUIDString];
  setxattr(path.fileSystemRepresentation, key, mark.UTF8String, strlen(mark.UTF8String), 0, 0);
}

// Whole: to its own name, marked as from the web.
- (void)settle:(TsubasaRun*)r {
  if (r->fd >= 0) close(r->fd);
  r->fd = -1;
  NSString* partial = Text(r->d[@"partial"]);
  if (![self mine:partial run:r]) {
    [self clear:r];
    return [self fail:r why:@"folder" error:@"It was moved or deleted while it was coming down. Try it again."];
  }
  NSURL *from = Link(Text(r->d[@"url"])), *page = Link(Text(r->d[@"page"]));
  // Before it has its name, so there's no moment it could be opened without: Gatekeeper asks about it.
  [self quarantine:partial from:from page:page];
  NSMutableArray* where = [NSMutableArray array];
  if (from) [where addObject:from.absoluteString];
  if (page) [where addObject:page.absoluteString];
  if (NSData* data = [NSPropertyListSerialization dataWithPropertyList:where format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]) {
    setxattr(partial.fileSystemRepresentation, "com.apple.metadata:kMDItemWhereFroms", data.bytes, data.length, 0, 0);
  }
  NSString* path = MoveInto(partial.stringByDeletingLastPathComponent, Text(r->d[@"name"]), partial);
  if (!path) return [self fail:r why:@"folder" error:[NSString stringWithFormat:@"It’s all here, but couldn’t be given its name: %s.", strerror(errno)]];
  r->checking = NO;
  r->now = NO;
  r->known = NO;
  r->d[@"path"] = path;
  r->d[@"name"] = path.lastPathComponent;
  r->d[@"state"] = @(TsubasaFlightLanded);
  r->d[@"landed"] = @(Now());
  [r->d removeObjectsForKeys:@[ @"partial", @"parts", @"error", @"why", @"etag", @"modified", @"ranges", @"into" ]];
  [r->parts removeAllObjects];
  [r->papers removeAllObjects];
  [r->logins removeAllObjects];
  r->dirty = YES;
  [self keep:YES];
  NSDictionary* f = [self picture:r];
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self.landed) self.landed(f);
  });
  [self round];
}

// --- Keeping it ---

- (void)flush:(TsubasaRun*)r {
  if (r->fd >= 0) fsync(r->fd);
}

- (void)keep:(BOOL)all {
  _saved = Now();
  NSMutableArray* items = [NSMutableArray array];
  for (TsubasaRun* r in _runs.allValues) {
    if (!r->dirty || r->took) continue;
    r->dirty = NO;
    NSMutableDictionary* d = [r->d mutableCopy];
    if (r->parts.count && r.size > 0) {
      // As it is now; and on the disk before the list says so.
      NSMutableArray* parts = [NSMutableArray array];
      for (TsubasaPart* p in r->parts) [parts addObject:@[ @(p->from), @(p->to), @(p->got) ]];
      d[@"parts"] = parts;
      [self flush:r];
    }
    [items addObject:d];
  }
  if (!items.count) return;
  Ask(_list, @"put", @{@"items" : items});
  Ask(_list, @"meta", @{@"key" : @"last", @"value" : @(_last)});
}

// --- What the main thread sees ---

- (NSDictionary*)picture:(TsubasaRun*)r {
  NSMutableDictionary* f = [r->d mutableCopy];
  [f removeObjectsForKeys:@[ @"parts", @"etag", @"modified" ]];
  if (r.state == TsubasaFlightLanded) {
    f[@"got"] = f[@"size"] ?: @0;
    return f;
  }
  const uint64_t got = r.got;
  const long long size = r.size;
  f[@"got"] = @(got);
  f[@"speed"] = @(r.state == TsubasaFlightFlying ? r->speed : 0);
  f[@"left"] = @(size >= 0 && r->speed > 1 && r.state == TsubasaFlightFlying ? (static_cast<double>(size) - got) / r->speed : -1);
  NSUInteger live = 0;
  for (TsubasaWing* w in r->wings) live += w->taken;
  f[@"flying"] = @(live);
  if (size > 0) {
    NSMutableArray* feathers = [NSMutableArray array];
    for (TsubasaPart* p in r->parts) {
      if (p->to == p->from || p->to == kNoEnd) continue;
      TsubasaWing* w = p->wing;
      [feathers addObject:@[ @(p->from / static_cast<double>(size)), @(p->to / static_cast<double>(size)), @(p->got / static_cast<double>(p->to - p->from)), @(w && w->taken ? 1 : 0) ]];
    }
    f[@"feathers"] = feathers;
  }
  if (r.state == TsubasaFlightWaiting) {
    f[@"note"] = [self keeps:r] ?: @"Waits its turn";
  } else if (r.state == TsubasaFlightFlying) {
    if (r->checking) {
      f[@"note"] = List(r->d[@"sum"]).count ? @"Checking it" : @"Landing";
    } else if (!_on) {
      f[@"note"] = @"No connection: it goes on by itself when there is one";
    } else if (!r->wings.count) {
      double after = 0;
      for (TsubasaPart* p in r->parts) {
        if (p->got < p->to - p->from) after = after ? std::min(after, p->after) : p->after;
      }
      const double wait = after - Now();
      if (wait > 1) f[@"note"] = [NSString stringWithFormat:@"%@ Trying again in %d s", r->lastError ?: @"", static_cast<int>(wait + 0.5)];
    } else if (!r->known) {
      f[@"note"] = @"Taking off";
    }
  }
  return f;
}

- (NSArray<NSDictionary*>*)pictures {
  NSMutableArray* all = [NSMutableArray array];
  for (TsubasaRun* r in _runs.allValues) {
    if (!r->took) [all addObject:[self picture:r]];
  }
  [all sortUsingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    const long long x = Whole(a[@"id"]), y = Whole(b[@"id"]);
    return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
  }];
  return all;
}

- (void)publish {
  if (_publishing) return;
  _publishing = YES;
  dispatch_async(_q, ^{
    self->_publishing = NO;
    NSArray* flights = [self pictures];
    const uint64_t taken = ++self->_taken;
    NSArray* speeds = [self->_samples copy];
    const double speed = self->_all;
    const BOOL on = self->_on;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (taken > self->_shown) {
        self->_flights = flights;
        self->_shown = taken;
      }
      self->_speeds = speeds;
      self->_speed = speed;
      self->_online = on;
      [self tell];
    });
  });
}
@end
