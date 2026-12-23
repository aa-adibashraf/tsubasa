#!/usr/bin/env node
// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Page loads: the browsers stay open together (headless, throwaway profiles) and take turns at the
// same page, so each load is compared with its neighbour. The pages come from a server here that
// answers like a real one: HTML in pieces, 40 ms away, with styles, scripts and pictures; each is a
// new site, so the first load of a site is measured, not the cache. Or --urls a,b,c for real ones.
//
//   node tsubasa/scripts/bench-load.mjs [--loads N] [--urls a,b] <binary>[,--flag…] …
//
// Prints each build's medians, and the median difference from the first build with a 95% range: if
// that range holds 0, there's no difference to speak of.
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const args = process.argv.slice(2);
const option = (name, fallback) => {
  const i = args.indexOf(name);
  return i < 0 ? fallback : args.splice(i, 2)[1];
};
const loads = Number(option('--loads', 40));
const urls = option('--urls', '').split(',').filter(Boolean);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

// The page: about 60 KB of HTML in five pieces, 2 styles, 6 scripts (120 KB each, some work), 24 pictures.
const text = 'The quick brown fox jumps over the lazy dog while the strip scrolls by. '.repeat(6);
const block = (i) => `<article class="c${i % 7}"><h2>Part ${i}</h2><p>${text}</p><img src="/i${i}.svg" width="320" height="180"><ul>${'<li><a href="#">link</a></li>'.repeat(12)}</ul></article>`;
const css = Array.from({ length: 900 }, (_, i) => `.c${i % 7} .x${i}, article.c${i % 7}>h2+p{margin:${i % 9}px;color:rgb(${i % 255},40,60)}`).join('\n');
const js = (n) => Array.from({ length: 900 }, (_, i) => `function f${n}_${i}(a){const o={a,b:${i},c:[a,${i}]};return o.c.map(x=>x*o.b).reduce((p,q)=>p+q,0)}`).join('\n') +
  `\nlet t=0;for(let k=0;k<40;k++){${Array.from({ length: 900 }, (_, i) => `t+=f${n}_${i}(k);`).join('')}}window.t${n}=t;`;
const scripts = Array.from({ length: 6 }, (_, n) => js(n));
const server = http.createServer(async (q, s) => {
  await sleep(40);
  const path = q.url.split('?')[0];
  if (path.endsWith('.css')) return s.setHeader('content-type', 'text/css'), s.end(css);
  if (path.endsWith('.js')) return s.setHeader('content-type', 'text/javascript'), s.end(scripts[Number(path.match(/\d/)[0])]);
  if (path.endsWith('.svg')) return s.setHeader('content-type', 'image/svg+xml'), s.end('<svg xmlns="http://www.w3.org/2000/svg" width="320" height="180"><rect width="320" height="180" fill="teal"/></svg>');
  s.setHeader('content-type', 'text/html');
  s.write(`<!doctype html><title>load</title><link rel=stylesheet href=/a.css><link rel=stylesheet href=/b.css><script src=/s0.js defer></script><script src=/s1.js></script><h1>Page</h1>`);
  for (let i = 0; i < 24; i++) {
    s.write(block(i));
    if (i % 5 === 4) await sleep(12);
    if (i % 6 === 5) s.write(`<script src=/s${2 + ((i / 6) | 0)}.js async></script>`);
  }
  s.end('<footer>end</footer>');
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const port = server.address().port;

async function open(spec) {
  const [binary, ...flags] = spec.split(/,(?=--)/);
  const profile = mkdtempSync(join(tmpdir(), 'tsubasa-load-'));
  const browser = spawn(binary, ['--headless=new', `--user-data-dir=${profile}`, '--use-mock-keychain', '--no-first-run',
    '--remote-debugging-port=0', '--window-size=1400,900', ...flags, 'about:blank'], { stdio: 'ignore' });
  const gone = new Promise((done) => browser.once('exit', done));
  const close = async () => {
    browser.kill();
    await Promise.race([gone, sleep(5000)]);
    // Its helpers write a moment longer.
    for (let i = 0; i < 10; i++) {
      try { return rmSync(profile, { recursive: true, force: true }); } catch { await sleep(300); }
    }
  };
  const file = join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 75 && !existsSync(file); i++) await sleep(200);
  await sleep(500);
  const at = readFileSync(file, 'utf8').split('\n')[0];
  const page = (await (await fetch(`http://127.0.0.1:${at}/json`)).json()).find((t) => t.type === 'page');
  const socket = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((done, fail) => { socket.onopen = done; socket.onerror = fail; });
  let last = 0;
  const waiting = new Map();
  socket.onmessage = (m) => {
    const { id, result } = JSON.parse(m.data);
    waiting.get(id)?.(result);
    waiting.delete(id);
  };
  const call = (method, params) => Promise.race([
    new Promise((done) => { waiting.set(++last, done); socket.send(JSON.stringify({ id: last, method, params })); }), sleep(15000)]);
  const load = async (url) => {
    await call('Page.navigate', { url });
    for (let i = 0; i < 100; i++) {
      await sleep(100);
      const r = (await call('Runtime.evaluate', { returnByValue: true, expression: `(() => {
        const n = performance.getEntriesByType('navigation')[0], p = performance.getEntriesByName('first-contentful-paint')[0];
        return location.href !== 'about:blank' && n?.loadEventEnd > 0 && p ? { first: p.startTime, ready: n.domContentLoadedEventEnd, load: n.loadEventEnd } : null })()` }))?.result?.value;
      if (r) return r;
    }
    return null;
  };
  return { load, close, call };
}

const browsers = await Promise.all(args.map(open));
const got = args.map(() => []);
try {
  for (let i = -3; i < loads; i++) {  // three to warm up
    const order = args.map((_, k) => (k + i + 3 * args.length) % args.length);
    for (const k of order) {
      const url = urls.length ? urls[(i + 3) % urls.length] : `http://s${i + 3}.localhost:${port}/`;
      if (urls.length) await browsers[k].call('Network.clearBrowserCache');
      const r = await browsers[k].load(url);
      if (i >= 0) got[k].push(r);
    }
  }
} finally {
  await Promise.all(browsers.map((b) => b.close()));
}
const median = (a) => a.toSorted((x, y) => x - y)[a.length >> 1];
for (const [k, spec] of args.entries()) {
  const name = k ? spec.split(/,(?=--)/).slice(1).join(' ') || spec : 'first build';
  console.log(name);
  for (const what of ['first', 'ready', 'load']) {
    const pairs = got[k].map((r, i) => [r?.[what], got[0][i]?.[what]]).filter(([a, b]) => a && b);
    const mine = median(pairs.map(([a]) => a));
    let line = `  ${{ first: 'first paint', ready: 'page ready ', load: 'all loaded ' }[what]}  ${mine.toFixed(0)} ms`;
    if (k) {
      const d = pairs.map(([a, b]) => a - b);
      const tries = Array.from({ length: 2000 }, () => median(d.map(() => d[(Math.random() * d.length) | 0]))).sort((x, y) => x - y);
      line += `   ${median(d).toFixed(1)} ms (${tries[50].toFixed(1)} to ${tries[1949].toFixed(1)}), ${pairs.length} pairs`;
    }
    console.log(line);
  }
}
server.close();
process.exit();
