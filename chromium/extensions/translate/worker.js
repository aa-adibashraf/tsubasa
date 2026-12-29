// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Runs Firefox's translation engine (Bergamot: bergamot-translator.js and .wasm, MPL-2.0) for
// translate.js, set up as Firefox does. It blocks while it translates, hence the worker.

importScripts('bergamot-translator.js');

// How each kind of file must lie in the engine's memory.
const ALIGNED = { model: 256, lex: 64, vocab: 64, srcvocab: 64, trgvocab: 64 };

const engine = (async () => {
  const wasmBinary = await (await fetch('bergamot-translator.wasm')).arrayBuffer();
  return new Promise((yes, no) => {
    const bergamot = loadBergamot({
      INITIAL_MEMORY: 41_943_040,
      print() {},
      onAbort: () => no(new Error('the engine stopped')),
      // (A turn later: `bergamot` isn't whole until this returns.)
      onRuntimeInitialized: () => Promise.resolve().then(() => yes(bergamot)),
      wasmBinary,
    });
  });
})();

let service;
const models = new Map();

async function load({ pair, from, to, files, precision }) {
  const bergamot = await engine;
  service ??= new bergamot.BlockingService({ cacheSize: 0 });
  const at = {};
  for (const [type, bytes] of Object.entries(files)) {
    at[type] = new bergamot.AlignedMemory(bytes.byteLength, ALIGNED[type]);
    at[type].getByteArrayView().set(new Uint8Array(bytes));
  }
  const vocabs = new bergamot.AlignedMemoryList();
  for (const v of at.vocab ? [at.vocab] : [at.srcvocab, at.trgvocab]) vocabs.push_back(v);
  const config = {
    'beam-size': '1',
    normalize: '1.0',
    'word-penalty': '0',
    'max-length-break': '128',
    'mini-batch-words': '1024',
    workspace: '128',
    'max-length-factor': '2.0',
    'skip-cost': 'true',
    'cpu-threads': '0',
    quiet: 'true',
    'quiet-translation': 'true',
    'gemm-precision': precision,
    alignment: 'soft',
  };
  const text = '\n' + Object.entries(config).map(([k, v]) => `            ${k}: ${v}\n`).join('') + '            ';
  models.set(pair, new bergamot.TranslationModel(from, to, text, at.model, at.lex ?? null, vocabs, null));
}

async function translate({ pair, texts }) {
  const bergamot = await engine;
  const out = texts.slice();
  // The engine can't take a piece with nothing in it.
  const full = texts.map((t, i) => (t.trim() ? i : -1)).filter(i => i >= 0);
  if (!full.length) return out;
  const messages = new bergamot.VectorString(), options = new bergamot.VectorResponseOptions();
  let answers;
  try {
    for (const i of full) {
      messages.push_back(texts[i]);
      options.push_back({ qualityScores: false, alignment: false, html: false });
    }
    answers = service.translate(models.get(pair), messages, options);
    full.forEach((i, n) => { out[i] = answers.get(n).getTranslatedText(); });
  } finally {
    messages.delete();
    options.delete();
    answers?.delete();
  }
  return out;
}

// One thing at a time, in the order asked.
let last = Promise.resolve();
self.onmessage = e => {
  const q = e.data;
  last = last.then(async () => {
    try {
      self.postMessage({ id: q.id, result: await (q.do === 'load' ? load(q) : translate(q)) });
    } catch (error) {
      self.postMessage({ id: q.id, error: String((error && error.message) || error) });
    }
  });
};
