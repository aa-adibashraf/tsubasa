// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Boosts: the person's own changes to sites, seen only in their Tsubasa (docs/boosts-design.md).
// A boost keeps what it's for (the person's words) beside its code and checks that say whether it
// still works, so an agent can make it, and repair it when the site changes.
//
//   style   CSS (a constructed sheet: the page's CSP doesn't apply)
//   zap     elements hidden (CSS made from clicks: "Hide elements…")
//   script  JavaScript run on the page when its document is ready (not on sign-in pages unless
//           the boost says it may)
//   action  JavaScript an agent runs on request (`tsubasa boost act <name>`): a site's actions,
//           named, for agents; never run by itself
//
// Where: a site (`youtube.com`, subdomains too), a path on it (`github.com/*/pulls`), a kind of page
// (`kind:recipe`, `kind:article`, `kind:product`, `kind:video`, `kind:discussion`: from the page's
// schema.org data, judged in the page, no model), or every page (`*`).
//
// The browser asks for a page's script as each page commits (`tsubasa_boosts_script`, boosts.patch)
// and runs it in Tsubasa's isolated world; the page's own scripts can't see it. Checks run here after
// a page loads: a boost whose checks fail on two loads in a row is broken (the grip's wand turns
// red; its menu offers Repair, which asks an agent with the boost's words). Nothing here needs an
// agent or a model to run: only making, editing and repairing do.
//
// Kept in <user data>/Boosts.json. Each change keeps the version before it (Undo).

#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <cstdlib>
#include <cstring>
#include <vector>

#import "tsubasa_views.h"
#import "tsubasa_window.h"

namespace {

NSString* const kKinds = @"recipe article product video discussion";

// --- Small helpers ---

NSString* JSONString(id o) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:@[ o ?: @"" ] options:0 error:nil];
  NSString* s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  return [s substringWithRange:NSMakeRange(1, s.length - 2)];
}

NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host.lowercaseString ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

NSString* Short(NSString* s, NSUInteger n) {
  s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
  return s.length > n ? [[s substringToIndex:n - 1] stringByAppendingString:@"…"] : s;
}

// A path pattern (`*` any run of characters) as a regular expression over path + query.
NSRegularExpression* PathPattern(NSString* glob) {
  NSMutableString* re = [NSMutableString stringWithString:@"^"];
  for (NSString* part in [glob componentsSeparatedByString:@"*"]) {
    if (re.length > 1) [re appendString:@".*"];
    [re appendString:[NSRegularExpression escapedPatternForString:part]];
  }
  // `/watch` also means `/watch?v=…`; `/a/` means under it.
  [re appendString:[glob hasSuffix:@"*"] ? @"$" : @"(?:[?#/].*)?$"];
  return [NSRegularExpression regularExpressionWithPattern:re options:NSRegularExpressionCaseInsensitive error:nil];
}

// Whether a scope (not a kind) covers a page. Kinds are judged in the page.
BOOL ScopeCovers(NSString* scope, NSString* url) {
  if ([scope isEqualToString:@"*"]) return [url hasPrefix:@"http"];
  if ([scope hasPrefix:@"kind:"]) return NO;
  NSString* site = scope, *path = nil;
  const NSRange slash = [scope rangeOfString:@"/"];
  if (slash.location != NSNotFound) {
    site = [scope substringToIndex:slash.location];
    path = [scope substringFromIndex:slash.location];
  }
  site = site.lowercaseString;
  if ([site hasPrefix:@"www."]) site = [site substringFromIndex:4];
  NSString* host = HostOf(url);
  if (!host.length) return NO;
  if (![host isEqualToString:site] && ![host hasSuffix:[@"." stringByAppendingString:site]]) return NO;
  if (!path.length || [path isEqualToString:@"/*"]) return YES;
  NSURLComponents* c = [NSURLComponents componentsWithString:url];
  NSString* p = c.percentEncodedPath.length ? c.percentEncodedPath : @"/";
  if (c.percentEncodedQuery.length) p = [p stringByAppendingFormat:@"?%@", c.percentEncodedQuery];
  NSRegularExpression* re = PathPattern(path);
  return re && [re firstMatchInString:p options:0 range:NSMakeRange(0, p.length)] != nil;
}

NSString* ScopeProblem(NSString* scope) {
  if (!scope.length) return @"a scope: a site (youtube.com), a path on it (github.com/*/pulls), kind:recipe|article|product|video|discussion, or *";
  if ([scope isEqualToString:@"*"]) return nil;
  if ([scope hasPrefix:@"kind:"]) {
    NSString* k = [scope substringFromIndex:5];
    return [[kKinds componentsSeparatedByString:@" "] containsObject:k] ? nil
                                                                       : [NSString stringWithFormat:@"no such kind of page: %@ (%@)", k, kKinds];
  }
  if ([scope containsString:@"://"]) return @"a scope is a site without https:// (youtube.com, github.com/*/pulls)";
  NSString* site = [scope componentsSeparatedByString:@"/"].firstObject;
  if (![site containsString:@"."] && ![site isEqualToString:@"localhost"]) return [NSString stringWithFormat:@"“%@” isn't a site", site];
  return nil;
}

NSString* CSSForZaps(NSArray<NSString*>* selectors) {
  NSMutableString* css = [NSMutableString string];
  for (NSString* s in selectors) [css appendFormat:@"%@ { display: none !important; }\n", s];
  return css;
}

// The script that runs in a page: the boosts for it, and what Tsubasa asks it later (state,
// checks, the original look). Each boost's code is compiled on its own, so one with a mistake
// doesn't stop the others.
NSString* const kRuntime =
    @"(() => {\n"
     "const B = globalThis.__tsb || (globalThis.__tsb = {ran: {}, peek: false});\n"
     "if (B.sheets) document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => !B.sheets.includes(s));\n"
     "B.sheets = []; B.applied = []; B.ms = {}; B.errors = {}; B.kind = undefined; B.list = LIST;\n"
     "const time = (b, f) => { const t = performance.now(); try { f(); } catch (e) { B.errors[b.id] = String(e && e.message || e); }"
     " B.ms[b.id] = (B.ms[b.id] || 0) + performance.now() - t; };\n"
     "const sheet = b => time(b, () => { const s = new CSSStyleSheet(); s.replaceSync(b.css); s.disabled = B.peek;"
     " document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]; B.sheets.push(s); });\n"
     "const sensitive = () => !!document.querySelector('input[type=password], input[autocomplete=one-time-code], input[autocomplete^=cc-]');\n"
     "const run = b => { if (B.ran[b.id]) return; if (!b.sensitive && sensitive()) { B.errors[b.id] = 'not on a sign-in or payment page';"
     " B.applied = B.applied.filter(x => x !== b.id); return; }"
     " B.ran[b.id] = 1; time(b, () => new Function('d', b.js)(document)); };\n"
     "const apply = b => { B.applied.push(b.id); if (b.css) sheet(b); if (b.js) { if (document.readyState === 'loading')"
     " document.addEventListener('DOMContentLoaded', () => run(b), {once: true}); else run(b); } };\n"
     "B.kindOf = () => { const t = new Set(); const walk = o => { if (!o || typeof o !== 'object') return; if (Array.isArray(o)) return o.forEach(walk);"
     " for (const x of [].concat(o['@type'] || [])) t.add(String(x).toLowerCase()); if (o['@graph']) walk(o['@graph']); };"
     " for (const s of document.querySelectorAll('script[type=\"application/ld+json\"]')) { try { walk(JSON.parse(s.textContent)); } catch (e) {} }"
     " for (const e of document.querySelectorAll('[itemscope][itemtype]')) t.add(e.getAttribute('itemtype').split('/').pop().toLowerCase());"
     " const og = (document.querySelector('meta[property=\"og:type\"]')?.content || '').toLowerCase();"
     " if (t.has('recipe')) return 'recipe'; if (t.has('product') || og.startsWith('product')) return 'product';"
     " if (t.has('videoobject') || og.startsWith('video')) return 'video';"
     " if (t.has('qapage') || t.has('discussionforumposting') || t.has('socialmediaposting')) return 'discussion';"
     " if (['article', 'newsarticle', 'blogposting', 'reportagenewsarticle', 'techarticle', 'scholarlyarticle', 'analysisnewsarticle'].some(x => t.has(x)) || og === 'article') return 'article';"
     " return null; };\n"
     "for (const b of B.list) if (!b.kind) apply(b);\n"
     "const kinds = () => { B.kind = B.kindOf(); for (const b of B.list) if (b.kind && b.kind === B.kind) apply(b); };\n"
     "if (B.list.some(b => b.kind)) { if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', kinds, {once: true}); else kinds(); }\n"
     "B.check = () => { const out = {}; for (const b of B.list) { if (!B.applied.includes(b.id) || !b.checks.length) continue;"
     " out[b.id] = b.checks.map(c => { try { return !!new Function('d', 'return (' + c + ');')(document); } catch (e) { return false; } }); } return out; };\n"
     "B.state = () => ({applied: B.applied, kind: B.kind === undefined ? null : B.kind, ms: B.ms, errors: B.errors, peek: B.peek});\n"
     "B.setPeek = on => { B.peek = on; for (const s of B.sheets) s.disabled = on; return on; };\n"
     "return B.applied.length;\n"
     "})()";

