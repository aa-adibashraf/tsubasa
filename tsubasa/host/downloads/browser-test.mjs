// Downloads in a real browser: one started on a page taken over with its cookies, one its server
// can't send in parts left alone and paused there, one held back until it's kept, a page's files, and
// Download Link in a page's menu.
//   node browser-test.mjs path/to/Tsubasa.app/Contents/MacOS/Tsubasa path/to/libtsubasa_mac.dylib [pictures' folder]
// Off-screen: have the bench display up. About 25 seconds; its profile and its files are temporary.
import http from 'node:http'
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { bytes, sha256 } from './server.mjs'

const [app, lib, out] = process.argv.slice(2)
if (!app || !lib) { console.error('usage: browser-test.mjs APP LIB [OUT]'); process.exit(2) }
const dir = mkdtempSync(join(tmpdir(), 'tsubasa-downloads-')), got = join(dir, 'got'), theirs = join(dir, 'theirs'), M = 1 << 20
mkdirSync(join(dir, 'Default'), { recursive: true })
mkdirSync(got)
mkdirSync(theirs)
if (out) mkdirSync(out, { recursive: true })
writeFileSync(join(dir, 'Default/Preferences'), JSON.stringify({ download: { default_directory: theirs, prompt_for_download: false }, savefile: { default_directory: theirs } }))

const asked = [], picture = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '../../branding/wallpapers/sky.jpg'))
const files = { '/large.bin': { size: 48 * M, rate: 3 * M, parts: true }, '/twin.bin': { size: 40 * M, rate: 3 * M, parts: true }, '/whole.bin': { size: 24 * M, rate: 6 * M, parts: false }, '/held.zip': { size: M, rate: 4 * M, parts: true }, '/menu.bin': { size: 3 * M, rate: 6 * M, parts: true }, '/small.zip': { size: 2 * M, rate: 1 * M, parts: true }, '/made.bin': { size: 20 * M, rate: 3 * M, parts: true, post: true } }
const server = http.createServer((q, s) => {
  const path = new URL(q.url, 'http://x').pathname, f = files[path], cookie = q.headers.cookie ?? '', ours = q.headers.range !== undefined
  if (path.startsWith('/pic/')) { s.setHeader('content-type', 'image/jpeg'); return s.end(picture) }
  if (!f) {
    s.setHeader('content-type', 'text/html; charset=utf-8')
    s.setHeader('set-cookie', ['who=person; HttpOnly; path=/', 'theme=sky; path=/'])
    const start = { '/start-large': '/large.bin', '/start-twin': '/twin.bin', '/start-whole': '/whole.bin', '/start-small': '/small.zip', '/start-held': '/held.zip' }[path]
    if (path === '/start-made') return s.end(`<title>Made</title><form method=post action=/made.bin></form><script>setTimeout(() => document.forms[0].submit(), 900)</script>`)
    if (start) return s.end(`<title>${path}</title><p>It starts by itself.</p><a href="${start}" download>it</a><script>setTimeout(() => document.links[0].click(), 900)</script>`)
    return s.end(`<title>Papers and pictures</title><h1>Papers and pictures</h1><a href="/a/thesis.pdf">The thesis</a> <a href="/a/data.csv">Data</a> <a href="/a/album.zip?x=1" download="Album.zip">All of them</a> <a href="/elsewhere">Not a file</a> <a id="menu" href="/menu.bin">By the menu</a>
      <img src="/pic/one.jpg" width=900 height=300 alt="The bay"><img srcset="/pic/s.jpg 300w, /pic/l.jpg 1600w" src="/pic/s.jpg"><video src="/film/clip.mp4"></video><audio><source src="/sound/song.mp3"></audio>`)
  }
  asked.push({ path, method: q.method, range: q.headers.range, cookie, referer: q.headers.referer, agent: q.headers['user-agent'], at: Date.now() })
  if (!cookie.includes('who=person')) { s.writeHead(403); return s.end('who are you?') }
  // Made for a form: asked for any other way, it's a page.
  if (f.post && q.method !== 'POST') { s.setHeader('content-type', 'text/html'); return s.end('<p>Fill in the form first</p>') }
  const m = f.parts && /^bytes=(\d+)-(\d*)$/.exec(q.headers.range ?? ''), from = m ? Number(m[1]) : 0, to = m && m[2] ? Math.min(f.size, Number(m[2]) + 1) : f.size
  s.writeHead(m ? 206 : 200, { 'content-type': 'application/octet-stream', 'content-length': to - from, 'content-disposition': 'attachment', ...(f.parts ? { 'accept-ranges': 'bytes', etag: '"one"' } : {}), ...(m ? { 'content-range': `bytes ${from}-${to - 1}/${f.size}` } : {}) })
  let at = from
  const step = Math.floor(f.rate / 20), send = () => {
    if (s.destroyed) return
    if (at >= to) return s.end()
    const next = Math.min(to, at + step)
    s.write(bytes(0, at, next))
    at = next
    setTimeout(send, 50)
  }
  send()
  void ours
})
await new Promise((r) => server.listen(0, '127.0.0.1', r))
const base = `http://127.0.0.1:${server.address().port}`

