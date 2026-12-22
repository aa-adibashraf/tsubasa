// Cuttings in a real browser: cut, resize, brought up to date with the right logins, lost, turned off.
//   node browser-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib
// Off-screen: have the bench display up. About 50 seconds; its profile is a temporary folder.
import http from 'node:http';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [app, lib] = process.argv.slice(2);
if (!app || !lib) { console.error('usage: browser-test.mjs APP LIB'); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const dir = mkdtempSync(join(tmpdir(), 'tsubasa-cuttings-'));
let ids = 0, gone = false, phase = 'start';
const asked = [];  // [phase, path, cookie]

const server = http.createServer((q, s) => {
  const cookie = q.headers.cookie || '';
  asked.push([phase, q.url, cookie]);
  s.setHeader('content-type', 'text/html; charset=utf-8');
  // Each set of logins is somebody else.
  if (!cookie) s.setHeader('set-cookie', `who=v${++ids}; path=/`);
  const table = '<h2>Next departures</h2><table id=dep style="width:420px;height:120px"><tr><td>Airport<td>3 min</table>';
  s.end(`<title>${q.url}</title><p>${'Some words. '.repeat(400)}</p>${gone ? '<h2>Moved</h2>' : table}<p>${'More. '.repeat(400)}</p>`);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${server.address().port}`;

// Until it has said how its cuttings are as often as it's asked to (timers' slack: seconds, late in a run).
async function run(acts, seconds, env, at = []) {
  const asks = acts.match(/:cuttings(?=,|$)/g).length;
  const p = spawn(app, [`--user-data-dir=${dir}`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser',
    `--tsubasa-pages=${base}/other,${base}/buses`, `--tsubasa-ui=${lib}`],
    { env: { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_CUTTINGS: '1', TSUBASA_TEST_ACTS: acts, ...env } });
  let err = '', died = null;
  p.stderr.on('data', (d) => (err += d));
  p.on('exit', (code, signal) => (died = `${code}/${signal}`));
  const start = Date.now();
  for (const [t, f] of [...at, [seconds, () => {}]]) { await sleep(Math.max(0, t * 1000 - (Date.now() - start))); f(); }
  for (let i = 0; i < 75 && !died && (err.match(/act cuttings: /g) || []).length < asks; i++) await sleep(200);
  const early = died;
  if (!died) p.kill();
  for (let i = 0; i < 25 && !died; i++) await sleep(200);
  if (!died) p.kill('SIGKILL');
  return { early, said: err.match(/tsubasa: act (cuttings|board).*/g) || [] };
}

let failed = 0;
const check = (name, ok, more) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${more}`}`); };
const last = (r, what) => r.said.filter((l) => l.includes(`act ${what}`)).at(-1) || '(nothing)';

const a = await run('3:isolate=1,5:go=/buses,7.5:cut=#dep,10:cuttings,10.5:drag=458 198 558 228,11:cuttings,13:cuttings=update,18:isolate=0,20:cuttings=update,24:cuttings=update,36:cuttings', 37, {},
  [[12, () => (phase = 'own')], [18.5, () => (phase = 'between')], [20.5, () => (phase = 'everyone')], [23.5, () => { gone = true; phase = 'gone'; }]]);
check('ran to the end', !a.early, `died ${a.early}`);
const cards = a.said.filter((l) => /act cuttings: /.test(l));
check('cut out, with its place on the board and room around it', /at the board, 1: Next departures 420x120 at \{\{16, 52\}, \{440, 1[45]\d\}\}/.test(cards[0]), cards[0]);
check('resized by its corner, where it was', /at \{\{16, 52\}, \{5\d\d, 1\d\d\}\}/.test(cards[1]), cards[1]);
const who = (p) => asked.find(([when, path, cookie]) => when === p && path === '/buses' && cookie)?.[2];
check('brought up to date with the space’s logins', !!who('own'), 'never asked for');
check('and with everyone’s once those are off', !!who('everyone') && who('everyone') !== who('own'), `${who('own')} then ${who('everyone')}`);
check('says when it’s not on the page any more', / lost/.test(last(a, 'cuttings: ')), last(a, 'cuttings: '));
const b = await run('4:board,5:cuttings', 6, { TSUBASA_CUTTINGS: '0' });
check('turned off: no board, and it’s kept', /board: 0/.test(last(b, 'board')) && /1: Next departures.*no card/.test(last(b, 'cuttings: ')), b.said.join(' / '));
rmSync(dir, { recursive: true, force: true });
console.log(failed ? 'cuttings in a browser: FAILED' : 'cuttings in a browser: passed');
process.exit(failed ? 1 : 0);