// Hide elements…: the person points at what to hide. ↑ picks the element around it, ↓ back, a
// click hides it, ⌫ shows the last one again, ⏎ keeps them, esc forgets them. Tsubasa polls
// `__tsb.zap` for the selectors.
NSString* const kZapper =
    @"(() => {\n"
     "const B = globalThis.__tsb || (globalThis.__tsb = {ran: {}, peek: false});\n"
     "if (B.zap && !B.zap.done) return 'already';\n"
     "const Z = B.zap = {done: false, keep: false, selectors: []};\n"
     "const box = document.createElement('div');\n"
     "box.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border:2px solid #ff4f6d;background:rgba(255,79,109,.14);border-radius:4px;transition:all .06s;display:none';\n"
     "const tip = document.createElement('div');\n"
     "tip.style.cssText = 'position:fixed;z-index:2147483647;left:50%;top:12px;transform:translateX(-50%);pointer-events:none;font:600 12px -apple-system,system-ui;"
     "color:#fff;background:rgba(20,20,24,.86);padding:7px 12px;border-radius:9px;box-shadow:0 4px 18px rgba(0,0,0,.3)';\n"
     "const say = () => { tip.textContent = (Z.selectors.length ? Z.selectors.length + ' hidden · ' : '') + 'Click what to hide · ↑ bigger · ⌫ undo · ⏎ keep · esc cancel'; };\n"
     "say(); document.documentElement.append(box, tip);\n"
     "const hide = new CSSStyleSheet(); document.adoptedStyleSheets = [...document.adoptedStyleSheets, hide];\n"
     "const redo = () => { hide.replaceSync(Z.selectors.map(s => s + '{display:none!important}').join('\\n')); say(); };\n"
     "const generated = c => c.length > 24 || /\\d{3,}|^css-|^sc-|^jsx-|^_|__[a-z0-9]{4,}|^[a-z]{1,3}-[a-z0-9]{5,}$|[A-Za-z]+[0-9]+[A-Za-z]+[0-9]/.test(c);\n"
     "const q = v => '\"' + v.replace(/[\"\\\\]/g, '\\\\$&') + '\"';\n"
     "const count = s => { try { return document.querySelectorAll(s).length; } catch (e) { return 99; } };\n"
     "const own = el => {\n"
     " if (el.id && /^[A-Za-z][\\w-]{0,40}$/.test(el.id) && !/\\d{4,}/.test(el.id)) return '#' + CSS.escape(el.id);\n"
     " for (const a of ['data-testid', 'data-test', 'data-qa', 'aria-label', 'itemprop', 'role', 'name', 'data-component', 'data-module']) {\n"
     "  const v = el.getAttribute(a); if (v && v.length < 60) { const s = el.localName + '[' + a + '=' + q(v) + ']'; if (count(s) <= 3) return s; } }\n"
     " const cls = [...el.classList].filter(c => !generated(c)).slice(0, 2);\n"
     " return el.localName + cls.map(c => '.' + CSS.escape(c)).join('');\n"
     "};\n"
     "const sel = el => { let s = own(el); let e = el;\n"
     " for (let i = 0; count(s) > 1 && i < 4 && e.parentElement && e.parentElement !== document.documentElement; i++) {\n"
     "  const p = e.parentElement; const same = [...p.children].filter(c => c.localName === e.localName);\n"
     "  if (count(s) > 1 && same.length > 1 && i === 0 && !s.startsWith('#')) s = s + ':nth-of-type(' + (same.indexOf(e) + 1) + ')';\n"
     "  if (count(s) <= 1) break; s = own(p) + ' > ' + s; e = p; }\n"
     " return s; };\n"
     "let at = null, stack = [];\n"
     "const show = el => { at = el; if (!el) { box.style.display = 'none'; return; } const r = el.getBoundingClientRect();"
     " Object.assign(box.style, {display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px'}); };\n"
     "const move = e => { stack = []; const el = document.elementFromPoint(e.clientX, e.clientY); if (el && el !== document.documentElement && el !== document.body) show(el); };\n"
     "const stop = e => { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); };\n"
     "const click = e => { stop(e); if (!at) return; Z.selectors.push(sel(at)); redo(); show(null); };\n"
     "const end = keep => { Z.keep = keep && Z.selectors.length > 0; Z.done = true; box.remove(); tip.remove();"
     " if (!Z.keep) document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== hide); else B.zapSheet = hide;"
     " removeEventListener('mousemove', move, true); removeEventListener('click', click, true); removeEventListener('keydown', key, true);"
     " for (const t of ['mousedown', 'mouseup', 'pointerdown', 'pointerup']) removeEventListener(t, stop, true); };\n"
     "const key = e => { if (e.key === 'Escape') { stop(e); end(false); } else if (e.key === 'Enter') { stop(e); end(true); }"
     " else if (e.key === 'Backspace') { stop(e); Z.selectors.pop(); redo(); }"
     " else if (e.key === 'ArrowUp' && at && at.parentElement && at.parentElement !== document.body) { stop(e); stack.push(at); show(at.parentElement); }"
     " else if (e.key === 'ArrowDown' && stack.length) { stop(e); show(stack.pop()); } };\n"
     "addEventListener('mousemove', move, true); addEventListener('click', click, true); addEventListener('keydown', key, true);\n"
     "for (const t of ['mousedown', 'mouseup', 'pointerdown', 'pointerup']) addEventListener(t, stop, true);\n"
     "return 'zapping';\n"
     "})()";

}  // namespace

// --- The boosts ---

@interface TsubasaBoosts : NSObject
@end

@implementation TsubasaBoosts {
 @public
  __weak id<TsubasaViewsHost> _host;
  id<TsubasaWindowDelegate> _Nullable (^_delegate)(void);
  NSString* _path;
  NSMutableArray<NSMutableDictionary*>* _all;
  uint32_t _next;
  NSMutableSet<NSNumber*>* _loading;                       // tabs loading now
  NSMutableDictionary<NSNumber*, NSString*>* _urls;        // each tab's address, last seen
  NSMutableDictionary<NSNumber*, NSDictionary*>* _state;   // what each tab's page said (applied, kind, ms…)
  NSMutableDictionary<NSNumber*, NSNumber*>* _epoch;       // a tab's page loads, to drop stale checks
  NSMutableSet<NSNumber*>* _peek;                          // tabs showing the original
}

- (instancetype)initWithHost:(id<TsubasaViewsHost>)host dir:(NSString*)dir delegate:(id<TsubasaWindowDelegate> (^)(void))delegate {
  if ((self = [super init])) {
    _host = host;
    _delegate = [delegate copy];
    _path = [dir stringByAppendingPathComponent:@"Boosts.json"];
    _all = [NSMutableArray array];
    _loading = [NSMutableSet set];
    _urls = [NSMutableDictionary dictionary];
    _state = [NSMutableDictionary dictionary];
    _epoch = [NSMutableDictionary dictionary];
    _peek = [NSMutableSet set];
    NSData* d = [NSData dataWithContentsOfFile:_path];
    NSDictionary* read = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([read isKindOfClass:NSDictionary.class]) {
      for (NSDictionary* b in read[@"boosts"]) {
        if ([b isKindOfClass:NSDictionary.class] && [b[@"id"] isKindOfClass:NSString.class]) [_all addObject:[self mutable:b]];
      }
      _next = [read[@"next"] unsignedIntValue];
    }
    if (!_next) _next = 1;
  }
  return self;
}

- (NSMutableDictionary*)mutable:(NSDictionary*)b {
  NSMutableDictionary* m = [b mutableCopy];
  m[@"checks"] = [b[@"checks"] isKindOfClass:NSArray.class] ? [b[@"checks"] mutableCopy] : [NSMutableArray array];
  m[@"versions"] = [b[@"versions"] isKindOfClass:NSArray.class] ? [b[@"versions"] mutableCopy] : [NSMutableArray array];
  return m;
}

- (void)save {
  NSData* d = [NSJSONSerialization dataWithJSONObject:@{@"boosts" : _all, @"next" : @(_next)}
                                              options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                error:nil];
  [d writeToFile:_path atomically:YES];
  [self changed];
}

- (void)changed {
  id<TsubasaViewsHost> host = _host;
  if ([host respondsToSelector:@selector(boostsChanged)]) [host boostsChanged];
}

- (NSMutableDictionary*)find:(NSString*)bid {
  for (NSMutableDictionary* b in _all) {
    if ([b[@"id"] isEqualToString:bid] || [b[@"action"] isEqualToString:bid]) return b;
  }
  return nil;
}

// Boosts that may run on a page: on, and its scope covers it (or a kind, judged in the page).
- (NSArray<NSDictionary*>*)boostsFor:(NSString*)url {
  NSMutableArray* out = [NSMutableArray array];
  if (![url hasPrefix:@"http"]) return out;
  for (NSDictionary* b in _all) {
    if (![b[@"on"] boolValue] || [b[@"kind"] isEqualToString:@"action"]) continue;
    NSString* scope = b[@"scope"];
    if ([scope hasPrefix:@"kind:"] || ScopeCovers(scope, url)) [out addObject:b];
  }
  return out;
}

- (NSString*)scriptFor:(NSString*)url extra:(NSDictionary*)extra {
  NSArray* boosts = [self boostsFor:url];
  if (!boosts.count && !extra) return nil;
  NSMutableArray* list = [NSMutableArray array];
  for (NSDictionary* b in extra ? [boosts arrayByAddingObject:extra] : boosts) {
    NSMutableArray* checks = [NSMutableArray array];
    for (NSDictionary* c in b[@"checks"]) {
      if ([c[@"js"] length]) [checks addObject:c[@"js"]];
    }
    NSString* scope = b[@"scope"];
    [list addObject:@{
      @"id" : b[@"id"],
      @"css" : b[@"css"] ?: @"",
      @"js" : [b[@"kind"] isEqualToString:@"script"] ? (b[@"js"] ?: @"") : @"",
      @"kind" : [scope hasPrefix:@"kind:"] ? [scope substringFromIndex:5] : @"",
      @"checks" : checks,
      @"sensitive" : @([b[@"sensitive"] boolValue]),
    }];
  }
  NSData* d = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
  NSString* json = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  return [kRuntime stringByReplacingOccurrencesOfString:@"LIST" withString:json];
}

// --- Pages ---

