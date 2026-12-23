// Crash reports: macOS writes one for every app that crashes (~/Library/Logs/DiagnosticReports).
// When Tsubasa finds one of its own that's newer than the last it looked at, the bar says so, and a
// click shows a short report made from it: the versions, the kind of crash and the code it was in.
// Nothing is sent by itself, and nothing at all until the person has seen the text and chooses to
// open it as an issue on GitHub (or copies it). The report holds no page, address, file path, name
// of the Mac or of the person: only the fields read below.

#import <AppKit/AppKit.h>

#include "tsubasa_views.h"

namespace {

NSDictionary* g_crash;  // {when: NSDate, text, path}, or nil

NSString* const kSeen = @"TsubasaCrashSeen";  // the date of the newest crash dealt with

NSString* Text(id v) {
  return [v isKindOfClass:NSString.class] ? v : [v isKindOfClass:NSNumber.class] ? [v stringValue] : @"";
}
NSDictionary* Dict(id v) {
  return [v isKindOfClass:NSDictionary.class] ? v : nil;
}
NSArray* List(id v) {
  return [v isKindOfClass:NSArray.class] ? v : nil;
}

// An .ips file: a line of JSON about it, then the report as JSON. nil if it isn't this app's.
NSString* ReportFrom(NSString* path) {
  NSData* data = [NSData dataWithContentsOfFile:path];
  const char* bytes = static_cast<const char*>(data.bytes);
  const char* line = bytes ? static_cast<const char*>(memchr(bytes, '\n', data.length)) : nullptr;
  if (!line) return nil;
  const NSUInteger head = static_cast<NSUInteger>(line - bytes);
  NSDictionary* about = Dict([NSJSONSerialization JSONObjectWithData:[data subdataWithRange:NSMakeRange(0, head)] options:0 error:nil]);
  NSDictionary* body = Dict([NSJSONSerialization JSONObjectWithData:[data subdataWithRange:NSMakeRange(head + 1, data.length - head - 1)] options:0 error:nil]);
  if (!about || !body) return nil;
  NSString* mine = NSBundle.mainBundle.bundleIdentifier;
  NSString* its = Text(about[@"bundleID"]);
  if (mine.length && !getenv("TSUBASA_CRASH_REPORTS") && ![its isEqualToString:mine]) return nil;

  NSMutableString* out = [NSMutableString string];
  NSDictionary* os = Dict(body[@"osVersion"]);
  [out appendFormat:@"Tsubasa %@ (%@)\n", Text(about[@"app_version"]), Text(about[@"build_version"])];
  [out appendFormat:@"%@ (%@), %@\n", Text(os[@"train"]), Text(os[@"build"]), Text(body[@"modelCode"])];
  NSDictionary* exception = Dict(body[@"exception"]);
  [out appendFormat:@"%@ %@\n", Text(exception[@"type"]), Text(exception[@"signal"])];

  NSArray* threads = List(body[@"threads"]);
  NSArray* images = List(body[@"usedImages"]);
  const NSUInteger at = [Text(body[@"faultingThread"]) integerValue];
  NSDictionary* thread = at < threads.count ? Dict(threads[at]) : nil;
  if (thread) {
    NSString* name = Text(thread[@"name"]);
    [out appendFormat:@"\nThread %lu%@%@\n", (unsigned long)at, name.length ? @" " : @"", name];
    NSMutableOrderedSet<NSNumber*>* used = [NSMutableOrderedSet orderedSet];
    NSUInteger n = 0;
    for (id f in List(thread[@"frames"])) {
      if (n == 24) break;
      NSDictionary* frame = Dict(f);
      const NSUInteger i = [Text(frame[@"imageIndex"]) integerValue];
      NSDictionary* image = i < images.count ? Dict(images[i]) : nil;
      if (image) [used addObject:@(i)];
      // Tsubasa's own code has no names in it: the nearest exported one would mislead.
      const BOOL own = [Text(image[@"path"]) containsString:@".app/"];
      NSString* symbol = own ? @"" : Text(frame[@"symbol"]);
      [out appendFormat:@"%2lu  %@ + 0x%llx%@%@\n", (unsigned long)n++, Text(image[@"name"]).length ? Text(image[@"name"]) : @"?",
                        [Text(frame[@"imageOffset"]) longLongValue], symbol.length ? @"  " : @"", symbol];
    }
    // Which builds those are, to find the lines by.
    [out appendString:@"\n"];
    for (NSNumber* i in used) {
      NSDictionary* image = Dict(images[i.unsignedIntegerValue]);
      if ([Text(image[@"path"]) containsString:@".app/"]) [out appendFormat:@"%@ %@\n", Text(image[@"name"]), Text(image[@"uuid"])];
    }
  }
  return out;
}

void Look() {
  const char* other = getenv("TSUBASA_CRASH_REPORTS");  // debugging: a folder to look in, every report in it new
  NSString* folder = other ? @(other) : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"];
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  NSDate* seen = other ? NSDate.distantPast : [d objectForKey:kSeen];
  if (![seen isKindOfClass:NSDate.class]) {
    // The first time: only crashes from now on.
    [d setObject:NSDate.date forKey:kSeen];
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString* newest = nil;
    NSDate* when = seen;
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
      // The browser itself: a page's own crash (Tsubasa Helper) shows on the page.
      if (![name hasPrefix:@"Tsubasa-"] || ![name.pathExtension isEqualToString:@"ips"]) continue;
      NSString* path = [folder stringByAppendingPathComponent:name];
      NSDate* made = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
      if (!made || [made compare:when] != NSOrderedDescending) continue;
      newest = path;
      when = made;
    }
    NSString* text = newest ? ReportFrom(newest) : nil;
    if (!text) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      g_crash = @{@"when" : when, @"text" : text, @"path" : newest};
      [NSNotificationCenter.defaultCenter postNotificationName:@"TsubasaBarItemsChanged" object:nil];
    });
  });
}

}  // namespace

