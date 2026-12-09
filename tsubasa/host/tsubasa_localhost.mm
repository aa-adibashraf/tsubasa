// Servers running on this Mac: TCP ports this user's processes listen on at localhost (or on every
// address), read from the kernel (libproc: each process's sockets), not by running lsof. Each with
// its process (node, python, ruby…) and, once asked, the page's <title> there. ⌘T lists them for
// "localhost", "local" or ":3000"; the DevTools drawer's menu opens one as a page.

#import <AppKit/AppKit.h>

#include <libproc.h>
#include <netinet/in.h>
#include <sys/proc_info.h>
#include <unistd.h>

#include <vector>

#include "tsubasa_views.h"

namespace {

NSArray<NSDictionary*>* g_last;
CFTimeInterval g_lastAt;
NSMutableDictionary<NSNumber*, NSString*>* g_titles;  // port → its page's title (or "" when none)
BOOL g_scanning;

// What a developer runs servers with: shown on any port. Apps' own ports (Discord, an agent's
// helper, a version-named binary) aren't servers a person would open; nor is the browser's own.
BOOL DevRuntime(NSString* name) {
  NSString* n = name.lowercaseString;
  for (NSString* r in @[ @"node", @"python", @"php", @"ruby", @"deno", @"bun", @"java", @"go", @"dotnet", @"beam.smp", @"uvicorn",
                         @"gunicorn", @"puma", @"rails", @"hugo", @"caddy", @"nginx", @"httpd", @"vite", @"esbuild", @"docker",
                         @"com.docker", @"postgres", @"redis", @"mysqld", @"jekyll", @"zola", @"air", @"wrangler", @"workerd" ]) {
    if ([n hasPrefix:r]) return YES;
  }
  return NO;
}

BOOL Skip(NSString* name, int port) {
  static NSSet* const kSkip = [NSSet setWithArray:@[
    @"Tsubasa", @"rapportd", @"ControlCenter", @"sharingd", @"identityservicesd", @"launchd", @"mDNSResponder", @"Techou",
    @"Rex", @"Discord", @"Droppy", @"claude", @"Claude", @"Code Helper", @"Slack", @"Spotify", @"Figma", @"Dropbox"
  ]];
  for (NSString* s in kSkip) {
    if ([name hasPrefix:s]) return YES;
  }
  if ([name containsString:@"Helper"]) return YES;
  // A binary named by its version (an agent's: "2.1.332").
  if ([name rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) return YES;
  if (port == 8790) return YES;  // Tsubasa's own update feed
  // High ports are mostly apps talking to themselves: only dev runtimes there.
  return port >= 49152 && !DevRuntime(name);
}

NSArray<NSDictionary*>* Scan(void) {
  const int n = proc_listpids(PROC_ALL_PIDS, 0, nullptr, 0);
  std::vector<pid_t> pids(n / sizeof(pid_t) + 64);
  const int got = proc_listpids(PROC_ALL_PIDS, 0, pids.data(), (int)(pids.size() * sizeof(pid_t)));
  pids.resize(got / sizeof(pid_t));
  const uid_t me = getuid();
  NSMutableDictionary<NSNumber*, NSDictionary*>* byPort = [NSMutableDictionary dictionary];
  for (pid_t pid : pids) {
    if (pid <= 0) continue;
    struct proc_bsdshortinfo info = {};
    if (proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof info) != sizeof info || info.pbsi_uid != me) continue;
    const int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nullptr, 0);
    if (size <= 0) continue;
    std::vector<proc_fdinfo> fds(size / sizeof(proc_fdinfo));
    const int fdsGot = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds.data(), size);
    fds.resize(fdsGot / sizeof(proc_fdinfo));
    NSString* name = nil;
    for (const proc_fdinfo& fd : fds) {
      if (fd.proc_fdtype != PROX_FDTYPE_SOCKET) continue;
      struct socket_fdinfo si = {};
      if (proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof si) != sizeof si) continue;
      if (si.psi.soi_kind != SOCKINFO_TCP) continue;
      const struct tcp_sockinfo& tcp = si.psi.soi_proto.pri_tcp;
      if (tcp.tcpsi_state != TSI_S_LISTEN) continue;
      const struct in_sockinfo& in = tcp.tcpsi_ini;
      const int port = ntohs(static_cast<uint16_t>(in.insi_lport));
      if (port <= 0 || byPort[@(port)]) continue;
      // Reachable at localhost: bound to loopback or to every address.
      BOOL local = NO;
      if (in.insi_vflag & INI_IPV4) {
        const uint32_t a = ntohl(in.insi_laddr.ina_46.i46a_addr4.s_addr);
        local = a == INADDR_ANY || (a >> 24) == 127;
      }
      if (in.insi_vflag & INI_IPV6) {
        const struct in6_addr& a6 = in.insi_laddr.ina_6;
        local |= IN6_IS_ADDR_UNSPECIFIED(&a6) || IN6_IS_ADDR_LOOPBACK(&a6);
      }
      if (!local) continue;
      if (!name) {
        char path[PROC_PIDPATHINFO_MAXSIZE] = {};
        name = proc_pidpath(pid, path, sizeof path) > 0 ? @(path).lastPathComponent : @(info.pbsi_comm);
      }
      if (Skip(name, port)) continue;
      byPort[@(port)] = @{@"port" : @(port), @"name" : name, @"pid" : @(pid), @"url" : [NSString stringWithFormat:@"http://localhost:%d", port]};
    }
  }
  return [byPort.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    return [a[@"port"] compare:b[@"port"]];
  }];
}