- (std::vector<TsubasaPageInfo>)pages {
  std::vector<TsubasaPageInfo> pages(512);
  id<TsubasaViewsHost> host = _host;
  if (!host) return {};
  pages.resize(tsubasa_core_pages(host.core, 1, pages.data(), 512));
  return pages;
}

- (void)script:(NSString*)js tab:(TsubasaTab)tab done:(void (^)(id))done {
  id<TsubasaWindowDelegate> d = _delegate ? _delegate() : nil;
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) {
    if (done) done(nil);
    return;
  }
  // A page that never answers (busy, frozen, mid-navigation) mustn't hold a command forever: after
  // 6 s it counts as no answer, once.
  __block BOOL answered = NO;
  void (^once)(id) = ^(id v) {
    if (answered) return;
    answered = YES;
    if (done) done(v);
  };
  [d tsubasaRunScript:js inTab:tab done:^(id v) { once(v); }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (!answered) fprintf(stderr, "tsubasa: boosts: tab %llu didn't answer a script in 6 s\n", (unsigned long long)tab);
    once(nil);
  });
}

// The boosts as they are now, into every open page (a change shows at once; a script boost that
// was turned off stays until the page reloads).
- (void)applyEverywhere {
  for (const TsubasaPageInfo& p : [self pages]) {
    NSString* url = p.url ? @(p.url) : nil;
    if (![url hasPrefix:@"http"]) continue;
    const BOOL had = [_state[@(p.id)][@"applied"] count] > 0;
    NSString* js = [self scriptFor:url extra:nil];
    if (!js && !had) continue;
    [self script:js ?: [kRuntime stringByReplacingOccurrencesOfString:@"LIST" withString:@"[]"] tab:p.id done:nil];
    if ([_peek containsObject:@(p.id)]) [self script:@"__tsb.setPeek(true)" tab:p.id done:nil];
    [self readState:p.id];
  }
}

- (void)readState:(TsubasaTab)tab {
  __weak TsubasaBoosts* weak = self;
  [self script:@"globalThis.__tsb && __tsb.state ? __tsb.state() : null"
           tab:tab
          done:^(id v) {
            TsubasaBoosts* me = weak;
            if (!me) return;
            NSDictionary* old = me->_state[@(tab)];
            if ([v isKindOfClass:NSDictionary.class]) {
              me->_state[@(tab)] = v;
            } else {
              [me->_state removeObjectForKey:@(tab)];
            }
            if (![old isEqual:me->_state[@(tab)]]) [me changed];
          }];
}

- (void)tab:(TsubasaTab)tab url:(NSString*)url loading:(float)loading {
  NSNumber* key = @(tab);
  NSString* before = _urls[key];
  if (url.length) _urls[key] = url;
  url = _urls[key];
  if (loading >= 0) {
    if (![_loading containsObject:key]) {
      [_loading addObject:key];
      [_peek removeObject:key];  // a new page shows boosted again
    }
    return;
  }
  const BOOL finished = [_loading containsObject:key];
  [_loading removeObject:key];
  // Loaded, or another address on the same page (sites that change pages themselves).
  if (!finished && (!before || [before isEqualToString:url])) return;
  if (![url hasPrefix:@"http"]) {
    [_state removeObjectForKey:key];
    return;
  }
  const NSUInteger epoch = [_epoch[key] unsignedIntegerValue] + 1;
  _epoch[key] = @(epoch);
  __weak TsubasaBoosts* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaBoosts* me = weak;
    if (!me || [me->_epoch[key] unsignedIntegerValue] != epoch) return;
    [me readState:tab];
    [me check:tab url:url epoch:epoch again:YES];
  });
}

// A page's checks: failing ones are tried again a few seconds later (pages that fill in late);
// still failing, it counts. Two loads failing in a row: broken.
- (void)check:(TsubasaTab)tab url:(NSString*)url epoch:(NSUInteger)epoch again:(BOOL)again {
  __weak TsubasaBoosts* weak = self;
  [self script:@"globalThis.__tsb && __tsb.check ? __tsb.check() : null"
           tab:tab
          done:^(id v) {
            TsubasaBoosts* me = weak;
            if (!me || ![v isKindOfClass:NSDictionary.class] || [me->_epoch[@(tab)] unsignedIntegerValue] != epoch) return;
            NSDictionary* results = v;
            BOOL anyFailed = NO;
            for (NSString* bid in results) {
              for (id r in results[bid]) anyFailed |= ![r boolValue];
            }
            if (anyFailed && again) {
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                TsubasaBoosts* m = weak;
                if (m && [m->_epoch[@(tab)] unsignedIntegerValue] == epoch) [m check:tab url:url epoch:epoch again:NO];
              });
              return;
            }
            [me checked:results tab:tab url:url];
          }];
}

- (void)checked:(NSDictionary*)results tab:(TsubasaTab)tab url:(NSString*)url {
  BOOL dirty = NO;
  for (NSString* bid in results) {
    NSMutableDictionary* b = [self find:bid];
    if (!b) continue;
    NSArray* r = results[bid];
    NSMutableArray* failed = [NSMutableArray array];
    for (NSUInteger i = 0; i < r.count && i < [b[@"checks"] count]; ++i) {
      if (![r[i] boolValue]) [failed addObject:b[@"checks"][i][@"what"] ?: @"a check"];
    }
    b[@"checked"] = @(NSDate.date.timeIntervalSince1970);
    if (!failed.count) {
      if ([b[@"status"] isEqualToString:@"broken"] || [b[@"fails"] intValue]) dirty = YES;
      b[@"status"] = @"ok";
      [b removeObjectForKey:@"fails"];
      [b removeObjectForKey:@"broken"];
      continue;
    }
    const int fails = [b[@"fails"] intValue] + 1;
    b[@"fails"] = @(fails);
    dirty = YES;
    if (fails >= 2 && ![b[@"status"] isEqualToString:@"broken"]) {
      b[@"status"] = @"broken";
      b[@"broken"] = @{@"url" : url ?: @"", @"at" : @(NSDate.date.timeIntervalSince1970), @"failed" : failed};
      id<TsubasaViewsHost> host = _host;
      if ([host respondsToSelector:@selector(boostToast:symbol:tab:)]) {
        [host boostToast:[NSString stringWithFormat:@"Boost broke: %@", Short(b[@"name"], 30)] symbol:@"wand.and.rays" tab:tab];
      }
    }
  }
  if (dirty) [self save];
}

// --- Changing them ---

- (NSString*)newId {
  return [NSString stringWithFormat:@"b%u", _next++];
}

// The version before a change, kept for Undo (the last 10).
- (void)keepVersion:(NSMutableDictionary*)b by:(NSString*)by {
  NSMutableDictionary* v = [NSMutableDictionary dictionary];
  for (NSString* k in @[ @"css", @"js", @"checks", @"scope", @"intent", @"name", @"kind", @"sensitive" ]) {
    if (b[k]) v[k] = [b[k] isKindOfClass:NSMutableArray.class] ? [b[k] copy] : b[k];
  }
  v[@"at"] = @(NSDate.date.timeIntervalSince1970);
  v[@"by"] = by ?: @"";
  NSMutableArray* vs = b[@"versions"];
  [vs addObject:v];
  while (vs.count > 10) [vs removeObjectAtIndex:0];
}

- (BOOL)undo:(NSString*)bid {
  NSMutableDictionary* b = [self find:bid];
  NSMutableArray* vs = b[@"versions"];
  if (!vs.count) return NO;
  NSDictionary* v = vs.lastObject;
  [vs removeLastObject];
  for (NSString* k in @[ @"css", @"js", @"checks", @"scope", @"intent", @"name", @"kind", @"sensitive" ]) {
    if (v[k]) {
      b[k] = [v[k] isKindOfClass:NSArray.class] ? [v[k] mutableCopy] : v[k];
    } else {
      [b removeObjectForKey:k];
    }
  }
  b[@"status"] = @"new";
  [b removeObjectForKey:@"fails"];
  [b removeObjectForKey:@"broken"];
  b[@"changed"] = @(NSDate.date.timeIntervalSince1970);
  [self save];
  [self applyEverywhere];
  return YES;
}

- (void)setOn:(NSString*)bid on:(BOOL)on {
  NSMutableDictionary* b = [self find:bid];
  if (!b || [b[@"on"] boolValue] == on) return;
  b[@"on"] = @(on);
  [self save];
  [self applyEverywhere];
}

- (BOOL)remove:(NSString*)bid {
  NSMutableDictionary* b = [self find:bid];
  if (!b) return NO;
  [_all removeObject:b];
  [self save];
  [self applyEverywhere];
  return YES;
}

// What a boost may do, in words (Settings, import, the agent's list).
- (NSString*)permissions:(NSDictionary*)b {
  NSString* kind = b[@"kind"];
  if ([kind isEqualToString:@"style"] || [kind isEqualToString:@"zap"]) return @"changes how the page looks";
  if ([kind isEqualToString:@"action"]) return @"runs on the page when an agent asks";
  return [b[@"sensitive"] boolValue] ? @"runs code on the page, sign-in pages too" : @"runs code on the page (not on sign-in pages)";
}

// --- Hide elements… ---

- (void)zap:(TsubasaTab)tab {
  NSString* url = _urls[@(tab)];
  id<TsubasaViewsHost> host = _host;
  if (!url.length) {
    for (const TsubasaPageInfo& p : [self pages]) {
      if (p.id == tab && p.url) url = @(p.url);
    }
  }
  if (![url hasPrefix:@"http"]) return;
  tsubasa_core_focus(host.core, tab);
  [host wake];
  [host focusPageBeforeKey];
  __weak TsubasaBoosts* weak = self;
  [self script:kZapper
           tab:tab
          done:^(id v) {
            if (![v isEqual:@"zapping"]) return;
            [weak pollZap:tab url:url tries:0];
          }];
}

