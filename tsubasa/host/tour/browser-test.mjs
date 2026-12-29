// The tour in a real browser: by itself in a new profile, over the whole screen, and back into the window.
//   node browser-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib [OUT]
// Off-screen: have the bench display up. About 25 seconds; its profile is a temporary folder. Pictures in OUT.
// What each hour does is checked without a browser: tsubasa/scripts/checks.sh OUT tourtest.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [app, lib, out] = process.argv.slice(2);
if (!app || !lib) { console.error('usage: browser-test.mjs APP LIB [OUT]'); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failed = 0;
const check = (name, ok, more) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${more}`}`); };

const picture = (name) => (out ? [`tour=screen ${join(out, name)}.png`] : []);
const steps = [
  [9, 'tour=state'], [0, ...picture('dark')],
  [0.2, 'tour=key return'], [4.5, 'tour=state'], [0, ...picture('start')],
  [0.1, 'tour=key cmd+t'], [0.8, 'tour=sent g'], [0.1, 'tour=sent i'], [0.1, 'tour=sent x'], [0.1, 'tour=sent back'], [0.1, 'tour=sent t'], [0.4, 'tour=key return'], [6.5, 'tour=state'], [0, ...picture('strip')], [0.1, 'tour=heard'],
  [0.1, 'tour=key esc'], [4.5, 'tour=state'], [0, ...picture('dawn')],
  [0.1, 'tour=key return'], [3, 'tour=state'], [0.3, 'title'],
];
let at = 0;
const acts = steps.flatMap(([after, act]) => { at += after; return act ? [`${at.toFixed(2)}:${act}`] : []; });
const dir = mkdtempSync(join(tmpdir(), 'tsubasa-tour-'));
const p = spawn(app, [`--user-data-dir=${dir}`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser', '--tsubasa-pages=', '--no-startup-window', `--tsubasa-ui=${lib}`],
  { env: { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_CUTTINGS: '0', TSUBASA_TEST_TOUR: '1', TSUBASA_TEST_ACTS: acts.join(',') } });
let err = '', died = null;
p.stderr.on('data', (d) => (err += d));
p.on('exit', (code, signal) => (died = `${code}/${signal}`));
for (let i = 0; i < 250 && !died && !/act title/.test(err); i++) await sleep(200);
const early = died;
if (!died) p.kill();
for (let i = 0; i < 25 && !died; i++) await sleep(200);
if (!died) p.kill('SIGKILL');
rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
if (process.env.VERBOSE) console.log(err.match(/tsubasa: .*/g)?.join('\n'));
const said = [...err.matchAll(/act tour=state: (.*)/g)].map((m) => m[1]);
check('ran to the end', !early, `died ${early}`);
check('a new profile begins with the tour', /^dark.0 /.test(said[0]), said[0]);
check('↩ takes off', /^start.0 hour 8.2 /.test(said[1]), said[1]);
const typed = err.match(/act tour=sent t: (.*)/)?.[1];
check('⌘T, and what’s typed goes into the line', /asking "git"\+"hub.com"/.test(typed), typed);
check('↩, and on to the strip', /^strip.0 hour 12.7 .* of 6 /.test(said[2]), said[2]);
const heard = err.match(/act tour=heard: (.*)/)?.[1];
check('VoiceOver has its words, and its keys as buttons', /^AXStaticText 12:40 over lunch.*Pages stand side by side.* \| AXButton Option Command Left: the page before \| .*AXButton Skip the tour/.test(heard), heard);
check('esc: the end, with what can come along', /^dawn.0 hour 30.2 .*Start browsing/.test(said[3]), said[3]);
check('↩: it has gone, and ⌘T is there', /^no tour, and ⌘T/.test(said[4]), said[4]);
console.log(failed ? 'tour in a browser: FAILED' : 'tour in a browser: ok');
process.exit(failed ? 1 : 0);
