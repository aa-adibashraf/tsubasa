#!/usr/bin/env node
// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Page speed: Speedometer 3.1 (browserbench.org), headless, in a throwaway profile. Give two or
// more builds to compare them: each round runs them one after the other, so a busy Mac slows all
// of them alike. --together runs a round's builds at the same time: scores are lower, but on a Mac
// that's in use they compare better (no more than three). Differences within the ± it prints aren't differences.
//
//   node tsubasa/scripts/bench-speed.mjs [--rounds N] [--iterations N] <binary>[,--flag…] …
//
//   node tsubasa/scripts/bench-speed.mjs $R "$R,--js-flags=--turbolev"
//     (R=…/out/Release/Tsubasa.app/Contents/MacOS/Tsubasa)
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const args = process.argv.slice(2);
const number = (name, fallback) => {
  const i = args.indexOf(name);
  return i < 0 ? fallback : Number(args.splice(i, 2)[1]);
};
const rounds = number('--rounds', 1);
const iterations = number('--iterations', 10);
const together = args.includes('--together') && !!args.splice(args.indexOf('--together'), 1);
if (!args.length) {
  console.error('bench-speed.mjs [--rounds N] [--iterations N] <binary>[,--flag…] …');
  process.exit(2);
}
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

async function run(spec) {
  const [binary, ...flags] = spec.split(/,(?=--)/);  // a flag's own commas stay
  const profile = mkdtempSync(join(tmpdir(), 'tsubasa-speed-'));
  const browser = spawn(binary, ['--headless=new', `--user-data-dir=${profile}`, '--use-mock-keychain', '--no-first-run',
    '--remote-debugging-port=0', '--window-size=1400,900', ...flags, 'about:blank'], { stdio: 'ignore' });
  const gone = new Promise((done) => browser.once('exit', done));
  try {
    const portFile = join(profile, 'DevToolsActivePort');
    for (let i = 0; i < 75 && !existsSync(portFile); i++) await sleep(200);
    await sleep(500);
    const port = readFileSync(portFile, 'utf8').split('\n')[0];
    const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((t) => t.type === 'page');
    const socket = new WebSocket(page.webSocketDebuggerUrl);
    await new Promise((done, fail) => { socket.onopen = done; socket.onerror = fail; });
    let last = 0;
    const waiting = new Map();
    socket.onmessage = (m) => {
      const { id, result } = JSON.parse(m.data);
      waiting.get(id)?.(result);
      waiting.delete(id);
    };
    const call = (method, params) => new Promise((done) => {
      waiting.set(++last, done);
      socket.send(JSON.stringify({ id: last, method, params }));
    });
    const read = async (expression) => (await call('Runtime.evaluate', { expression, returnByValue: true }))?.result?.value;
    await call('Page.navigate', { url: `https://browserbench.org/Speedometer3.1/?startAutomatically&iterationCount=${iterations}` });
    const started = Date.now();
    while (Date.now() - started < 240_000) {
      await sleep(1000);
      if (Date.now() - started > 20_000 && (await read('location.href')) === 'about:blank') throw new Error("the page didn't open");
      const text = await read("location.hash === '#summary' ? document.querySelector('#result-number').textContent + ' ' + document.querySelector('#confidence-number').textContent : ''");
      if (/\d/.test(text ?? '')) {
        socket.close();
        return `${text.trim()}  (${Math.round((Date.now() - started) / 1000)} s)`;
      }
    }
    throw new Error('no result in 4 minutes');
  } finally {
    browser.kill();
    await Promise.race([gone, sleep(5000)]);
    rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  }
}

for (let r = 1; r <= rounds; r++) {
  const one = async (spec) => {
    const name = spec.slice(spec.split(',')[0].lastIndexOf('/') + 1);
    console.log(`${r}  ${name}: ${await run(spec).catch((e) => `failed: ${e.message}`)}`);
  };
  if (together) await Promise.all(args.map(one));
  else for (const spec of args) await one(spec);
}