- (void)pollZap:(TsubasaTab)tab url:(NSString*)url tries:(int)tries {
  __weak TsubasaBoosts* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaBoosts* me = weak;
    if (!me) return;
    [me script:@"globalThis.__tsb && __tsb.zap ? __tsb.zap : null"
           tab:tab
          done:^(id v) {
            TsubasaBoosts* m = weak;
            if (!m) return;
            // The page went (closed, or another page loaded): nothing kept.
            if (![v isKindOfClass:NSDictionary.class]) return;
            if (![v[@"done"] boolValue]) {
              if (tries < 3000) [m pollZap:tab url:url tries:tries + 1];  // 15 minutes at most
              return;
            }
            if ([v[@"keep"] boolValue]) [m zapped:v[@"selectors"] tab:tab url:url];
          }];
  });
}

- (void)zapped:(NSArray<NSString*>*)selectors tab:(TsubasaTab)tab url:(NSString*)url {
  if (!selectors.count) return;
  NSString* site = HostOf(url);
  // One "hidden on this site" boost per site: new picks join it (a new version).
  NSMutableDictionary* b = nil;
  for (NSMutableDictionary* x in _all) {
    if ([x[@"kind"] isEqualToString:@"zap"] && [x[@"scope"] isEqualToString:site] && [x[@"made"] isEqualToString:@"you"]) b = x;
  }
  NSMutableArray* zaps = [NSMutableArray arrayWithArray:[b[@"zaps"] isKindOfClass:NSArray.class] ? b[@"zaps"] : @[]];
  for (NSString* s in selectors) {
    if (![zaps containsObject:s]) [zaps addObject:s];
  }
  if (b) {
    [self keepVersion:b by:@"you"];
  } else {
    b = [self mutable:@{
      @"id" : [self newId],
      @"name" : [NSString stringWithFormat:@"Hidden on %@", site],
      @"scope" : site,
      @"kind" : @"zap",
      @"on" : @YES,
      @"made" : @"you",
      @"created" : @(NSDate.date.timeIntervalSince1970),
    }];
    [_all addObject:b];
  }
  b[@"zaps"] = zaps;
  b[@"css"] = CSSForZaps(zaps);
  b[@"intent"] = [NSString stringWithFormat:@"Hide %lu thing%@ on %@ (picked by hand)", (unsigned long)zaps.count, zaps.count == 1 ? @"" : @"s", site];
  // Still working: at least one of them is still on the site's pages (a redesign that renames
  // them all is what breaks it; one missing from some pages isn't).
  NSMutableArray* any = [NSMutableArray array];
  for (NSString* s in zaps) [any addObject:[NSString stringWithFormat:@"d.querySelector(%@)", JSONString(s)]];
  b[@"checks"] = [NSMutableArray arrayWithObject:@{@"what" : @"what it hides is still on the page", @"js" : [any componentsJoinedByString:@" || "]}];
  b[@"status"] = @"new";
  b[@"changed"] = @(NSDate.date.timeIntervalSince1970);
  [self save];
  // The picker's own sheet gives way to the boost's.
  [self script:@"(() => { const B = globalThis.__tsb; if (B && B.zapSheet) { document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== B.zapSheet); B.zapSheet = null; } })()"
           tab:tab
          done:nil];
  [self applyEverywhere];
  id<TsubasaViewsHost> host = _host;
  if ([host respondsToSelector:@selector(boostToast:symbol:tab:)]) {
    [host boostToast:[NSString stringWithFormat:@"Hidden on %@", site] symbol:@"wand.and.stars" tab:tab];
  }
}

// --- Show original ---

- (void)peek:(TsubasaTab)tab {
  const BOOL on = ![_peek containsObject:@(tab)];
  if (on) {
    [_peek addObject:@(tab)];
  } else {
    [_peek removeObject:@(tab)];
  }
  __weak TsubasaBoosts* weak = self;
  [self script:[NSString stringWithFormat:@"globalThis.__tsb && __tsb.setPeek ? __tsb.setPeek(%@) : null", on ? @"true" : @"false"]
           tab:tab
          done:^(id) { [weak readState:tab]; }];
}

// --- The agent's commands (`tsubasa boost …`) ---

// Flags after the positional words: --css, --js, --zap (more than once), --check "<what>" '<js>'
// (more than once), --intent, --name, --scope, --kind, --action, --sensitive.
- (NSDictionary*)flags:(NSArray<NSString*>*)args from:(NSUInteger)i positional:(NSMutableArray*)positional error:(NSString**)error {
  NSMutableDictionary* f = [NSMutableDictionary dictionary];
  NSMutableArray* checks = [NSMutableArray array], *zaps = [NSMutableArray array];
  for (; i < args.count; ++i) {
    NSString* a = args[i];
    NSString* (^next)(void) = ^NSString* { return i + 1 < args.count ? args[i + 1] : nil; };
    if ([a isEqualToString:@"--sensitive"]) {
      f[@"sensitive"] = @YES;
    } else if ([a isEqualToString:@"--check"]) {
      if (i + 2 >= args.count) {
        *error = @"--check \"<what it means>\" '<js expression over d, true while the boost works>'";
        return nil;
      }
      [checks addObject:@{@"what" : args[i + 1], @"js" : args[i + 2]}];
      i += 2;
    } else if ([a hasPrefix:@"--"]) {
      NSString* v = next();
      if (!v) {
        *error = [NSString stringWithFormat:@"%@ needs a value", a];
        return nil;
      }
      NSString* k = [a substringFromIndex:2];
      if ([k isEqualToString:@"zap"]) {
        [zaps addObject:v];
      } else if ([k isEqualToString:@"more-css"] || [k isEqualToString:@"more-js"]) {
        // Long code in pieces (a shell command an agent may run is one line): added to what's there.
        NSString* key = [k substringFromIndex:5];
        f[[@"more-" stringByAppendingString:key]] = [(f[[@"more-" stringByAppendingString:key]] ?: @"") stringByAppendingFormat:@"%@\n", v];
      } else if ([@[ @"css", @"js", @"intent", @"name", @"scope", @"kind", @"action" ] containsObject:k]) {
        f[k] = v;
      } else {
        *error = [NSString stringWithFormat:@"no such flag: %@", a];
        return nil;
      }
      ++i;
    } else {
      [positional addObject:a];
    }
  }
  if (checks.count) f[@"checks"] = checks;
  if (zaps.count) f[@"zaps"] = zaps;
  return f;
}

- (NSString*)line:(NSDictionary*)b {
  NSString* status = [b[@"status"] isEqualToString:@"broken"] ? @" BROKEN" : @"";
  NSString* name = [b[@"kind"] isEqualToString:@"action"] ? [NSString stringWithFormat:@"%@ (action %@)", b[@"name"], b[@"action"]] : b[@"name"];
  return [NSString stringWithFormat:@"%@ [%@%@] %@ · %@ · %@: %@", b[@"id"], [b[@"on"] boolValue] ? @"on" : @"off", status, b[@"kind"], b[@"scope"],
                                    name, Short(b[@"intent"] ?: @"", 90)];
}

- (NSString*)show:(NSDictionary*)b {
  NSMutableString* s = [NSMutableString stringWithFormat:@"%@\nwhat it's for: %@\nmay: %@\n", [self line:b], b[@"intent"] ?: @"", [self permissions:b]];
  if ([b[@"status"] isEqualToString:@"broken"]) {
    NSDictionary* br = b[@"broken"];
    [s appendFormat:@"broken on %@: failing %@\n", br[@"url"], [br[@"failed"] componentsJoinedByString:@"; "]];
  }
  if ([b[@"zaps"] count]) [s appendFormat:@"hides: %@\n", [b[@"zaps"] componentsJoinedByString:@" , "]];
  if ([b[@"css"] length] && ![b[@"kind"] isEqualToString:@"zap"]) [s appendFormat:@"css:\n%@\n", b[@"css"]];
  if ([b[@"js"] length]) [s appendFormat:@"js:\n%@\n", b[@"js"]];
  for (NSDictionary* c in b[@"checks"]) [s appendFormat:@"check “%@”: %@\n", c[@"what"], c[@"js"]];
  [s appendFormat:@"versions kept: %lu", (unsigned long)[b[@"versions"] count]];
  return s;
}

- (NSString*)listFor:(NSString*)url {
  NSMutableArray* lines = [NSMutableArray array];
  for (NSDictionary* b in _all) {
    if (url && ![[self boostsFor:url] containsObject:b] && !([b[@"kind"] isEqualToString:@"action"] && ScopeCovers(b[@"scope"], url))) continue;
    [lines addObject:[self line:b]];
  }
  if (!lines.count) return url ? @"no boosts for this page" : @"no boosts yet";
  return [lines componentsJoinedByString:@"\n"];
}

// Page-less commands; nil when the command needs a page.
- (NSString*)command:(NSArray<NSString*>*)args fail:(NSString**)fail {
  NSString* sub = args.firstObject ?: @"list";
  NSString* bid = args.count > 1 ? args[1] : nil;
  if ([sub isEqualToString:@"list"] && args.count < 2) return [self listFor:nil];
  if ([sub isEqualToString:@"show"]) {
    NSDictionary* b = [self find:bid];
    if (!b) *fail = @"no such boost (tsubasa boost list)";
    return b ? [self show:b] : nil;
  }
  if ([sub isEqualToString:@"on"] || [sub isEqualToString:@"off"]) {
    if (![self find:bid]) {
      *fail = @"no such boost (tsubasa boost list)";
      return nil;
    }
    [self setOn:bid on:[sub isEqualToString:@"on"]];
    return [NSString stringWithFormat:@"%@ is %@", bid, sub];
  }
  if ([sub isEqualToString:@"remove"]) {
    if (![self remove:bid]) *fail = @"no such boost (tsubasa boost list)";
    return *fail ? nil : [NSString stringWithFormat:@"removed %@", bid];
  }
  if ([sub isEqualToString:@"undo"]) {
    if (![self undo:bid]) *fail = [self find:bid] ? @"no earlier version kept" : @"no such boost (tsubasa boost list)";
    return *fail ? nil : [NSString stringWithFormat:@"%@ is back to its version before\n%@", bid, [self line:[self find:bid]]];
  }
  if ([sub isEqualToString:@"kinds"]) {
    return [NSString stringWithFormat:@"kinds of page (kind:<name> as a scope): %@. Judged from the page's schema.org data (JSON-LD, microdata) and og:type.", kKinds];
  }
  return nil;
}

