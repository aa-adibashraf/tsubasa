// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The translator's page, open out of sight while pages are being translated (translate_win.cc).
// Tsubasa asks with 'tsubasa-ask' events and is answered with 'tsubasa-answer' ones, both JSON
// with the question's id (crates/tsubasa-win/src/translate.rs):
//   look      {lang, sample, to}   -> {from, can, bytes}: the text's language, whether it can be
//                                     translated, and how much must be fetched first
//   get       {from, to}           -> {progress} while fetching, then {done}
//   translate {from, to, texts}    -> {texts}
//
// The models are Mozilla's, made for Firefox's translations (MPL-2.0): small ones that run on the
// processor. The list and the models come from the public store Mozilla keeps them in
// (https://mozilla.github.io/translations/), each model once, and are kept. Only which languages
// are fetched can be seen there, never a page or its text. Languages go through English when
// there's no model for the two.

const STORE = 'https://storage.googleapis.com/moz-fx-translations-data--303e-prod-translations-data/';
const LIST = STORE + 'db/models.json';
const WEEK = 7 * 24 * 3600 * 1000;

const say = (id, answer) =>
  document.dispatchEvent(new CustomEvent('tsubasa-answer', { detail: JSON.stringify({ id, ...answer }) }));

// --- The list of models ---

/** Each pair's files by kind, as the engine calls them: {url, hash of what's unpacked}. */
let list;
async function models() {
  if (list) return list;
  const kept = await caches.open('list');
  const had = await kept.match(LIST);
  let all = had && Date.now() - Number(had.headers.get('x-at')) < WEEK ? await had.json() : null;
  if (!all) {
    try {
      const r = await fetch(LIST, { credentials: 'omit' });
      if (!r.ok) throw new Error(`list: ${r.status}`);
      all = (await r.json()).models;
      await kept.put(LIST, new Response(JSON.stringify(all), { headers: { 'x-at': String(Date.now()) } }));
    } catch (e) {
      if (!had) throw e;
      all = await had.json(); // offline: an old list will do
    }
  }
  const pairs = new Map();
  for (const [pair, made] of Object.entries(all)) {
    // The one Firefox has on computers (phones get a lighter one, some are only being tried).
    const m = ['Release Desktop', 'Release'].map(s => made.find(x => x.releaseStatus === s)).find(Boolean);
    if (!m) continue;
    const files = {};
    for (const [kind, name] of Object.entries({ model: 'model', lex: 'lexicalShortlist', vocab: 'vocab', srcvocab: 'srcVocab', trgvocab: 'trgVocab' })) {
      if (m.files[name]) files[kind] = { url: STORE + m.files[name].path, hash: m.files[name].uncompressedHash };
    }
    if (files.model && (files.vocab || (files.srcvocab && files.trgvocab))) pairs.set(pair, files);
  }
  return (list = pairs);
}

// Chinese by the list's names for it.
const listed = code => ({ 'zh-Hans': 'zh', 'zh-Hant': 'zh_hant' })[code] || code;
const pairOf = (from, to) => `${listed(from)}-${listed(to)}`;

/** The pairs that take `from` to `to`: one, or two through English; none when it can't be done. */
async function route(from, to) {
  const all = await models();
  if (all.has(pairOf(from, to))) return [pairOf(from, to)];
  const two = [pairOf(from, 'en'), pairOf('en', to)];
  return two.every(p => all.has(p)) ? two : [];
}

// --- Their files, kept as they come (gzip) ---

/** What of these pairs isn't here yet, and how big each is. */
async function missing(pairs) {
  const all = await models(), kept = await caches.open('models');
  const files = pairs.flatMap(p => Object.values(all.get(p)));
  const here = await Promise.all(files.map(f => kept.match(f.url)));
  const away = files.filter((_, i) => !here[i]);
  await Promise.all(away.map(async f => {
    if (f.size) return;
    const r = await fetch(f.url, { method: 'HEAD', credentials: 'omit' });
    if (!r.ok) throw new Error(`${f.url}: ${r.status}`);
    f.size = Number(r.headers.get('content-length')) || 1;
  }));
  return away;
}

