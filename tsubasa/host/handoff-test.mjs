// What an agent asks the person for (`tsubasa handoff`), in a real browser: the card is in the middle of
// its page, though the page is in a space that hasn't been shown yet, and all of it can be read.
//   node handoff-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib path/to/tsubasa [picture.png]
// Off-screen: have the bench display up. About 15 seconds; its profile is a temporary folder.
import http from 'node:http';
import { execFile, spawn } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [app, lib, cli, picture] = process.argv.slice(2);
if (!cli) { console.error('usage: handoff-test.mjs APP LIB CLI [PICTURE]'); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failed = 0;
const check = (name, ok, got) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${got}`}`); };
const server = http.createServer((q, s) => { s.setHeader('content-type', 'text/html; charset=utf-8'); s.end(`<title>${q.url}</title><h1>${q.url}</h1>`); });
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const { port } = server.address();

const dir = mkdtempSync(join(tmpdir(), 'ts-ask-')), sock = join(dir, 'a.sock');
const p = spawn(app, [`--user-data-dir=${dir}/p`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser',
  `--tsubasa-pages=${['a', 'b', 'c'].map((x) => `http://127.0.0.1:${port}/${x}`).join(',')}`, `--tsubasa-ui=${lib}`],
  { env: { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_CUTTINGS: '0', TSUBASA_AGENT_SOCKET: sock,
    TSUBASA_TEST_ACTS: ['9:needs', '11:asks', picture && `11.2:snap=${picture}`, '11.5:title'].filter(Boolean).join(',') } });
let err = '', died = null;
p.stderr.on('data', (d) => (err += d));
p.on('exit', (code, signal) => (died = `${code}/${signal}`));
const start = Date.now();
const t = (...args) => new Promise((done) => execFile(cli, args, { env: { ...process.env, TSUBASA_AGENT_SOCKET: sock }, timeout: 30000 }, (e, out, bad) => done((out + bad).trim())));
for (let i = 0; i < 100 && !existsSync(sock) && !died; i++) await sleep(100);
await sleep(Math.max(0, 4000 - (Date.now() - start)));
const words = 'Sign in to App Store Connect to update the screenshots and send version 1.4 for review';
const opened = await t('open', `http://a-long-name.appstoreconnect.site.localhost:${port}/agents`);
check('a page of its own', /^t\d/.test(opened), opened);
const asking = t('handoff', words);
for (let i = 0; i < 100 && !died && !/act title/.test(err); i++) await sleep(200);
check('ran to the end', !died, died);
if (!died) p.kill();
await asking;
for (let i = 0; i < 25 && !died; i++) await sleep(200);
if (!died) p.kill('SIGKILL');
rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
server.close();

const said = err.match(/tsubasa: act asks: (.*?) \(tab/)?.[1] ?? 'nothing';
const [x, , w, , , W] = said.split(' ').map(Number);
check('the card is in the middle of the page', w > 0 && Math.abs(x + w / 2 - W / 2) <= 1, said);
check('it says where', /needs you on a-long-name\.appstoreconnect\.site\.localhost(?! \(cut\))/.test(said), said);
check('it says all of what for', said.includes(words) && !said.includes(`${words} (cut)`), said);
console.log(failed ? 'handoff: FAILED' : 'handoff: passed');
process.exit(failed ? 1 : 0);
