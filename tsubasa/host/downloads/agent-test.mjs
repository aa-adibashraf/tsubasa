// Agents and downloads: `tsubasa downloads …`, in a real browser.
//   node agent-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib path/to/tsubasa
// Off-screen: have the bench display up. About 40 seconds; its profile, its files and its home are temporary.
import http from 'node:http'
import { execFile, spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { bytes, sha256 } from './server.mjs'

const [app, lib, cli] = process.argv.slice(2)
if (!cli) { console.error('usage: agent-test.mjs APP LIB CLI'); process.exit(2) }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms)), M = 1 << 20
const dir = realpathSync(mkdtempSync(join(tmpdir(), 'ts-agent-'))), got = join(dir, 'got'), home = join(dir, 'home'), sock = join(dir, 'a.sock')
for (const d of [got, join(home, 'Downloads'), join(home, 'Library')]) mkdirSync(d, { recursive: true })

// Files that say who asked for them, at `rate` bytes a second.
const files = { '/paper.pdf': { size: 2 * M, rate: 8 * M }, '/set-a.bin': { size: 24 * M, rate: 1.5 * M }, '/set-b.bin': { size: 24 * M, rate: 1.5 * M }, '/person.bin': { size: 60 * M, rate: 0.4 * M }, '/summed.bin': { size: 3 * M, rate: 8 * M }, '/clicked.bin': { size: 36 * M, rate: 6 * M }, '/later.bin': { size: M, rate: 8 * M }, '/never.bin': { size: 200 * M, rate: 1 * M } }
const asked = []
let ids = 0
const server = http.createServer((q, s) => {
  const path = new URL(q.url, 'http://x').pathname, f = files[path], cookie = q.headers.cookie ?? ''
  if (path === '/gone.bin') { s.writeHead(404); return s.end() }
  if (!f) {
    s.setHeader('content-type', 'text/html; charset=utf-8')
    if (!cookie) s.setHeader('set-cookie', `who=v${++ids}; HttpOnly; path=/`)
    return s.end(`<title>Papers and pictures</title><h1>Papers</h1><a href="/paper.pdf" download="The paper.pdf">The paper</a> <a href="/set-a.bin">Set A</a> <a href="/set-b.bin">Set B</a> <a href="/clicked.bin" download>Clicked</a> <a href="blob:nothing">Made here</a> <button>Not a file</button>`)
  }
  asked.push({ path, cookie, referer: q.headers.referer })
  const m = /^bytes=(\d+)-(\d*)$/.exec(q.headers.range ?? ''), from = m ? Number(m[1]) : 0, to = m && m[2] ? Math.min(f.size, Number(m[2]) + 1) : f.size
  s.writeHead(m ? 206 : 200, { 'content-type': 'application/octet-stream', 'content-length': to - from, 'accept-ranges': 'bytes', etag: '"one"', ...(m ? { 'content-range': `bytes ${from}-${to - 1}/${f.size}` } : {}) })
  let at = from
  const send = () => {
    if (s.destroyed) return
    if (at >= to) return s.end()
    const next = Math.min(to, at + Math.floor(f.rate / 20))
    s.write(bytes(0, at, next))
    at = next
    setTimeout(send, 50)
  }
  send()
})
await new Promise((r) => server.listen(0, '127.0.0.1', r))
const base = `http://127.0.0.1:${server.address().port}`