const total = files => files.reduce((n, f) => n + f.size, 0);
const unpack = body => new Response(body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
const hex = b => Array.from(new Uint8Array(b), x => x.toString(16).padStart(2, '0')).join('');

async function get(pairs, progress) {
  const files = await missing(pairs), all = total(files), kept = await caches.open('models');
  let got = 0;
  await Promise.all(files.map(async f => {
    const r = await fetch(f.url, { credentials: 'omit' });
    if (!r.ok) throw new Error(`${f.url}: ${r.status}`);
    const parts = [];
    for (const reader = r.body.getReader();;) {
      const { done, value } = await reader.read();
      if (done) break;
      parts.push(value);
      got += value.length;
      progress(Math.min(got / all, 1));
    }
    const file = new Blob(parts);
    // (Unpacking also fails on a file cut short.)
    const bytes = await unpack(file.stream());
    if (f.hash && hex(await crypto.subtle.digest('SHA-256', bytes)) !== f.hash) throw new Error(`${f.url}: not what the list says`);
    await kept.put(f.url, new Response(file));
  }));
  // Models that others have replaced: gone.
  const wanted = new Set([...(await models()).values()].flatMap(x => Object.values(x).map(f => f.url)));
  for (const q of await kept.keys()) if (!wanted.has(q.url)) await kept.delete(q);
}

// --- What language it's in ---

async function language(sample, declared) {
  const found = await chrome.i18n.detectLanguage(sample);
  const best = found.languages[0];
  // What the text is in wins over a page's wrong lang attribute, when that's sure and most of it.
  const sure = found.isReliable && best && best.percentage >= 50;
  if (best && best.language !== 'und' && (sure || !declared)) return base(best.language);
  return declared ? base(declared) : '';
}

function base(code) {
  const parts = code.toLowerCase().split(/[-_]/);
  if (parts[0] === 'zh') return parts.slice(1).some(p => ['hant', 'tw', 'hk', 'mo'].includes(p)) ? 'zh-Hant' : 'zh-Hans';
  // Names Chromium's detector has for what the models call otherwise.
  return { iw: 'he', no: 'nb', in: 'id', jw: 'jv' }[parts[0]] || parts[0];
}

// --- Translating, in a worker ---

let worker;
const asked = new Map();
let next = 0;

function ask(message, transfer) {
  if (!worker) {
    worker = new Worker('worker.js');
    worker.onmessage = e => {
      const { id, error, result } = e.data;
      const wait = asked.get(id);
      asked.delete(id);
      if (wait) error ? wait.no(new Error(error)) : wait.yes(result);
    };
    worker.onerror = e => {
      for (const wait of asked.values()) wait.no(new Error(e.message));
      asked.clear();
      worker = null;
      ready.clear();
    };
  }
  return new Promise((yes, no) => {
    asked.set(++next, { yes, no });
    worker.postMessage({ id: next, ...message }, transfer || []);
  });
}

// Pairs whose model the worker has, or is being given.
const ready = new Map();

function load(pair) {
  if (!ready.has(pair)) {
    ready.set(pair, (async () => {
      const files = (await models()).get(pair), kept = await caches.open('models');
      const loaded = {};
      for (const [kind, f] of Object.entries(files)) {
        const r = await kept.match(f.url);
        if (!r) throw new Error(`${f.url} isn't here`);
        loaded[kind] = await unpack(r.body);
      }
      const [from, to] = pair.split('-');
      const precision = /intgemm8\.bin/.test(files.model.url) ? 'int8shiftAll' : 'int8shiftAlphaAll';
      await ask({ do: 'load', pair, from, to, files: loaded, precision }, Object.values(loaded));
    })());
    ready.get(pair).catch(() => ready.delete(pair));
  }
  return ready.get(pair);
}

// A sentence with a link or bold words in it comes in pieces, and the engine starts each as if it
// were a sentence: one that began in small letters does again. (German's nouns keep theirs.)
function inside(was, now, to) {
  if (to === 'de' || !/^\P{L}*\p{Ll}/u.test(was)) return now;
  return now.replace(/^(\P{L}*)(\p{Lu})(?=\p{Ll}|\s(?!\S*\p{Lu}))/u, (all, before, first, at, s) =>
    to === 'en' && /^\P{L}*I(?!\p{L})/u.test(s) ? all : before + first.toLowerCase());
}

const answers = {
  async look({ lang, sample, to }) {
    const from = await language(sample || '', lang || '');
    if (!from || from === to) return { from };
    const pairs = await route(from, to);
    const bytes = total(await missing(pairs));
    return { from, can: pairs.length > 0, bytes };
  },
  async get({ id, from, to }) {
    const pairs = await route(from, to);
    let said = 0;
    await get(pairs, progress => {
      if (Date.now() - said > 200) {
        said = Date.now();
        say(id, { progress });
      }
    });
    for (const p of pairs) await load(p);
    return { done: true };
  },
  async translate({ from, to, texts }) {
    const pairs = await route(from, to), were = texts;
    for (const p of pairs) {
      await load(p);
      texts = await ask({ do: 'translate', pair: p, texts });
    }
    return { texts: texts.map((t, i) => inside(were[i], t, to)) };
  },
};

document.addEventListener('tsubasa-ask', async e => {
  const q = JSON.parse(e.detail);
  try {
    say(q.id, await answers[q.do](q));
  } catch (error) {
    console.error(error);
    say(q.id, { error: String(error.message || error) });
  }
});
