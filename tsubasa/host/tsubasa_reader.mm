// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Reader: a page's article on its own. Defuddle (host/reader, MIT) finds the article in the page as
// it is now, in Tsubasa's isolated world, with nothing sent anywhere; it shows over the page in a
// dialog of its own (a shadow tree, so neither's styles reach the other). The article is the site's:
// scripts, frames, forms and event handlers are taken out before it's shown. Esc or Reader again
// brings the page back, where it was.

#import <AppKit/AppKit.h>

#include <dlfcn.h>
#include <mach-o/getsect.h>

#import "tsubasa_views.h"
#import "tsubasa_window.h"

namespace {

NSString* const kLookKey = @"TsubasaReaderLook";

// The library as linked in (section __reader, build.sh).
NSString* Library() {
  static NSString* text;
  if (text) return text;
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&Library), &info) || !info.dli_fbase) return nil;
  unsigned long size = 0;
  const uint8_t* bytes = getsectiondata(static_cast<const struct mach_header_64*>(info.dli_fbase), "__TSUBASA", "__reader", &size);
  if (!bytes || !size) return nil;
  return text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding];
}

// Closes Reader if it's open ("off"); says whether Defuddle is in this page already ("ready", "need").
NSString* const kToggle = @R"JS((() => {
  const open = globalThis.__tsubasaReader;
  if (open && open.isConnected) { open.remove(); return 'off'; }
  return typeof Defuddle === 'undefined' ? 'need' : 'ready';
})())JS";

NSString* const kIsOpen = @"!!(globalThis.__tsubasaReader && globalThis.__tsubasaReader.isConnected)";

// Shows the article; "none" when there's nothing to read. LOOK is the look as JSON.
NSString* const kShow = @R"JS(((look) => {
  let r;
  // (A page that requires Trusted Types lets no script write HTML, this one included: none.)
  try { r = new Defuddle(document, { url: location.href, useAsync: false }).parse(); } catch (e) { return 'none'; }
  // An inert document: nothing in it loads or runs.
  const doc = document.implementation.createHTMLDocument('');
  const box = doc.createElement('article');
  box.innerHTML = r.content || '';
  for (const e of box.querySelectorAll('script,style,link,meta,base,iframe,frame,object,embed,form,input,button,select,textarea,template,dialog,portal')) {
    if (e.tagName === 'FORM') e.replaceWith(...e.childNodes); else e.remove();
  }
  for (const e of box.querySelectorAll('*')) {
    for (const a of [...e.attributes]) {
      const n = a.name.toLowerCase();
      if (n.startsWith('on') || n === 'style' || n === 'class' || n === 'id' || n === 'slot' || n === 'autoplay' ||
          (/^(href|src|xlink:href|action|poster)$/.test(n) && /^\s*(javascript|vbscript|data:text)/i.test(a.value.replace(/[\u0000-\u0020]/g, '')))) {
        e.removeAttribute(a.name);
      }
    }
  }
  const words = (box.textContent.match(/\S+/g) || []).length;
  // CJK text has few spaces: its length counts too.
  if (words < 60 && box.textContent.trim().length < 400) return 'none';
  const make = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; };
  const host = make('tsubasa-reader');
  const root = host.attachShadow({ mode: 'closed' });
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`
    :host { all: initial; }
    dialog { position: fixed; inset: 0; width: 100%; height: 100%; max-width: none; max-height: none; margin: 0; border: 0;
      padding: 64px 28px 120px; box-sizing: border-box; overflow: auto; overscroll-behavior: contain; outline: none;
      background: var(--bg); color: var(--fg); font: var(--size)/1.62 -apple-system, system-ui, sans-serif;
      overflow-wrap: break-word; -webkit-font-smoothing: antialiased; }
    dialog::backdrop { background: var(--bg); }
    dialog, dialog::backdrop { --bg: #fbfbfa; --fg: #1d1d1f; color-scheme: light; }
    dialog.sepia, dialog.sepia::backdrop { --bg: #f6eedd; --fg: #40331f; }
    dialog.dark, dialog.dark::backdrop { --bg: #1b1b1d; --fg: #e3e3e6; color-scheme: dark; }
    @media (prefers-color-scheme: dark) { dialog.auto, dialog.auto::backdrop { --bg: #1b1b1d; --fg: #e3e3e6; color-scheme: dark; } }
    dialog.serif { font-family: ui-serif, "New York", Georgia, serif; }
    header, article { max-width: 36em; margin: 0 auto; }
    h1 { font: 700 1.7em/1.2 -apple-system, system-ui, sans-serif; letter-spacing: -.015em; margin: .25em 0 .35em; text-wrap: balance; }
    dialog.serif h1, dialog.serif h2, dialog.serif h3 { font-family: ui-serif, "New York", Georgia, serif; }
    h2, h3, h4 { line-height: 1.3; margin: 1.6em 0 .5em; }
    .site, .by { font-family: -apple-system, system-ui, sans-serif; margin: 0; opacity: .62; }
    .site { font-size: .74em; font-weight: 600; }
    .by { font-size: .82em; margin-bottom: 2em; }
    img, video, svg, picture { max-width: 100%; height: auto; border-radius: 10px; }
    figure { margin: 1.6em 0; } figcaption { font-size: .8em; opacity: .65; margin-top: .4em; }
    a { color: inherit; text-decoration-color: color-mix(in srgb, currentColor 40%, transparent); text-underline-offset: .15em; }
    a:hover { text-decoration-color: currentColor; }
    blockquote { margin: 1.4em 0; padding-left: 1em; border-left: 3px solid color-mix(in srgb, currentColor 25%, transparent); opacity: .85; }
    pre, code { font: .86em/1.5 ui-monospace, "SF Mono", Menlo, monospace; }
    pre { overflow-x: auto; padding: 1em; border-radius: 10px; background: color-mix(in srgb, currentColor 7%, transparent); }
    table { border-collapse: collapse; display: block; overflow-x: auto; font-size: .9em; }
    th, td { border: 1px solid color-mix(in srgb, currentColor 20%, transparent); padding: .4em .7em; text-align: left; }
    hr { border: 0; border-top: 1px solid color-mix(in srgb, currentColor 20%, transparent); margin: 2em 0; }
    @media print { dialog, dialog.dark, dialog.sepia, dialog.auto { --bg: #fff; --fg: #000; position: absolute; height: auto; overflow: visible; padding: 0; } }
  `);
  root.adoptedStyleSheets = [sheet];
  const d = make('dialog');
  d.lang = r.language || document.documentElement.lang || '';
  d.dir = document.documentElement.dir || (document.body && getComputedStyle(document.body).direction) || '';
  d.setAttribute('aria-label', 'Reader');
  d.tabIndex = -1;
  const head = make('header');
  const count = Math.max(words, box.textContent.length / 6);
  head.append(make('p', 'site', `${r.site || location.hostname.replace(/^www\./, '')} · ${Math.max(1, Math.round(count / 230))} min read`));
  head.append(make('h1', '', r.title || document.title || ''));
  const by = [r.author, (r.published || '').split('T')[0]].filter(Boolean).join(' · ');
  if (by) head.append(make('p', 'by', by));
  d.append(head, document.adoptNode(box));
  root.append(d);
  // The look can change while it shows (applyLook), and the page behind doesn't print with it.
  host.applyLook = (l) => { d.className = `${l.theme}${l.serif ? ' serif' : ''}`; d.style.setProperty('--size', `${l.size}px`); };
  host.applyLook(look);
  const page = new CSSStyleSheet();
  page.replaceSync('@media print { body > *, html > *:not(body):not(tsubasa-reader) { display: none !important; } html, body { height: auto !important; overflow: visible !important; } }');
  const sheets = document.adoptedStyleSheets;
  document.adoptedStyleSheets = [...sheets, page];
  const gone = host.remove.bind(host);
  host.remove = () => { document.adoptedStyleSheets = [...document.adoptedStyleSheets].filter((s) => s !== page); gone(); };
  d.addEventListener('close', () => host.remove());
  // A link to a place in the page: the page has it, not the article.
  d.addEventListener('click', (e) => {
    const a = e.composedPath().find((n) => n.tagName === 'A');
    if (a && a.hash && a.href.split('#')[0] === location.href.split('#')[0]) host.remove();
  });
  document.documentElement.append(host);
  d.showModal();
  d.focus();
  d.scrollTop = 0;
  globalThis.__tsubasaReader = host;
  return 'on';
})(LOOK))JS";

