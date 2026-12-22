// Agents and Cuttings: `tsubasa cut`, `cuttings` and `uncut`, in a real browser.
//   node agent-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib path/to/tsubasa
// Off-screen: have the bench display up. About a minute; its profile is a temporary folder.
import http from 'node:http';
import { execFile, spawn } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [app, lib, cli] = process.argv.slice(2);
if (!cli) { console.error('usage: agent-test.mjs APP LIB CLI'); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let ids = 0, failed = 0;
const asked = [];  // [path, cookie]
const server = http.createServer((q, s) => {
  const cookie = q.headers.cookie || '';
  asked.push([q.url, cookie]);
  s.setHeader('content-type', 'text/html; charset=utf-8');
  if (!cookie) s.setHeader('set-cookie', `who=v${++ids}; path=/`);
  s.end(`<title>${q.url}</title><h1>Town</h1><p style="height:1000px">Some words.</p><h2>Next departures</h2><table id=dep style="width:420px;height:120px"><tr><td>Airport<td>3 min</table>
    <section id=wx style="width:300px;height:140px"><h3>Weather</h3><p>Rain, 24</p><button onclick="document.querySelector('#late').innerHTML='<div id=made style=width:200px;height:80px>Only after a click</div>'">More</button></section><div id=late></div>`);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${server.address().port}`;
const check = (name, ok, got) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${got}`}`); };

async function browser(env, acts, body) {
  const dir = mkdtempSync(join(tmpdir(), 'ts-cut-')), sock = join(dir, 'a.sock');
  const p = spawn(app, [`--user-data-dir=${dir}/p`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser', `--tsubasa-pages=${base}/mine`, `--tsubasa-ui=${lib}`],
    { env: { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_CUTTINGS: '1', TSUBASA_AGENT_SOCKET: sock, TSUBASA_TEST_ACTS: acts, ...env } });
  let err = '', died = null;
  p.stderr.on('data', (d) => (err += d));
  p.on('exit', (code, signal) => (died = `${code}/${signal}`));
  const start = Date.now();
  const t = (...args) => new Promise((done) => execFile(cli, args, { env: { ...process.env, TSUBASA_AGENT_SOCKET: sock }, timeout: 45000 }, (e, out, bad) => done((e ? 'error: ' : '') + (out + bad).trim())));
  for (let i = 0; i < 100 && !existsSync(sock) && !died; i++) await sleep(100);
  await body(t, (secs) => sleep(Math.max(0, secs * 1000 - (Date.now() - start))), () => err.match(/tsubasa: (act|js) .*/g) || []);
  check('still running at the end', !died, died);
  if (!died) p.kill();
  for (let i = 0; i < 25 && !died; i++) await sleep(200);
  if (!died) p.kill('SIGKILL');
  rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}

// The person's space has its own logins; the agent's page has everyone's.
await browser({}, '2:isolate=1,4:go=/mine,6:cut=#wx,9:go=/mine,30:cuttings', async (t, at, said) => {
  await at(11);
  let r = await t('open', `${base}/town`);
  check('a page of its own', /^t\d/.test(r), r);
  const who = await t('eval', 'document.cookie');
  const from = asked.length;
  r = await t('cut', '#dep');
  check('cut by a selector, on the person’s board', /^c\d+ “Next departures” is on “.+”’s board, 420×120/.test(r) && /Airport/.test(r), r);
  check('seen with the logins of the page it was cut from', asked.slice(from).some(([p, c]) => p === '/town' && c && who.includes(c)), `${who} / ${JSON.stringify(asked.slice(from))}`);
  const name = r.split(' ')[0];
  r = await t('cut', 'next departures');
  check('asked for again: the same one', r.startsWith(`${name} `) && /already there/.test(r), r);
  r = await t('cut', 'Weather', '--title', 'Rain today');
  check('cut by words, with a title of its own', /“Rain today” is on .* 300×140/.test(r), r);
  const ref = (await t('snap')).match(/(e\d+) button More/)?.[1];
  await t('click', ref);
  r = await t('cut', '#made');
  check('one that needs a click isn’t kept', /^error: not kept: that piece isn't there/.test(r), r);
  r = await t('cut', 'e999');
  check('a ref that’s gone', /^error: e999 is gone/.test(r), r);
  r = await t('cut', '#dep', '--space', 'Nowhere');
  check('a space that isn’t', /^error: no space called “Nowhere”/.test(r), r);
  r = await t('cuttings');
  check('the list: its own two, the person’s only counted', r.split('\n').length === 3 && /and 1 of the person's own$/.test(r) && !r.includes('/mine'), r);
  const numbers = r.match(/^c(\d+)/gm).map((x) => +x.slice(1)), other = `c${[1, 2, 3].find((n) => !numbers.includes(n))}`;
  r = await t('uncut', other);
  check('the person’s stays', /^error: that's the person's own/.test(r), r);
  r = await t('uncut', name);
  check('its own goes', /took “Next departures” off/.test(r), r);
  for (let i = 0; i < 200 && !said().some((l) => / act cuttings: /.test(l)); i++) await sleep(200);
  const last = said().filter((l) => / cuttings: /.test(l)).at(-1) || '';
  check('the person’s view didn’t move to the board', / cuttings: 2: /.test(last) && !/ busy/.test(last), last);
});
await browser({ TSUBASA_CUTTINGS: '0' }, '99:title', async (t) => {
  await sleep(2500);
  await t('open', `${base}/town`);
  const r = await t('cut', '#dep');
  check('turned off: agents can’t either', /^error: the person turned Cuttings off/.test(r), r);
});
console.log(failed ? 'agents and cuttings: FAILED' : 'agents and cuttings: passed');
process.exit(failed ? 1 : 0);
