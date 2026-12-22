(() => {
const B = globalThis.__tsb || (globalThis.__tsb = {ran: {}, peek: false});
if (B.sheets) document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => !B.sheets.includes(s));
B.sheets = []; B.applied = []; B.ms = {}; B.errors = {}; B.kind = undefined; B.list = LIST;
const time = (b, f) => { const t = performance.now(); try { f(); } catch (e) { B.errors[b.id] = String(e && e.message || e); } B.ms[b.id] = (B.ms[b.id] || 0) + performance.now() - t; };
const sheet = b => time(b, () => { const s = new CSSStyleSheet(); s.replaceSync(b.css); s.disabled = B.peek; document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]; B.sheets.push(s); });
const sensitive = () => !!document.querySelector('input[type=password], input[autocomplete=one-time-code], input[autocomplete^=cc-]');
const run = b => { if (B.ran[b.id]) return; if (!b.sensitive && sensitive()) { B.errors[b.id] = 'not on a sign-in or payment page'; B.applied = B.applied.filter(x => x !== b.id); return; } B.ran[b.id] = 1; time(b, () => new Function('d', b.js)(document)); };
const apply = b => { B.applied.push(b.id); if (b.css) sheet(b); if (b.js) { if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => run(b), {once: true}); else run(b); } };
B.kindOf = () => { const t = new Set(); const walk = o => { if (!o || typeof o !== 'object') return; if (Array.isArray(o)) return o.forEach(walk); for (const x of [].concat(o['@type'] || [])) t.add(String(x).toLowerCase()); if (o['@graph']) walk(o['@graph']); }; for (const s of document.querySelectorAll('script[type="application/ld+json"]')) { try { walk(JSON.parse(s.textContent)); } catch (e) {} } for (const e of document.querySelectorAll('[itemscope][itemtype]')) t.add(e.getAttribute('itemtype').split('/').pop().toLowerCase()); const og = (document.querySelector('meta[property="og:type"]')?.content || '').toLowerCase(); if (t.has('recipe')) return 'recipe'; if (t.has('product') || og.startsWith('product')) return 'product'; if (t.has('videoobject') || og.startsWith('video')) return 'video'; if (t.has('qapage') || t.has('discussionforumposting') || t.has('socialmediaposting')) return 'discussion'; if (['article', 'newsarticle', 'blogposting', 'reportagenewsarticle', 'techarticle', 'scholarlyarticle', 'analysisnewsarticle'].some(x => t.has(x)) || og === 'article') return 'article'; return null; };
for (const b of B.list) if (!b.kind) apply(b);
const kinds = () => { B.kind = B.kindOf(); for (const b of B.list) if (b.kind && b.kind === B.kind) apply(b); };
if (B.list.some(b => b.kind)) { if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', kinds, {once: true}); else kinds(); }
B.check = () => { const out = {}; for (const b of B.list) { if (!B.applied.includes(b.id) || !b.checks.length) continue; out[b.id] = b.checks.map(c => { try { return !!new Function('d', 'return (' + c + ');')(document); } catch (e) { return false; } }); } return out; };
B.state = () => ({applied: B.applied, kind: B.kind === undefined ? null : B.kind, ms: B.ms, errors: B.errors, peek: B.peek});
B.setPeek = on => { B.peek = on; for (const s of B.sheets) s.disabled = on; return on; };
return B.applied.length;
})()
