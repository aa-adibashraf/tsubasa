// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// What a tab in the bar shows for its page's title (Settings › Layout › Tab bar): the site's own
// name and counts like "(3)" come off, and with Apple Intelligence on, a long title gets a short
// name made on this Mac (tsubasa_namer.swift), once per title. The full title stays the tooltip.

#import <AppKit/AppKit.h>

#import "tsubasa_views.h"

// tsubasa_namer.swift.
@interface TsubasaNamer : NSObject
@property(class, readonly) BOOL available;
+ (void)tabTitleWithTitle:(NSString*)title address:(NSString*)address completion:(void (^)(NSString* _Nullable title))completion;
@end

BOOL TsubasaCanShortenTitles(void) {
  return NSClassFromString(@"TsubasaNamer") && TsubasaNamer.available;
}

namespace {

// Letters and digits only, lower case: "Hacker News" and "hackernews" match.
NSString* Squash(NSString* s) {
  NSMutableString* out = [NSMutableString string];
  NSCharacterSet* keep = NSCharacterSet.alphanumericCharacterSet;
  for (NSUInteger i = 0; i < s.length; ++i) {
    const unichar c = [s characterAtIndex:i];
    if ([keep characterIsMember:c]) [out appendFormat:@"%C", c];
  }
  return out.lowercaseString;
}

// The part of a host that names the site: en.wikipedia.org → wikipedia, github.com → github.
NSString* SiteLabel(NSString* domain) {
  NSArray<NSString*>* parts = [domain componentsSeparatedByString:@"."];
  if (parts.count < 2) return Squash(domain);
  NSString* label = parts[parts.count - 2];
  // co.uk, com.au…: one further in.
  if (parts.count >= 3 && label.length <= 3 && parts.lastObject.length == 2) label = parts[parts.count - 3];
  return Squash(label);
}

BOOL IsSiteName(NSString* part, NSString* label, NSString* domain) {
  NSString* p = Squash(part);
  if (!p.length) return YES;
  if (label.length >= 3 && [p isEqualToString:label]) return YES;
  if ([p isEqualToString:Squash(domain)]) return YES;
  // "Wikipedia, the free encyclopedia", "Stack Overflow on X": short and naming the site.
  const NSUInteger words = [part componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet].count;
  return label.length >= 4 && words <= 4 && [p containsString:label];
}

NSMutableDictionary<NSString*, id>* gShort;  // tidied title → its short name, or NSNull (asked, none)
NSMutableArray<NSArray<NSString*>*>* gQueue;  // [tidied title, address] waiting for the model
BOOL gAsking;
dispatch_block_t gChanged;
NSString* gFile;  // where the short names are kept (the profile), so a tab keeps its name next launch

void Save() {
  if (!gFile) return;
  NSMutableDictionary* names = [NSMutableDictionary dictionary];
  [gShort enumerateKeysAndObjectsUsingBlock:^(NSString* k, id v, BOOL*) {
    if ([v isKindOfClass:NSString.class]) names[k] = v;
  }];
  [names writeToURL:[NSURL fileURLWithPath:gFile] error:nil];
}

void AskNext() {
  if (gAsking || !gQueue.count) return;
  NSArray<NSString*>* next = gQueue.firstObject;
  [gQueue removeObjectAtIndex:0];
  gAsking = YES;
  NSString* title = next[0];
  [TsubasaNamer tabTitleWithTitle:title
                          address:next[1]
                       completion:^(NSString* shortTitle) {
                         gAsking = NO;
                         // "reverse list in Python" → "Reverse list in Python"; "anomalyco/rune" and
                         // "iPhone" stay as they are (only a plain lower-case word).
                         NSString* first = [shortTitle componentsSeparatedByString:@" "].firstObject;
                         if (first.length && [first isEqualToString:first.lowercaseString] &&
                             [first rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet.invertedSet].location == NSNotFound) {
                           shortTitle = [[shortTitle substringToIndex:1].uppercaseString stringByAppendingString:[shortTitle substringFromIndex:1]];
                         }
                         gShort[title] = shortTitle.length ? shortTitle : (id)NSNull.null;
                         if (shortTitle.length) Save();
                         if (getenv("TSUBASA_DEBUG_TITLES")) {
                           fprintf(stderr, "tsubasa-titles: \"%s\" → \"%s\"\n", title.UTF8String, shortTitle.UTF8String ?: "(none)");
                         }
                         if (shortTitle.length && gChanged) gChanged();
                         AskNext();
                       }];
}

}  // namespace

