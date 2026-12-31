#!/usr/bin/env node
// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The page side of Tsubasa's memory (memory.js) on made-up pages, headless.
//   node tsubasa/host/memory/test.mjs [browser binary] [folder for pictures]
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const binary = process.argv[2] || '/Volumes/Dev/chromium/ungoogled-macos/build/src/out/Release/Tsubasa.app/Contents/MacOS/Tsubasa';
const pictures = process.argv[3];
// The parts run side by side, each in a browser of its own (one window at a time is visible).
const PARTS = ['changes', 'endless', 'recycled', 'table', 'facebook', 'twice'];
const part = process.argv[4];
if (!part) {
  const codes = await Promise.all(PARTS.map((p) => new Promise((done) => spawn(process.execPath, [process.argv[1], binary, pictures ?? '', p], { stdio: 'inherit' }).once('exit', done))));
  console.log(codes.some(Boolean) ? 'memory.js: FAILED' : 'memory.js: passed');
  process.exit(codes.some(Boolean) ? 1 : 0);
}
const library = readFileSync(new URL('memory.js', import.meta.url), 'utf8');
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const lorem = (n) => `Paragraph ${'abcdefghijklmnopqrstuvwxyz'[n % 26].repeat(4)}${n} talks at some length about the harbour, the weather and what the boats brought in.`;
const page = (body, css = '') => `<!doctype html><meta charset=utf-8><title>t</title><style>body{font:16px/1.5 system-ui;max-width:720px;margin:20px auto}${css}</style>${body}`;
const article = (v) => page(`<nav><a href=/x>Home ${v}</a></nav><h1>Harbour news</h1><p>${v} minutes ago · ${v * 100} views</p>
  ${Array.from({ length: 12 }, (_, i) => `<p>${i === 4 && v === 2 ? 'The mayor has <b>resigned</b> since this was first published, the office said.' : lorem(i)}</p>`).join('')}
  <p>Price: <span>$${v === 1 ? 499 : 449}</span></p><p>Stock: ${v * 7} left in the warehouse</p>
  <ul>${Array.from({ length: v === 1 ? 3 : 5 }, (_, i) => `<li><b>user${i}</b> <time>${v + i}h ago</time><p>Comment number ${'one two three four five'.split(' ')[i]} says something.</p><p>And a second line of it, ${'uvwxyz'[i].repeat(5)}.</p></li>`).join('')}</ul>`);
