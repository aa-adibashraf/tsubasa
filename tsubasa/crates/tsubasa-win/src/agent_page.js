(() => {
  const S = { ids: new WeakMap(), els: new Map(), next: 1, last: null, changed: performance.now() };
  new MutationObserver(() => { S.changed = performance.now(); })
    .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
  const PICK = 'a[href],button,input:not([type=hidden]),textarea,select,summary,[role=button],[role=link],' +
    '[role=checkbox],[role=radio],[role=tab],[role=menuitem],[role=menuitemcheckbox],[role=menuitemradio],' +
    '[role=option],[role=switch],[role=combobox],[role=textbox],[role=searchbox],[role=slider],' +
    '[role=spinbutton],[role=treeitem],[contenteditable=""],[contenteditable=true]';
  const clean = (s, n = 60) => {
    s = (s || '').replace(/\s+/g, ' ').trim();
    return s.length > n ? s.slice(0, n - 1) + '…' : s;
  };
  const shown = el => {
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return false;
    const cs = getComputedStyle(el);
    if (cs.visibility === 'hidden' || +cs.opacity === 0) return false;
    return !el.closest('[aria-hidden="true"],[inert]');
  };
  const name = el => {
    const a = el.getAttribute('aria-label');
    if (a) return clean(a);
    const by = el.getAttribute('aria-labelledby');
    if (by) {
      const t = by.split(/\s+/).map(i => document.getElementById(i)?.innerText || '').join(' ');
      if (t.trim()) return clean(t);
    }
    if (el.labels && el.labels.length) {
      // The label's own words, not the control's inside it (a select's options).
      const c = el.labels[0].cloneNode(true);
      c.querySelectorAll('select,input,textarea,button').forEach(x => x.remove());
      const t = clean(c.textContent);
      if (t) return t;
    }
    const t = el.innerText;
    if (t && t.trim()) return clean(t);
    const inner = el.querySelector?.('img[alt],[title],svg title,[aria-label]');
    const n = clean(el.getAttribute('title') || el.getAttribute('placeholder') || el.getAttribute('alt') ||
      (inner && (inner.getAttribute('alt') || inner.getAttribute('title') || inner.getAttribute('aria-label') || inner.textContent)) ||
      (el.tagName === 'INPUT' ? '' : el.value) || el.getAttribute('name') || '');
    if (n) return n;
    // A link with nothing to read (an image without alt): where it goes.
    if (el.tagName === 'A') { try { const u = new URL(el.href); return clean((u.host === location.host ? '' : u.host) + u.pathname, 30) || '/'; } catch (e) {} }
    return '';
  };
  const kind = el => {
    const role = el.getAttribute('role');
    if (role) return role;
    const tag = el.tagName.toLowerCase();
    if (tag === 'a') return 'a';
    if (tag === 'input') {
      const t = (el.type || 'text').toLowerCase();
      if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
      return t === 'text' ? 'input' : 'input:' + t;
    }
    if (el.isContentEditable) return 'editable';
    return tag;
  };
  const ref = el => {
    let id = S.ids.get(el);
    if (!id) { id = 'e' + S.next++; S.ids.set(el, id); }
    S.els.set(id, new WeakRef(el));
    return id;
  };
  let prefix = '';
  const line = el => {
    const k = kind(el);
    let s = prefix + ref(el) + (k === 'a' ? '' : ' ' + k);
    const n = name(el);
    if (n) s += ' ' + n;
    const tag = el.tagName, type = (el.type || '').toLowerCase();
    if ((tag === 'INPUT' && !['checkbox', 'radio', 'submit', 'button', 'reset'].includes(type)) || tag === 'TEXTAREA') {
      if (el.value) s += ' =' + clean(type === 'password' ? '••••' : el.value, 40);
    }
    if (tag === 'SELECT') s += ' =' + clean(el.selectedOptions[0]?.text || '', 30);
    if (el.checked || el.getAttribute('aria-checked') === 'true' || el.getAttribute('aria-selected') === 'true') s += ' [x]';
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') s += ' [off]';
    if (el.getAttribute('aria-expanded') === 'true') s += ' [open]';
    return s;
  };
  const lines = all => {
    const out = [];
    for (const el of document.querySelectorAll(PICK + (all ? ',h1,h2,h3' : ',h1,h2'))) {
      if (el.tagName === 'A' && !el.getAttribute('role') && !el.href) continue;
      if (!shown(el)) continue;
      if (/^H[1-3]$/.test(el.tagName)) {
        const t = clean(el.innerText, 80);
        if (t) out.push('# ' + t);
        continue;
      }
      // Once: a link inside a button (or the reverse) is one thing to click.
      if (el.parentElement && el.parentElement.closest(PICK)) continue;
      out.push(line(el));
    }
    return out;
  };
  const head = () => {
    const h = document.documentElement.scrollHeight, v = innerHeight;
    const at = h > v ? ' · ' + Math.round(100 * scrollY / Math.max(1, h - v)) + '% of ' + Math.round(h / v * 10) / 10 + ' screens' : '';
    return clean(document.title, 80) + ' · ' + location.href.replace(/^https?:\/\//, '') + at;
  };
  const MAX = 400;
  return {
    // In a frame (`pre` "f2"): just its lines, refs prefixed, none when there's nothing to use.
    frame(pre) {
      prefix = pre;
      const l = lines(false);
      prefix = '';
      S.last = l.map(x => x.startsWith(pre) ? x.slice(pre.length) : x);
      return l.slice(0, 60).join('\n');
    },
    // Where this frame sits in the page (CSS px), when it may look (same origin all the way up).
    offset() {
      let x = 0, y = 0, w = window;
      try {
        while (w !== w.top) {
          const fe = w.frameElement;
          if (!fe) return null;
          const r = fe.getBoundingClientRect();
          x += r.left + fe.clientLeft; y += r.top + fe.clientTop;
          w = w.parent;
        }
      } catch (e) { return null; }
      return { x, y };
    },
    // The page's own iframe for an address (by host), when the frame can't say where it is.
    frameBox(host) {
      for (const f of document.querySelectorAll('iframe,frame')) {
        try { if (new URL(f.src, location.href).host === host) { const r = f.getBoundingClientRect(); return { x: r.left + f.clientLeft, y: r.top + f.clientTop }; } } catch (e) {}
      }
      return null;
    },
    snapshot(all) {
      const l = lines(all);
      S.last = l;
      const more = l.length > MAX ? '\n… ' + (l.length - MAX) + ' more (scroll, or snapshot -a)' : '';
      return head() + '\n' + l.slice(0, MAX).join('\n') + more;
    },
    diff() {
      const now = lines(false);
      if (!S.last) { S.last = now; return head() + '\n' + now.slice(0, MAX).join('\n'); }
      const before = new Set(S.last), after = new Set(now);
      const gone = S.last.filter(x => !after.has(x)), added = now.filter(x => !before.has(x));
      S.last = now;
      if (!gone.length && !added.length) return 'no visible change';
      if (gone.length + added.length > 80) return 'page changed (' + added.length + ' new, ' + gone.length + ' gone): snapshot to see it';
      return added.map(x => '+ ' + x).concat(gone.map(x => '- ' + x)).join('\n');
    },
    find(id) {
      const el = S.els.get(id)?.deref();
      if (!el || !el.isConnected) return { error: id + ' is gone (snapshot again)' };
      const r0 = el.getBoundingClientRect();
      if (r0.top < 0 || r0.bottom > innerHeight || r0.left < 0 || r0.right > innerWidth) {
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
      }
      const r = el.getBoundingClientRect();
      const x = r.left + Math.min(r.width / 2, 40), y = r.top + r.height / 2;
      const top = document.elementFromPoint(x, y);
      const covered = top && top !== el && !el.contains(top) && !top.contains(el);
      return { x, y, dpr: devicePixelRatio, covered: covered ? kind(top) + ' ' + name(top) : '' };
    },
    focus(id, clear) {
      const el = S.els.get(id)?.deref();
      if (!el) return id + ' is gone';
      el.focus();
      if (clear) {
        if (typeof el.select === 'function') el.select();
        else if (el.isContentEditable) { const r = document.createRange(); r.selectNodeContents(el); const s = getSelection(); s.removeAllRanges(); s.addRange(r); }
      }
      return document.activeElement === el || el.contains(document.activeElement) ? '' : 'could not focus ' + id;
    },
    choose(id, value) {
      const el = S.els.get(id)?.deref();
      if (!el || el.tagName !== 'SELECT') return id + ' is not a select';
      const v = String(value).toLowerCase();
      const o = [...el.options].find(o => o.value.toLowerCase() === v || o.text.trim().toLowerCase() === v) ||
                [...el.options].find(o => o.text.toLowerCase().includes(v));
      if (!o) return 'no option ' + value + ' (options: ' + [...el.options].map(o => o.text.trim()).slice(0, 20).join(', ') + ')';
      el.value = o.value;
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
      return '';
    },
    text(from) {
      const t = (document.body || document.documentElement).innerText.replace(/[ \t]+/g, ' ').replace(/\n\s*\n+/g, '\n').trim();
      const start = Math.max(0, from | 0), end = Math.min(t.length, start + 6000);
      return { text: t.slice(start, end), more: end < t.length ? end : 0, total: t.length };
    },
    quiet() { return { ms: performance.now() - S.changed, ready: document.readyState }; },
  };
})()
