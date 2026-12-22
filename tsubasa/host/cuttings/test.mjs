#!/usr/bin/env node
// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The page side of Cuttings (cuttings.js): a piece is found again after the page changed, and another
// one never taken for it.      node tsubasa/host/cuttings/test.mjs [browser binary]
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const binary = process.argv[2] || '/Volumes/Dev/chromium/ungoogled-macos/build/src/out/Release/Tsubasa.app/Contents/MacOS/Tsubasa';
const library = readFileSync(new URL('cuttings.js', import.meta.url), 'utf8');
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const card = (cls, h, body, more = '') => `<section class="${cls}" style="width:300px;height:140px;border:1px solid #999;margin:10px" ${more}><h3>${h}</h3><p>${body}</p></section>`;
const css = '<!doctype html><style>body{font:15px system-ui;margin:0}</style>';
// [what, the page cut from, what was cut, the page later, what should be found (null: nothing)]
const cases = [
  ['the same page', `<main>${card('card', 'Weather', 'Dhaka 24 degrees and rain')}${card('card', 'Buses', 'Next bus in 4 minutes')}</main>`, 'section:nth-of-type(2)', null, 'Buses'],
  ['other words in it', `<main>${card('card', 'Weather', 'Dhaka 24 degrees and rain')}${card('card', 'Buses', 'Next bus in 4 minutes')}</main>`, 'section:nth-of-type(1)', `<main>${card('card', 'Weather', 'Dhaka 31 degrees, clear sky tonight')}${card('card', 'Buses', 'None')}</main>`, 'Weather'],
  ['moved down by an advert', `<main>${card('card', 'Weather', 'rain')}${card('card', 'Buses', 'soon')}</main>`, 'section:nth-of-type(2)', `<main>${card('card ad', 'Buy a car today', 'cheap')}${card('card', 'Weather', 'sun')}${card('card', 'Buses', 'late')}</main>`, 'Buses'],
  ['class names from another build', `<div><div>${card('css-1x2y3z', 'Score', 'Home 2, Away 1')}</div></div>`, 'section', `<div><p>Live</p><div>${card('css-9q8w7e', 'Score', 'Home 3, Away 1')}</div></div>`, 'Score'],
  ['in another place, under its heading', '<main><h2>Prices</h2><table id=t style="width:400px;height:120px"><tr><td>Gold<td>100</table></main>', 'table', '<aside>News</aside><main><div><h2>Prices</h2><table style="width:400px;height:130px"><tr><td>Gold<td>140</table></div></main>', 'Gold'],
  ['gone', `<main>${card('card', 'Weather', 'rain in the west')}</main>`, 'section', '<main><h1>Sign in to go on</h1><form style="width:300px;height:140px"><input></form></main>', null],
  ['gone, another in its place', `<main>${card('card', 'Weather', 'Dhaka degrees rain humid')}</main>`, 'section', `<main><article style="width:900px;height:700px"><h3>Terms of service</h3><p>Please read these before going on</p></article></main>`, null],
  ['by its test id', `<main>${card('a', 'One', 'x')}${card('a', 'Two', 'y', 'data-testid=price')}</main>`, '[data-testid=price]', `<main>${card('b', 'One', 'x')}<div>${card('b', 'Deal of the day', 'z', 'data-testid=price')}</div></main>`, 'Deal'],
];
const profile = mkdtempSync(join(tmpdir(), 'tsubasa-cut-'));
const browser = spawn(binary, ['--headless=new', `--user-data-dir=${profile}`, '--use-mock-keychain', '--no-first-run', '--remote-debugging-port=0', '--window-size=1000,900', 'about:blank'], { stdio: 'ignore' });
let failed = 0;
const check = (ok, what) => { if (!ok) failed++; console.log(`cuttings.js ${ok ? 'ok' : 'FAIL'}  ${what}`); };
try {
  const file = join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 75 && !existsSync(file); i++) await sleep(200);
  const port = readFileSync(file, 'utf8').split('\n')[0];
  const t = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
  const ws = new WebSocket(t.webSocketDebuggerUrl);
  await new Promise((done) => (ws.onopen = done));
  let id = 0;
  const waiting = new Map();
  ws.onmessage = (m) => { const d = JSON.parse(m.data); waiting.get(d.id)?.(d); waiting.delete(d.id); };
  await sleep(300);
  const call = (method, params = {}) => new Promise((done) => { waiting.set(++id, done); ws.send(JSON.stringify({ id, method, params })); });
  const run = async (expression) => { const r = await call('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true }); if (r.result.exceptionDetails) throw new Error(r.result.exceptionDetails.exception?.description); return r.result.result.value; };
  const page = (html) => run(`document.documentElement.innerHTML = ${JSON.stringify(css + html)}; delete globalThis.__tsubasaCut; ${library}; 1`);
  const C = '__tsubasaCut';
  for (const [what, before, cut, after, want] of cases) {
    await page(before);
    const d = await run(`${C}.pick(), ${C}.keep(document.querySelector(${JSON.stringify(cut)})), ${C}.state.find`);
    await page(after ?? before);
    const got = await run(`(() => { const e = ${C}.look(${JSON.stringify(d)}); return e ? e.textContent.slice(0, 40) : null; })()`);
    check(want === null ? got === null : got?.startsWith(want), `${what}: ${JSON.stringify(got)}`);
  }
  // The picture's place, with a header stuck over it and a page zoomed.
  await page(`<header style="position:fixed;top:0;left:0;right:0;height:80px;background:red">Menu</header><div style="height:1500px"></div>${card('card', 'Weather', 'rain')}<div style="height:2000px"></div>`);
  const d = await run(`${C}.pick(), ${C}.keep(document.querySelector('section')), ${C}.state.find`);
  const r = await run(`(() => { const r = ${C}.take(${JSON.stringify(d)}, innerWidth * 1.5); return { ...r, header: getComputedStyle(document.querySelector('header')).visibility }; })()`);
  check(Math.abs(r.w - 302 * 1.5) < 2 && Math.abs(r.y) < 4 && r.header === 'hidden', `its picture: in view, the header over it out of the way (${JSON.stringify(r)})`);
  // Picking by hand: the pointer, up, and esc.
  await page(`<div id=out style="width:500px;height:300px;padding:20px"><p id=in style="width:300px;height:80px">Some <b>words</b> here</p></div>`);
  await run(`${C}.pick()`);
  const at = await run(`(() => { const q = document.querySelector('b').getBoundingClientRect(); return [q.left + 5, q.top + 5]; })()`);
  await call('Input.dispatchMouseEvent', { type: 'mouseMoved', x: at[0], y: at[1] });
  await call('Input.dispatchKeyEvent', { type: 'keyDown', key: 'ArrowUp' });
  for (const type of ['mousePressed', 'mouseReleased']) await call('Input.dispatchMouseEvent', { type, x: at[0], y: at[1], button: 'left', clickCount: 1 });
  const s = await run(`${C}.state`);
  check(s.done && s.find.css[0] === '#out' && !(await run(`!!document.querySelector('tsubasa-cut')`)), `a word pointed at, ↑, a click: what's around it (${s.find?.css[0]})`);
  // Dragged across: whole rows of a list, all of the list, and no click for the page after it.
  await page(`<table id=news style="width:600px;border-spacing:0">${Array.from({ length: 12 }, (_, i) => `<tr style="height:30px"><td style="width:30px">${i + 1}.<td><a href="#gone">Story number ${i + 1}</a>`).join('')}</table><p>Below</p>`);
  const pull = async (x0, y0, x1, y1) => {
    await run(`${C}.pick()`);
    const o = await run(`(() => { const q = document.querySelector('#news').getBoundingClientRect(); return [q.left, q.top]; })()`);
    const ev = (type, x, y, buttons = 1) => call('Input.dispatchMouseEvent', { type, x: o[0] + x, y: o[1] + y, button: 'left', buttons, clickCount: 1 });
    await ev('mouseMoved', x0, y0, 0); await ev('mousePressed', x0, y0);
    for (let i = 1; i <= 6; i++) await ev('mouseMoved', x0 + (x1 - x0) * i / 6, y0 + (y1 - y0) * i / 6);
    await ev('mouseReleased', x1, y1, 0);
    return run(`${C}.state`);
  };
  const some = await pull(60, 5, 300, 146);
  check(some.find?.css[0] === '#news' && Math.abs(some.rect[3] - 150) < 3 && some.rect[2] > 590, `dragged over five rows: those five, whole (${some.find?.css[0]} ${some.rect})`);
  const whole = await pull(5, 4, 590, 355);
  check(whole.find?.css[0] === '#news' && !whole.find.part && Math.abs(whole.rect[3] - 360) < 3, `dragged over all of it: the list itself (${JSON.stringify(whole.find?.part)} ${whole.rect})`);
  check((await run('location.hash')) === '', 'the page gets no click from it');
  const five = await run(`(() => { const r = ${C}.take(${JSON.stringify(some.find)}, innerWidth); return [r.w, r.h]; })()`);
  check(five[0] > 590 && Math.abs(five[1] - 150) < 3, `found again: the same five (${five})`);
  // What it's called: words, not numbers marked up as a heading.
  await page(`<title>weather - Google Search</title><div id=wob style="width:400px;height:200px"><div role=heading style="height:30px">20<span>68</span>°C°C°F °F</div><p>Partly cloudy</p></div>`);
  const w = await run(`document.title = 'weather - Google Search', ${C}.of(null, '#wob').title`);
  check(w === 'weather', `a row of numbers isn't its title (${w})`);
  // An agent's: a selector exactly, words with what they're the title of, a control with what it's in.
  await page(`<main><h1>Town</h1><p style="height:900px">Intro</p><h2>Next departures</h2><table id=dep style="width:400px;height:90px"><tr><td>Airport<td>3 min</table>
    <section id=wx style="width:300px;height:120px"><h3>Weather</h3><p>Rain, 24</p></section><div id=box style="width:320px;height:60px"><a href="#" style="font-size:9px">x</a></div><p style="height:1900px">End</p></main>`);
  const of = (what, el = 'null') => run(`(() => { const r = ${C}.of(${el}, ${JSON.stringify(what)}); return r.error ? 'error: ' + r.error : ${C}.look(r.find)?.id || r.find.css[0]; })()`);
  for (const [what, el, want] of [['#dep', , /^dep$/], ['next departures', , /^dep$/], ['Weather', , /^wx$/], ['3 min', , /^(dep|td|tr|#dep)/], ['', "document.querySelector('a')", /^box$/], ['no such words', , /^error: nothing/], ['body', , /^error: that is the whole/], ['main', , /^error: .*tall/]]) {
    const got = await of(what, el);
    check(want.test(got), `an agent asks for “${what || el}”: ${got}`);
  }
  await run(`${C}.pick()`);
  await call('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape' });
  const e = await run(`${C}.state`);
  check(e.done && !e.find, 'esc keeps nothing');
} catch (e) { check(false, e.stack); } finally {
  browser.kill();
  await sleep(700);
  try { rmSync(profile, { recursive: true, force: true, maxRetries: 8, retryDelay: 200 }); } catch {}
}
console.log(failed ? 'cuttings.js: FAILED' : 'cuttings.js: passed');
process.exit(failed ? 1 : 0);
