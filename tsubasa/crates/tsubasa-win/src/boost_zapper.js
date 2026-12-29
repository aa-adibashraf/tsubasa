(() => {
const B = globalThis.__tsb || (globalThis.__tsb = {ran: {}, peek: false});
if (B.zap && !B.zap.done) return 'already';
const Z = B.zap = {done: false, keep: false, selectors: []};
const box = document.createElement('div');
box.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border:2px solid #ff4f6d;background:rgba(255,79,109,.14);border-radius:4px;transition:all .06s;display:none';
const tip = document.createElement('div');
tip.style.cssText = 'position:fixed;z-index:2147483647;left:50%;top:12px;transform:translateX(-50%);pointer-events:none;font:600 12px system-ui;color:#fff;background:rgba(20,20,24,.86);padding:7px 12px;border-radius:9px;box-shadow:0 4px 18px rgba(0,0,0,.3)';
const say = () => { tip.textContent = (Z.selectors.length ? Z.selectors.length + ' hidden · ' : '') + 'Click what to hide · ↑ bigger · ⌫ undo · ⏎ keep · esc cancel'; };
say(); document.documentElement.append(box, tip);
const hide = new CSSStyleSheet(); document.adoptedStyleSheets = [...document.adoptedStyleSheets, hide];
const redo = () => { hide.replaceSync(Z.selectors.map(s => s + '{display:none!important}').join('\n')); say(); };
const generated = c => c.length > 24 || /\d{3,}|^css-|^sc-|^jsx-|^_|__[a-z0-9]{4,}|^[a-z]{1,3}-[a-z0-9]{5,}$|[A-Za-z]+[0-9]+[A-Za-z]+[0-9]/.test(c);
const q = v => '"' + v.replace(/["\\]/g, '\\$&') + '"';
const count = s => { try { return document.querySelectorAll(s).length; } catch (e) { return 99; } };
const own = el => {
 if (el.id && /^[A-Za-z][\w-]{0,40}$/.test(el.id) && !/\d{4,}/.test(el.id)) return '#' + CSS.escape(el.id);
 for (const a of ['data-testid', 'data-test', 'data-qa', 'aria-label', 'itemprop', 'role', 'name', 'data-component', 'data-module']) {
  const v = el.getAttribute(a); if (v && v.length < 60) { const s = el.localName + '[' + a + '=' + q(v) + ']'; if (count(s) <= 3) return s; } }
 const cls = [...el.classList].filter(c => !generated(c)).slice(0, 2);
 return el.localName + cls.map(c => '.' + CSS.escape(c)).join('');
};
const sel = el => { let s = own(el); let e = el;
 for (let i = 0; count(s) > 1 && i < 4 && e.parentElement && e.parentElement !== document.documentElement; i++) {
  const p = e.parentElement; const same = [...p.children].filter(c => c.localName === e.localName);
  if (count(s) > 1 && same.length > 1 && i === 0 && !s.startsWith('#')) s = s + ':nth-of-type(' + (same.indexOf(e) + 1) + ')';
  if (count(s) <= 1) break; s = own(p) + ' > ' + s; e = p; }
 return s; };
let at = null, stack = [];
const show = el => { at = el; if (!el) { box.style.display = 'none'; return; } const r = el.getBoundingClientRect(); Object.assign(box.style, {display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px'}); };
const move = e => { stack = []; const el = document.elementFromPoint(e.clientX, e.clientY); if (el && el !== document.documentElement && el !== document.body) show(el); };
const stop = e => { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); };
const click = e => { stop(e); if (!at) return; Z.selectors.push(sel(at)); redo(); show(null); };
const end = keep => { Z.keep = keep && Z.selectors.length > 0; Z.done = true; box.remove(); tip.remove(); if (!Z.keep) document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== hide); else B.zapSheet = hide; removeEventListener('mousemove', move, true); removeEventListener('click', click, true); removeEventListener('keydown', key, true); for (const t of ['mousedown', 'mouseup', 'pointerdown', 'pointerup']) removeEventListener(t, stop, true); };
const key = e => { if (e.key === 'Escape') { stop(e); end(false); } else if (e.key === 'Enter') { stop(e); end(true); } else if (e.key === 'Backspace') { stop(e); Z.selectors.pop(); redo(); } else if (e.key === 'ArrowUp' && at && at.parentElement && at.parentElement !== document.body) { stop(e); stack.push(at); show(at.parentElement); } else if (e.key === 'ArrowDown' && stack.length) { stop(e); show(stack.pop()); } };
addEventListener('mousemove', move, true); addEventListener('click', click, true); addEventListener('keydown', key, true);
for (const t of ['mousedown', 'mouseup', 'pointerdown', 'pointerup']) addEventListener(t, stop, true);
return 'zapping';
})()
