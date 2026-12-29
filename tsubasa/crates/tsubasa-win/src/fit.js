// How far a page's content reaches (the Mac's, tsubasa_fit.mm): {w, held, fill, vw, dpr} in CSS
// pixels, or null when there's nothing to measure yet.
(() => {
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
})()
