// Fit: how wide a site is built for. A script in Tsubasa's isolated world measures how far the
// page's content reaches across it (text, pictures and controls in its first few screens; not
// full-width backgrounds, nor things fixed over it like cookie bars and chat buttons), and whether
// a centred column of it is held narrower than it wants (its max-width, when the page is shown
// narrower than that). The page then fits that width with a margin each side; a site whose
// content fills any width (a map, a mail app) fills the strip.

#import <AppKit/AppKit.h>

#include <cmath>

#import "tsubasa_views.h"
#import "tsubasa_window.h"

namespace {

// Returns {w, held, fill, vw, dpr} in the page's CSS pixels, or null when there's nothing to
// measure yet: w the content's width with a margin each side; held how wide a column held narrower
// than it wants would be (0: none); fill whether the content reaches both edges.
NSString* const kMeasure = @R"JS((() => {
  const de = document.documentElement, body = document.body;
  if (!body || !de) return null;
  const vw = de.clientWidth, vh = innerHeight;
  if (vw < 200 || vh < 100) return null;
  const limit = vh * 3, gutter = 24;
  // Wider than the window already (a fixed-width layout): it's held.
  let held = de.scrollWidth > vw + 8 && de.scrollWidth < vw * 2 ? de.scrollWidth : 0;
  const fixedCache = new Map();
  const fixed = (el) => {
    const chain = [];
    let hit = false;
    for (let e = el; e && e !== body && e !== de; e = e.parentElement) {
      if (fixedCache.has(e)) { hit = fixedCache.get(e); break; }
      chain.push(e);
      const p = getComputedStyle(e).position;
      if (p === 'fixed') { hit = true; break; }
    }
    for (const e of chain) fixedCache.set(e, hit);
    return hit;
  };
  const leafy = new Set(['IMG', 'VIDEO', 'CANVAS', 'svg', 'SVG', 'INPUT', 'TEXTAREA', 'SELECT', 'BUTTON', 'IFRAME', 'PICTURE']);
  const lefts = [], rights = [];
  const all = body.getElementsByTagName('*');
  const n = Math.min(all.length, 6000);
  for (let i = 0; i < n; i++) {
    const el = all[i];
    const r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2 || r.bottom < 0 || r.top > limit || r.right <= 0 || r.left >= vw) continue;
    // A column held narrower than it wants (max-width in pixels): the site is built wider.
    if (r.width >= vw * 0.6) {
      const mw = parseFloat(getComputedStyle(el).maxWidth);
      if (mw > r.width + 2 && mw <= 3000 && !fixed(el)) held = Math.max(held, mw + 2 * gutter);
    }
    let has = leafy.has(el.tagName);
    if (!has) {
      for (let c = el.firstChild; c; c = c.nextSibling) {
        if (c.nodeType === 3 && c.data.trim()) { has = true; break; }
      }
    }
    if (!has || r.width >= vw - 2 || fixed(el)) continue;
    lefts.push(Math.max(0, r.left));
    rights.push(Math.min(vw, r.right));
  }
  // Too little to go by (a bot check, a sign-in box): it would set the whole site's width.
  if (lefts.length < 20) return null;
  lefts.sort((a, b) => a - b);
  rights.sort((a, b) => a - b);
  // A stray outlier or two doesn't count (a skip link parked at the edge, a badge).
  const cut = lefts.length >= 40 ? Math.floor(lefts.length * 0.02) : 0;
  const L = lefts[cut], R = rights[rights.length - 1 - cut];
  const centred = Math.abs(L - (vw - R)) <= Math.max(32, vw * 0.04);
  const w = Math.min(vw, centred ? R - L + 2 * gutter : R + gutter);
  return { w, held, fill: L <= 40 && R >= vw - 40, vw, dpr: devicePixelRatio };
})())JS";

}  // namespace

void TsubasaMeasureSite(id<TsubasaWindowDelegate> d, TsubasaTab tab, CGFloat backing, BOOL final, void (^done)(CGFloat points)) {
  void (^reply)(CGFloat) = [done copy];
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) {
    reply(-1);
    return;
  }
  [d tsubasaRunScript:kMeasure
                inTab:tab
                 done:^(id result) {
                   NSDictionary* r = [result isKindOfClass:NSDictionary.class] ? result : nil;
                   const double w = [r[@"w"] doubleValue], held = [r[@"held"] doubleValue], vw = [r[@"vw"] doubleValue];
                   const double dpr = [r[@"dpr"] doubleValue];
                   if (!r || !std::isfinite(w) || w <= 0 || !std::isfinite(held)) {
                     reply(-1);
                     return;
                   }
                   // Only empty space beside the content says how wide the site is built for: a
                   // page whose content fills it (or is held narrower) may be built wider, and is
                   // measured again as wide as the strip. There, filling it means any width.
                   const BOOL fills = [r[@"fill"] boolValue] || w >= vw * 0.85;
                   if (!final && (fills || held > 0)) {
                     reply(kTsubasaFitWider);
                     return;
                   }
                   if ([r[@"fill"] boolValue]) {
                     reply(kTsubasaFitFill);
                     return;
                   }
                   // CSS pixels to points: the page's zoom is its pixel ratio over the screen's.
                   const double zoom = dpr > 0 && backing > 0 ? dpr / backing : 1;
                   reply(std::ceil(std::max(w, held) * zoom));
                 }];
}