// A page's title at a port (a quick GET; servers that aren't web servers just don't answer).
void FetchTitle(NSNumber* port) {
  NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"http://localhost:%@/", port]];
  NSURLSessionConfiguration* c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  c.timeoutIntervalForRequest = 1.5;
  c.timeoutIntervalForResource = 2;
  NSURLSession* session = [NSURLSession sessionWithConfiguration:c];
  [[session dataTaskWithURL:url
          completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
            NSString* title = @"";
            if (data.length) {
              NSString* html = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, MIN(data.length, (NSUInteger)65536))]
                                                     encoding:NSUTF8StringEncoding] ?: @"";
              const NSRange a = [html rangeOfString:@"<title" options:NSCaseInsensitiveSearch];
              if (a.location != NSNotFound) {
                const NSRange gt = [html rangeOfString:@">" options:0 range:NSMakeRange(a.location, html.length - a.location)];
                const NSRange b = gt.location == NSNotFound ? gt : [html rangeOfString:@"</title" options:NSCaseInsensitiveSearch range:NSMakeRange(gt.location, html.length - gt.location)];
                if (b.location != NSNotFound) {
                  title = [[html substringWithRange:NSMakeRange(gt.location + 1, b.location - gt.location - 1)]
                      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                }
              }
            }
            dispatch_async(dispatch_get_main_queue(), ^{ g_titles[port] = title; });
            [session finishTasksAndInvalidate];
          }] resume];
}

}  // namespace

NSArray<NSDictionary*>* TsubasaLocalServers(void (^_Nullable changed)(void)) {
  if (!g_titles) g_titles = [NSMutableDictionary dictionary];
  const CFTimeInterval now = CACurrentMediaTime();
  if (!g_scanning && now - g_lastAt > 2) {
    g_scanning = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSArray* found = Scan();
      dispatch_async(dispatch_get_main_queue(), ^{
        const BOOL differs = ![found isEqualToArray:g_last ?: @[]];
        g_last = found;
        g_lastAt = CACurrentMediaTime();
        g_scanning = NO;
        for (NSDictionary* s in found) {
          if (!g_titles[s[@"port"]]) {
            g_titles[s[@"port"]] = @"";
            FetchTitle(s[@"port"]);
          }
        }
        if (differs && changed) changed();
        // Titles come a moment later.
        if (changed && found.count) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), changed);
      });
    });
  }
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* s in g_last ?: @[]) {
    NSMutableDictionary* d = [s mutableCopy];
    NSString* t = g_titles[s[@"port"]];
    if (t.length) d[@"title"] = t;
    [out addObject:d];
  }
  return out;
}

// Does a ⌘T query ask for local servers? "localhost", "local", "127.0.0.1", ":3000", "localhost:30".
BOOL TsubasaQueryWantsLocal(NSString* query) {
  NSString* q = query.lowercaseString;
  if (!q.length) return NO;
  if ([q hasPrefix:@":"]) return YES;
  for (NSString* w in @[ @"localhost", @"127.0.0.1", @"local server", @"servers" ]) {
    if ([w hasPrefix:q] && q.length >= 3) return YES;
    if ([q hasPrefix:w]) return YES;
  }
  return NO;
}
