// The list under a sign-in field, in a real browser: under the field wherever the frame it's in is, along
// with it when it moves, and with the page's passkeys in it (never the browser's own menu as well).
//   node browser-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib [OUT]
// Off-screen: have the bench display up. About 20 seconds; its profiles are temporary folders. Pictures in OUT.
// The browser needs one-login-list.patch for `passkeys`, `passkeysInFrame` and `alone` (ONLY=plain,same,… runs some).
import http from 'node:http';
import { spawn } from 'node:child_process';
import { generateKeyPairSync } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [app, lib, out] = process.argv.slice(2);
if (!app || !lib) { console.error('usage: browser-test.mjs APP LIB [OUT]'); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// The field: 400x50 at (60, 40) of its own document.
const field = (more = '') => `<style>body{margin:0}</style><input id=u name=username type=email ${more} style="position:absolute;left:60px;top:40px;width:400px;height:50px;box-sizing:border-box">`;
const frame = (src, style) => `<iframe src="${src}" allow="publickey-credentials-get *" style="position:absolute;box-sizing:content-box;border:0;${style}"></iframe>`;
const waits = `<script>navigator.credentials.get({ mediation: 'conditional', publicKey: { challenge: new Uint8Array(32), rpId: 'site.localhost', userVerification: 'preferred' } })
  .then((c) => { document.title = 'in as ' + new TextDecoder().decode(c.response.userHandle); }, (e) => { document.title = 'no: ' + e.name; });</script>`;
let port;
const at = (host, path) => `http://${host}.localhost:${port}${path}`;
const pages = {
  '/field': () => field(),
  '/plain': () => field(),
  // App Store Connect's: another part of the same site, 150 down, in the page's own process.
  '/same': () => frame(at('id.site', '/field'), 'left:0;top:150px;width:900px;height:400px'),
  '/other': () => frame(at('elsewhere', '/field'), 'left:30px;top:120px;width:700px;height:400px;border:3px solid;padding:7px'),
  '/middle': () => frame(at('id.site', '/field'), 'left:20px;top:90px;width:700px;height:300px'),
  '/nested': () => frame(at('elsewhere', '/middle2'), 'left:10px;top:50px;width:800px;height:500px'),
  '/middle2': () => frame(at('deep.elsewhere', '/field'), 'left:20px;top:90px;width:700px;height:300px'),
  '/half': () => frame(at('id.site', '/field'), 'left:100px;top:100px;width:900px;height:400px;transform:scale(0.75);transform-origin:0 0'),
  '/moves': () => frame(at('id.site', '/field'), 'left:0;top:40px;width:900px;height:400px'),
  '/code': () => '<style>body{margin:0}</style><input id=u name=app_otp autocomplete=one-time-code style="position:absolute;left:60px;top:40px;width:400px;height:50px;box-sizing:border-box">',
  '/hint': () => field('autocomplete="username webauthn"'),
  '/wants': () => field('autocomplete="username webauthn"') + waits,
  '/passkeys': () => frame(at('id.site', '/wants'), 'left:0;top:150px;width:900px;height:400px'),
  '/both': () => field('autocomplete="username webauthn"') + waits,
};
const server = http.createServer((q, s) => {
  s.setHeader('content-type', 'text/html; charset=utf-8');
  s.end(`<!doctype html><title>${q.url}</title>${pages[q.url]?.() ?? ''}`);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
port = server.address().port;

let failed = 0;
const check = (name, ok, more) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${more}`}`); };

// Runs the browser on some pages; `during` gets its DevTools address.
async function run(list, acts, env = {}, during) {
  if (list.length === 1) acts = [`2.5:go=www.site.localhost:${port}${list[0]}`, ...acts];
  const dir = mkdtempSync(join(tmpdir(), 'tsubasa-logins-'));
  const p = spawn(app, [`--user-data-dir=${dir}`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser',
    ...(during ? ['--remote-debugging-port=0'] : []), `--tsubasa-pages=${list.map((x) => at('www.site', x)).join(',')}`, `--tsubasa-ui=${lib}`],
    { env: { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_CUTTINGS: '0', TSUBASA_TEST_LOGINS: 'a@b.c d@e.f', ...env, TSUBASA_TEST_ACTS: [...acts, `${acts.at(-1).split(':')[0] * 1 + 0.4}:title`].join(',') } });
  let err = '', died = null;
  p.stderr.on('data', (d) => (err += d));
  p.on('exit', (code, signal) => (died = `${code}/${signal}`));
  let found = null;
  if (during) {
    for (let i = 0; i < 100 && !died && !(found = err.match(/DevTools listening on (ws:\S+)/)); i++) await sleep(100);
    if (found) await during(found[1]).catch((e) => check('drives the page', false, e.message));
  }
  for (let i = 0; i < 200 && !died && !/act title/.test(err); i++) await sleep(200);
  const early = died;
  if (!died) p.kill();
  for (let i = 0; i < 25 && !died; i++) await sleep(200);
  if (!died) p.kill('SIGKILL');
  rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  const said = [...err.matchAll(/act logins: field (.*?); key (.*?); list (.*?); (.*) \(tab \d+, (\d+) windows\)/g)]
    .map(([, f, k, l, rows, windows]) => ({ field: f, key: k, list: l, rows, windows: +windows }));
  if (process.env.VERBOSE) console.log(list.join(' '), early, err.match(/tsubasa: (js|act) .*/g)?.join('\n'));
  return { early, said, err };
}
const box = (s) => (s || '').split(' ').map(Number);
const near = (a, b, by = 1.5) => Math.abs(a - b) <= by;
// The list right under a field that's really at (x, y), as wide as `w`; the key inside it.
function under(name, one, x, y, w = 400, h = 50) {
  const l = box(one?.list), k = box(one?.key);
  check(name, one && near(l[0], x) && near(l[1], y + h + 4), `field at ${x} ${y}, list at ${one?.list}`);
  check(`${name}: the key's in it`, one && k[0] > x && k[0] + k[2] < x + w && k[1] > y && k[1] + k[3] < y + h, `field at ${x} ${y} ${w} ${h}, key at ${one?.key}`);
}

const click = (x, y) => [`3.7:click=${x} ${y}`, '4.6:logins'];
const snap = (name) => (out ? [`4.7:snaplogins=${join(out, name)}.png`] : []);
// Where it's clicked, and where the field really is.
async function place(name, path, [x, y], ...real) {
  const r = await run([path], [...click(x, y), ...snap(path.slice(1))]);
  check(`${name}: ran to the end`, !r.early, `died ${r.early}`);
  under(name, r.said[0], ...real);
  check(`${name}: the site’s logins, the first chosen`, /^\[a@b\.c \/ .*\] \| d@e\.f \/ .* \| Open Passwords/.test(r.said[0]?.rows), r.said[0]?.rows);
}
// Passwords' verification codes: listed by whose they are (they come without the code), and the one picked
// is filled as it is then.
async function codes() {
  const value = "js=document.querySelector('#u').value";
  const r = await run(['/code'], [...click(200, 60), ...snap('codes'), '5.4:code=36', '6.2:logins', `6.4:${value}`]);
  under('a code field', r.said[0], 60, 40);
  check('the verification codes, by account, the first chosen', /^\[a@b\.c \/ Verification code · www\.site\.localhost\] \| d@e\.f \/ Verification code/.test(r.said[0]?.rows), r.said[0]?.rows);
  check('↩ fills the chosen one’s code, and the list goes', /js 100001/.test(r.err) && r.said[1]?.list === 'no', `${r.said[0]?.rows} → ${(r.err.match(/tsubasa: (js|act js).*/g) || []).at(-1)}; list ${r.said[1]?.list}`);
}
// Off-screen the mini window never has the keyboard, and its page would say it isn't focused: it's told it is.
async function focused(address) {
  const ws = new WebSocket(address);
  await new Promise((r, no) => { ws.onopen = r; ws.onerror = () => no(new Error('no DevTools')); });
  let id = 0;
  const calls = new Map();
  ws.onmessage = ({ data }) => { const m = JSON.parse(data); calls.get(m.id)?.(m.result); };
  const send = (method, params = {}, sessionId) => new Promise((ok) => { calls.set(++id, ok); ws.send(JSON.stringify({ id, method, params, sessionId })); });
  await sleep(3000);
  for (const t of (await send('Target.getTargets')).targetInfos.filter((t) => t.type === 'page' && t.url.includes('site.localhost'))) {
    const { sessionId } = await send('Target.attachToTarget', { targetId: t.targetId, flatten: true });
    await send('Emulation.setFocusEmulationEnabled', { enabled: true }, sessionId);
  }
}
// A page in Peek or the mini window (the strip's page is another): the list, esc for the list alone, a code.
async function over(name, act) {
  const during = act === 'mini' ? focused : undefined;
  const [logins, code] = await Promise.all([
    run(['/plain'], [`3.6:${act}`, '6.4:over click=200 60', '7.3:logins', ...(out ? [`7.4:snaplogins=${join(out, act)}.png`] : []), '7.6:over code=53', '8:logins', '8.2:over click=200 60', '9.1:logins', '9.3:over code=125', '9.5:logins'], {}, during),
    run(['/code'], [`3.6:${act}`, '6.4:over click=200 60', '7.3:logins', '7.6:over code=36', '8.4:logins', "8.6:over js=document.querySelector('#u').value"], {}, during),
  ]);
  check(`${name}: ran to the end`, !logins.early && !code.early, `died ${logins.early} ${code.early}`);
  const [first, shut, again, down] = logins.said;
  under(name, first, 60, 40);
  check(`${name}: the site’s logins, the first chosen`, /^\[a@b\.c \/ .*\] \| d@e\.f \/ .* \| Open Passwords/.test(first?.rows), first?.rows);
  check(`${name}: esc closes the list, not the page`, shut?.list === 'no' && again?.list && again.list !== 'no', `${shut?.list}, then ${again?.list}`);
  check(`${name}: ↓ chooses the next`, /^a@b\.c.*\[d@e\.f/.test(down?.rows), down?.rows);
  check(`${name}: a verification code, filled with ↩`, /Verification code/.test(code.said[0]?.rows) && /js 100001/.test(code.err) && code.said[1]?.list === 'no', `${code.said[0]?.rows} → ${(code.err.match(/tsubasa: js .*/g) || []).at(-1)}`);
}
const peek = () => over('in Peek', 'peek'), mini = () => over('in the mini window', 'mini');
async function moves() {
  const r = await run(['/moves'], [...click(200, 105), "4.7:js=document.querySelector('iframe').style.top='190px'", '5.8:logins', '5.9:code=53', '6.2:logins']);
  under('before it moves', r.said[0], 60, 80);
  under('it moves: the list goes with it', r.said[1], 60, 230);
  check('esc: gone', r.said[2]?.list === 'no', r.said[2]?.list);
}

// A page of the browser's, over DevTools, with somebody's passkeys (Chromium's virtual authenticator).
async function withPasskeys(address, path, users) {
  const ws = new WebSocket(address);
  await new Promise((r, no) => { ws.onopen = r; ws.onerror = () => no(new Error('no DevTools')); });
  let id = 0;
  const calls = new Map();
  ws.onmessage = ({ data }) => { const m = JSON.parse(data); if (calls.has(m.id)) { const [ok, no] = calls.get(m.id); m.error ? no(new Error(m.error.message)) : ok(m.result); } };
  const send = (method, params = {}, sessionId) => new Promise((ok, no) => { calls.set(++id, [ok, no]); ws.send(JSON.stringify({ id, method, params, sessionId })); });
  let target;
  for (let i = 0; i < 50 && !target; i++) { target = (await send('Target.getTargets')).targetInfos.find((t) => t.type === 'page' && t.url.endsWith(path)); if (!target) await sleep(100); }
  if (!target) throw new Error(`no page at ${path}`);
  const { sessionId } = await send('Target.attachToTarget', { targetId: target.targetId, flatten: true });
  await send('WebAuthn.enable', { enableUI: true }, sessionId);
  const { authenticatorId } = await send('WebAuthn.addVirtualAuthenticator', { options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true } }, sessionId);
  for (const user of users) {
    await send('WebAuthn.addCredential', { authenticatorId, credential: { credentialId: Buffer.from(user).toString('base64'), isResidentCredential: true, rpId: 'site.localhost', signCount: 1, userName: user, userDisplayName: user,
      userHandle: Buffer.from(user).toString('base64'), privateKey: generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey.export({ type: 'pkcs8', format: 'der' }).toString('base64') } }, sessionId);
  }
  await send('Page.reload', {}, sessionId);
  return { send, sessionId };
}
const title = "js=(document.querySelector('iframe')?.contentDocument || document).title";
async function passkeys() {
  let page;
  const r = await run(['/both'], ['5:click=200 60', '6:logins', ...(out ? [`6.1:snaplogins=${join(out, 'passkeys')}.png`] : []), '6.3:code=36', `7.8:${title}`, '8:logins'], {},
    async (ws) => { page = await withPasskeys(ws, '/both', ['me@site', 'you@site']); });
  under('with passkeys', r.said[0], 60, 40);
  check('the passkeys are in the list, then the logins, one line for another device',
    /^\[me@site \/ Passkey.*\] \| you@site \/ Passkey.* \| a@b\.c \/ .* \| d@e\.f \/ .* \| Passkey from Another Device… \| Open Passwords/.test(r.said[0]?.rows), r.said[0]?.rows);
  check('↩ signs in with the passkey', /js in as me@site/.test(r.err), (r.err.match(/tsubasa: js .*/g) || []).at(-1));
  return r;
}
async function passkeysInFrame() {
  const r = await run(['/passkeys'], ['5:click=200 215', '6:logins'], {}, async (ws) => { await withPasskeys(ws, '/passkeys', ['me@site']); });
  under('with a passkey, in a frame of the same site', r.said[0], 60, 190);
  check('the passkey is in the list there too', /^\[me@site \/ Passkey/.test(r.said[0]?.rows), r.said[0]?.rows);
}
// The list's half of it, with passkeys that aren't the browser's (it needn't have the patch).
async function handed() {
  const r = await run(['/hint'], [...click(200, 60), '4.7:passkeys=me@site you@site', '5.2:logins', ...(out ? [`5.3:snaplogins=${join(out, 'handed')}.png`] : []), '5.5:code=125', '5.6:logins', '5.7:code=36', '6.2:logins', '6.9:click=200 60', '7.8:logins']);
  under('passkeys come while the list is up', r.said[1], 60, 40);
  check('they go first, above the logins', /^\[me@site \/ Passkey • Apple Passwords\] \| you@site \/ Passkey • Apple Passwords \| a@b\.c \/ .* \| d@e\.f \/ .* \| Passkey from Another Device… \| Open Passwords/.test(r.said[1]?.rows), r.said[1]?.rows);
  check('↓ chooses the next', /\| \[you@site/.test(r.said[2]?.rows) || /^me@site.*\[you@site/.test(r.said[2]?.rows), r.said[2]?.rows);
  check('↩ picks it, and the list goes', /passkey picked: 1\b/.test(r.err) && r.said[3]?.list === 'no', r.said[3]?.list);
  check('the one used last comes first the next time', /^\[you@site/.test(r.said[4]?.rows), r.said[4]?.rows);
}
async function alone() {
  const r = await run(['/both'], ['5:click=200 60', '6:logins'], { TSUBASA_TEST_LOGINS: '' }, async (ws) => { await withPasskeys(ws, '/both', ['me@site']); });
  check('a passkey and no logins', /^\[me@site \/ Passkey.*\] \| Passkey from Another Device… \| Open Passwords/.test(r.said[0]?.rows), r.said[0]?.rows);
}

const parts = {
  plain: () => place('in the page itself', '/plain', [200, 60], 60, 40),
  same: () => place('in a frame of the same site', '/same', [200, 215], 60, 190),
  other: () => place('in a frame from another site, with a border', '/other', [200, 200], 100, 170),
  nested: () => place('in a frame in a frame', '/nested', [200, 200], 90, 180),
  half: () => place('in a frame drawn smaller', '/half', [250, 145], 145, 130, 300, 37.5),
  codes, peek, mini, moves, handed, passkeys, passkeysInFrame, alone,
};
// Each has its own browser and profile: five at a time.
const only = process.env.ONLY?.split(',');
const left = Object.entries(parts).filter(([n]) => !only || only.includes(n)).map(([, f]) => f);
await Promise.all(Array.from({ length: 5 }, async () => { for (let f; (f = left.shift()); ) await f(); }));
server.close();
console.log(failed ? 'logins in a browser: FAILED' : 'logins in a browser: passed');
process.exit(failed ? 1 : 0);