@end

// --- C entry points ---

static TsubasaBoosts* g_boosts;

void TsubasaBoostsStart(id<TsubasaViewsHost> host, NSString* dir, id<TsubasaWindowDelegate> _Nullable (^delegate)(void)) {
  if (g_boosts) return;
  g_boosts = [[TsubasaBoosts alloc] initWithHost:host dir:dir delegate:delegate];
  // Pages restored before the boosts were read get them now.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [g_boosts applyEverywhere];
  });
}

void TsubasaBoostsTab(TsubasaTab tab, NSString* url, float loading) {
  [g_boosts tab:tab url:url loading:loading];
}

void TsubasaBoostsTabClosed(TsubasaTab tab) {
  if (!g_boosts) return;
  [g_boosts->_state removeObjectForKey:@(tab)];
  [g_boosts->_urls removeObjectForKey:@(tab)];
  [g_boosts->_loading removeObject:@(tab)];
  [g_boosts->_epoch removeObjectForKey:@(tab)];
  [g_boosts->_peek removeObject:@(tab)];
}

NSDictionary<NSString*, id>* TsubasaBoostsTabState(TsubasaTab tab) {
  if (!g_boosts) return nil;
  NSArray* applied = g_boosts->_state[@(tab)][@"applied"];
  if (![applied isKindOfClass:NSArray.class] || !applied.count) return nil;
  BOOL broken = NO;
  for (NSString* bid in applied) broken |= [[g_boosts find:bid][@"status"] isEqualToString:@"broken"];
  return @{@"count" : @(applied.count), @"broken" : @(broken), @"peek" : @([g_boosts->_peek containsObject:@(tab)])};
}

NSArray<NSDictionary*>* TsubasaBoostRows(void) {
  return g_boosts ? [g_boosts->_all copy] : @[];
}

NSString* TsubasaBoostPermissions(NSDictionary* boost) {
  return [g_boosts permissions:boost] ?: @"";
}

void TsubasaBoostSetOn(NSString* bid, BOOL on) {
  [g_boosts setOn:bid on:on];
}

BOOL TsubasaBoostRemove(NSString* bid) {
  return [g_boosts remove:bid];
}

BOOL TsubasaBoostUndo(NSString* bid) {
  return [g_boosts undo:bid];
}

void TsubasaBoostsZap(TsubasaTab tab) {
  [g_boosts zap:tab];
}

void TsubasaBoostsPeek(TsubasaTab tab) {
  [g_boosts peek:tab];
}

// Export: the boosts as a file to share (no versions, no state).
NSData* TsubasaBoostsExport(NSArray<NSString*>* _Nullable ids) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* b in TsubasaBoostRows()) {
    if (ids && ![ids containsObject:b[@"id"]]) continue;
    NSMutableDictionary* x = [NSMutableDictionary dictionary];
    for (NSString* k in @[ @"name", @"intent", @"scope", @"kind", @"css", @"js", @"zaps", @"checks", @"action", @"sensitive" ]) {
      if (b[k]) x[k] = b[k];
    }
    [out addObject:x];
  }
  return [NSJSONSerialization dataWithJSONObject:@{@"tsubasaBoosts" : @1, @"boosts" : out}
                                         options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                           error:nil];
}

// Import: what's in a file, to show before keeping it (nil: not a boosts file).
NSArray<NSDictionary*>* _Nullable TsubasaBoostsRead(NSData* data) {
  NSDictionary* d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  if (![d isKindOfClass:NSDictionary.class] || ![d[@"boosts"] isKindOfClass:NSArray.class]) return nil;
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* b in d[@"boosts"]) {
    if (![b isKindOfClass:NSDictionary.class] || ![b[@"name"] isKindOfClass:NSString.class] || ScopeProblem(b[@"scope"])) continue;
    NSString* kind = b[@"kind"];
    if (![@[ @"style", @"zap", @"script", @"action" ] containsObject:kind]) continue;
    [out addObject:b];
  }
  return out;
}

// Keeps imported boosts: ones that run code come in off (the person turns them on after reading).
NSUInteger TsubasaBoostsImport(NSArray<NSDictionary*>* boosts) {
  if (!g_boosts) return 0;
  for (NSDictionary* in in boosts) {
    NSMutableDictionary* b = [g_boosts mutable:in];
    b[@"id"] = [g_boosts newId];
    b[@"on"] = @([in[@"kind"] isEqualToString:@"style"] || [in[@"kind"] isEqualToString:@"zap"]);
    b[@"made"] = @"imported";
    b[@"status"] = @"new";
    b[@"created"] = @(NSDate.date.timeIntervalSince1970);
    if ([b[@"zaps"] isKindOfClass:NSArray.class]) b[@"css"] = CSSForZaps(b[@"zaps"]);
    [b removeObjectForKey:@"versions"];
    b[@"versions"] = [NSMutableArray array];
    [g_boosts->_all addObject:b];
  }
  [g_boosts save];
  [g_boosts applyEverywhere];
  return boosts.count;
}

// A boost's code tried on a page (the agent's): applied with the page's other boosts, its checks
// run 0.8 s later. `done`: nil when it works, else what's wrong.
static void TryOnPage(TsubasaTab tab, NSDictionary* boost, NSString* url, void (^done)(NSString* _Nullable problem, NSDictionary* _Nullable state)) {
  NSString* tryId = [NSString stringWithFormat:@"try-%@", boost[@"id"] ?: @"new"];
  NSMutableDictionary* b = [boost mutableCopy];
  b[@"id"] = tryId;
  // A boost being edited doesn't also run as it was.
  NSMutableArray* keep = [NSMutableArray array];
  for (NSDictionary* x in [g_boosts boostsFor:url]) {
    if (![x[@"id"] isEqualToString:boost[@"id"]]) [keep addObject:x];
  }
  NSString* js = nil;
  {
    NSMutableArray* list = [NSMutableArray array];
    for (NSDictionary* x in [keep arrayByAddingObject:b]) {
      NSMutableArray* checks = [NSMutableArray array];
      for (NSDictionary* c in x[@"checks"]) [checks addObject:c[@"js"] ?: @"false"];
      NSString* scope = x[@"scope"] ?: @"";
      // Tried here whatever its scope says (a kind is judged in the page, as it will be).
      [list addObject:@{
        @"id" : x[@"id"],
        @"css" : x[@"css"] ?: @"",
        @"js" : [x[@"kind"] isEqualToString:@"script"] ? (x[@"js"] ?: @"") : @"",
        @"kind" : x == b ? @"" : ([scope hasPrefix:@"kind:"] ? [scope substringFromIndex:5] : @""),
        @"checks" : checks,
        @"sensitive" : @([x[@"sensitive"] boolValue]),
      }];
    }
    NSData* d = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
    js = [kRuntime stringByReplacingOccurrencesOfString:@"LIST" withString:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]];
  }
  // Its code must at least compile.
  NSMutableString* compile = [NSMutableString stringWithString:@"(() => { const bad = [];"];
  if ([b[@"kind"] isEqualToString:@"script"]) {
    [compile appendFormat:@" try { new Function('d', %@); } catch (e) { bad.push('js: ' + e.message); }", JSONString(b[@"js"] ?: @"")];
  } else if ([b[@"kind"] isEqualToString:@"action"]) {
    // Actions may await.
    [compile appendFormat:@" try { new (Object.getPrototypeOf(async function () {}).constructor)('d', 'args', %@); } catch (e) { bad.push('js: ' + e.message); }",
                          JSONString(b[@"js"] ?: @"")];
  }
  for (NSDictionary* c in b[@"checks"]) {
    [compile appendFormat:@" try { new Function('d', 'return (' + %@ + ');'); } catch (e) { bad.push('check “' + %@ + '”: ' + e.message); }", JSONString(c[@"js"] ?: @""),
                          JSONString(c[@"what"] ?: @"")];
  }
  if ([b[@"css"] length]) {
    [compile appendFormat:@" try { new CSSStyleSheet().replaceSync(%@); } catch (e) { bad.push('css: ' + e.message); }", JSONString(b[@"css"])];
  }
  [compile appendString:@" return bad.join('\\n'); })()"];
  [g_boosts script:compile
               tab:tab
              done:^(id bad) {
                // The compile check always answers a string: none means the page is busy or gone.
                if (![bad isKindOfClass:NSString.class]) return done(@"the page didn't answer (it may be busy or have navigated): try again", nil);
                if ([bad length]) return done(bad, nil);
                if ([b[@"kind"] isEqualToString:@"action"]) return done(nil, nil);  // runs only when asked
                [g_boosts script:js
                             tab:tab
                            done:^(id) {
                              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                [g_boosts script:@"({check: __tsb.check(), state: __tsb.state()})"
                                             tab:tab
                                            done:^(id v) {
                                              if (![v isKindOfClass:NSDictionary.class]) return done(@"the page didn't answer (it may be busy or have navigated): try again", nil);
                                              NSDictionary* state = v[@"state"];
                                              NSString* err = state[@"errors"][tryId];
                                              if (err) return done([NSString stringWithFormat:@"it failed on the page: %@", err], state);
                                              NSArray* r = v[@"check"][tryId];
                                              NSMutableArray* failed = [NSMutableArray array];
                                              for (NSUInteger i = 0; i < r.count && i < [b[@"checks"] count]; ++i) {
                                                if (![r[i] boolValue]) [failed addObject:b[@"checks"][i][@"what"]];
                                              }
                                              if (failed.count) {
                                                return done([NSString stringWithFormat:@"applied, but its checks fail here: %@ (fix the boost or the check)",
                                                                                       [failed componentsJoinedByString:@"; "]],
                                                            state);
                                              }
                                              done(nil, state);
                                            }];
                              });
                            }];
              }];
}