void TsubasaStartCrashReports(void) {
  static BOOL started = NO;
  if (started) return;
  started = YES;
  // Twice: macOS may still be writing it when Tsubasa is opened again at once.
  for (int s : {2, 30}) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, s * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ Look(); });
  }
}

NSDictionary* TsubasaCrash(void) {
  return g_crash;
}

void TsubasaForgetCrash(void) {
  if (!g_crash) return;
  if (!getenv("TSUBASA_CRASH_REPORTS")) [NSUserDefaults.standardUserDefaults setObject:g_crash[@"when"] forKey:kSeen];
  g_crash = nil;
  [NSNotificationCenter.defaultCenter postNotificationName:@"TsubasaBarItemsChanged" object:nil];
}

NSString* TsubasaCrashIssueURL(NSString* text) {
  NSURLComponents* url = [NSURLComponents componentsWithString:@"https://github.com/aa-adibashraf/tsubasa/issues/new"];
  NSString* body = [NSString stringWithFormat:@"What I was doing when it quit:\n\n\n```\n%@```\n", text];
  url.queryItems = @[ [NSURLQueryItem queryItemWithName:@"title" value:@"Tsubasa quit unexpectedly"],
                      [NSURLQueryItem queryItemWithName:@"body" value:body] ];
  // A + in a query is a space to GitHub.
  url.percentEncodedQuery = [url.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return url.string;
}

void TsubasaShowCrashReport(NSWindow* window, void (^open)(NSString* url)) {
  NSDictionary* crash = g_crash;
  if (!crash || !window) return;
  NSString* text = crash[@"text"];
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Tsubasa quit unexpectedly";
  alert.informativeText = [NSString stringWithFormat:@"%@. This is all a report would say: no pages, addresses or names. "
                                                     @"Open on GitHub puts it in a new public issue for you to look over; it's posted only when you submit it there.",
                                                     [NSDateFormatter localizedStringFromDate:crash[@"when"] dateStyle:NSDateFormatterMediumStyle
                                                                                    timeStyle:NSDateFormatterShortStyle]];
  NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 460, 200)];
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSLineBorder;
  NSTextView* view = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 460, 200)];
  view.editable = NO;
  view.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightRegular];
  view.textContainerInset = NSMakeSize(4, 6);
  view.string = text;
  view.accessibilityLabel = @"Report";
  scroll.documentView = view;
  alert.accessoryView = scroll;
  [alert addButtonWithTitle:@"Open on GitHub"];
  [alert addButtonWithTitle:@"Don't Report"];
  [alert addButtonWithTitle:@"Copy"];
  [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) {
      open(TsubasaCrashIssueURL(text));
    } else if (r == NSAlertThirdButtonReturn) {
      [NSPasteboard.generalPasteboard clearContents];
      [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
    }
    TsubasaForgetCrash();
  }];
}
