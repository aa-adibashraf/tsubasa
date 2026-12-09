// Translating a page in place: a script in the page (Tsubasa's isolated world) gathers its text
// nodes, Apple's on-device Translation (tsubasa_translate.swift) translates them in chunks, and
// a second script puts each chunk back as it arrives; "Show original" restores the text. Nothing
// leaves the Mac.

#import <AppKit/AppKit.h>

#include <algorithm>

#include "tsubasa_views.h"
#include "tsubasa_window.h"

// tsubasa_translate.swift.
@interface TsubasaTranslator : NSObject
@property(class, readonly) BOOL available;
+ (nullable NSString*)languageOf:(NSString*)text;
+ (NSString*)nameOfLanguage:(NSString*)code;
+ (void)statusFrom:(NSString*)from to:(NSString*)to completion:(void (^)(NSInteger status))completion;
+ (void)translate:(NSArray<NSString*>*)texts
             from:(NSString*)from
               to:(NSString*)to
       completion:(void (^)(NSArray<NSString*>* _Nullable texts, NSString* _Nullable error))completion;
@end

namespace {

// The page's text: each text node with letters in it, outside code, forms and anything marked
// translate="no"; kept in the isolated world (with the originals) for the scripts below.
NSString* const kCollect = @R"JS((() => {
  const skip = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'CODE', 'PRE', 'TEXTAREA', 'INPUT', 'SELECT', 'OPTION',
                        'SVG', 'MATH', 'KBD', 'SAMP', 'VAR', 'TEMPLATE']);
  const prior = window.__tsubasaT;
  if (prior) prior.nodes.forEach((n, i) => { n.nodeValue = prior.originals[i]; });
  const accept = n => {
    const t = n.nodeValue;
    if (!t || !/\p{L}/u.test(t)) return NodeFilter.FILTER_REJECT;
    for (let e = n.parentElement; e; e = e.parentElement) {
      if (skip.has(e.tagName) || e.isContentEditable || e.getAttribute('translate') === 'no' ||
          e.classList.contains('notranslate')) return NodeFilter.FILTER_REJECT;
    }
    return NodeFilter.FILTER_ACCEPT;
  };
  const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT,
                                           { acceptNode: accept });
  const nodes = [], texts = [];
  let chars = 0;
  for (let n; (n = walker.nextNode()) && nodes.length < 5000 && chars < 400000;) {
    nodes.push(n);
    texts.push(n.nodeValue.trim());
    chars += n.nodeValue.length;
  }
  window.__tsubasaT = { nodes, originals: nodes.map(n => n.nodeValue) };
  return { lang: (document.documentElement.lang || '').trim(), texts, sample: texts.join(' ').slice(0, 3000) };
})())JS";

// Puts translations back from `offset`, keeping each node's own leading and trailing spaces.
NSString* ApplyScript(NSUInteger offset, NSArray<NSString*>* texts) {
  NSData* json = [NSJSONSerialization dataWithJSONObject:texts options:0 error:nil];
  NSString* list = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"[]";
  return [NSString stringWithFormat:@R"JS(((o, t) => {
  const s = window.__tsubasaT;
  if (!s) return 0;
  t.forEach((x, i) => {
    const n = s.nodes[o + i], orig = s.originals[o + i];
    if (!n || x == null) return;
    n.nodeValue = orig.match(/^\s*/)[0] + x + orig.match(/\s*$/)[0];
  });
  return t.length;
})(%lu, %@))JS", (unsigned long)offset, list];
}

NSString* const kRestore = @R"JS((() => {
  const s = window.__tsubasaT;
  if (!s) return 0;
  s.nodes.forEach((n, i) => { n.nodeValue = s.originals[i]; });
  delete window.__tsubasaT;
  return s.nodes.length;
})())JS";

// "en-GB" → "en"; Chinese and others keep their script ("zh-Hans").
NSString* Base(NSString* code) {
  NSArray<NSString*>* parts = [code componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]];
  if (!parts.count) return code;
  NSString* lang = [parts.firstObject lowercaseString];
  if ([lang isEqualToString:@"zh"] && parts.count > 1) {
    NSString* second = parts[1];
    return [second.lowercaseString hasPrefix:@"hant"] || [second.uppercaseString isEqualToString:@"TW"] ? @"zh-Hant" : @"zh-Hans";
  }
  return lang;
}