const hn = (from) => page(`<table>${Array.from({ length: 30 }, (_, i) => `<tr class=athing><td>${i + 1}.</td><td><a href="https://s${from + i}.example/story">Story ${from + i} about something interesting that happened</a></td></tr><tr class=sub><td></td><td>${i} points by someone <a href="/item?id=${90000 + from + i}">${i + 1} hours ago</a></td></tr>`).join('')}</table>`);
const post = (i) => `<article data-testid=post style="height:220px;border:1px solid #8884;margin:12px 0;padding:12px"><a href=/user${i % 5}>User</a> <a href=/user${i % 5}/status/${100000 + i}><time>${i}m</time></a><p>${lorem(i)}</p></article>`;
const endless = (from) => page(`<main id=f>${Array.from({ length: 8 }, (_, i) => post(from + i)).join('')}</main><script>let n=${from + 8};addEventListener('scroll',()=>{if(scrollY+innerHeight>document.documentElement.scrollHeight-300&&n<${from + 60})for(let k=0;k<6;k++,n++)f.insertAdjacentHTML('beforeend',(${post.toString()}).call(null,n).replaceAll('undefined',''))})</script>`.replace('lorem(i)', '`Post ${i} talks at some length about the harbour`'), '');
// As X: only the posts near the screen exist, each put in its place.
const recycled = (from) => page(`<div role=feed id=f style="position:relative;height:9000px"></div><script>const post=${post.toString().replace('lorem(i)', '`Post ${i} talks at some length about the harbour`')};let had='';const draw=()=>{const a=Math.max(0,Math.floor(scrollY/250)-2),b=a+9;if(had===a)return;had=a;f.innerHTML=Array.from({length:b-a},(_,k)=>'<div class=cell style="position:absolute;width:100%;transform:translateY('+(a+k)*250+'px)">'+post(${from}+a+k)+'</div>').join('')};draw();addEventListener('scroll',draw)</script>`);
const menu = page(`<h1>Docs</h1><ul>${Array.from({ length: 14 }, (_, i) => `<li><a href=/docs/part-${i}>Part ${i} of the documentation, all about setting it up</a></li>`).join('')}</ul>${Array.from({ length: 30 }, (_, i) => `<p>${lorem(i)}</p>`).join('')}`);
// Replies to one post: dated, each with a link of its own, on the post's page.
const thread = (n) => page(`<h1>A question about boats</h1><p>${lorem(1)}</p>${Array.from({ length: n }, (_, i) => `<article data-testid=reply style="height:150px"><a href="/user${i}">user${i}</a> <a href="/talk/thread/${81000 + i}"><time>${i + 1}h</time></a><p>Reply ${'abcdefghijklmnop'[i].repeat(4)} has something to say about the boats in the harbour.</p></article>`).join('')}`);
// As Facebook: a post's own address is nowhere in it, its links go to people and by way of l.php, what
// follows them is new each load, and a post far from the screen is emptied. Every third is a photo, every third a link.
const facebook = (ids) => page(`<div role=main><div id=f></div></div><script>const ids=${JSON.stringify(ids)},cft='__cft__[0]=AZ'+Math.random().toString(36).slice(2)+'12345';
  const who=(i)=>i<9000?i%4:i,post=(i)=>'<div><a href="/stories/'+(1000+who(i))+'/UzpfSVNDOjE1/?view_single=1&'+cft+'">o</a> <h4><a data-ad-rendering-role=profile_name href="/page'+who(i)+'?'+cft+'">Page '+who(i)+'</a></h4><a href="?'+cft+'#?abc">12 hours ago</a><div data-ad-rendering-role=story_message>Post '+i+' talks at some length about the harbour</div>'
    +(i%3==0?'<a href="/photo/?fbid='+(700000+i)+'&set=a.'+(i*7919)+'&'+cft+'">photo</a>':i%3==1?'<a href="https://l.facebook.com/l.php?u=https%3A%2F%2Fshop'+i+'.example%2Fa&h=AT'+Math.random()+'">A long headline for whatever it is they sell here</a>':'')+'<div data-ad-rendering-role=like_button>626</div></div>';
  f.innerHTML=ids.map(()=>'<div class=post style="height:300px;margin:12px 0;overflow:hidden"></div>').join('');
  const draw=()=>[...f.children].forEach((c,k)=>{const q=c.getBoundingClientRect(),near=q.bottom>-900&&q.top<innerHeight+2600;if(near!==!!c.firstChild)c.innerHTML=near?post(ids[k]):''});draw();addEventListener('scroll',draw)</script>`);
const run = (from, n) => Array.from({ length: n }, (_, i) => from + i);
// Dated things that all lead to one address: it names none of them.
const alike = (from) => page(`<main>${run(from, 14).map((i) => `<article data-testid=post style="height:220px;margin:12px 0"><a href="/view/photo?n=${i}">Photo</a> <time>${i % 9}h</time><p>Post ${i} talks at some length about the harbour</p></article>`).join('')}</main>`);
const routes = { '/fb': facebook(run(400, 24)), '/fb-new': facebook([...run(9001, 3), ...run(500, 21)]), '/fb-back': facebook([...run(600, 4), ...run(400, 8), ...run(620, 14)]), '/alike': alike(900), '/alike2': alike(950), '/article1': article(1), '/article2': article(2), '/hn': hn(100), '/hn2': hn(92), '/endless': endless(500), '/endless2': endless(494), '/x': recycled(800), '/x2': recycled(795), '/menu': menu, '/front2': page(Array.from({ length: 20 }, (_, i) => `<p>${lorem(i + 60)}</p>`).join('')),
  '/talk/thread/70001': thread(9), '/talk/thread/70001?new': thread(12), '/groups/700012345': page(`<div role=feed>${Array.from({ length: 10 }, (_, i) => post(300 + i)).join('')}</div>`), '/groups/700012345?new': page(`<div role=feed>${Array.from({ length: 10 }, (_, i) => post(297 + i)).join('')}</div>`),
  '/account/login': page('<form><input type=password></form>'), '/shop/checkout': page('<p>Pay here</p>'), '/blog/passwordless-future': page('<p>Fine to read</p>') };
