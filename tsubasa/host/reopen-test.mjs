// ⇧⌘T in a real browser: a closed page comes back where it was, with its history and its logins.
//   node reopen-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib [picture.png]
// Off-screen: have the bench display up. About 30 seconds; its profile is a temporary folder.
import http from 'node:http';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [app, lib, picture] = process.argv.slice(2);
if (!app || !lib) { console.error('usage: reopen-test.mjs APP LIB [PICTURE]'); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const dir = mkdtempSync(join(tmpdir(), 'tsubasa-reopen-'));
let ids = 0;
const server = http.createServer((q, s) => {
  s.setHeader('content-type', 'text/html; charset=utf-8');
  if (!q.headers.cookie) s.setHeader('set-cookie', `who=v${++ids}; path=/`);
  s.end(`<title>${q.url}</title><h1>${q.url}</h1><p>${'Some words. '.repeat(200)}</p>`);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${server.address().port}`;

const state = "js=location.pathname+' '+history.length+' '+document.cookie";
const acts = [
  '3:go=/c', '4:strip', "4.5:js=location.href='/c2'", `6:${state}`,
  // Closed, the page after it in front; then back.
  '6.5:shut', picture && `7.6:snap=${picture}`, '8:strip', '8.5:undo', '10:strip', `10.5:${state}`,
  // Changed one's mind while it's still closing.
  '11:shut', '11.1:undo', '12:strip', `12.5:${state}`,
  // From the menu bar.
  '13:shut', '14.5:menu=Reopen Closed', '16:strip',
  // A space with its own logins.
  '16.5:isolate=1', `19:${state}`, '19.5:shut', '21:undo', '23:strip', `23.5:${state}`,
  // Two: the last one first.
  '24:shut', '25:shut', '26:strip', '26.5:undo', '28:strip', '28.5:undo', '30:strip', '30.2:title',
].filter(Boolean).join(',');
const p = spawn(app, [`--user-data-dir=${dir}`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser',
  `--tsubasa-pages=${['a', 'b', 'c', 'd'].map((x) => `${base}/${x}`).join(',')}`, `--tsubasa-ui=${lib}`],
  { env: { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_CUTTINGS: '0', TSUBASA_TEST_ACTS: acts } });
let err = '', died = null;
p.stderr.on('data', (d) => (err += d));
p.on('exit', (code, signal) => (died = `${code}/${signal}`));
for (let i = 0; i < 300 && !died && !/act title/.test(err); i++) await sleep(200);
const early = died;
if (!died) p.kill();
for (let i = 0; i < 25 && !died; i++) await sleep(200);
if (!died) p.kill('SIGKILL');

const strips = [...err.matchAll(/act strip: (.*?) \(tab/g)].map((m) => m[1].replace(/ w\d+/g, '').replace(' / ', ' '));  // without the new tab page it starts with
const pages = [...err.matchAll(/js (\/\S* \d+ .*)/g)].map((m) => m[1].trim());
if (process.env.VERBOSE) console.log(strips, pages);
let failed = 0;
const check = (name, ok, more) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${more}`}`); };
check('ran to the end', !early, `died ${early}`);
check('closed', strips[1] === '/a /b [/d]', strips[1]);
check('back where it was, in front', strips[2] === '/a /b [/c2] /d', strips[2]);
check('with its history', !!pages[0] && pages[0] === pages[1], `${pages[0]} then ${pages[1]}`);
check('undone while it closes: it never went', strips[3] === '/a /b [/c2] /d' && pages[2] === pages[0], `${strips[3]} ${pages[2]}`);
check('Reopen Closed Tab in the menu bar does the same', strips[4] === '/a /b [/c2] /d', strips[4]);
check('a space with its own logins keeps them', strips[5] === '/a /b [/c2] /d' && !!pages[3] && pages[3].split(' ')[2] !== pages[0].split(' ')[2] && pages[4]?.split(' ')[2] === pages[3].split(' ')[2], `${strips[5]} ${pages[3]} then ${pages[4]}`);
check('two closed', strips[6] === '/a [/b]', strips[6]);
check('the last one first', strips[7] === '/a /b [/d]' && strips[8] === '/a /b [/c2] /d', `${strips[7]} then ${strips[8]}`);
rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
console.log(failed ? 'reopen: FAILED' : 'reopen: passed');
process.exit(failed ? 1 : 0);