constexpr NSUInteger kChunk = 250;

void TranslateChunks(id<TsubasaWindowDelegate> d,
                     TsubasaTab tab,
                     NSArray<NSString*>* texts,
                     NSUInteger from,
                     NSString* source,
                     NSString* target,
                     void (^say)(NSString*, NSString*)) {
  if (from >= texts.count) {
    say([NSString stringWithFormat:@"Translated from %@", [TsubasaTranslator nameOfLanguage:source]], @"translate");
    return;
  }
  NSArray* chunk = [texts subarrayWithRange:NSMakeRange(from, std::min(kChunk, texts.count - from))];
  [TsubasaTranslator translate:chunk
                          from:source
                            to:target
                    completion:^(NSArray<NSString*>* out, NSString* error) {
                      dispatch_async(dispatch_get_main_queue(), ^{
                        if (!out) {
                          say(error ?: @"Couldn't translate this page", @"exclamationmark.triangle");
                          return;
                        }
                        [d tsubasaRunScript:ApplyScript(from, out)
                                      inTab:tab
                                       done:^(id) {
                                         TranslateChunks(d, tab, texts, from + chunk.count, source, target, say);
                                       }];
                      });
                    }];
}

}  // namespace

BOOL TsubasaCanTranslate(void) {
  return NSClassFromString(@"TsubasaTranslator") && TsubasaTranslator.available;
}

void TsubasaTranslatePage(id<TsubasaWindowDelegate> d, TsubasaTab tab, BOOL original, void (^say)(NSString* text, NSString* symbol)) {
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)] || !TsubasaCanTranslate()) {
    say(@"Translation needs macOS 26 or later", @"exclamationmark.triangle");
    return;
  }
  if (original) {
    [d tsubasaRunScript:kRestore inTab:tab done:^(id) { say(@"Showing the original", @"character.book.closed"); }];
    return;
  }
  [d tsubasaRunScript:kCollect
                inTab:tab
                 done:^(id result) {
                   NSDictionary* page = [result isKindOfClass:NSDictionary.class] ? result : nil;
                   NSArray<NSString*>* texts = [page[@"texts"] isKindOfClass:NSArray.class] ? page[@"texts"] : nil;
                   if (!texts.count) {
                     say(@"Nothing on this page to translate", @"text.badge.xmark");
                     return;
                   }
                   NSString* declared = page[@"lang"];
                   NSString* source = declared.length ? Base(declared) : [TsubasaTranslator languageOf:page[@"sample"] ?: @""];
                   // What the text is actually in wins over a page's wrong lang attribute.
                   NSString* detected = [TsubasaTranslator languageOf:page[@"sample"] ?: @""];
                   if (detected.length && ![Base(detected) isEqualToString:source]) source = Base(detected);
                   NSString* target = Base(NSLocale.preferredLanguages.firstObject ?: @"en");
                   if (!source.length) {
                     say(@"Couldn't tell what language this page is in", @"questionmark.circle");
                     return;
                   }
                   if ([source isEqualToString:target]) {
                     say([NSString stringWithFormat:@"Already in %@", [TsubasaTranslator nameOfLanguage:target]], @"checkmark");
                     return;
                   }
                   [TsubasaTranslator statusFrom:source
                                              to:target
                                      completion:^(NSInteger status) {
                                        dispatch_async(dispatch_get_main_queue(), ^{
                                          NSString* name = [TsubasaTranslator nameOfLanguage:source];
                                          if (status == 0) {
                                            say([NSString stringWithFormat:@"This Mac can't translate %@", name], @"exclamationmark.triangle");
                                          } else if (status == 2) {
                                            say([NSString stringWithFormat:@"Download %@ in Translation Languages first", name], @"arrow.down.circle");
                                            [NSWorkspace.sharedWorkspace
                                                openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Localization-Settings.extension"]];
                                          } else {
                                            say([NSString stringWithFormat:@"Translating from %@…", name], @"translate");
                                            TranslateChunks(d, tab, texts, 0, source, target, say);
                                          }
                                        });
                                      }];
                 }];
}
