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
  if (open && open.isConnected && !open.leaving) { open.leave(); return 'off'; }
  if (open && open.isConnected) open.remove();
  return typeof Defuddle === 'undefined' ? 'need' : 'ready';
})())JS";

NSString* const kIsOpen = @"!!(globalThis.__tsubasaReader && globalThis.__tsubasaReader.isConnected && !globalThis.__tsubasaReader.leaving)";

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
    dialog::backdrop { background: transparent; }
    dialog { transition: background-color .3s, color .3s; }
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
  host.remove = () => { if (!host.isConnected) return; document.adoptedStyleSheets = [...document.adoptedStyleSheets].filter((s) => s !== page); gone(); };
  d.addEventListener('close', () => host.remove());
  // A link to a place in the page: the page has it, not the article.
  d.addEventListener('click', (e) => {
    const a = e.composedPath().find((n) => n.tagName === 'A');
    if (a && a.hash && a.href.split('#')[0] === location.href.split('#')[0]) host.remove();
  });
  // Where the article is in the page now: Reader grows out of it, and folds back into it.
  const same = (a, b) => a && b && a === b;
  const plain = (e) => (e.textContent || '').replace(/\s+/g, ' ').trim().toLowerCase();
  const start = (e) => plain(e).slice(0, 80);
  const samples = [...box.querySelectorAll('p,li,h2,h3,blockquote')].filter((e) => plain(e).length > 30);
  const wanted = new Map(samples.map((e) => [start(e), e]));
  const found = [];
  for (const e of document.querySelectorAll('p,li,h2,h3,blockquote')) {
    const mine = wanted.get(start(e));
    if (mine) found.push([e, mine]);
    if (found.length > 400) break;
  }
  const heading = [...document.querySelectorAll('h1,h2')].find((e) => same(plain(e), plain(head.querySelector('h1'))) && e.getBoundingClientRect().width > 0);
  const place = () => {
    let l = innerWidth, t = innerHeight, rr = 0, b = 0;
    for (const e of [heading, ...found.map(([e]) => e)]) {
      const q = e && e.getBoundingClientRect();
      if (!q || !q.width || !q.height) continue;
      l = Math.min(l, q.left); t = Math.min(t, q.top); rr = Math.max(rr, q.right); b = Math.max(b, q.bottom);
    }
    if (rr <= l || b <= 0 || t >= innerHeight) { l = innerWidth * .2; rr = innerWidth * .8; t = innerHeight * .12; b = innerHeight; }
    const pad = 24;
    return `inset(${Math.max(0, t - pad)}px ${Math.max(0, innerWidth - rr - pad)}px ${Math.max(0, innerHeight - b - pad)}px ${Math.max(0, l - pad)}px round 18px)`;
  };
  const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
  // The paragraph being read (the first one whole on the screen) stays in sight.
  const reading = scrollY > 200 && found.find(([e]) => { const q = e.getBoundingClientRect(); return q.top >= 40 && q.top < innerHeight * .7; });
  document.documentElement.append(host);
  const from = place();
  d.showModal();
  d.focus({ preventScroll: true });
  d.scrollTop = reading ? Math.max(0, reading[1].getBoundingClientRect().top - reading[0].getBoundingClientRect().top + d.scrollTop) : 0;
  const ease = 'cubic-bezier(.22,.9,.24,1)';
  const title = head.querySelector('h1');
  const letters = (e) => { const r = document.createRange(); r.selectNodeContents(e); return r.getBoundingClientRect(); };
  // The title's flight, from the page's own to Reader's (or back): the same words, laid exactly over
  // the page's at its end of it, in their colour. The page's own hides meanwhile.
  const flight = () => {
    const a = heading && letters(heading), z = letters(title);
    if (!a || !a.width || !z.width || a.bottom < 0 || a.top > innerHeight || z.bottom < 0) return null;
    const k = Math.min(4, Math.max(.3, a.width / z.width));
    // Set over different lines, the words can't lie on each other.
    if (Math.abs(a.height / k - z.height) > z.height * .45) return null;
    return { transform: `translate(${a.left - z.left}px, ${a.top + a.height / 2 - z.top - (z.height * k) / 2 + (z.top - title.getBoundingClientRect().top) * (1 - k)}px) scale(${k})`, transformOrigin: '0 0', color: getComputedStyle(heading).color };
  };
  const hide = (e, ms) => e.animate([{ opacity: 0, outlineOffset: '0px' }, { opacity: 0, outlineOffset: '1px' }], { duration: ms });
  const paper = () => getComputedStyle(d).backgroundColor;
  const clear = (c) => c.replace(/^rgb\(([^)]*)\)$/, (_, v) => `rgba(${v.replace(/\s+/g, ',').replace(/,+/g, ',')},0)`);
  const texts = () => [...head.querySelectorAll('p'), ...box.children].filter((e) => { const q = e.getBoundingClientRect(); return q.bottom > 0 && q.top < innerHeight; }).slice(0, 24);
  if (calm) {
    d.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 160 });
  } else {
    // The article's own place turns to paper at once, and the paper opens out over the page.
    const full = 'inset(0px 0px 0px 0px round 0px)', c = paper(), ms = 520;
    d.animate([{ backgroundColor: clear(c) }, { backgroundColor: c }], { duration: 130, easing: 'ease-out' });
    d.animate([{ clipPath: from }, { clipPath: full }], { duration: ms, easing: 'cubic-bezier(.3,.7,.15,1)' });
    const f = flight();
    if (f) hide(heading, ms);
    title.animate([f || { transform: 'translateY(14px)', opacity: 0 }, { transform: 'none', transformOrigin: '0 0' }], { duration: ms, easing: 'cubic-bezier(.3,.7,.15,1)' });
    // The text settles onto it, a line after another. (The outline, which there isn't, keeps this in
    // step with the paper: with only what the compositor can animate, it would run ahead of it.)
    texts().forEach((e, n) => e.animate([{ transform: 'translateY(16px)', opacity: 0, outlineOffset: '0px' }, { transform: 'none', opacity: getComputedStyle(e).opacity, outlineOffset: '1px' }],
                                        { duration: 420, delay: 130 + 26 * n, easing: ease, fill: 'backwards' }));
  }
  host.leave = () => {
    if (host.leaving) return;
    host.leaving = true;
    const end = () => host.remove();
    d.style.pointerEvents = 'none';
    let a;
    if (calm) {
      a = d.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 140, fill: 'forwards' });
    } else {
      // Back the same way: the text goes, the paper folds to the article's place, and the page is there.
      const c = paper(), ms = 340, back = 'cubic-bezier(.45,0,.2,1)';
      const f = flight();
      for (const e of texts()) e.animate([{ outlineOffset: '0px' }, { opacity: 0, outlineOffset: '1px' }], { duration: 110, fill: 'forwards' });
      if (f) hide(heading, ms);
      title.animate(f ? [{ transform: 'none', transformOrigin: '0 0' }, f] : [{}, { opacity: 0 }], { duration: f ? ms : 110, easing: back, fill: 'forwards' });
      d.animate([{ backgroundColor: c }, { backgroundColor: c, offset: .5 }, { backgroundColor: clear(c) }], { duration: ms, fill: 'forwards' });
      a = d.animate([{ clipPath: 'inset(0px 0px 0px 0px round 0px)' }, { clipPath: place() }], { duration: ms, easing: back, fill: 'forwards' });
    }
    a.onfinish = a.oncancel = end;
    // Off screen nothing animates: it goes all the same.
    setTimeout(end, 700);
  };
  // Esc folds it back too, rather than cutting.
  d.addEventListener('cancel', (e) => { e.preventDefault(); host.leave(); });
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