const shot = (n) => (out ? `snap=${join(out, n)}.png` : 'downloads=list')
const acts = [
  [0.4, `downloads=set folder ${got}`], [1, 'downloads=list'], [1.2, 'downloads=then 1'], [3.4, 'downloads=to pause whole.bin'], [4.2, 'downloads=list'], [5.4, 'downloads=list'], [5.5, 'downloads=to resume whole.bin'], [5.6, 'downloads=to dare held.zip'], [6, 'downloads'], [7.5, shot('browser-taking')], [8, 'code=53'],
  [12.4, 'downloads=list'], [12.5, 'go=/papers'], [13.4, 'downloads=menu #menu Download_Link'], [14, 'pagefiles'], [14.2, 'downloads=sure'], [15.4, 'downloads=sure'], [15.8, 'downloads='], [16, shot('browser-page-files')], [16.2, 'downloads=cancel'], [16.4, 'code=53'], [19, 'downloads=list'], [19.3, 'quit'],
].map(([t, a]) => `${t}:${a}`).join(',')
const env = { ...process.env, TSUBASA_TEST_OFFSCREEN: '1', TSUBASA_MEMORY: '0', TSUBASA_TEST_ACTS: acts }
delete env.TSUBASA_AGENT_SOCKET
const p = spawn(app, [`--user-data-dir=${dir}`, '--use-mock-keychain', '--host-resolver-rules=MAP files.test 127.0.0.1', '--no-first-run', '--enable-logging=stderr', '--tsubasa-browser',
  `--tsubasa-pages=${['start-large', 'start-twin', 'start-whole', 'start-small', 'start-made', 'start-held', 'papers'].map((x) => `${x === 'start-held' ? base.replace('127.0.0.1', 'files.test') : base}/${x}`).join(',')}`, `--tsubasa-ui=${lib}`], { env })
let err = ''
p.stderr.on('data', (d) => (err += d))
// Two of them are something else by then: they mustn't be taken for what came down.
let swapped = ''
const swap = setInterval(() => {
  if (swapped || !err.includes('act downloads=sure')) return
  swapped = readdirSync(got).filter((f) => /^(small|large)/i.test(f)).join()
  for (const f of swapped.split(',').filter(Boolean)) { renameSync(join(got, f), join(dir, f)); writeFileSync(join(got, f), 'mine') }
}, 50)
const kill = setTimeout(() => p.kill('SIGKILL'), 40000)
const ended = await new Promise((r) => p.on('exit', (code, signal) => r(signal ?? code)))
clearTimeout(kill)
clearInterval(swap)
const sure = err.match(/sure of .*/g) ?? []
for (const f of swapped.split(',').filter(Boolean)) renameSync(join(dir, f), join(got, f))
server.closeAllConnections(); server.close()

