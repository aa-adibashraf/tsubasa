// The Downloads view with real downloads in it, off-screen: node view-test.mjs TEST_HOST DYLIB OUT [scene…]
// Pictures of it go to OUT, and what it says of itself is checked. Needs the Tsubasa Bench display.
import { spawn } from 'node:child_process'
import { mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { serve } from './server.mjs'

const [host, lib, out, ...only] = process.argv.slice(2)
rmSync(out, { recursive: true, force: true })
mkdirSync(out, { recursive: true })
const walls = join(dirname(fileURLToPath(import.meta.url)), '../../branding/wallpapers')
const M = 1 << 20

// Acts are [seconds in, what] (tsubasa_window.mm's runTestActs); a scene checks what was said back.
const scenes = {
  // Everything at once: flying, waiting, paused, failed, landed.
  all: { env: { TSUBASA_TEST_HOUR: '17.6' }, acts: (at) => [
    [0.6, 'downloads=set most 5'],
    ...['Morning_over_the_bay.jpg', 'Evening_over_the_bay.jpg'].map((p, i) => [0.7 + i * 0.1, `downloads=fetch ${at('/real/sky.jpg')} name=${p} page=https://unsplash.com title=Unsplash`]),
    [0.9, `downloads=fetch ${at(`/plain/${3 * M}/Field%20notes.pdf?type=application/pdf`)}`],
    [1.0, `downloads=fetch ${at(`/missing/10/Old%20talk.mp4`)}`],
    [1.6, `downloads=fetch ${at(`/plain/${90 * M}/ubuntu-26.04-desktop-arm64.iso?rate=2500000`)} wings=8`],
    [1.7, `downloads=fetch ${at(`/plain/${40 * M}/Rivers%20from%20above.mov?rate=1500000&type=video/quicktime`)}`],
    [1.8, `downloads=fetch ${at(`/plain/${14 * M}/Live%20at%20the%20harbour.flac?rate=600000&type=audio/flac`)} wings=4`],
    [1.9, `downloads=fetch ${at(`/chunked/${30 * M}/export.csv?rate=900000`)}`],
    [2.0, `downloads=fetch ${at(`/plain/${20 * M}/Zed.dmg?rate=700000`)} wings=3`],
    [2.1, `downloads=fetch ${at(`/plain/${9 * M}/typeface-family.zip?rate=700000`)}`],
    [2.2, `downloads=fetch ${at(`/plain/${50 * M}/dataset.tar.gz?rate=700000`)}`],
    [2.3, `downloads=fetch ${at(`/plain/${5 * M}/manual.epub`)} paused=1`],
    [2.6, 'downloads'], [5, 'downloads='], [5.1, 'snap=OUT/all.png'],
    [5.3, 'downloads=pick 0'], [5.8, 'snap=OUT/all-picked.png'],
    [6.0, 'downloads=which 3'], [6.1, 'downloads=pick 0'], [6.7, 'snap=OUT/all-landed.png'],
    [6.9, 'downloads=which 2'], [7.0, 'downloads=pick 1'], [7.4, 'snap=OUT/all-wire.png'], [7.5, 'downloads='],
    [7.7, 'downloads=add ' + at('/plain/1000/photo[001-120].jpg')], [8.2, 'snap=OUT/all-add.png'], [8.3, 'downloads='], [8.4, 'downloads=cancel'],
    [8.6, 'downloads=ask limit'], [9.1, 'snap=OUT/all-ask.png'], [9.2, 'downloads=cancel'],
    [9.4, 'code=53'], [9.6, 'code=53'], [9.8, 'code=53'], [10.2, 'downloads='], [10.3, 'popover=2'], [11, 'snappop=OUT/all-glance.png'], [11.2, 'quit'],
  ], check: (said) => [
    /5 flying/.test(said('downloads=', 0)) || 'five are in the air at once',
    /1 paused/.test(said('downloads=', 0)) || 'one is paused',
    /3 landed/.test(said('downloads=', 0)) || 'three have landed',
    /1 failed/.test(said('downloads=', 0)) || 'one failed',
    /card yes/.test(said('downloads=', 2)) || 'the add card is up',
    /closed/.test(said('downloads=', 3)) || 'escape goes back a step at a time and then out',
  ] },
  empty: { env: { TSUBASA_TEST_HOUR: '9' }, acts: () => [
    [1, 'downloads'], [2.2, 'snap=OUT/empty.png'], [2.4, 'downloads='], [2.5, 'code=53'], [2.8, 'popover=2'], [3.4, 'snappop=OUT/empty-glance.png'], [3.6, 'settings=7'], [4.6, 'snapkey=OUT/settings.png'], [4.8, 'quit'],
  ], check: (said) => [/open, 0 lines/.test(said('downloads=', 0)) || 'nothing is listed'] },
  // By the keyboard: pause and go on, rename, add, search, pick all, remove.
  hands: { acts: (at) => [
    [0.8, `downloads=fetch ${at(`/plain/${60 * M}/horse.zip?rate=700000`)}`], [1.4, 'downloads'], [1.8, 'code=125'], [2, 'code=49'], [2.5, 'downloads='],
    [2.6, 'code=49'], [3.2, 'downloads='], [3.3, 'downloads=ask rename'], [3.6, 'type=Zebra'], [3.9, 'code=36'], [4.4, 'downloads=list'],
    [4.5, `downloads=add ${at(`/plain/${M}/small.txt`)}`], [5, 'code=36+cmd'], [6, 'downloads=list'],
    [6.1, 'type=zeb'], [6.5, 'downloads='], [6.6, 'code=53'], [6.9, 'key=a'], [7.2, 'downloads='], [7.3, 'code=51'], [7.8, 'downloads='], [7.9, 'key=a'], [8.1, 'code=51'], [8.5, 'downloads='], [8.7, 'quit'],
  ], check: (said, got) => [
    /1 paused/.test(said('downloads=', 0)) || 'space pauses it',
    /1 flying/.test(said('downloads=', 1)) || 'and again, it goes on',
    /"Zebra.zip"/.test(said('downloads=list', 0)) || 'renamed while it comes down',
    /3 100% "[^"]*"/.test(said('downloads=list', 1)) || 'one added from its card has landed',
    /open, 2 lines/.test(said('downloads=', 2)) || 'typing finds it',
    /picked 2/.test(said('downloads=', 3)) || '⌘A picks both',
    /open, 2 lines, 0 waiting 1 flying 0 paused 0 landed/.test(said('downloads=', 4)) || 'delete takes the landed one off the list, not the one still coming',
    /open, 0 lines/.test(said('downloads=', 5)) || 'by itself, that one too',
    (got.length === 1 && !got[0].endsWith('.tsubasa')) || `the landed file stays and nothing half done does (${got.join(', ')})`,
  ] },
  // Quit in the middle; the next time it goes on from there.
  again: { acts: (at) => [[0.8, `downloads=fetch ${at(`/plain/${24 * M}/long.bin?rate=1000000`)}`], [3, 'downloads=list'], [3.1, 'quit']],
    then: () => [[1.2, 'downloads=list'], [6.5, 'downloads=list'], [6.7, 'quit']],
    check: (said, got, server) => {
      const before = Number(/\[1 1 (\d+)%/.exec(said('downloads=list', 0))?.[1]), after = Number(/\[1 1 (\d+)%/.exec(said('downloads=list', 1))?.[1])
      return [
        before > 10 || `it was well under way (${before}%)`,
        after >= before - 8 || `it goes on from where it was (${before}%, then ${after}%)`,
        /\[1 3 100%/.test(said('downloads=list', 2)) || 'and lands',
        server.seen.filter((r) => r.range).length > 6 || 'asked for what was missing',
      ]
    } },
  // The browser's own: on its way, paused, held back, landed, cancelled; then one fails.
  theirs: { env: { TSUBASA_TEST_HOUR: '11' }, files: (dir) => {
    const now = Date.now() / 1000, one = (id, name, more) => ({ id, name, state: 0, progress: 0.4, detail: '', url: `http://files.test/${name}`, mime: '', page: 'Files', from: 'http://files.test/', partition: 0, got: 8 * M, size: 20 * M, speed: 2e6, left: 6, paused: false, resumes: false, path: `${dir}/got/${name}`, half: '', asked: false, began: now - id, ended: 0, why: '', held: 0, ...more })
    const all = [one(1, 'Rivers.mov'), one(2, 'Harbour.flac', { paused: true, speed: 0 }), one(3, 'Setup.zip', { held: 2, got: 20 * M }), one(4, 'Notes.txt'), one(5, 'Old.iso', { state: 2, ended: now - 9 }), one(6, 'Months ago.iso', { state: 2, why: 'The connection was lost.', resumes: true, ended: now - 9e6 })]
    writeFileSync(`${dir}/got/Notes.txt`, 'landed')
    writeFileSync(`${dir}/one.json`, JSON.stringify(all))
    writeFileSync(`${dir}/two.json`, JSON.stringify([{ ...all[0], state: 2, why: 'The connection was lost.', resumes: true, ended: now }, all[1], all[2], { ...all[3], state: 1, got: 6, size: 6, ended: now }, all[4], all[5]]))
  }, acts: (at) => [
    [0.7, 'downloads=theirs DIR/one.json'], [0.8, 'downloads'], [2.6, 'downloads='], [2.7, 'downloads=list'], [2.8, 'snap=OUT/theirs.png'],
    [3, 'downloads=to pause Rivers.mov'], [3.1, 'downloads=to resume Harbour.flac'], [3.2, 'downloads=to resume Setup.zip'], [3.3, 'downloads=to dare Setup.zip'],
    [3.4, 'downloads=theirs DIR/two.json'], [3.5, 'downloads=which 2'], [3.6, 'downloads=pick 2'], [4.6, 'downloads='], [4.7, 'downloads=list'], [4.8, 'downloads=sure'], [4.9, 'snap=OUT/theirs-held.png'],
    [5, 'downloads=to resume Rivers.mov'], [5.1, 'downloads=to rename Notes.txt'],
    [5.2, 'downloads=folder http://a.test/x.zip x.zip'], [5.3, 'downloads=link https://files.test/menu.txt 0'], [5.4, `downloads=link ${at('/plain/1000/menu.txt')} 1`], [5.5, 'downloads=link blob:x 1'],
    [6.4, 'downloads=which 0'], [6.5, 'downloads=list'], [6.6, 'quit'],
  ], check: (said, got, server, log) => [
    /2 flying 1 paused 0 landed/.test(said('downloads=', 0)) || `paused and held ones aren’t in the air (${said('downloads=', 0)})`,
    /"Rivers.mov" 8.4 MB of 21 MB  ·  2.0 MB\/s  ·  /.test(said('downloads=list', 0)) || 'the bytes, speed and time of the browser’s own are told',
    /"Setup.zip" Held back/.test(said('downloads=list', 0)) || 'one held back says so',
    /download 1 action 4\n/.test(log) || 'it’s paused by the browser',
    /download 2 action 5\n/.test(log) || 'and goes on',
    log.match(/download 3 action \d/g)?.join() === 'download 3 action 6' || 'only keeping it lets a held one through',
    /open, 4 lines.*3 on the wire/.test(said('downloads=', 1)) || 'what fell just now is on the wire, what was cancelled or fell long ago isn’t',
    /download 1 action 5\n/.test(log) || 'a failed one goes on where it was',
    /sure of Notes.txt \(/.test(said('downloads=sure', 0)) || 'a landed one is known by its file',
    /got \(/.test(said('downloads=folder', 0)) || 'the folder set in Tsubasa holds for the browser’s too',
    ([/: yes/, /: no/, /: no/].every((r, i) => r.test(said('downloads=link', i))) && !got.includes('menu.txt')) || 'the page menu’s links: not a plain one from a secure page, nor one that isn’t on the web',
  ] },
  // Thousands in the list.
  many: { acts: (at) => [[0.6, 'downloads=many 3000 ' + at('/plain/1000')], [2.2, 'downloads'], [2.6, `downloads=fetch ${at(`/plain/${30 * M}/one.zip?rate=700000`)}`], [3.4, 'downloads=time'], [3.8, 'snap=OUT/many.png'], [4, 'quit']],
    check: (said) => [parseFloat(said('downloads=time', 0).split(': ')[2]) < 60 || `a refresh is quick (${said('downloads=time', 0)})`] },
  narrow: { env: { TSUBASA_TEST_HOUR: '22', TSUBASA_TEST_WIDTH: '640' }, acts: (at) => [
    [0.8, `downloads=fetch ${at(`/plain/${30 * M}/A%20film%20with%20a%20rather%20long%20name%20that%20has%20no%20end.mkv?rate=900000`)}`],
    [0.9, `downloads=fetch ${at(`/plain/${2 * M}/notes.txt`)}`],
    [1.4, 'downloads'], [3, 'snap=OUT/narrow.png'], [3.1, 'downloads='], [3.3, 'quit'],
  ], check: (said) => [/1 flying/.test(said('downloads=', 0)) || 'one is in the air'] },
}

let bad = 0
await Promise.all(Object.entries(scenes).filter(([n]) => !only.length || only.includes(n)).map(async ([name, scene]) => {
  const server = await serve(walls), dir = mkdtempSync(join(tmpdir(), 'tsubasa-view-'))
  mkdirSync(join(dir, 'got'))
  scene.files?.(dir)
  let log = '', code, signal
  for (const part of [scene.acts, scene.then]) {
    if (!part || code) continue
    const acts = [[0.5, `downloads=set folder ${dir}/got`], ...part(server.at)].map(([t, a]) => `${t}:${a.replace('OUT', out).replace('DIR', dir)}`)
    const child = spawn(host, [lib], { env: { ...process.env, TSUBASA_STORE: join(dir, 'tsubasa.db'), TSUBASA_TEST_OFFSCREEN: '1', NSZombieEnabled: 'YES', ...scene.env, TSUBASA_TEST_ACTS: acts.join(',') } })
    child.stderr.on('data', (d) => (log += d))
    const stop = setTimeout(() => child.kill('SIGKILL'), 30000)
    ;[code, signal] = await new Promise((ok) => child.on('exit', (...a) => ok(a)))
    clearTimeout(stop)
  }
  server.stop()
  const lines = log.split('\n')
  const said = (act, i) => lines.filter((l) => l.startsWith(`tsubasa: act ${act}`) && (l.startsWith(`tsubasa: act ${act}: `) || !act.endsWith('=')))[i] ?? ''
  const wrong = scene.check(said, readdirSync(join(dir, 'got')), server, log).filter((w) => w !== true)
  if (code !== 0) wrong.push(`it ended with ${signal ?? code}`)
  wrong.push(...lines.filter((l) => !l.startsWith('objc[') && /FAIL|[Zz]ombie|deallocated|Unable to simultaneously|[Ee]xception/.test(l)))
  if (wrong.length) bad++
  console.log(`${wrong.length ? 'FAIL' : 'ok  '} ${name}${wrong.map((w) => '\n       not so: ' + w).join('')}`)
  if (wrong.length) console.log(lines.filter((l) => l.includes('act downloads')).slice(-12).join('\n'))
  if (process.env.KEEP) console.log(dir, '\n' + log); else rmSync(dir, { recursive: true, force: true })
}))
process.exit(bad ? 1 : 0)