NSString* Json(NSDictionary* d) {
  NSData* data = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSDictionary* Clean(NSDictionary* d) {
  NSString* theme = [d[@"theme"] isKindOfClass:NSString.class] ? d[@"theme"] : @"auto";
  if (![@[ @"auto", @"light", @"sepia", @"dark" ] containsObject:theme]) theme = @"auto";
  const double size = [d[@"size"] isKindOfClass:NSNumber.class] ? [d[@"size"] doubleValue] : 19;
  const BOOL serif = [d[@"serif"] isKindOfClass:NSNumber.class] ? [d[@"serif"] boolValue] : NO;
  return @{@"theme" : theme, @"size" : @(MIN(32, MAX(13, round(size)))), @"serif" : @(serif)};
}

}  // namespace

NSDictionary<NSString*, id>* TsubasaReaderLook(void) {
  return Clean([NSUserDefaults.standardUserDefaults dictionaryForKey:kLookKey]);
}

void TsubasaSetReaderLook(NSDictionary<NSString*, id>* look, id<TsubasaWindowDelegate> d, TsubasaTab tab) {
  look = Clean(look);
  [NSUserDefaults.standardUserDefaults setObject:look forKey:kLookKey];
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) return;
  [d tsubasaRunScript:[NSString stringWithFormat:@"{ const h = globalThis.__tsubasaReader; if (h && h.isConnected) h.applyLook(%@); }", Json(look)]
                inTab:tab
                 done:^(id){
                 }];
}

void TsubasaReaderIsOpen(id<TsubasaWindowDelegate> d, TsubasaTab tab, void (^done)(BOOL open)) {
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) return done(NO);
  [d tsubasaRunScript:kIsOpen inTab:tab done:^(id v) { done([v isKindOfClass:NSNumber.class] && [v boolValue]); }];
}

void TsubasaToggleReader(id<TsubasaWindowDelegate> d, TsubasaTab tab, void (^done)(TsubasaReaderResult result)) {
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) return done(TsubasaReaderNothing);
  __weak id<TsubasaWindowDelegate> weak = d;
  [d tsubasaRunScript:kToggle
                inTab:tab
                 done:^(id v) {
                   if ([v isEqual:@"off"]) return done(TsubasaReaderOff);
                   id<TsubasaWindowDelegate> to = weak;
                   NSString* lib = [v isEqual:@"need"] ? Library() : @"";
                   if (!to || !lib || ![v isKindOfClass:NSString.class]) return done(TsubasaReaderNothing);
                   NSString* show = [kShow stringByReplacingOccurrencesOfString:@"(LOOK)" withString:[NSString stringWithFormat:@"(%@)", Json(TsubasaReaderLook())]];
                   [to tsubasaRunScript:[lib stringByAppendingFormat:@"\n;%@", show]
                                  inTab:tab
                                   done:^(id r) { done([r isEqual:@"on"] ? TsubasaReaderOn : TsubasaReaderNothing); }];
                 }];
}
