// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The page's side of Tsubasa's memory (host/tsubasa_memory.mm), in Tsubasa's isolated world. It
// reads the page's text, shows what's new since the last visit, and draws the line in a feed below
// which everything has been seen. It changes nothing of the page's own: what's new is a custom
// highlight, and the line is an element of Tsubasa's over the page. Nothing here is sent anywhere.
(() => {
  if (globalThis.__tsubasaMemory) return;
  const M = (globalThis.__tsubasaMemory = {});
  const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;

  // A 53-bit hash (cyrb53): a block's mark.
  const mark = (s) => {
    let a = 0xdeadbeef, b = 0x41c6ce57;
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      a = Math.imul(a ^ c, 2654435761);
      b = Math.imul(b ^ c, 1597334677);
    }
    a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909);
    b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909);
    return 4294967296 * (2097151 & b) + (a >>> 0);
  };
  const plain = (s) => s.replace(/\s+/g, ' ').trim();

  // --- What mustn't be remembered ---

  // A page to sign in, pay or confirm on. (Its site's name is Tsubasa's to judge.)
  M.sensitive = () => {
    for (const e of document.querySelectorAll('input[type=password],input[autocomplete^=cc-],input[autocomplete=one-time-code],input[name*=cardnumber i],input[name*=cvv i],input[name*=cvc i]')) {
      if (e.getClientRects().length) return true;
    }
    return /(^|[/._-])(log-?in|sign-?in|sign-?up|oauth2?|authorize|2fa|otp|password|passwd|checkout|payments?|billing)([/._-]|$)/i.test(location.pathname);
  };

  // --- The page's text ---

  const SKIP = 'script,style,noscript,template,svg,canvas,select,textarea,input,button,[contenteditable=""],[contenteditable=true],[aria-hidden=true],tsubasa-reader,tsubasa-feed-end';
  const FRAME = 'nav,footer,[role=navigation],[role=contentinfo],[role=search],[role=menu],[role=menubar],[role=toolbar],[role=dialog]';
  const INLINE = /^(inline|contents|ruby)/;

  // The page's blocks of text, in order: {el, text, nodes}.
  const blocks = () => {
    const out = [], of = new Map(), blockOf = new Map(), skipped = new Map();
    const skips = (e) => {
      if (!e || e === document.body) return false;
      let s = skipped.get(e);
      if (s === undefined) skipped.set(e, (s = e.matches(SKIP) || e.matches(FRAME) || (e.tagName === 'HEADER' && e.parentElement === document.body) || skips(e.parentElement)));
      return s;
    };
    const block = (e) => {
      if (e === document.body || !e.parentElement) return e;
      let b = blockOf.get(e);
      if (!b) blockOf.set(e, (b = INLINE.test(getComputedStyle(e).display) ? block(e.parentElement) : e));
      return b;
    };
    if (!document.body) return out;
    const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let n = 0, chars = 0;
    for (let t = walk.nextNode(); t && n < 12000 && chars < 200000; t = walk.nextNode()) {
      const s = t.data;
      if (!/\S/.test(s)) continue;
      const p = t.parentElement;
      if (!p || skips(p)) continue;
      n++;
      const b = block(p);
      let o = of.get(b);
      if (!o) {
        of.set(b, (o = { el: b, text: '', nodes: [] }));
        out.push(o);
      }
      o.text += ` ${s}`;
      o.nodes.push(t);
      chars += s.length;
    }
    return out.filter((o) => (o.text = plain(o.text)).length > 2 && o.el.getClientRects().length);
  };

  const MONEY = /[$€£¥₹৳₩₽₺]\s?\d|\d\s?(usd|eur|gbp|bdt|inr|tk|taka|kr|zł)\b/i;
  const WHEN = /\b(\d+|an?|few)\s?(s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?|d|days?|w|wks?|weeks?|mo|months?|y|yrs?|years?)\b(\s+ago)?|\b(just now|yesterday|today|online|active)\b/gi;
  const COUNT = /\b[\d.,]+\s?[kmb]?\s*(views?|likes?|comments?|replies|reply|points?|votes?|shares?|reposts?|bookmarks?|followers?|reads?|claps?|stars?|watching|online|results?)\b/gi;
  // What a block says, without what changes by itself (how long ago, how many views); and the same
  // without any number at all.
  const said = (s) => plain(s.toLowerCase().replace(COUNT, '').replace(WHEN, ''));
  const shape = (s) => said(s).replace(/[\d.,:]+/g, '#');
  // Numbers alone, or next to nothing once those are gone, isn't something to point at.
  const telling = (s) => /\p{L}{3}/u.test(said(s)) || MONEY.test(s);
  const marksOf = (bs) => {
    const out = [];
    for (const b of bs) {
      const s = said(b.text);
      if (s) out.push(mark(s), mark(`#${shape(b.text)}`));
    }
    return [...new Set(out)].slice(0, 6000);
  };

  // The page now: what to remember of it.
  M.read = () => {
    const bs = blocks();
    let text = '';
    for (const b of bs) {
      if (text.length > 60000) break;
      text += `${b.text}\n`;
    }
    return { url: location.href, title: document.title, text, marks: marksOf(bs) };
  };

  // --- What changed ---

  const LEVELS = 6;  // of a highlight's strength, to fade by
  let fresh = [], at = -1, base = null, sheet = null, watching = 0;

  const dark = () => {
    for (const e of [document.body, document.documentElement]) {
      const c = e && getComputedStyle(e).backgroundColor.match(/[\d.]+/g);
      if (c && (c.length < 4 || +c[3] > 0.3)) return 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2] < 110;
    }
    return matchMedia('(prefers-color-scheme: dark)').matches && /dark/.test(getComputedStyle(document.documentElement).colorScheme);
  };
  const styles = () => {
    if (sheet) return;
    sheet = new CSSStyleSheet();
    const [rgb, most] = dark() ? ['255 200 90', 0.34] : ['255 196 40', 0.5];
    let css = '';
    for (let i = 1; i <= LEVELS; i++) {
      const a = (most * i) / LEVELS;
      css += `::highlight(tsubasa-new-${i}){background-color:rgb(${rgb} / ${a.toFixed(3)});text-shadow:0 0 ${(10 * i) / LEVELS}px rgb(${rgb} / ${(a * 0.9).toFixed(3)})}`;
    }
    sheet.replaceSync(css);
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
  };
  const level = (g, to) => {
    if (g.level === to) return;
    if (g.level) CSS.highlights.get(`tsubasa-new-${g.level}`)?.delete(g.range[0]), g.range.slice(1).forEach((r) => CSS.highlights.get(`tsubasa-new-${g.level}`)?.delete(r));
    g.level = to;
    if (!to) return;
    const name = `tsubasa-new-${to}`;
    if (!CSS.highlights.has(name)) CSS.highlights.set(name, new Highlight());
    for (const r of g.range) CSS.highlights.get(name).add(r);
  };
  const fade = (g, to, ms) => {
    clearInterval(g.timer);
    if (calm || document.hidden) return level(g, to);
    const step = () => {
      if (g.level === to) return clearInterval(g.timer);
      level(g, g.level + Math.sign(to - g.level));
    };
    g.timer = setInterval(step, Math.max(30, ms / LEVELS));
    step();
  };

  // One thing that's new: a post, a comment, a row, or paragraphs next to each other.
  const ITEM = 'article,li,tr,dd,[role=article],[role=listitem],[role=row],[role=comment]';

  // Compares the page with the marks it had. {new, total, mostly}.
  M.compare = (marks) => {
    if (marks) base = new Set(marks);
    if (!base || !base.size || !globalThis.Highlight) return { new: 0 };
    // New posts are what a feed is for: lit, they'd be most of it. Its line says where they end.
    if (isFeed()) {
      M.clear();
      return { new: 0, feed: true };
    }
    const bs = blocks().filter((b) => telling(b.text));
    const news = bs.filter((b) => {
      if (base.has(mark(said(b.text)))) return false;
      // Only its numbers are different: a price is news, a counter isn't.
      return MONEY.test(b.text) || !base.has(mark(`#${shape(b.text)}`));
    });
    // Nearly all of it is new: another page at the same address (a front page, search results).
    if (news.length > 8 && news.length > bs.length * 0.6) {
      M.clear();
      return { new: 0, mostly: true };
    }
    const old = new Map(fresh.map((g) => [g.el, g]));
    const groups = [];
    let last = null, index = -2;
    for (const b of news) {
      const i = bs.indexOf(b), item = b.el.closest(ITEM);
      const el = item && item.textContent.length < 6000 ? item : b.el;
      if (last && (last.el === el || last.el.contains(el) || (!item && !last.item && i === index + 1))) {
        last.blocks.push(b);
      } else {
        groups.push((last = { el, item: !!item, blocks: [b] }));
      }
      index = i;
    }
    styles();
    const next = groups.slice(0, 200).map((g) => {
      const was = old.get(g.el);
      if (was) {
        old.delete(g.el);
        return was;
      }
      const range = g.blocks.flatMap((b) => b.nodes).filter((t) => t.isConnected).map((t) => {
        const r = document.createRange();
        const s = t.data;
        r.setStart(t, s.length - s.trimStart().length);
        r.setEnd(t, s.trimEnd().length);
        return r;
      });
      return { el: g.el, range, level: 0, seen: 0 };
    });
    for (const g of old.values()) level(g, 0);
    fresh = next;
    next.forEach((g, i) => {
      if (!g.level && !g.seen) setTimeout(() => fade(g, LEVELS, 500), Math.min(i * 60, 900));
    });
    if (fresh.length && !watching) watching = setInterval(watch, 500);
    return { new: fresh.length, total: bs.length };
  };
  // What's been on the screen a few seconds has been seen: it fades to a trace.
  const watch = () => {
    if (document.hidden) return;
    let left = 0;
    for (const g of fresh) {
      if (g.seen >= 9) continue;
      left++;
      const q = g.el.getBoundingClientRect();
      if (q.bottom > 40 && q.top < innerHeight - 40 && ++g.seen === 9) fade(g, 1, 1200);
    }
    if (!left) watching = clearInterval(watching) || 0;
  };
  M.clear = () => {
    for (const g of fresh) clearInterval(g.timer), level(g, 0);
    fresh = [];
    at = -1;
  };
  // Goes to the next thing that's new (the first one below, then round). {at, of}.
  M.next = () => {
    fresh = fresh.filter((g) => g.el.isConnected);
    if (!fresh.length) return { of: 0 };
    if (at < 0) {
      const i = fresh.findIndex((g) => g.el.getBoundingClientRect().top > 80 || !g.seen);
      at = i < 0 ? 0 : i;
    } else {
      at = (at + 1) % fresh.length;
    }
    const g = fresh[at], q = g.el.getBoundingClientRect();
    g.el.scrollIntoView({ behavior: calm ? 'auto' : 'smooth', block: q.height > innerHeight * 0.7 ? 'start' : 'center' });
    g.seen = 0;
    fade(g, LEVELS, 300);
    if (!watching) watching = setInterval(watch, 500);
    return { at: at + 1, of: fresh.length };
  };
  M.left = () => fresh.filter((g) => g.seen < 9).length;

  // --- The end of a feed ---

  let feed = null;    // {box, known: Map(key → when, 0: not), at: Map(key → times on screen), twice: Set(key), told, line}
  let grew = false, tall = 0;
  let took = new Set();

  const sign = (e) => `${e.tagName}|${(e.getAttribute('data-testid') || e.getAttribute('role') || e.className || '').toString().split(/\s+/).slice(0, 2).join(' ')}`;
  // Facebook puts its feed in an order of its own, and keeps where a post leads from the page until
  // it's pointed at: its links go to people, their stories, their groups. A post is named by its
  // photo or video, else by who wrote it and what it says. (What isn't a post has no name.)
  const FACEBOOK = /(^|\.)facebook\.com$/.test(location.hostname);
  const postOf = (e) => {
    if (!e.querySelector('[data-ad-rendering-role]')) return '';
    let who = '';
    for (const a of e.querySelectorAll('a[href]')) {
      if (!/(^|\.)facebook\.com$/.test(a.hostname)) continue;
      const id = /^\/photo/.test(a.pathname) ? new URLSearchParams(a.search).get('fbid') : a.pathname.match(/\/(?:videos|reel)\/(?:[^/]+\/)?(\d{4,})/)?.[1];
      if (id) return `facebook:${id}`;
      if (!who && a.pathname.length > 1 && !/^\/(stories|hashtag|l\.php)\b/.test(a.pathname)) who = a.pathname === '/profile.php' ? new URLSearchParams(a.search).get('id') || '' : a.pathname;
    }
    // Its start: the rest may be behind "See more".
    const words = plain(e.querySelector('[data-ad-rendering-role=story_message]')?.textContent || '').slice(0, 80);
    return words ? `facebook:${mark(`${who}|${words}`)}` : '';
  };
  // What a link carries of where it was followed from, not of where it leads.
  const TRACK = /^(utm_|__|fbclid=|gclid=|igsh=)/i;
  // An item's name: where it leads (its own page, not a person's or a tag's), else what it says.
  const nameOf = (e) => {
    if (FACEBOOK) return postOf(e);
    let best = '';
    for (const a of e.matches('a[href]') ? [e] : e.querySelectorAll('a[href]')) {
      if (!/^https?:$/.test(a.protocol)) continue;
      // By way of another page (a redirect, a share button), which is the same for every item.
      if (/[?&][^=&]+=https?(:|%3A)/i.test(a.search)) continue;
      const time = a.querySelector('time') ? 1000 : 0;
      const search = a.search.slice(1).split('&').filter((q) => !TRACK.test(q)).join('&');
      const v = `${a.hostname}${a.pathname}${/(^|&)(id|p|v|story|item|t)=/.test(search) ? `?${search}` : ''}`;
      const w = time + a.pathname.split('/').filter(Boolean).length * 10 + (/\d{4,}/.test(a.pathname + a.search) ? 40 : 0) + Math.min(30, a.textContent.trim().length);
      if (a.pathname.length > 1 && w > (best.w || 0)) best = { v, w };
    }
    if (best) return best.v;
    const s = said(e.textContent).slice(0, 160);
    return s.length > 24 ? `#${mark(s)}` : '';
  };
  // Its name still, once a page has emptied it for being far from the screen.
  const named = new WeakMap();
  const called = (e) => {
    if (!e.textContent.trim() && !e.querySelector('a[href]')) return named.get(e) || '';
    const k = nameOf(e);
    named.set(e, k);
    return k;
  };
  // The list that is the page: the most alike, sizeable children that lead somewhere.
  // `sure`: only one that is a feed of its own, not a thread or a list.
  const findFeed = (sure) => {
    let best = null;
    const parents = new Set();
    for (const e of document.querySelectorAll('article,[role=article],[role=listitem],li,tr,div>a[href],h2 a[href],h3 a[href],time')) {
      let p = e.parentElement;
      for (let up = 0; p && up < 7; up++, p = p.parentElement) parents.add(p);
      if (parents.size > 3000) break;
    }
    for (const p of parents) {
      if (p.childElementCount < 6 || p.closest(FRAME)) continue;
      const by = new Map();
      for (const c of p.children) by.set(sign(c), (by.get(sign(c)) || 0) + 1);
      const [s, n] = [...by].sort((x, y) => y[1] - x[1])[0];
      if (n < 6) continue;
      let area = 0, dated = 0, good = 0, k = 0;
      for (const c of p.children) {
        if (sign(c) !== s || ++k > 12) continue;
        const q = c.getBoundingClientRect();
        if (q.width < 240 || q.height < 14) continue;
        const t = c.textContent, links = c.matches('a[href]') || c.querySelector('a[href]');
        if (!links || t.trim().length < 20) continue;
        good++;
        area += q.width * Math.min(q.height, 700);
        if (c.querySelector('time') || t.search(WHEN) >= 0) dated++;
      }
      if (good < 5) continue;
      // The children go down the page, not across it.
      const kids = [...p.children].filter((c) => sign(c) === s && c.getClientRects().length).slice(0, 4).map((c) => c.getBoundingClientRect());
      if (kids.length > 1 && kids[1].top < kids[0].top + kids[0].height * 0.5) continue;
      // When each is from may be in a row of its own, under it.
      const when = dated * 2 >= good || (p.textContent.slice(0, 40000).match(WHEN) || []).length >= good / 2;
      const v = area * (when ? 2 : 1);
      if (!best || v > best.v) best = { box: p, s, v, dated: when };
    }
    if (!best) return null;
    // Many things, each with a page of its own; replies lead back to the page they're on.
    let away = 0, all = 0;
    for (const c of [...best.box.children].filter((c) => sign(c) === best.s).slice(0, 12)) {
      const v = nameOf(c);
      if (!v) continue;
      all++;
      if (!v.startsWith('#') && v.split('?')[0] !== `${location.hostname}${location.pathname}`) away++;
    }
    best.many = !!best.box.closest('[role=feed]') || (!about() && away * 2 > all);
    return sure && !(best.dated && best.many) ? null : best;
  };
  // The page's own address is one thing's (a post, a story), so its list is what was said about it.
  const about = () => {
    const last = location.pathname.split('/').filter(Boolean).pop() || '';
    return /\d{4,}/.test(location.pathname + location.search) || last.split(/[-_]/).length > 3;
  };
  const isFeed = () => {
    if (!feed || !feed.box.isConnected) return !!findFeed(true);
    return (feed.dated || grew) && feed.many;
  };
  const items = () => (feed && feed.box.isConnected ? [...feed.box.children].filter((c) => sign(c) === feed.s && c.getClientRects().length) : []);

  const look = () => {
    if (document.hidden || !feed) return;
    for (const c of items()) {
      const q = c.getBoundingClientRect();
      if (q.top > innerHeight) break;
      if (q.bottom < (scrollY > 60 ? 60 : 10) || q.top + Math.min(q.height * 0.5, 160) > innerHeight) continue;
      const k = called(c);
      if (!k) continue;
      const n = (feed.at.get(k) || 0) + 1;
      feed.at.set(k, n);
      if (n === 2) took.add(k);  // about a second on the screen
    }
  };

  // Each look of Tsubasa's: a feed's name here, what was just seen, and what it should look up.
  M.feed = () => {
    const h = document.documentElement.scrollHeight;
    if (tall && h > tall + innerHeight * 0.5 && scrollY > innerHeight * 0.5) grew = true;
    tall = h;
    if (!feed || !feed.box.isConnected) {
      const f = h > innerHeight * 1.5 || document.querySelector('[role=feed]') ? findFeed() : null;
      if (!f) return null;
      const keep = feed;
      keep?.line?.remove();
      feed = { ...f, known: keep?.known || new Map(), at: keep?.at || new Map(), twice: keep?.twice || new Set(), line: null, told: keep?.told };
      if (!keep) setInterval(look, 550);
    }
    // A list that isn't dated and doesn't grow is a menu, a table, a set of results: no feed.
    if (!feed.dated && !grew) return null;
    // Known for one only now (it grew): what was lit in it goes out.
    if (feed.many && fresh.length) M.clear();
    const ask = [], here = new Set();
    for (const c of items()) {
      const k = called(c);
      // Two things of one name: it names neither, and says nothing of what was seen.
      if (k && here.has(k)) feed.twice.add(k);
      here.add(k);
      if (k && !feed.known.has(k) && ask.length < 200) ask.push(k), feed.known.set(k, 0);
    }
    const seen = [...took].filter((k) => !feed.twice.has(k));
    took = new Set();
    // More of the list may be here than when it was last looked at.
    if (feed.label !== undefined) draw(feed.label);
    return { state: feed.told || '', feed: `${location.origin}${location.pathname}${/[?&](sort|tab|f|filter|list)=/.test(location.search) ? location.search : ''}`, seen, ask };
  };

  // When each was seen (0: not), and the feed last open; `label` says when, in the person's words.
  M.known = (names, when, label) => {
    names.forEach((k, i) => feed && feed.known.set(k, when[i]));
    if (feed) feed.label = label || '';
    return draw(label);
  };
  const draw = (label) => {
    if (!feed || feed.line?.isConnected) return feed?.told || null;
    const all = items().map((c) => [c, called(c)]).map(([c, k]) => [c, feed.twice.has(k) ? 0 : feed.known.get(k)]).filter(([, v]) => v !== undefined);
    const old = all.map(([, v]) => v > 0);
    // From here on, all but the odd one were seen before.
    const i = old.findIndex((v, k) => v && old.slice(k, k + 5).length >= 4 && old.slice(k, k + 5).filter(Boolean).length >= 4);
    if (i < 0) return null;
    // (In an order of the site's own, there may be something new further down.)
    if (i === 0) return FACEBOOK ? null : (feed.told = feed.told || 'none');
    feed.line = line(all[i][0], called(all[i][0]), i, label);
    return (feed.told = 'line');
  };

  const line = (item, name, above, label) => {
    const host = document.createElement('tsubasa-feed-end');
    const root = host.attachShadow({ mode: 'closed' });
    const css = new CSSStyleSheet();
    css.replaceSync(`
      :host { all: initial; position: absolute; z-index: 2147483000; pointer-events: none; height: 0; display: block; left: 0; top: 0; }
      div { position: absolute; left: 0; right: 0; top: 0; transform: translateY(-50%); display: flex; align-items: center; gap: 12px;
        font: 600 12.5px/1.3 -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased; }
      i { flex: 1; height: 1.5px; border-radius: 1px; background: linear-gradient(90deg, transparent, var(--c)); transform: scaleX(0); transform-origin: right; transition: transform .7s cubic-bezier(.2,.8,.2,1) .12s; }
      i:last-child { background: linear-gradient(270deg, transparent, var(--c)); transform-origin: left; }
      b { font-weight: 600; padding: 7px 14px 7px 11px; border-radius: 999px; color: var(--ink); background: var(--bg); display: flex; gap: 7px; align-items: center; white-space: nowrap;
        box-shadow: 0 0 0 .5px var(--rim), 0 4px 18px rgb(0 0 0 / .16); opacity: 0; transform: scale(.86); transition: opacity .35s, transform .55s cubic-bezier(.2,1.3,.35,1); }
      b span { opacity: .62; font-weight: 500; }
      svg { width: 14px; height: 14px; color: var(--c); }
      .tight { gap: 8px; } .tight i:last-child, .tight svg, .tight .head { display: none; } .tight b { padding: 3px 9px; font-size: 11px; box-shadow: 0 0 0 .5px var(--rim); }
      .on i { transform: none; } .on b { opacity: 1; transform: none; }
      @media (prefers-reduced-motion: reduce) { i, b { transition: opacity .2s; transform: none; } }
      @media print { :host { display: none; } }`);
    root.adoptedStyleSheets = [css];
    const d = document.createElement('div');
    const night = dark();
    for (const [k, v] of Object.entries(night ? { c: '#6fd6a4', ink: '#f2f3f5', bg: '#26282c', rim: 'rgb(255 255 255 / .16)' } : { c: '#22a06b', ink: '#1c1d20', bg: '#ffffff', rim: 'rgb(0 0 0 / .12)' })) d.style.setProperty(`--${k}`, v);
    const pill = document.createElement('b');
    const NS = 'http://www.w3.org/2000/svg';
    const tick = document.createElementNS(NS, 'svg');
    tick.setAttribute('viewBox', '0 0 16 16');
    const path = document.createElementNS(NS, 'path');
    for (const [k, v] of Object.entries({ d: 'M3 8.6l3.2 3.2L13 4.8', fill: 'none', stroke: 'currentColor', 'stroke-width': '2.2', 'stroke-linecap': 'round', 'stroke-linejoin': 'round' })) path.setAttribute(k, v);
    tick.append(path);
    const small = document.createElement('span');
    small.textContent = FACEBOOK ? `${label ? `${label} · ` : ''}new ones may follow` : `you’ve seen the rest${label ? ` · ${label}` : ''}`;
    const head = document.createElement('span');
    head.className = 'head';
    head.style.cssText = 'opacity:1;font-weight:600';
    head.textContent = FACEBOOK ? 'You’ve seen the next few' : 'You’re all caught up';
    pill.append(tick, head, small);
    // Rows close together have no room for it between them: a slim one, at their end.
    if (item.getBoundingClientRect().height < 56) d.classList.add('tight');
    d.append(document.createElement('i'), pill, document.createElement('i'));
    root.append(d);
    (document.body || document.documentElement).append(host);
    // It goes with the item under it, wherever the page puts that (lists made as they scroll make
    // their items again: the one of that name).
    let el = item, on = false;
    const put = () => {
      if (!host.isConnected) return stop();
      if (!el.isConnected || called(el) !== name) el = items().find((c) => called(c) === name) || el;
      const shown = el.isConnected && called(el) === name;
      host.style.visibility = shown ? 'visible' : 'hidden';
      if (!shown) return;
      const q = el.getBoundingClientRect(), up = el.previousElementSibling?.getBoundingClientRect();
      const gap = up && up.bottom <= q.top && q.top - up.bottom < 60 ? (q.top - up.bottom) / 2 : 0;
      // From where it is to where it should be: whatever it's placed from.
      const o = host.getBoundingClientRect(), to = (now, is, want) => `${(parseFloat(now) || 0) + want - is}px`;
      if (Math.abs(o.left - q.left) > 0.5) host.style.left = to(host.style.left, o.left, q.left);
      if (Math.abs(o.top - q.top + gap) > 0.5) host.style.top = to(host.style.top, o.top, q.top - gap);
      host.style.width = `${q.width}px`;
      if (!on && q.top < innerHeight * 0.92 && q.top > 0) {
        on = true;
        requestAnimationFrame(() => d.classList.add('on'));
      }
    };
    let queued = false;
    const soon = () => {
      if (queued) return;
      queued = true;
      requestAnimationFrame(() => ((queued = false), put()));
    };
    addEventListener('scroll', soon, { capture: true, passive: true });
    addEventListener('resize', soon);
    const often = setInterval(put, 600);
    const stop = () => (removeEventListener('scroll', soon, { capture: true }), removeEventListener('resize', soon), clearInterval(often));
    put();
    host.above = above;
    return host;
  };

  // Turned off, or the site isn't to be remembered: nothing of it stays.
  M.stop = () => {
    M.clear();
    base = null;
    feed?.line?.remove();
    feed = null;
  };
})();
