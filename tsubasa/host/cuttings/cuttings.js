// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The page's side of Cuttings (host/tsubasa_cuttings.mm), in Tsubasa's isolated world: picking a piece
// of the page, saying how to find it again, and finding it, in the page or in a copy of it loaded out
// of sight for its picture.
(() => {
  if (globalThis.__tsubasaCut) return;
  const C = (globalThis.__tsubasaCut = { state: null });
  const plain = (s) => (s || '').replace(/\s+/g, ' ').trim();
  const all = (s) => { try { return [...document.querySelectorAll(s)]; } catch { return []; } };
  const shown = (e) => { const q = e.getBoundingClientRect(); return q.width >= 8 && q.height >= 8; };

  // --- How to find it again ---

  // Class names made by a build change with the next one.
  const made = (c) => c.length > 24 || /\d{3,}|^css-|^sc-|^jsx-|^_|__[a-z0-9]{4,}|^[a-z]{1,3}-[a-z0-9]{5,}$|[A-Za-z]+[0-9]+[A-Za-z]+[0-9]/.test(c);
  const quote = (v) => `"${v.replace(/["\\]/g, '\\$&')}"`;
  const own = (e) => {
    if (e.id && /^[A-Za-z][\w-]{0,40}$/.test(e.id) && !/\d{4,}/.test(e.id)) return `#${CSS.escape(e.id)}`;
    for (const a of ['data-testid', 'data-test', 'data-qa', 'aria-label', 'itemprop', 'role', 'name', 'data-component', 'data-module']) {
      const v = e.getAttribute(a);
      if (v && v.length < 60 && all(`${e.localName}[${a}=${quote(v)}]`).length <= 3) return `${e.localName}[${a}=${quote(v)}]`;
    }
    return e.localName + [...e.classList].filter((c) => !made(c)).slice(0, 2).map((c) => `.${CSS.escape(c)}`).join('');
  };
  // By what it is, going up to what's around it as far as it takes to be the only one.
  const byName = (el) => {
    let s = own(el), e = el;
    for (let i = 0; all(s).length > 1 && i < 6 && e.parentElement && e.parentElement !== document.documentElement; i++) {
      const p = e.parentElement, same = [...p.children].filter((c) => c.localName === e.localName);
      if (same.length > 1 && !/^#/.test(own(e))) s = s.replace(own(e), `${own(e)}:nth-of-type(${same.indexOf(e) + 1})`);
      if (all(s).length <= 1) break;
      s = `${own(p)} > ${s}`;
      e = p;
    }
    return s;
  };
  // By where it is, from the nearest thing with a name of its own.
  const byPlace = (el) => {
    const steps = [];
    let e = el;
    for (; e && e !== document.body; e = e.parentElement) {
      if (/^#/.test(own(e))) {
        steps.unshift(own(e));
        return steps.join(' > ');
      }
      steps.unshift(`${e.localName}:nth-child(${[...e.parentElement.children].indexOf(e) + 1})`);
    }
    return `body > ${steps.join(' > ')}`;
  };
  const heading = (el) => {
    const inside = el.querySelector('h1,h2,h3,h4,h5,h6,[role=heading],caption,legend');
    if (inside && plain(inside.textContent)) return { text: plain(inside.textContent).slice(0, 80), inside: true };
    let last = null;
    for (const h of all('h1,h2,h3,h4,h5,h6,[role=heading]')) {
      if (h.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING) last = h; else break;
    }
    return last && plain(last.textContent) ? { text: plain(last.textContent).slice(0, 80), inside: false } : null;
  };
  const words = (s) => new Set(plain(s).toLowerCase().split(/[^\p{L}]+/u).filter((w) => w.length > 2).slice(0, 60));
  const describe = (el) => {
    const q = el.getBoundingClientRect();
    return { css: [...new Set([byName(el), byPlace(el)])], tag: el.localName, w: Math.round(q.width), h: Math.round(q.height), heading: heading(el), words: [...words(el.textContent)] };
  };

  // How much an element is like the one that was cut: what it says changes (that's the point), its
  // kind, its size and what it's called much less.
  const like = (e, d) => {
    const q = e.getBoundingClientRect();
    let s = e.localName === d.tag ? 2 : 0;
    const w = q.width / d.w, h = q.height / d.h;
    s += w > 0.75 && w < 1.34 ? 2 : w > 0.4 && w < 2.5 ? 0 : -3;
    s += h > 0.6 && h < 1.7 ? 1 : h > 0.2 && h < 5 ? 0 : -2;
    if (d.heading) s += plain(heading(e)?.text).slice(0, 80) === d.heading.text ? 3 : 0;
    const now = words(e.textContent), had = d.words.filter((x) => now.has(x)).length;
    if (d.words.length > 2) s += had / d.words.length > 0.5 ? 3 : had / d.words.length > 0.15 ? 1 : 0;
    return s;
  };
  // The piece in this page, or null: rather nothing than another part of it.
  C.look = (d) => {
    const seen = new Map();
    const add = (e, more) => { if (e && shown(e) && !seen.has(e)) seen.set(e, like(e, d) + more); };
    d.css.forEach((s, i) => { const m = all(s); m.slice(0, 40).forEach((e) => add(e, m.length === 1 ? (i ? 1 : 2) : 0)); });
    // Its name and its place are both gone: under the heading it was under.
    if (d.heading) {
      for (const h of all('h1,h2,h3,h4,h5,h6,[role=heading],caption,legend').filter((h) => plain(h.textContent).slice(0, 80) === d.heading.text)) {
        for (let e = d.heading.inside ? h.parentElement : h.nextElementSibling, n = 0; e && e !== document.body && n < 6; e = d.heading.inside ? e.parentElement : e.nextElementSibling, n++) {
          add(e.localName === d.tag ? e : e.querySelector(d.tag), 0);
        }
      }
    }
    const [best] = [...seen].sort((a, b) => b[1] - a[1]);
    return best && best[1] >= 4 ? best[0] : null;
  };

  // --- Its picture, in a copy of the page nobody sees ---

  let tries = 0;
  // Where it is ({x, y, w, h}) once it's there and drawn, in points for a page `wide` points wide;
  // null until then.
  C.take = (d, wide) => {
    const el = C.look(d);
    if (!el) return null;
    if ([...el.querySelectorAll('img')].some((i) => i.loading === 'lazy')) for (const i of el.querySelectorAll('img')) i.loading = 'eager';
    el.scrollIntoView({ block: 'start', behavior: 'instant' });
    const waiting = [...el.querySelectorAll('img')].some((i) => i.src && !i.complete) || document.fonts.status === 'loading';
    if (waiting && ++tries < 8) return null;
    const q = el.getBoundingClientRect(), k = wide / innerWidth;
    // The card rounds its own corners.
    el.style.setProperty('border-radius', '0', 'important');
    // What floats over it (a header that stays, a cookie notice) isn't part of it.
    for (const [fx, fy] of [[.5, .02], [.5, .5], [.1, .1], [.9, .1], [.1, .9], [.9, .9], [.5, .98]]) {
      for (let n = 0; n < 4; n++) {
        const over = document.elementFromPoint(q.left + q.width * fx, q.top + q.height * fy);
        if (!over || el.contains(over) || over.contains(el)) break;
        let top = over;
        while (top.parentElement && !top.parentElement.contains(el)) top = top.parentElement;
        top.style.setProperty('visibility', 'hidden', 'important');
      }
    }
    return { x: Math.max(0, q.left) * k, y: Math.max(0, q.top) * k, w: q.width * k, h: q.height * k };
  };

  // --- Going to it, in the page itself ---

  C.show = (d) => {
    const el = C.look(d);
    if (!el) return false;
    const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
    el.scrollIntoView({ block: el.getBoundingClientRect().height > innerHeight * 0.8 ? 'start' : 'center', behavior: calm ? 'auto' : 'smooth' });
    const q = getComputedStyle(el).borderRadius;
    el.animate([{ boxShadow: '0 0 0 3px #ffc53d, 0 0 26px #ffc53d88', borderRadius: q === '0px' ? '6px' : q }, { boxShadow: '0 0 0 3px #ffc53d00, 0 0 26px #ffc53d00', borderRadius: q === '0px' ? '6px' : q }], { duration: 1800, delay: 350, easing: 'ease-in', fill: 'backwards' });
    return true;
  };

  // --- Picking ---

  // Something worth keeping: not a word or an icon, but what it's in.
  const worth = (el) => {
    for (; el && el !== document.body && el !== document.documentElement; el = el.parentElement) {
      const q = el.getBoundingClientRect();
      if (q.width >= 60 && q.height >= 24 && !/^inline$/.test(getComputedStyle(el).display) && !/^(path|g|tbody|thead)$/.test(el.localName)) return el;
    }
    return null;
  };

  // An agent's piece: an element it has a ref for (`el`), or by `what`: a selector, else words on the
  // page. What it is and how to find it again, or {error}.
  const TITLES = 'h1,h2,h3,h4,h5,h6,[role=heading],caption,legend';
  C.of = (el, what) => {
    let many = 0;
    if (!el) {
      const hits = all(what).filter(shown);
      if (hits.length) { el = hits[0]; many = hits.length; }
    }
    const exact = el && many;
    if (!el) {
      const want = plain(what).toLowerCase(), says = (e) => plain(e.textContent).toLowerCase();
      const has = all('body *').filter((e) => !/^(script|style|noscript|template)$/.test(e.localName) && shown(e) && says(e).includes(want));
      const deep = has.filter((e) => ![...e.children].some((c) => has.includes(c)));
      el = deep.find((e) => says(e) === want) || deep[0];
      if (!el) return { error: 'nothing on the page matches that: a ref, a CSS selector, or words it shows' };
      many = deep.length;
    }
    // A title is asked for with what's under it.
    const title = !exact && el.closest(TITLES);
    if (title) {
      let e = title;
      while (e.parentElement && e.parentElement !== document.body && plain(e.textContent) === plain(title.textContent)) e = e.parentElement;
      const alone = e.getBoundingClientRect().height > innerHeight * 1.2 || e.querySelectorAll('h1,h2,h3,h4,h5,h6,[role=heading]').length > 1 || plain(e.textContent) === plain(title.textContent);
      el = alone && title.nextElementSibling && shown(title.nextElementSibling) ? title.nextElementSibling : e;
    } else if (!exact) el = worth(el);
    if (!el || el === document.body || el === document.documentElement) return { error: 'that is the whole page: name a part of it' };
    const q = el.getBoundingClientRect();
    if (q.height > 2400) return { error: `that is ${Math.round(q.height)} px tall: name a smaller part of it` };
    const find = describe(el);
    return { find, title: plain(heading(el)?.text) || document.title, url: location.href, wide: innerWidth, tall: innerHeight, dpr: devicePixelRatio, w: q.width, h: q.height, many, says: plain(el.innerText).slice(0, 240) };
  };

  C.pick = () => {
    if (C.state && !C.state.done) return 'already';
    const S = (C.state = { done: false });
    const ui = document.createElement('tsubasa-cut');
    const root = ui.attachShadow({ mode: 'closed' });
    const css = new CSSStyleSheet();
    css.replaceSync(`:host{all:initial;position:fixed;inset:0;z-index:2147483647;pointer-events:none}
      i{position:fixed;border-radius:8px;box-shadow:0 0 0 2px #ffc53d,0 0 0 200vmax rgb(0 0 0/.34),0 10px 40px rgb(0 0 0/.35);transition:all .12s cubic-bezier(.2,.8,.2,1);opacity:0}
      p{position:fixed;left:50%;top:14px;transform:translateX(-50%);margin:0;padding:8px 14px;border-radius:999px;background:rgb(24 24 28/.92);color:#fff;font:600 12.5px/1.3 -apple-system,system-ui,sans-serif;box-shadow:0 6px 24px rgb(0 0 0/.35);white-space:nowrap}
      p span{opacity:.6;font-weight:500}`);
    root.adoptedStyleSheets = [css];
    const box = document.createElement('i'), tip = document.createElement('p'), more = document.createElement('span');
    more.textContent = '  ↑ bigger · ↓ smaller · esc';
    tip.append('Click the piece to keep', more);
    root.append(box, tip);
    document.documentElement.append(ui);
    let at = null, down = [];
    const show = (el) => {
      at = el;
      if (!el) return void (box.style.opacity = 0);
      const q = el.getBoundingClientRect();
      Object.assign(box.style, { opacity: 1, left: `${q.left}px`, top: `${q.top}px`, width: `${q.width}px`, height: `${q.height}px` });
    };
    const stop = (e) => (e.preventDefault(), e.stopPropagation(), e.stopImmediatePropagation());
    const move = (e) => { down = []; const el = worth(document.elementFromPoint(e.clientX, e.clientY)); if (el && el !== at) show(el); };
    const again = () => at && show(at);
    const off = () => {
      ui.remove();
      for (const [t, f] of on) removeEventListener(t, f, true);
    };
    const keep = (el) => {
      off();
      const q = el.getBoundingClientRect();
      if (q.top < 0 || q.bottom > innerHeight) el.scrollIntoView({ block: q.height > innerHeight ? 'start' : 'nearest', behavior: 'instant' });
      const z = el.getBoundingClientRect();
      // Square while its picture's taken: the card rounds its own corners.
      el.animate([{ borderRadius: '0px' }, { borderRadius: '0px' }], { duration: 1200 });
      Object.assign(S, { find: describe(el), rect: [z.left, z.top, z.width, z.height], wide: innerWidth, tall: innerHeight, title: plain(heading(el)?.text) || document.title, url: location.href, done: true });
    };
    C.keep = keep;
    const key = (e) => {
      if (e.key === 'Escape') { stop(e); off(); S.done = true; }
      else if (e.key === 'Enter' && at) { stop(e); keep(at); }
      else if (e.key === 'ArrowUp' && at?.parentElement && at.parentElement !== document.body) { stop(e); down.push(at); show(at.parentElement); }
      else if (e.key === 'ArrowDown') { stop(e); if (down.length) show(down.pop()); }
    };
    const click = (e) => { stop(e); if (at) keep(at); };
    const on = [['mousemove', move], ['click', click], ['keydown', key], ['scroll', again], ...['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'auxclick', 'contextmenu'].map((t) => [t, stop])];
    for (const [t, f] of on) addEventListener(t, f, true);
    C.stopPicking = () => { off(); S.done = true; };
    return 'picking';
  };
})();