const server = http.createServer((q, s) => { s.setHeader('content-type', 'text/html'); s.end(routes[q.url] ?? ''); });
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const here = `http://127.0.0.1:${server.address().port}`;
const profile = mkdtempSync(join(tmpdir(), 'tsubasa-memory-'));
const browser = spawn(binary, ['--headless=new', `--user-data-dir=${profile}`, '--use-mock-keychain', '--no-first-run', '--remote-debugging-port=0', '--window-size=1000,900', `--host-resolver-rules=MAP *.facebook.com 127.0.0.1:${server.address().port}`, '--disable-features=HttpsUpgrades,HttpsFirstBalancedMode,HttpsFirstBalancedModeAutoEnable', 'about:blank'], { stdio: 'ignore' });
let failed = 0;
const check = (ok, what) => { if (!ok) failed++; console.log(`memory.js ${ok ? 'ok' : 'FAIL'}  ${what}`); };
try {
  const file = join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 75 && !existsSync(file); i++) await sleep(200);
  const port = readFileSync(file, 'utf8').split('\n')[0];
  const root = new WebSocket((await (await fetch(`http://127.0.0.1:${port}/json/version`)).json()).webSocketDebuggerUrl);
  await new Promise((done) => (root.onopen = done));
  let asked = 0;
  const answers = new Map();
  root.onmessage = (m) => { const d = JSON.parse(m.data); answers.get(d.id)?.(d); answers.delete(d.id); };
  const control = (method, params) => new Promise((done) => { answers.set(++asked, done); root.send(JSON.stringify({ id: asked, method, params })); });
  const open = async (path, origin = here) => {
    // A window each: a tab behind another counts as hidden, and nothing in it as seen.
    const { targetId } = (await control('Target.createTarget', { url: origin + path, newWindow: true })).result;
    const t = { id: targetId, webSocketDebuggerUrl: `ws://127.0.0.1:${port}/devtools/page/${targetId}` };
    const ws = new WebSocket(t.webSocketDebuggerUrl);
    await new Promise((done) => (ws.onopen = done));
    let id = 0;
    const waiting = new Map();
    ws.onmessage = (m) => { const d = JSON.parse(m.data); waiting.get(d.id)?.(d); waiting.delete(d.id); };
    const call = (method, params = {}) => new Promise((done) => { waiting.set(++id, done); ws.send(JSON.stringify({ id, method, params })); });
    // In a world of its own, as Tsubasa runs it.
    await call('Page.enable');
    await sleep(500);
    const frame = (await call('Page.getFrameTree')).result.frameTree.frame.id;
    const contextId = (await call('Page.createIsolatedWorld', { frameId: frame, worldName: 'tsubasa' })).result.executionContextId;
    const run = async (expression) => {
      const r = await call('Runtime.evaluate', { expression, contextId, returnByValue: true, awaitPromise: true });
      if (r.result.exceptionDetails) throw new Error(`${path}: ${r.result.exceptionDetails.exception?.description}`);
      return r.result.result.value;
    };
    await run(library);
    return { run, picture: async (name) => { if (pictures) writeFileSync(join(pictures, `${name}.png`), Buffer.from((await call('Page.captureScreenshot')).result.data, 'base64')); }, close: () => (ws.close(), control('Target.closeTarget', { targetId })) };
  };
  const M = '__tsubasaMemory';

  // What changed.
  if (part === 'changes') {
    const a = await open('/article1');
    const was = await a.run(`${M}.read()`);
    check(was.text.includes('Harbour news') && !was.text.includes('Home 1') && was.marks.length > 20, `reads the article (${was.text.length} characters, ${was.marks.length} marks), without its menu`);
    check((await a.run(`${M}.compare(${JSON.stringify(was.marks)})`)).new === 0, 'the same page: nothing new');
    a.close();
    const b = await open('/article2');
    const r = await b.run(`${M}.compare(${JSON.stringify(was.marks)})`);
    await sleep(1600);
    const lit = await b.run(`[...CSS.highlights].flatMap(([n, h]) => [...h].map((r) => r.toString())).join('|')`);
    check(r.new === 4, `an edited paragraph, a price, two comments: 4 new (${r.new})`);
    check(/resigned/.test(lit) && /\$449/.test(lit) && /four/.test(lit) && /five/.test(lit), 'they are lit');
    check(!/views|left in|ago|three|harbour/.test(lit), `not what counts by itself (${lit.slice(0, 160)})`);
    await b.picture('changed');
    const n = [await b.run(`${M}.next()`), await b.run(`${M}.next()`)];
    check(n[0].of === 4 && n[1].at === (n[0].at % 4) + 1, 'next goes round them');
    b.close();
    const c = await open('/front2');
    check((await c.run(`${M}.compare(${JSON.stringify(was.marks)})`)).mostly === true, 'another page at the same address: says nothing');
    c.close();
  }
  // In a feed new posts aren't lit (the line says it); new replies in a thread are.
  if (part === 'changes') {
    for (const [first, second, want] of [['/endless', '/endless2', 0], ['/hn', '/hn2', 0], ['/groups/700012345', '/groups/700012345?new', 0], ['/talk/thread/70001', '/talk/thread/70001?new', 3]]) {
      const a = await open(first);
      const was = await a.run(`${M}.read()`);
      a.close();
      for (const looked of [false, true]) {
        const b = await open(second);
        if (looked) await b.run(`${M}.feed()`);
        const r = await b.run(`${M}.compare(${JSON.stringify(was.marks)})`);
        check(r.new === want && !r.mostly, `${second}${looked ? ', its feed looked at first' : ''}: ${want} lit (${JSON.stringify(r)})`);
        b.close();
      }
    }
  }
  // What isn't to be remembered.
  for (const [path, want] of part !== 'changes' ? [] : [['/account/login', true], ['/shop/checkout', true], ['/blog/passwordless-future', false], ['/article1', false]]) {
    const p = await open(path);
    check((await p.run(`${M}.sensitive()`)) === want, `${path} is ${want ? '' : 'not '}sensitive`);
    p.close();
  }
  // Feeds: read one, come back to it with new posts on top.
  const feed = async (first, second, scrolls, above, shot) => {
    const a = await open(first);
    const store = new Map();
    const look = async (p) => {
      const f = await p.run(`${M}.feed()`);
      if (!f) return null;
      const said = f.ask.length ? await p.run(`${M}.known(${JSON.stringify(f.ask)}, ${JSON.stringify(f.ask.map((k) => store.get(k) ?? 0))}, 'yesterday, 21:04')`) : null;
      return { ...f, said: said || f.state };
    };
    await look(a);
    await sleep(1300);
    for (let i = 0; i < scrolls; i++) {
      await a.run(`scrollBy(0, 500)`);
      await sleep(1350);
      for (const k of (await look(a))?.seen ?? []) store.set(k, 1000);
    }
    const none = (await a.run(`!!document.querySelector('tsubasa-feed-end')`)) === false;
    check(store.size >= 5 && none, `${first}: saw ${store.size} items, drew no line the first time`);
    a.close();
    const b = await open(second);
    let r = await look(b);
    for (let i = 0; i < 14 && r?.said !== 'line'; i++) { await b.run(`scrollBy(0, 300)`); await sleep(300); r = await look(b); }
    await b.run(`document.querySelector('tsubasa-feed-end') && scrollTo(0, scrollY + document.querySelector('tsubasa-feed-end').getBoundingClientRect().top - 420)`);
    await sleep(1500);
    const at = await b.run(`(() => { const e = document.querySelector('tsubasa-feed-end'); if (!e) return null; const y = e.getBoundingClientRect(); const under = [...document.querySelectorAll('[data-testid=post],tr.athing')].find((p) => p.getBoundingClientRect().top >= y.top - 1); return { top: y.top, shown: e.style.visibility, under: under?.textContent.slice(0, 60) }; })()`);
    check(at && at.shown === 'visible' && new RegExp(above).test(at.under), `${second}: the line is right above the first seen one (${JSON.stringify(at)})`);
    await b.picture(shot);
    b.close();
  };
  if (part === 'endless') await feed('/endless', '/endless2', 6, '500m|Post 500', 'endless');
  if (part === 'recycled') await feed('/x', '/x2', 6, '800m|Post 800', 'recycled');
  if (part === 'table') await feed('/hn', '/hn2', 2, 'Story 100 ', 'hn');
  if (part === 'facebook' || part === 'twice') {
    const at = part === 'facebook' ? 'http://feed.facebook.com' : undefined;
    const store = new Map();
    const look = async (p) => {
      const f = await p.run(`${M}.feed()`);
      if (f?.ask.length) await p.run(`${M}.known(${JSON.stringify(f.ask)}, ${JSON.stringify(f.ask.map((k) => store.get(k) ?? 0))}, 'yesterday, 21:04')`);
      return f;
    };
    // Where the lines are, all the way down: each place one was seen at, by the post under it.
    const down = async (path, keep, shot) => {
      const p = await open(path, at), places = new Set(), took = new Set();
      let most = 0, feed = false, shown = false;
      for (let i = 0; i < 16; i++) {
        const f = await look(p);
        feed ||= !!f;
        await sleep(keep ? 1250 : 350);
        const l = await p.run(`(() => { const all = [...document.querySelectorAll('tsubasa-feed-end')], e = all.find((e) => e.style.visibility === 'visible'), y = e?.getBoundingClientRect().top; return { n: all.length, under: e && y > 0 && y < innerHeight ? [...document.querySelectorAll('.post,article')].find((c) => c.getBoundingClientRect().top >= y - 1)?.textContent.match(/Post \\d+/)?.[0] : null }; })()`);
        most = Math.max(most, l.n);
        if (l.under) places.add(l.under);
        if (l.under && shot && !shown) shown = true, await sleep(700), await p.picture(shot);
        for (const k of (await look(p))?.seen ?? []) took.add(k);
        await p.run(`scrollBy(0, 400)`);
      }
      p.close();
      if (keep) for (const k of took) store.set(k, 1000);
      return { feed, took: took.size, most, places: [...places] };
    };
    if (part === 'facebook') {
      const a = await down('/fb', true);
      check(a.feed && a.took >= 15 && !a.most, `Facebook: each post is one of its own, no line the first time (${JSON.stringify(a)})`);
      const b = await down('/fb-new', false);
      check(b.feed && !b.most, `Facebook: other posts by the same people, photos and links too: no line (${JSON.stringify(b)})`);
      const c = await down('/fb-back', false, 'facebook');
      check(c.most === 1 && c.places.join() === 'Post 400', `Facebook: one line, above the first seen one, and it stays there (${JSON.stringify(c)})`);
    } else {
      const a = await down('/alike', true), b = await down('/alike2', false);
      check(a.feed && b.feed && !a.took && !b.most, `things of one name: none counts as seen, no line (${JSON.stringify([a, b])})`);
    }
  }
  if (part === 'changes') {
    const m = await open('/menu');
    await m.run(`${M}.feed()`);
    await sleep(600);
    check((await m.run(`${M}.feed()`)) === null, 'a list of links in the docs is no feed');
    m.close();
  }
} catch (e) {
  check(false, e.stack);
} finally {
  browser.kill();
  await sleep(700);
  try { rmSync(profile, { recursive: true, force: true, maxRetries: 8, retryDelay: 200 }); } catch {}
  server.close();
}
process.exit(failed ? 1 : 0);