// An action's answer (it may be async: the browser's runner doesn't wait, so it lands in a global).
static void PollAction(TsubasaTab tab, NSString* key, int tries, void (^ok)(NSString*), void (^fail)(NSString*)) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [g_boosts script:[NSString stringWithFormat:@"globalThis.__tsb && __tsb.acts ? __tsb.acts['%@'] : undefined", key]
                 tab:tab
                done:^(id v) {
                  if ([v isKindOfClass:NSString.class]) {
                    if ([v hasPrefix:@"error: "]) return fail([v substringFromIndex:7]);
                    return ok(v);
                  }
                  if (tries >= 100) return fail(@"the action didn't finish in 20 s");
                  PollAction(tab, key, tries + 1, ok, fail);
                }];
  });
}

// `tsubasa boost …` from the agent socket. Page-less ones answer at once; `add`, `edit`, `try`,
// `check`, `act`, `actions`, `list here` use the page (`tab`, with its address `url`).
void TsubasaBoostCommand(NSArray<NSString*>* args, TsubasaTab tab, NSString* _Nullable url, NSString* agent,
                         void (^ok)(NSString*), void (^fail)(NSString*)) {
  if (!g_boosts) return fail(@"boosts aren't ready yet");
  NSString* sub = args.firstObject ?: @"list";
  NSString* problem = nil;
  NSString* out = [g_boosts command:args fail:&problem];
  if (out) return ok(out);
  if (problem) return fail(problem);
  if (!tab || ![url hasPrefix:@"http"]) return fail(@"that needs a web page: tsubasa open <url> first (or -t <page>)");
  if ([sub isEqualToString:@"list"]) return ok([g_boosts listFor:url]);
  if ([sub isEqualToString:@"actions"]) {
    NSMutableArray* lines = [NSMutableArray array];
    for (NSDictionary* b in g_boosts->_all) {
      if ([b[@"kind"] isEqualToString:@"action"] && [b[@"on"] boolValue] && ScopeCovers(b[@"scope"], url)) {
        [lines addObject:[NSString stringWithFormat:@"%@: %@", b[@"action"], b[@"intent"] ?: b[@"name"]]];
      }
    }
    return ok(lines.count ? [lines componentsJoinedByString:@"\n"] : @"no actions for this page");
  }
  if ([sub isEqualToString:@"act"]) {
    NSDictionary* b = args.count > 1 ? [g_boosts find:args[1]] : nil;
    if (!b || ![b[@"kind"] isEqualToString:@"action"]) return fail(@"no such action here (tsubasa boost actions)");
    if (![b[@"on"] boolValue]) return fail(@"that action is turned off (the person's Settings › Boosts)");
    if (!ScopeCovers(b[@"scope"], url)) return fail([NSString stringWithFormat:@"that action is for %@, not this page", b[@"scope"]]);
    NSArray* rest = args.count > 2 ? [args subarrayWithRange:NSMakeRange(2, args.count - 2)] : @[];
    NSString* js = [NSString stringWithFormat:@"(async () => { try { const r = await (new Function('d', 'args', 'return (async () => {' + %@ + '})()'))(document, %@);"
                                              @" return r === undefined ? 'done' : (typeof r === 'string' ? r : JSON.stringify(r)); } catch (e) { return 'error: ' + e.message; } })()",
                                              JSONString(b[@"js"]), [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rest options:0 error:nil]
                                                                                           encoding:NSUTF8StringEncoding]];
    // Results come back through a global: the browser's runner doesn't wait for promises.
    NSString* key = [NSString stringWithFormat:@"a%u", arc4random()];
    NSString* wrapped = [NSString stringWithFormat:@"(() => { const B = globalThis.__tsb || (globalThis.__tsb = {ran: {}, peek: false}); B.acts = B.acts || {};"
                                                   @" B.acts['%@'] = null; %@.then(v => { B.acts['%@'] = String(v); }); return 1; })()",
                                                   key, js, key];
    [g_boosts script:wrapped tab:tab done:nil];
    return PollAction(tab, key, 0, ok, fail);
  }
  if ([sub isEqualToString:@"check"]) {
    NSDictionary* b = args.count > 1 ? [g_boosts find:args[1]] : nil;
    if (!b) return fail(@"no such boost (tsubasa boost list)");
    return TryOnPage(tab, b, url, ^(NSString* p, NSDictionary*) {
      p ? fail(p) : ok([NSString stringWithFormat:@"%@ works on this page: its checks pass", b[@"id"]]);
    });
  }
  const BOOL add = [sub isEqualToString:@"add"], edit = [sub isEqualToString:@"edit"], trying = [sub isEqualToString:@"try"];
  if (!add && !edit && !trying) {
    return fail(@"boost list [here] | show <id> | add \"<name>\" <scope> --intent \"<their words>\" [--css …] [--zap <selector>]… [--js …] "
                @"[--check \"<what>\" '<js over d>']… [--sensitive] | edit <id> [same flags] | try [same flags] | check <id> | on|off|remove|undo <id> | "
                @"actions | act <name> [args…] | kinds");
  }
  NSMutableArray* positional = [NSMutableArray array];
  NSString* error = nil;
  NSDictionary* f = [g_boosts flags:args from:1 positional:positional error:&error];
  if (!f) return fail(error);
  NSMutableDictionary* b = nil;
  if (edit) {
    NSMutableDictionary* old = positional.count ? [g_boosts find:positional[0]] : nil;
    if (!old) return fail(@"edit <id> [flags]: no such boost (tsubasa boost list)");
    b = [g_boosts mutable:old];
    if (positional.count > 1) b[@"name"] = positional[1];
  } else {
    b = [g_boosts mutable:@{@"id" : @"new", @"on" : @YES}];
    if (positional.count) b[@"name"] = positional[0];
    if (positional.count > 1) b[@"scope"] = positional[1];
  }
  for (NSString* k in @[ @"css", @"js", @"intent", @"name", @"scope", @"kind", @"action", @"sensitive" ]) {
    if (f[k]) b[k] = f[k];
  }
  for (NSString* k in @[ @"css", @"js" ]) {
    NSString* more = f[[@"more-" stringByAppendingString:k]];
    if (more) b[k] = [[(b[k] ?: @"") stringByAppendingString:[b[k] length] ? @"\n" : @""] stringByAppendingString:more];
  }
  if (f[@"checks"]) b[@"checks"] = [f[@"checks"] mutableCopy];
  if (f[@"zaps"]) {
    NSMutableArray* z = [NSMutableArray arrayWithArray:edit && [b[@"zaps"] isKindOfClass:NSArray.class] ? b[@"zaps"] : @[]];
    for (NSString* s in f[@"zaps"]) {
      if (![z containsObject:s]) [z addObject:s];
    }
    b[@"zaps"] = z;
  }
  if ([b[@"scope"] isEqualToString:@"here"]) b[@"scope"] = HostOf(url);
  if (!b[@"kind"]) {
    b[@"kind"] = b[@"action"] ? @"action" : [b[@"js"] length] ? @"script" : [b[@"zaps"] count] && ![b[@"css"] length] ? @"zap" : @"style";
  }
  NSString* kind = b[@"kind"];
  if (![@[ @"style", @"zap", @"script", @"action" ] containsObject:kind]) return fail(@"--kind style|zap|script|action");
  if ([kind isEqualToString:@"zap"]) {
    if (![b[@"zaps"] count]) return fail(@"a zap boost needs --zap '<selector>' (one per thing to hide)");
    b[@"css"] = CSSForZaps(b[@"zaps"]);
  }
  if ([kind isEqualToString:@"style"] && ![b[@"css"] length]) return fail(@"a style boost needs --css");
  if (([kind isEqualToString:@"script"] || [kind isEqualToString:@"action"]) && ![b[@"js"] length]) return fail(@"it needs --js");
  if ([kind isEqualToString:@"action"]) {
    NSString* name = b[@"action"];
    if (![name isKindOfClass:NSString.class] || ![name rangeOfString:@"^[a-z0-9][a-z0-9_.-]{1,48}$" options:NSRegularExpressionSearch].length) {
      return fail(@"an action needs --action <name> (like github.approve: lowercase, dots)");
    }
    for (NSDictionary* x in g_boosts->_all) {
      if ([x[@"action"] isEqualToString:name] && ![x[@"id"] isEqualToString:b[@"id"]]) return fail(@"there's an action by that name already");
    }
  }
  if (!trying) {
    if (![b[@"name"] length]) return fail(@"add \"<name>\" <scope> …: a short name the person will see");
    if (![b[@"intent"] length]) return fail(@"--intent \"<what it's for, in the person's words>\": it's what a repair works from");
    NSString* sp = ScopeProblem(b[@"scope"]);
    if (sp) return fail(sp);
    if (![kind isEqualToString:@"action"] && ![b[@"checks"] count]) {
      return fail(@"at least one --check \"<what>\" '<js expression over d, true while the boost works>' (say what it does, "
                  @"not that the code ran: e.g. !d.querySelector('ytd-reel-shelf-renderer')?.checkVisibility())");
    }
    if (![b[@"scope"] hasPrefix:@"kind:"] && !ScopeCovers(b[@"scope"], url)) {
      return fail([NSString stringWithFormat:@"try it on a page it's for: this one (%@) isn't covered by %@", HostOf(url), b[@"scope"]]);
    }
  }
  TryOnPage(tab, b, url, ^(NSString* p, NSDictionary* state) {
    if (p) return fail(p);
    id ms = state[@"ms"][[NSString stringWithFormat:@"try-%@", b[@"id"]]];
    NSString* cost = ms ? [NSString stringWithFormat:@" (%.1f ms)", [ms doubleValue]] : @"";
    if (trying) {
      return ok([NSString stringWithFormat:@"applied to this page only%@; checks pass. Look with `snap`/`shot`; `boost add` keeps it.", cost]);
    }
    NSMutableDictionary* kept = edit ? [g_boosts find:b[@"id"]] : nil;
    if (kept) {
      [g_boosts keepVersion:kept by:agent];
      for (NSString* k in b) {
        if (![k isEqualToString:@"versions"]) kept[k] = b[k];
      }
    } else {
      kept = b;
      kept[@"id"] = [g_boosts newId];
      kept[@"made"] = agent;
      kept[@"created"] = @(NSDate.date.timeIntervalSince1970);
      [g_boosts->_all addObject:kept];
    }
    kept[@"status"] = @"ok";
    [kept removeObjectForKey:@"fails"];
    [kept removeObjectForKey:@"broken"];
    kept[@"changed"] = @(NSDate.date.timeIntervalSince1970);
    [g_boosts save];
    [g_boosts applyEverywhere];
    NSUInteger open = 0;
    for (const TsubasaPageInfo& pg : [g_boosts pages]) {
      if (pg.url && ScopeCovers(kept[@"scope"], @(pg.url))) ++open;
    }
    ok([NSString stringWithFormat:@"%@ %@%@: checks pass. %@ The person sees it in the page's menu › Boosts and Settings › Boosts%@.",
                                  edit ? @"updated" : @"kept", kept[@"id"], cost,
                                  [kind isEqualToString:@"action"] ? @"Agents run it with `tsubasa boost act`." :
                                  open ? [NSString stringWithFormat:@"Applied to %lu open page%@.", (unsigned long)open, open == 1 ? @"" : @"s"] : @"",
                                  edit ? @"; `boost undo` goes back" : @""]);
  });
}