// The person's space has its own logins: only the agent's page has the ones its downloads need.
const p = spawn(app, [`--user-data-dir=${dir}/p`, '--use-mock-keychain', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser', `--tsubasa-pages=${base}/mine`, `--tsubasa-ui=${lib}`],
  { env: { ...process.env, CFFIXED_USER_HOME: home, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_AGENT_SOCKET: sock, TSUBASA_TEST_ACTS: `0.4:downloads=set folder ${got},2:isolate=1,3:go=/mine,5:downloads=link ${base}/person.bin 1` } })
let err = '', died = null, failed = 0
p.stderr.on('data', (d) => (err += d))
p.on('exit', (code, signal) => (died = `${code}/${signal}`))
const t = (...args) => new Promise((done) => execFile(cli, args, { env: { ...process.env, TSUBASA_AGENT_SOCKET: sock }, timeout: 45000 }, (e, out, bad) => done((e ? 'error: ' : '') + (out + bad).trim())))
const check = (name, ok, said) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${said}`}`) }
const sum = (path) => existsSync(path) && createHash('sha256').update(readFileSync(path)).digest('hex')
const where = (line) => /landed .* · (\/.*?)(?: \(the person's\))?$/.exec(line)?.[1] ?? ''
for (let i = 0; i < 100 && !existsSync(sock) && !died; i++) await sleep(100)

let r = await t('downloads')
check('none yet', /^no downloads yet/.test(r), r)
// (The person's begins five seconds after the window's there, however long that takes.)
for (let i = 0; i < 60 && /^no downloads/.test(r); i++) { await sleep(300); r = await t('downloads') }
const theirs = /^(d\d+) (?:\d+%|on its way) person\.bin .*\(the person's\)$/m.exec(r)?.[1]
check('the person’s is listed as theirs', theirs, r)

r = await t('open', `${base}/papers`)
const ref = (name) => new RegExp(`^(e\\d+) (?:\\w+ )?${name}`, 'm').exec(r)?.[1] ?? 'e999'
const [paper, a, b, clicked, made, button] = ['The paper', 'Set A', 'Set B', 'Clicked', 'Made here', 'Not a file'].map(ref)
const who = asked.length

// One, from a link on the page, waited for.
r = await t('run', `downloads add ${paper}; downloads wait`)
const line = r.split('\n').at(-1), file = where(line)
check('from a link, and waited for: its path', /^d\d+ landed The paper\.pdf · /.test(line) && file.startsWith(got), r)
check('whole', sum(file) === sha256(0, 2 * M), file)
const mine = asked.slice(who).filter((x) => x.path === '/paper.pdf')
check('with the logins of the agent’s page, and where it was', mine.length && mine.every((x) => /^who=v\d+$/.test(x.cookie) && x.referer === `${base}/papers`), JSON.stringify(mine))
check('not the person’s own', !asked.some((x) => x.path === '/person.bin' && x.cookie === mine[0]?.cookie), JSON.stringify(asked.slice(0, 6)))

// Several, paused and gone on with.
r = await t('downloads', 'add', a, b)
const two = [...r.matchAll(/^(d\d+) \d+% set-[ab]\.bin · .* of 25 MB/gm)].map((m) => m[1])
check('two at once, answered while they come', two.length === 2, r)
r = await t('downloads', 'add', a)
check('asked for again: the same one', r.startsWith(`${two[0]} `) && !r.includes('\n'), r)
r = await t('downloads', 'pause', ...two)
check('paused', r.split('\n').length === 2 && r.split('\n').every((l) => / paused set-/.test(l)), r)
const far = r
await sleep(1200)
r = await t('downloads', 'set-')
check('and they stay so; found by name', r.split('\n').length === 2 && r.split('\n').every((l) => far.includes(l)), r)
r = await t('downloads', 'resume', 'all')
check('all go on', r.split('\n').length === 2 && !/paused/.test(r), r)
r = await t('downloads', 'wait', ...two, '1')
check('waiting gives up in time, and says it goes on', /^error: /.test(r) && /not here yet/.test(r), r)
r = await t('downloads', 'wait', ...two)
check('both here, whole', r.split('\n').length === 2 && r.split('\n').every((l) => sum(where(l)) === sha256(0, 24 * M)), r)

// Whose is whose.
r = await t('downloads', 'cancel', theirs)
check('the person’s isn’t cancelled', /^error: .*only they cancel it$/s.test(r), r)
r = await t('downloads', 'pause', theirs)
check('but can be paused', / paused person\.bin/.test(r), r)
r = await t('downloads', 'add', `${base}/never.bin`)
const never = r.split(' ')[0]
r = await t('downloads', 'cancel', 'all')
const list = await t('downloads')
check('its own is cancelled, with all that had come', r === 'cancelled never.bin' && !list.includes(`${never} `) && list.includes(theirs) && !readdirSync(got).some((f) => /never/.test(f)), `${r} / ${list} / ${readdirSync(got)}`)

// What can go wrong.
r = await t('run', `downloads add ${base}/summed.bin --sum sha256:${sha256(0, 3 * M)} --name "Checked.bin"; downloads wait`)
check('a checksum that’s right, a name of its own', sum(join(got, 'Checked.bin')) === sha256(0, 3 * M) && / landed Checked\.bin/.test(r), r)
r = await t('run', `downloads add ${base}/summed.bin --sum ${'ab'.repeat(32)}; downloads wait`)
check('one that’s wrong', /^error: d\d+ failed summed\.bin · It doesn’t match/m.test(r) && !existsSync(join(got, 'summed.bin')), `${r}: ${readdirSync(got)}`)
r = await t('downloads', 'add', `${base}/gone.bin`)
check('one that isn’t there', /^error: d\d+ failed gone\.bin · /.test(r), r)
r = await t('downloads', 'add', 'http://files.example/tool.zip')
check('nothing over a plain connection', /^error: .*isn't secure/.test(r), r)
r = await t('downloads', 'add', 'ftp://files.example/tool.zip')
check('nor from anywhere else', /^error: that isn't an address/.test(r), r)
r = await t('downloads', 'add', made)
check('a link with no address', /^error: .*tsubasa download e\d+ clicks it/.test(r), r)
r = await t('downloads', 'add', button)
check('a button', /^error: .*tsubasa download e\d+ clicks it/.test(r), r)
r = await t('downloads', 'add', 'e999')
check('a ref that’s gone', /^error: e999 is gone/.test(r), r)
r = await t('downloads', 'wait', 'd999')
check('one that isn’t', /^error: d999: no such download/.test(r), r)
const at = new Date(Date.now() + 7200e3)
r = await t('downloads', 'add', `${base}/later.bin`, '--at', `${at.getHours()}:${String(at.getMinutes()).padStart(2, '0')}`)
check('one for later waits', /^d\d+ waiting later\.bin · /.test(r) && !asked.some((x) => x.path === '/later.bin'), r)

// The one that clicks and waits: it's the browser's own, which mustn't be taken over from under it.
r = await t('download', clicked)
check('`download` still clicks and waits', /^downloaded .*clicked\.bin/.test(r) && !err.includes('took over'), `${r} ${err.match(/took over.*/) ?? ''}`)
check('what it says is there', sum(/downloaded (.*) \(/.exec(r)?.[1] ?? '') === sha256(0, 36 * M), `${r}: ${readdirSync(join(home, 'Downloads'))}`)
await sleep(2500)
check('files keep the names the agent was told', existsSync(file) && existsSync(join(got, 'set-a.bin')), readdirSync(got).join(', '))

check('still running at the end', !died, died)
if (failed || process.env.KEEP) console.log(err.split('\n').filter((l) => /tsubasa|FATAL/i.test(l)).slice(-40).join('\n').slice(0, 7000))
if (!died) p.kill()
for (let i = 0; i < 25 && !died; i++) await sleep(200)
if (!died) p.kill('SIGKILL')
server.closeAllConnections(); server.close()
rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 })
console.log(failed ? 'agents and downloads: FAILED' : 'agents and downloads: passed')
process.exit(failed ? 1 : 0)