let failed = 0
const check = (name, ok, more) => { if (!ok) failed++; console.log(`${ok ? '  ok ' : 'FAIL '} ${name}${ok ? '' : `: ${more}`}`) }
const said = err.match(/tsubasa: act downloads.*/g) ?? [], lists = said.filter((l) => l.includes('act downloads=list')), here = readdirSync(got), item = (list, n) => new RegExp(`"${n}" ([^\\]]*)\\]`).exec(list ?? '')?.[1] ?? 'not listed'
const sum = (n) => existsSync(join(got, n)) && createHash('sha256').update(readFileSync(join(got, n))).digest('hex')
// Apple Intelligence may have named it since.
const named = (n) => here.find((f) => f.toLowerCase().includes(n)) ?? n
const of = (path) => asked.filter((a) => a.path === path)
check('ran to the end', ended === 0, `it ended with ${ended}`)
check('a large one is taken over from the browser', err.includes('took over large.bin'), lists[1])
check('in several parts at once', of('/large.bin').filter((a) => a.range).length >= 4, JSON.stringify(of('/large.bin').map((a) => a.range)))
check('with the page’s cookies, where it was, and the browser’s name', of('/large.bin').filter((a) => a.range).every((a) => a.cookie.includes('who=person') && a.referer === `${base}/start-large` && /Chrome\//.test(a.agent)), JSON.stringify(of('/large.bin').at(-1)))
check('and it’s whole', sum(named('large')) === sha256(0, 48 * M), here.join(', '))
check('another begun at the same moment too', err.includes('took over twin.bin') && sum(named('twin')) === sha256(0, 40 * M), JSON.stringify(of('/twin.bin').map((a) => [a.range, a.cookie])))
check('the browser’s own says how far it is, and is paused', /^Paused.* of 25 MB/.test(item(lists[1], 'whole.bin')) && item(lists[1], 'whole.bin') === item(lists[2], 'whole.bin'), `${item(lists[1], 'whole.bin')}, then ${item(lists[2], 'whole.bin')}`)
check('one from a plain http site is held back until it’s kept', /^Held back/.test(item(lists[2], 'held.zip')) && sum(named('held')) === sha256(0, M), item(lists[2], 'held.zip'))
check('Download Link in the page’s menu brings it down with Tsubasa', /page menu: .*Download Link \| Save Link As/.test(err) && of('/menu.bin').some((a) => a.range && a.cookie.includes('who=person')) && sum(named('menu')) === sha256(0, 3 * M), `${err.match(/page menu:.*/)}, ${JSON.stringify(of('/menu.bin'))}`)
check('the folder set in Tsubasa is where the browser’s go too', readdirSync(theirs).length === 0, readdirSync(theirs).join(', '))
check('one that comes only whole is left to the browser', !err.includes('took over whole.bin') && sum(named('whole')) === sha256(0, 24 * M), here.join(', '))
check('a small one too', !err.includes('took over small.zip') && sum(named('small')) === sha256(0, 2 * M), here.join(', '))
check('and one made for a form', !err.includes('took over made.bin') && sum(named('made')) === sha256(0, 20 * M), here.join(', '))
check('each of the six is known by its file', ['large', 'twin', 'whole', 'small', 'made', 'held'].every((n) => sure[0]?.toLowerCase().includes(n)), sure[0])
check('but not another in its place', swapped.split(',').length === 2 && !/small|large/i.test(sure[1]) && /twin/i.test(sure[1]) && /whole/i.test(sure[1]), `${swapped}: ${sure[1]}`)
check('the Mac sleeps when all have landed, the browser’s too, and is told once', (err.match(/downloads done: sleep \(6 landed\)/g) ?? []).length === 1 && err.match(/downloads done/g).length === 1, err.match(/downloads done.*/g))
check('nothing half done is left', !here.some((n) => /crdownload|\.tsubasa$/.test(n)), here.join(', '))
const last = lists.at(-1) ?? ''
check('each is listed once', ['large', 'twin', 'whole', 'small', 'made', 'held', 'menu'].every((n) => [...last.matchAll(/\[(\d+) \d \d+% "([^"]*)"/g)].filter((m) => m[2].toLowerCase().includes(n)).length === 1), last)
check('the page’s files are found', /card yes: \d+ files/.test(said.join()), said.at(-3))
const n = Number(/card yes: (\d+) files/.exec(said.join())?.[1])
check('all of them, once each, the largest of a set', n === 8, `${n} files`)
if (failed || process.env.KEEP) console.log(err.split('\n').filter((l) => /tsubasa|FATAL|dyld|signature/i.test(l)).slice(0, 60).join('\n').slice(0, 9000))
rmSync(dir, { recursive: true, force: true })
console.log(failed ? 'downloads in a browser: FAILED' : 'downloads in a browser: passed')
process.exit(failed ? 1 : 0)