// --- Writing one yourself: the editor (the page's Boosts menu, Settings › Boosts) ---

@interface TsubasaBoostEditor : NSObject
@end

@implementation TsubasaBoostEditor {
 @public
  NSPanel* _panel;
  NSTextField *_name, *_scope, *_intent, *_problem;
  NSPopUpButton* _kind;
  NSTextView* _code;
  NSButton* _sensitive;
  NSString* _bid;       // editing this one (nil: a new one)
  TsubasaTab _tab;      // the page it was opened from (0: none)
  NSString* _url;
}

static TsubasaBoostEditor* g_editor;

static NSTextField* EditorLabel(NSString* text) {
  NSTextField* l = [NSTextField labelWithString:text];
  l.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  l.textColor = NSColor.secondaryLabelColor;
  return l;
}

static NSTextField* EditorField(NSString* value, NSString* placeholder) {
  NSTextField* f = [NSTextField textFieldWithString:value ?: @""];
  f.placeholderString = placeholder;
  f.font = [NSFont systemFontOfSize:13];
  return f;
}

- (instancetype)initWithBoost:(NSDictionary*)b tab:(TsubasaTab)tab url:(NSString*)url {
  if (!(self = [super init])) return nil;
  _bid = b[@"id"];
  _tab = tab;
  _url = url;
  const CGFloat W = 580, H = 520, P = 20;
  _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, W, H)
                                      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
  _panel.title = b ? @"Edit Boost" : @"New Boost";
  _panel.minSize = NSMakeSize(460, 420);
  NSView* v = _panel.contentView;
  NSString* site = [url hasPrefix:@"http"] ? HostOf(url) : @"";
  NSTextField* title = [NSTextField labelWithString:b ? @"Edit boost" : @"Write a boost"];
  title.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
  NSTextField* sub = [NSTextField wrappingLabelWithString:@"Your own CSS or JavaScript for a site, kept and applied on every visit. Seen only in your Tsubasa."];
  sub.font = [NSFont systemFontOfSize:12];
  sub.textColor = NSColor.secondaryLabelColor;
  _name = EditorField(b[@"name"], @"Name, e.g. Wider YouTube");
  _scope = EditorField(b ? b[@"scope"] : site, @"youtube.com · github.com/*/pulls · kind:recipe · *");
  _intent = EditorField(b[@"intent"], @"What it's for (optional; lets an agent repair it later)");
  _kind = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  [_kind addItemsWithTitles:@[ @"CSS: how the page looks", @"JavaScript: runs on the page" ]];
  const BOOL js = [b[@"kind"] isEqualToString:@"script"] || [b[@"kind"] isEqualToString:@"action"];
  [_kind selectItemAtIndex:js ? 1 : 0];
  _kind.enabled = ![b[@"kind"] isEqualToString:@"action"];
  _kind.target = self;
  _kind.action = @selector(kindChanged:);
  NSScrollView* scroll = [NSTextView scrollableTextView];
  _code = scroll.documentView;
  _code.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
  _code.automaticQuoteSubstitutionEnabled = NO;
  _code.automaticDashSubstitutionEnabled = NO;
  _code.automaticTextReplacementEnabled = NO;
  _code.automaticSpellingCorrectionEnabled = NO;
  _code.continuousSpellCheckingEnabled = NO;
  _code.richText = NO;
  _code.allowsUndo = YES;
  _code.textContainerInset = NSMakeSize(4, 6);
  _code.string = (js ? b[@"js"] : b[@"css"]) ?: @"";
  scroll.borderType = NSBezelBorder;
  _sensitive = [NSButton checkboxWithTitle:@"Also on sign-in and payment pages" target:nil action:nil];
  _sensitive.state = [b[@"sensitive"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  _problem = [NSTextField wrappingLabelWithString:@""];
  _problem.textColor = NSColor.systemRedColor;
  _problem.font = [NSFont systemFontOfSize:12];
  NSButton* save = [NSButton buttonWithTitle:@"Save" target:self action:@selector(save:)];
  save.keyEquivalent = @"\r";
  NSButton* cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
  cancel.keyEquivalent = @"\033";
  NSButton* tryIt = [NSButton buttonWithTitle:@"Try on Page" target:self action:@selector(tryIt:)];
  tryIt.hidden = !tab;
  // Laid out top to bottom; the code grows with the panel.
  NSArray* rows = @[ @[ EditorLabel(@"Name"), _name ], @[ EditorLabel(@"Where"), _scope ], @[ EditorLabel(@"Kind"), _kind ],
                     @[ EditorLabel(@"What for"), _intent ] ];
  for (NSView* x in @[ title, sub, scroll, _sensitive, _problem, save, cancel, tryIt ]) {
    x.translatesAutoresizingMaskIntoConstraints = NO;
    [v addSubview:x];
  }
  NSMutableArray* cs = [NSMutableArray array];
  [cs addObjectsFromArray:@[
    [title.topAnchor constraintEqualToAnchor:v.topAnchor constant:P], [title.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
    [sub.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:4], [sub.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
    [sub.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-P],
  ]];
  NSView* above = sub;
  for (NSArray* r in rows) {
    NSView* label = r[0], *field = r[1];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [v addSubview:label];
    [v addSubview:field];
    [cs addObjectsFromArray:@[
      [field.topAnchor constraintEqualToAnchor:above.bottomAnchor constant:above == sub ? 16 : 10],
      [field.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P + 80],
      [field.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-P],
      [label.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
      [label.centerYAnchor constraintEqualToAnchor:field.centerYAnchor],
    ]];
    above = field;
  }
  [cs addObjectsFromArray:@[
    [scroll.topAnchor constraintEqualToAnchor:above.bottomAnchor constant:12],
    [scroll.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
    [scroll.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-P],
    [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:140],
    [_sensitive.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:10],
    [_sensitive.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
    [_problem.topAnchor constraintEqualToAnchor:_sensitive.bottomAnchor constant:8],
    [_problem.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
    [_problem.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-P],
    [save.topAnchor constraintEqualToAnchor:_problem.bottomAnchor constant:10],
    [save.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-P],
    [save.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-P],
    [cancel.centerYAnchor constraintEqualToAnchor:save.centerYAnchor],
    [cancel.trailingAnchor constraintEqualToAnchor:save.leadingAnchor constant:-8],
    [tryIt.centerYAnchor constraintEqualToAnchor:save.centerYAnchor],
    [tryIt.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:P],
  ]];
  [NSLayoutConstraint activateConstraints:cs];
  [self kindChanged:nil];
  return self;
}

- (void)kindChanged:(id)sender {
  _sensitive.hidden = _kind.indexOfSelectedItem != 1;
}

// What's in the fields, as a boost (nil and a problem shown when something's missing).
- (NSMutableDictionary*)boost {
  NSString* name = [_name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  NSString* scope = [_scope.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  NSString* code = _code.string;
  NSString* problem = !name.length ? @"Give it a name." : ScopeProblem(scope);
  if (!problem && ![code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) problem = @"Write some code.";
  if (problem) {
    _problem.stringValue = problem;
    return nil;
  }
  NSDictionary* old = _bid ? [g_boosts find:_bid] : nil;
  NSMutableDictionary* b = old ? [g_boosts mutable:old] : [g_boosts mutable:@{@"id" : @"new", @"on" : @YES, @"made" : @"you"}];
  const BOOL js = _kind.indexOfSelectedItem == 1;
  b[@"name"] = name;
  b[@"scope"] = scope;
  b[@"intent"] = _intent.stringValue.length ? _intent.stringValue : name;
  if ([b[@"kind"] isEqualToString:@"action"]) {
    b[@"js"] = code;
  } else if (js) {
    b[@"kind"] = @"script";
    b[@"js"] = code;
    [b removeObjectForKey:@"css"];
  } else {
    b[@"kind"] = @"style";  // a hand-edited zap becomes plain CSS
    b[@"css"] = code;
    [b removeObjectForKey:@"js"];
    [b removeObjectForKey:@"zaps"];
  }
  b[@"sensitive"] = @(js && _sensitive.state == NSControlStateValueOn);
  return b;
}

- (void)tryIt:(id)sender {
  NSMutableDictionary* b = [self boost];
  if (!b || !_tab) return;
  _problem.textColor = NSColor.secondaryLabelColor;
  _problem.stringValue = @"Trying…";
  __weak TsubasaBoostEditor* weak = self;
  TryOnPage(_tab, b, _url, ^(NSString* p, NSDictionary*) {
    TsubasaBoostEditor* me = weak;
    if (!me) return;
    me->_problem.textColor = p ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    me->_problem.stringValue = p ?: @"Applied to this page. Save keeps it.";
  });
}

- (void)save:(id)sender {
  NSMutableDictionary* b = [self boost];
  if (!b) return;
  // CSS and JavaScript must at least compile: checked in the page when there's one.
  if (_tab && [_url hasPrefix:@"http"]) {
    __weak TsubasaBoostEditor* weak = self;
    _problem.textColor = NSColor.secondaryLabelColor;
    _problem.stringValue = @"Checking…";
    TryOnPage(_tab, b, _url, ^(NSString* p, NSDictionary*) {
      TsubasaBoostEditor* me = weak;
      if (!me) return;
      if (p && ![p hasPrefix:@"applied, but"]) {
        me->_problem.textColor = NSColor.systemRedColor;
        me->_problem.stringValue = p;
        return;
      }
      [me keep:b];
    });
    return;
  }
  [self keep:b];
}

- (void)keep:(NSMutableDictionary*)b {
  NSMutableDictionary* kept = _bid ? [g_boosts find:_bid] : nil;
  if (kept) {
    [g_boosts keepVersion:kept by:@"you"];
    for (NSString* k in @[ @"css", @"js", @"zaps" ]) [kept removeObjectForKey:k];
    for (NSString* k in b) {
      if (![k isEqualToString:@"versions"]) kept[k] = b[k];
    }
  } else {
    kept = b;
    kept[@"id"] = [g_boosts newId];
    kept[@"created"] = @(NSDate.date.timeIntervalSince1970);
    [g_boosts->_all addObject:kept];
  }
  kept[@"status"] = [kept[@"checks"] count] ? @"new" : @"ok";
  [kept removeObjectForKey:@"fails"];
  [kept removeObjectForKey:@"broken"];
  kept[@"changed"] = @(NSDate.date.timeIntervalSince1970);
  [g_boosts save];
  [g_boosts applyEverywhere];
  [self close];
}

- (void)cancel:(id)sender {
  [self close];
}

- (void)close {
  NSWindow* parent = _panel.sheetParent;
  if (parent) {
    [parent endSheet:_panel];
  } else {
    [_panel orderOut:nil];
  }
  if (g_editor == self) g_editor = nil;
}

@end

void TsubasaBoostEdit(NSWindow* _Nullable parent, TsubasaTab tab, NSString* _Nullable bid) {
  if (!g_boosts) return;
  [g_editor close];
  NSString* url = tab ? g_boosts->_urls[@(tab)] : nil;
  if (tab && !url.length) {
    for (const TsubasaPageInfo& p : [g_boosts pages]) {
      if (p.id == tab && p.url) url = @(p.url);
    }
  }
  NSDictionary* b = bid ? [g_boosts find:bid] : nil;
  g_editor = [[TsubasaBoostEditor alloc] initWithBoost:b tab:tab url:url ?: @""];
  if (parent) {
    [parent beginSheet:g_editor->_panel completionHandler:nil];
  } else {
    [g_editor->_panel center];
    [g_editor->_panel makeKeyAndOrderFront:nil];
  }
  [g_editor->_panel makeFirstResponder:b ? g_editor->_code : g_editor->_name];
}

// --- The page's Boosts menu (its menu, and the grip's wand) ---

@interface TsubasaBoostMenuAction : NSObject
@property(copy) void (^block)(void);
- (void)fire:(id)sender;
@end
@implementation TsubasaBoostMenuAction
- (void)fire:(id)sender {
  if (self.block) self.block();
}
@end

static NSMenuItem* BoostItem(NSString* title, NSString* symbol, void (^block)(void)) {
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:@selector(fire:) keyEquivalent:@""];
  TsubasaBoostMenuAction* a = [[TsubasaBoostMenuAction alloc] init];
  a.block = block;
  item.target = a;
  item.representedObject = a;
  if (symbol) item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  return item;
}

NSMenu* TsubasaBoostsMenu(id<TsubasaViewsHost> host, TsubasaTab tab, NSString* _Nullable url) {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Boosts"];
  if (!g_boosts) return menu;
  if (!url.length) url = g_boosts->_urls[@(tab)];
  if (!url.length) {
    for (const TsubasaPageInfo& p : [g_boosts pages]) {
      if (p.id == tab && p.url) url = @(p.url);
    }
  }
  url = url ?: @"";
  NSArray* applied = g_boosts->_state[@(tab)][@"applied"];
  NSString* kind = g_boosts->_state[@(tab)][@"kind"];
  NSMutableArray* here = [NSMutableArray array];
  for (NSDictionary* b in g_boosts->_all) {
    if ([b[@"kind"] isEqualToString:@"action"]) continue;
    NSString* scope = b[@"scope"];
    const BOOL covers = [scope hasPrefix:@"kind:"] ? ([kind isKindOfClass:NSString.class] && [scope isEqualToString:[@"kind:" stringByAppendingString:kind]])
                                                   : ScopeCovers(scope, url);
    if (covers || [applied containsObject:b[@"id"]]) [here addObject:b];
  }
  __weak id<TsubasaViewsHost> weakHost = host;
  for (NSDictionary* b in here) {
    NSString* bid = b[@"id"];
    const BOOL on = [b[@"on"] boolValue], broken = [b[@"status"] isEqualToString:@"broken"];
    NSMenuItem* it = BoostItem(broken ? [NSString stringWithFormat:@"%@ — broken", b[@"name"]] : b[@"name"], nil, ^{
      TsubasaBoostSetOn(bid, !on);
    });
    it.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    it.toolTip = [NSString stringWithFormat:@"%@\n%@ · %@", b[@"intent"] ?: @"", b[@"scope"], TsubasaBoostPermissions(b)];
    [menu addItem:it];
    if (broken) {
      NSMenuItem* fix = BoostItem([NSString stringWithFormat:@"Repair “%@”…", Short(b[@"name"], 30)], @"wrench.and.screwdriver", ^{
        id<TsubasaViewsHost> h = weakHost;
        NSDictionary* br = b[@"broken"];
        NSString* ask = [NSString stringWithFormat:
                                      @"Repair my boost %@ (“%@”) on this page. What it's for: %@. It stopped working here (failing: %@). "
                                      @"Read it with `tsubasa boost show %@`, look at the page as it is now, then fix it with `tsubasa boost edit %@ …` "
                                      @"(keep what it's for; update the checks if the page changed how they should look).",
                                      bid, b[@"name"], b[@"intent"], [br[@"failed"] componentsJoinedByString:@"; "] ?: @"its checks", bid, bid];
        if ([h respondsToSelector:@selector(boostWithAgent:text:send:)]) [h boostWithAgent:tab text:ask send:YES];
      });
      fix.indentationLevel = 1;
      [menu addItem:fix];
    }
  }
  if (here.count) [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:BoostItem(@"Boost this page…", @"sparkles", ^{
          id<TsubasaViewsHost> h = weakHost;
          if ([h respondsToSelector:@selector(boostWithAgent:text:send:)]) [h boostWithAgent:tab text:@"Boost this page: " send:NO];
        })];
  [menu addItem:BoostItem(@"Hide elements…", @"eye.slash", ^{
          TsubasaBoostsZap(tab);
        })];
  [menu addItem:BoostItem(@"Write a boost…", @"chevron.left.forwardslash.chevron.right", ^{
          id<TsubasaViewsHost> h = weakHost;
          TsubasaBoostEdit(h.window, tab, nil);
        })];
  if (here.count) {
    NSMenuItem* edit = [[NSMenuItem alloc] initWithTitle:@"Edit a boost" action:nil keyEquivalent:@""];
    edit.image = [NSImage imageWithSystemSymbolName:@"pencil" accessibilityDescription:nil];
    edit.submenu = [[NSMenu alloc] initWithTitle:@"Edit a boost"];
    for (NSDictionary* b in here) {
      NSString* bid = b[@"id"];
      [edit.submenu addItem:BoostItem([NSString stringWithFormat:@"%@…", b[@"name"]], nil, ^{
                      id<TsubasaViewsHost> h = weakHost;
                      TsubasaBoostEdit(h.window, tab, bid);
                    })];
    }
    [menu addItem:edit];
  }
  if (applied.count) {
    const BOOL peek = [g_boosts->_peek containsObject:@(tab)];
    [menu addItem:BoostItem(peek ? @"Show boosted" : @"Show original", peek ? @"wand.and.stars" : @"eye", ^{
            TsubasaBoostsPeek(tab);
          })];
  }
  [menu addItem:BoostItem(@"All boosts…", @"slider.horizontal.3", ^{
          id<TsubasaViewsHost> h = weakHost;
          [h showSettings:4];
        })];
  return menu;
}

// --- For the browser (boosts.patch): a page's script as it commits ---

extern "C" __attribute__((visibility("default"))) char* tsubasa_boosts_script(const char* url) {
  if (!g_boosts || !url) return nullptr;
  NSString* js = [g_boosts scriptFor:@(url) extra:nil];
  return js ? strdup(js.UTF8String) : nullptr;
}

extern "C" __attribute__((visibility("default"))) void tsubasa_boosts_free(char* s) {
  free(s);
}