void TsubasaKeepShortTitlesIn(NSString* path) {
  gFile = path;
  if (!gShort) {
    gShort = [NSMutableDictionary dictionary];
    gQueue = [NSMutableArray array];
  }
  NSDictionary* saved = [NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:path] error:nil];
  for (id k in saved) {
    if ([k isKindOfClass:NSString.class] && [saved[k] isKindOfClass:NSString.class]) gShort[k] = saved[k];
  }
}

NSString* TsubasaTidyTitle(NSString* title, NSString* domain) {
  NSString* t = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  // "(3) Inbox", "• Slack": unread counts lead some titles.
  static NSRegularExpression* count = [NSRegularExpression regularExpressionWithPattern:@"^(\\(\\d+\\+?\\)|•|\\*)\\s*" options:0 error:nil];
  t = [count stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@""];
  if (!domain.length) return t.length ? t : title;
  NSString* host = [domain hasPrefix:@"www."] ? [domain substringFromIndex:4] : domain;
  NSString* label = SiteLabel(host);
  static NSRegularExpression* seps = [NSRegularExpression regularExpressionWithPattern:@"\\s+[-–—|·•]\\s+" options:0 error:nil];
  NSArray<NSTextCheckingResult*>* found = [seps matchesInString:t options:0 range:NSMakeRange(0, t.length)];
  if (!found.count) return t.length ? t : title;
  // The parts between separators; the site's own name comes off whichever end it's at.
  NSMutableArray<NSString*>* parts = [NSMutableArray array];
  NSMutableArray<NSString*>* between = [NSMutableArray array];
  NSUInteger at = 0;
  for (NSTextCheckingResult* m in found) {
    [parts addObject:[t substringWithRange:NSMakeRange(at, m.range.location - at)]];
    [between addObject:[t substringWithRange:m.range]];
    at = NSMaxRange(m.range);
  }
  [parts addObject:[t substringFromIndex:at]];
  while (parts.count > 1 && IsSiteName(parts.lastObject, label, host)) {
    [parts removeLastObject];
    [between removeLastObject];
  }
  // At the front only when it's the site's name alone ("GitHub - owner/repo"): "Apple (UK) - Official
  // Site" keeps its first part.
  while (parts.count > 1 && ([Squash(parts.firstObject) isEqualToString:label] || [Squash(parts.firstObject) isEqualToString:Squash(host)])) {
    [parts removeObjectAtIndex:0];
    [between removeObjectAtIndex:0];
  }
  NSMutableString* out = [NSMutableString stringWithString:parts[0]];
  for (NSUInteger i = 1; i < parts.count; ++i) [out appendFormat:@"%@%@", between[i - 1], parts[i]];
  return out.length ? out : title;
}

NSString* TsubasaTabTitle(NSString* title, NSString* domain, NSString* url, BOOL ai, NSUInteger longerThan,
                          dispatch_block_t changed) {
  NSString* tidy = TsubasaTidyTitle(title, domain);
  if (!ai || tidy.length <= longerThan || !TsubasaCanShortenTitles()) return tidy;
  if (!gShort) {
    gShort = [NSMutableDictionary dictionary];
    gQueue = [NSMutableArray array];
  }
  gChanged = changed;
  id known = gShort[tidy];
  if ([known isKindOfClass:NSString.class]) return known;
  if (known) return tidy;  // asked already: the model had nothing shorter
  if (gShort.count > 1000) [gShort removeAllObjects];
  gShort[tidy] = NSNull.null;  // once per title, whatever comes of it
  // Addresses only for the web (not file: paths or data:).
  [gQueue addObject:@[ tidy, [url hasPrefix:@"http"] ? url : @"" ]];
  AskNext();
  return tidy;
}
