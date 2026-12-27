// The downloads' engine (tsubasa_flights.mm) against a server that misbehaves (server.mjs):
//   node test.mjs [name…]     (builds the driver first; CARGO_TARGET_DIR as for host/build.sh)
// Every scenario has an engine, a folder and a server of its own, so they all run at once.
import { spawn, execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, writeFileSync, existsSync, readdirSync, rmSync, renameSync, mkdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { createInterface } from 'node:readline'
import assert from 'node:assert/strict'
import { serve, bytes, sha256 } from './server.mjs'

const here = dirname(fileURLToPath(import.meta.url)), target = process.env.CARGO_TARGET_DIR
assert(target, 'CARGO_TARGET_DIR')
const bin = join(target, 'host', 'flights-test' + (process.env.FLIGHTS_FLAGS ?? '').replace(/[^a-z]/g, ''))
mkdirSync(dirname(bin), { recursive: true })
execFileSync('clang++', ['-std=gnu++20', '-fobjc-arc', '-O1', '-g', '-Wall', '-Wno-unguarded-availability-new', '-mmacosx-version-min=14.0',
  ...(process.env.FLIGHTS_FLAGS ? process.env.FLIGHTS_FLAGS.split(' ') : []),
  '-I', join(here, '..'), '-I', join(here, '../../crates/tsubasa-core/include'), join(here, 'flights-test.mm'), join(here, '../tsubasa_flights.mm'),
  join(target, 'debug', 'libtsubasa_core.a'), '-framework', 'Foundation', '-framework', 'CoreServices', '-framework', 'Network', '-framework', 'Security', '-liconv', '-o', bin], { stdio: 'inherit' })

const wait = (ms) => new Promise((ok) => setTimeout(ok, ms))
const MB = 1 << 20

class Engine {
  constructor(dir) {
    this.dir = dir
    this.out = join(dir, 'out')
    this.heard = []
    this.asked = []
    this.p = spawn(bin, [join(dir, 'list')], { stdio: ['pipe', 'pipe', 'inherit'] })
    this.gone = new Promise((ok) => this.p.on('exit', (code, signal) => ok(signal ?? code)))
    createInterface({ input: this.p.stdout }).on('line', (l) => {
      const [what, v] = JSON.parse(l)
      this.heard.push([what, v])
      const before = this.asked
      this.asked = []
      this.asked.push(...before.filter((a) => !a(what, v)))
    })
    this.setting('folder', this.out)
  }
  send(...call) { this.p.stdin.write(JSON.stringify(call) + '\n') }
  setting(k, v) { this.send('setting', k, v) }
  next(what, fits = () => true, ms = 14000) {
    return new Promise((ok, no) => {
      const t = setTimeout(() => no(new Error(`no "${what}" in ${ms} ms; heard ${JSON.stringify(this.heard.filter((h) => h[0] !== 'flights').slice(-4))}`)), ms)
      this.asked.push((w, v) => w === what && fits(v) && (clearTimeout(t), ok(v), true))
    })
  }
  // One question at a time: answers don't say what they're to.
  ask(what, ...call) {
    const asked = (this.last ?? Promise.resolve()).then(() => { const a = this.next(what); this.send(...call); return a })
    this.last = asked.catch(() => {})
    return asked
  }
  // One that may have been said already.
  told(what, id, ms) {
    this.used ??= new Set()
    const had = this.heard.find((h) => h[0] === what && h[1].id === id && !this.used.has(h))
    const take = (v) => { this.used.add(this.heard.find((h) => h[1] === v)); return v }
    return had ? Promise.resolve(take(had[1])) : this.next(what, (f) => f.id === id, ms).then(take)
  }
  async add(url, more = {}) { return (await this.ask('ids', 'add', [{ url, ...more }]))[0] }
  async flight(id) { return (await this.ask('flights', 'flights')).all.find((f) => f.id === id) }
  async until(id, fits, ms = 20000) {
    for (const end = Date.now() + ms; ;) {
      const f = await this.flight(id)
      if (fits(f)) return f
      if (Date.now() > end) throw new Error('never came to that: ' + JSON.stringify(f))
      await wait(60)
    }
  }
  landed(id, ms) { return this.told('landed', id, ms) }
  failed(id, ms) { return this.told('failed', id, ms) }
  quit() { this.send('quit'); return this.gone }
  kill() { this.p.kill('SIGKILL'); return this.gone }
}
const whole = (path, seed, size) => {
  const got = readFileSync(path)
  assert.equal(got.length, size)
  assert(got.equals(bytes(seed, 0, size)), 'the bytes are not the file’s')
}
const files = (e) => (existsSync(e.out) ? readdirSync(e.out).filter((f) => f !== '.DS_Store').sort() : [])

const tests = {
  async 'comes down over several connections, whole'(e, s) {
    const size = 24 * MB + 137
    const id = await e.add(s.at(`/plain/${size}/a%20file.zip?rate=6000000`), { page: 'https://page.example/x' })
    const f = await e.landed(id)
    assert.equal(f.name, 'a file.zip')
    assert.equal(f.kind, 'archive')
    whole(f.path, 0, size)
    assert.deepEqual(files(e), ['a file.zip'])
    assert(s.most[`/plain/${size}/a%20file.zip`] >= 5, 'connections: ' + JSON.stringify(s.most))
    assert.equal(s.seen[0].cookie, 'for=127.0.0.1')
    assert.equal(s.seen[0].agent, 'Tsubasa-Test')
    assert.equal(s.seen[0].referer, 'https://page.example/x')
    const attributes = execFileSync('xattr', ['-l', f.path], { encoding: 'utf8' })
    assert.match(attributes, /com\.apple\.quarantine: .*Tsubasa/)
    assert.match(attributes, /kMDItemWhereFroms/)
    await wait(100)
    assert(e.heard.some((h) => h[0] === 'allDone'))
  },
  async 'servers without parts, without a size, and with nothing'(e, s) {
    const all = [['norange', 3 * MB], ['chunked', 2 * MB + 5], ['empty', 0], ['plain', 1], ['plain', 100]]
    await Promise.all(all.map(async ([how, size], i) => {
      const id = await e.add(s.at(`/${how}/${size}/${how}${i}.bin`), { now: true })
      const f = await e.landed(id)
      whole(f.path, 0, size)
      assert.equal(f.size, size)
    }))
  },
  async 'pauses, and carries on where it was'(e, s) {
    const size = 12 * MB, path = `/plain/${size}/p.bin`
    const id = await e.add(s.at(path + '?rate=1500000'))
    await e.until(id, (f) => f.got > 2 * MB)
    e.send('pause', [id])
    const f = await e.until(id, (f) => f.state === 2)
    assert.deepEqual(files(e), ['p.bin.tsubasa'])
    await wait(400)
    assert.equal((await e.flight(id)).got, f.got)
    assert(!e.heard.some((h) => h[0] === 'allDone'))
    const before = s.seen.length
    e.send('resume', [id])
    whole((await e.landed(id)).path, 0, size)
    const again = s.seen.slice(before).map((x) => Number(/bytes=(\d+)/.exec(x.range)[1]))
    assert(again[0] > 0, 'began again from the start: ' + again)
  },
  async 'survives being killed'(e, s, dir) {
    const size = 16 * MB
    const id = await e.add(s.at(`/plain/${size}/k.bin?rate=700000`))
    await e.until(id, (f) => f.got > 4 * MB)
    await wait(3300)
    await e.kill()
    const e2 = new Engine(dir)
    const f0 = await e2.flight(id)
    assert(f0.got > 3 * MB, 'kept only ' + f0.got)
    whole((await e2.landed(id)).path, 0, size)
    await e2.quit()
  },
  async 'doesn’t carry on after a launch when told not to'(e, s, dir) {
    e.setting('carryOn', false)
    const id = await e.add(s.at(`/plain/${8 * MB}/c.bin?rate=500000`))
    await e.until(id, (f) => f.got > MB)
    await e.quit()
    const e2 = new Engine(dir)
    await wait(300)
    assert.equal((await e2.flight(id)).state, 2)
    await e2.quit()
  },
  async 'lines that drop all the time'(e, s) {
    const size = 9 * MB + 1
    const id = await e.add(s.at(`/drop/${size}/d.bin`))
    whole((await e.landed(id)).path, 0, size)
  },
  async 'a server that takes two at a time, and one that’s busy'(e, s) {
    const a = await e.add(s.at(`/few/${10 * MB}/f.bin?rate=4000000`)), b = await e.add(s.at(`/busy/${2 * MB}/b.bin`))
    const [fa, fb] = await Promise.all([e.landed(a), e.landed(b)])
    whole(fa.path, 0, 10 * MB)
    whole(fb.path, 0, 2 * MB)
  },
  async 'a file that changed on the server'(e, s) {
    const path = `/plain/${8 * MB}/v.bin`
    const id = await e.add(s.at(path + '?rate=800000'))
    await e.until(id, (f) => f.got > MB)
    e.send('pause', [id])
    await e.until(id, (f) => f.state === 2)
    s.change[path] = 3
    e.send('resume', [id])
    const f = await e.failed(id)
    assert.equal(f.why, 'changed')
    e.send('again', id)
    whole((await e.landed(id)).path, 3, 8 * MB)
    assert.deepEqual(files(e), ['v.bin'])
  },
  async 'an expired link, and a new address for it'(e, s) {
    const path = `/expires/${8 * MB}/x.bin`
    const id = await e.add(s.at(path + '?rate=800000'))
    await e.until(id, (f) => f.got > MB)
    e.send('pause', [id])
    const had = (await e.until(id, (f) => f.state === 2)).got
    s.change[path] = 1
    e.send('resume', [id])
    assert.equal((await e.failed(id)).why, 'gone')
    e.send('set', 'url', s.at(`/plain/${8 * MB}/other-name`), id)
    e.send('resume', [id])
    const f = await e.landed(id)
    whole(f.path, 0, 8 * MB)
    assert.equal(f.name, 'x.bin')
    assert(had > 0 && !s.seen.filter((x) => x.how === 'plain').some((x) => /bytes=0-/.test(x.range)), 'what was here was fetched again')
  },
  async 'goes where it’s sent, with papers for there'(e, s) {
    const id = await e.add(s.at(`/redirect/${5 * MB}/r.bin`))
    whole((await e.landed(id)).path, 0, 5 * MB)
    assert(s.seen.filter((x) => x.how === 'plain').every((x) => x.cookie === 'for=localhost'))
    const loop = await e.add(s.at('/loop/1/l.bin'))
    assert.equal((await e.failed(loop)).why, 'net')
  },
  async 'what can’t be had says so'(e, s) {
    const id = await e.add(s.at('/missing/1/m.bin'))
    const f = await e.failed(id)
    assert.equal(f.why, 'gone')
    assert.match(f.error, /no such file/)
    assert.deepEqual(await e.ask('ids', 'add', [{ url: 'ftp://x/y' }, { url: 'nonsense' }, {}]), [])
  },
  async 'a name and a password'(e, s) {
    const id = await e.add(s.at(`/login/${3 * MB}/l.bin`))
    assert.equal((await e.failed(id)).why, 'login')
    e.send('set', 'login', { user: 'me', password: 'secret' }, id)
    e.send('resume', [id])
    whole((await e.landed(id)).path, 0, 3 * MB)
    const kept = readFileSync(join(e.dir, 'list', 'Tsubasa Downloads.sqlite')).toString('latin1') + (existsSync(join(e.dir, 'list', 'Tsubasa Downloads.sqlite-wal')) ? readFileSync(join(e.dir, 'list', 'Tsubasa Downloads.sqlite-wal')).toString('latin1') : '')
    assert(!kept.includes('secret'), 'the password is on the disk')
  },
  async 'mirrors share the work; a wrong one is left out'(e, s) {
    const size = 12 * MB
    const id = await e.add(s.at(`/plain/${size}/one.bin?rate=900000`), { mirrors: [s.at(`/plain/${size}/two.bin?rate=900000`), s.at(`/plain/${size + 5}/wrong.bin`), s.at('/missing/1/gone.bin')] })
    whole((await e.landed(id)).path, 0, size)
    assert(s.count[`/plain/${size}/two.bin`] > 0)
  },
  async 'checksums, right and wrong'(e, s) {
    const size = 3 * MB
    const a = await e.add(s.at(`/plain/${size}/ok.bin`), { sum: ['sha256', sha256(0, size)] })
    assert.equal((await e.landed(a)).sumOk, true)
    const b = await e.add(s.at(`/wrong/${size}/bad.bin`), { sum: ['sha256', sha256(0, size)] })
    assert.equal((await e.failed(b)).why, 'sum')
    assert.deepEqual(files(e), ['bad.bin.tsubasa', 'ok.bin'])
    const kept = e.landed(b)
    e.send('keep', b)
    whole((await kept).path, 9, size)
    assert.equal(await e.ask('sum', 'sum', 'sha256', a), sha256(0, size))
  },
  async 'its turn: so many at once, reordered, right now'(e, s) {
    e.setting('most', 1)
    const u = (n) => s.at(`/plain/${2 * MB}/${n}.bin?rate=1000000`)
    e.setting('wings', 1)
    const [a, b, c, d] = await e.ask('ids', 'add', ['a', 'b', 'c', 'd'].map((n) => ({ url: u(n) })))
    await e.until(a, (f) => f.state === 1)
    assert.equal((await e.flight(b)).note, 'Waits its turn')
    e.send('place', d, b)
    e.send('now', c)
    await e.until(c, (f) => f.state === 1)
    await Promise.all([a, b, c, d].map((x) => e.landed(x)))
    const order = e.heard.filter((h) => h[0] === 'landed').map((h) => h[1].id)
    assert(order.indexOf(d) < order.indexOf(b), 'order ' + order)
  },
  async 'keeps to a speed'(e, s) {
    e.setting('limit', 1500000)
    const size = 9 * MB
    const t = Date.now()
    const id = await e.add(s.at(`/plain/${size}/slow.bin`))
    whole((await e.landed(id)).path, 0, size)
    // What was on its way when a connection was held still comes: waited for, but not after the last of it.
    const took = (Date.now() - t) / 1000, slowest = size / took, fastest = (size - 4 * MB) / took
    assert(fastest < 1700000 && slowest > 900000, `${slowest} (${fastest})`)
    e.setting('limit', 0)
    const own = await e.add(s.at(`/plain/${8 * MB}/own.bin`), { limit: 2000000 })
    const t2 = Date.now()
    await e.landed(own)
    assert(Date.now() - t2 > 1700, 'own limit: ' + (Date.now() - t2))
  },
  async 'a time to leave, and hours'(e, s) {
    const id = await e.add(s.at(`/plain/${MB}/later.bin`), { at: Date.now() / 1000 + 86400 })
    await wait(300)
    const f = await e.flight(id)
    assert.equal(f.state, 0)
    assert.match(f.note, /^Leaves/)
    const m = new Date().getHours() * 60 + new Date().getMinutes()
    e.setting('from', (m + 60) % 1440)
    e.setting('to', (m + 120) % 1440)
    e.setting('hours', true)
    const h = await e.add(s.at(`/plain/${MB}/night.bin`))
    await wait(300)
    assert.match((await e.flight(h)).note, /^Waits for \d\d:\d\d/)
    e.setting('hours', false)
    await e.landed(h)
    e.send('now', id)
    await e.landed(id)
  },
  async 'two files with one name; renaming; removing'(e, s) {
    const a = await e.add(s.at(`/plain/${MB}/same.tar.gz`)), b = await e.add(s.at(`/plain/${MB + 1}/same.tar.gz`))
    const [fa, fb] = await Promise.all([e.landed(a), e.landed(b)])
    assert.deepEqual([fa.name, fb.name].sort(), ['same (2).tar.gz', 'same.tar.gz'])
    whole(fa.path, 0, MB)
    whole(fb.path, 0, MB + 1)
    assert.equal(await e.ask('renamed', 'rename', a, '../up/new.tar.gz'), 'new.tar.gz')
    assert.equal(await e.ask('renamed', 'rename', b, 'new.tar.gz'), 'new (2).tar.gz')
    const c = await e.add(s.at(`/plain/${20 * MB}/half.bin?rate=500000`))
    await e.until(c, (f) => f.got > 0)
    e.send('remove', [c, a])
    await wait(400)
    assert.deepEqual(files(e), ['new (2).tar.gz', 'new.tar.gz'])
    assert.equal(await e.flight(c), undefined)
  },
  async 'names from the server, folders from the rules'(e, s) {
    e.setting('rules', [{ match: 'kind:picture', folder: join(e.dir, 'pictures') }])
    const cd = encodeURIComponent("attachment; filename=\"../../evil.png\"; filename*=UTF-8''..%2F%E7%BF%BC.png")
    const f = await e.landed(await e.add(s.at(`/plain/5000/x?type=image/png&cd=${cd}`)))
    assert.equal(f.path, join(e.dir, 'pictures', '翼.png'))
    const g = await e.landed(await e.add(s.at('/plain/5000/get?type=application/pdf')))
    assert.equal(g.path, join(e.out, 'get.pdf'))
    const h = await e.landed(await e.add(s.at('/plain/5000/y.bin'), { name: 'Mine.dat', folder: join(e.dir, 'here') }))
    assert.equal(h.path, join(e.dir, 'here', 'Mine.dat'))
  },
  async 'taken over from the browser only when it should be'(e, s) {
    const take = async (path, more, least, like) => e.ask('took', 'take', { url: s.at(path), name: 'T.bin', ...more }, least, like)
    const theirs = join(e.dir, 'T.bin.crdownload')
    assert.equal((await take(`/norange/${20 * MB}/a.bin`, {}, MB)), null)
    assert.equal((await take(`/plain/${MB}/b.bin`, {}, 2 * MB)), null)
    assert.equal((await take('/html/1/c.bin', {}, 1)), null)
    assert.equal((await take('/missing/1/d.bin', {}, 1)), null)
    assert.equal(await take(`/packed/${3 * MB}/p.bin`, {}, MB), null)
    // Not the one the browser is getting: somebody else's, say.
    writeFileSync(theirs, bytes(5, 0, 2 * MB))
    assert.equal(await take(`/plain/${4 * MB}/f.bin`, {}, MB, theirs), null)
    assert.equal(await take(`/plain/${4 * MB}/f.bin`, {}, MB, join(e.dir, 'gone.crdownload')), null)
    assert.deepEqual(files(e), [])
    assert.deepEqual((await e.ask('flights', 'flights')).all, [])
    writeFileSync(theirs, bytes(0, 0, 100000))
    const f = await take(`/plain/${4 * MB}/e.bin?rate=3000000`, { mime: 'application/zip' }, 2 * MB, theirs)
    assert.equal(f.size, 4 * MB)
    whole((await e.landed(f.id)).path, 0, 4 * MB)
    assert(!e.heard.some((h) => h[0] === 'failed'))
  },
  async 'the server goes away for a while'(e, s) {
    const size = 6 * MB
    const id = await e.add(s.at(`/drop/${size}/w.bin?rate=600000`))
    await e.until(id, (f) => f.got > MB)
    s.down = true
    await e.until(id, (f) => /Trying again/.test(f.note ?? ''))
    await wait(1500)
    s.down = false
    whole((await e.landed(id)).path, 0, size)
  },
  async 'a size it only says the second time'(e, s) {
    const size = 4 * MB, id = await e.add(s.at(`/late/${size}/l.bin?rate=1000000`))
    await e.until(id, (f) => f.got > MB)
    e.send('pause', [id])
    await e.until(id, (f) => f.state === 2)
    e.send('resume', [id])
    whole((await e.landed(id)).path, 0, size)
  },
  async 'kept compressed on the server'(e, s) {
    const small = await e.add(s.at('/packed/300000/s.bin')), large = await e.add(s.at(`/packed/${6 * MB}/l.bin`))
    whole((await e.landed(small)).path, 0, 300000)
    whole((await e.landed(large)).path, 0, 6 * MB)
  },
  async 'no tag: its date tells, unless that’s always now'(e, s) {
    const path = `/dated/${6 * MB}/d.bin`, id = await e.add(s.at(path + '?rate=700000'))
    await e.until(id, (f) => f.got > MB)
    e.send('pause', [id])
    await e.until(id, (f) => f.state === 2)
    s.change[path] = 2
    e.send('resume', [id])
    assert.equal((await e.failed(id)).why, 'changed')
    whole((await e.landed(await e.add(s.at(`/today/${6 * MB}/t.bin?rate=4000000`)))).path, 0, 6 * MB)
  },
  async 'a name and a password, only where they were given for'(e, s) {
    const id = await e.add(s.at(`/login/${MB}/a.bin`))
    await e.failed(id)
    e.send('set', 'login', { user: 'me', password: 'secret' }, id)
    e.send('set', 'url', `http://localhost:${s.port}/login/${MB}/a.bin`, id)
    e.send('resume', [id])
    assert.equal((await e.failed(id)).why, 'login')
    assert(!s.seen.some((x) => x.auth), 'another server was sent the password')
    const own = await e.landed(await e.add(`http://me:secret@127.0.0.1:${s.port}/login/${MB}/b.bin`, { page: 'https://me:secret@page.example/' }))
    whole(own.path, 0, MB)
    assert.equal(own.url, s.at(`/login/${MB}/b.bin`))
    const kept = readdirSync(join(e.dir, 'list')).map((f) => readFileSync(join(e.dir, 'list', f)).toString('latin1')).join('')
    assert(!kept.includes('secret') && !execFileSync('xattr', ['-l', own.path]).toString('latin1').includes('secret'), 'the password is on the disk')
  },
  async 'a mirror that sends it only whole doesn’t start it over'(e, s) {
    const size = 10 * MB, id = await e.add(s.at(`/plain/${size}/m.bin?rate=500000`))
    await e.until(id, (f) => f.got > 4 * MB)
    e.send('pause', [id])
    let most = (await e.until(id, (f) => f.state === 2)).got
    e.send('set', 'mirrors', [s.at(`/norange/${size}/n.bin`)], id)
    e.send('resume', [id])
    const f = await e.until(id, (f) => { assert(f.got >= most, `went back from ${most} to ${f.got}`); most = f.got; return f.state === 3 })
    whole(f.path, 0, size)
  },
  async 'every address dead; and one that always stops part-way'(e, s) {
    const id = await e.add(s.at('/missing/1/a.bin'), { mirrors: [s.at('/missing/1/b.bin'), s.at('/loop/1/c.bin')] })
    await e.failed(id, 5000)
    assert(s.seen.length < 40, `${s.seen.length} requests`)
    const cut = await e.add(s.at(`/cuts/${3 * MB}/c.bin`))
    assert.equal((await e.failed(cut)).why, 'net')
    assert(s.count[`/cuts/${3 * MB}/c.bin`] < 8, 'asked again and again')
  },
  async 'a half of one never touches another’s'(e, s) {
    const size = 6 * MB, u = s.at(`/plain/${size}/x.bin?rate=900000`), half = join(e.out, 'x.bin.tsubasa')
    const begin = async () => { const id = await e.add(u); await e.until(id, (f) => f.got > MB); return id }
    const old = await begin()
    e.send('pause', [old])
    await e.until(old, (f) => f.state === 2)
    rmSync(half)
    const next = await begin()
    assert(existsSync(half))
    e.send('resume', [old])  // its half is gone: from the start, beside the other
    const [a, b] = await Promise.all([e.landed(old), e.landed(next)])
    whole(a.path, 0, size)
    whole(b.path, 0, size)
    assert.notEqual(a.path, b.path)
    const third = await begin()
    e.send('pause', [third])
    await e.until(third, (f) => f.state === 2)
    rmSync(half)
    const last = await begin()
    e.send('remove', [third])
    whole((await e.landed(last)).path, 0, size)
    // One that isn't what came down isn't renamed either.
    rmSync(b.path)
    writeFileSync(b.path, 'mine')
    assert.equal(await e.ask('renamed', 'rename', next, 'other.bin'), null)
  },
  async 'a disk that’s away keeps its half'(e, s, dir) {
    const size = 6 * MB, disk = join(e.dir, 'disk')
    const id = await e.add(s.at(`/plain/${size}/u.bin?rate=900000`), { folder: disk })
    await e.until(id, (f) => f.got > 2 * MB)
    e.send('pause', [id])
    await e.until(id, (f) => f.state === 2)
    await e.quit()
    renameSync(disk, disk + '-away')
    const e2 = new Engine(dir)
    e2.send('resume', [id])
    assert.equal((await e2.failed(id)).why, 'folder')
    renameSync(disk + '-away', disk)
    const before = s.seen.length
    e2.send('resume', [id])
    whole((await e2.landed(id)).path, 0, size)
    assert(!s.seen.slice(before).some((x) => /bytes=0-/.test(x.range)), 'began again from the start')
    await e2.quit()
  },
  async 'what the shield stops goes on only when told in so many words'(e, s) {
    writeFileSync(join(e.dir, 'urlhaus.txt'), '0.0.0.0 bad.test\n')
    e.send('shield', e.dir)
    const id = await e.add('http://bad.test/a.bin')
    assert.equal((await e.failed(id)).why, 'danger')
    e.send('resume', [id]); e.send('now', id); e.send('again', id)
    await wait(300)
    const f = await e.flight(id)
    assert.deepEqual([f.state, f.why], [4, 'danger'])
    // Another address: looked at too, and one that's fine is.
    e.send('set', 'url', 'https://www.bad.test/b.bin', id)
    assert.equal((await e.failed(id)).why, 'danger')
    e.send('set', 'url', s.at(`/plain/${MB}/fine.bin`), id)
    e.send('set', 'mirrors', ['http://bad.test/a.bin', s.at(`/plain/${MB}/b.bin`)], id)
    e.send('resume', [id])
    const g = await e.landed(id)
    whole(g.path, 0, MB)
    assert.equal(g.mirrors.length, 1)
    const own = await e.add('http://bad.test/c.bin')
    await e.failed(own)
    e.send('dare', own)
    await e.until(own, (f) => f.why !== 'danger')
  },
  async 'a folder that can’t be used'(e, s) {
    writeFileSync(join(e.dir, 'afile'), '')
    const id = await e.add(s.at(`/plain/${MB}/n.bin`), { folder: join(e.dir, 'afile', 'sub') })
    assert.equal((await e.failed(id)).why, 'folder')
  },
  async 'fewer and more connections while it flies'(e, s) {
    const size = 20 * MB, path = `/plain/${size}/w.bin`
    const id = await e.add(s.at(path + '?rate=500000'))
    await e.until(id, (f) => f.flying === 6)
    e.setting('wings', 2)
    await e.until(id, (f) => f.flying === 2)
    e.send('set', 'wings', 12, id)
    const f = await e.until(id, (f) => f.flying === 12)
    assert(f.feathers.length >= 12)
    whole((await e.landed(id)).path, 0, size)
  },
}

const wanted = process.argv.slice(2)
const named = Object.entries(tests).filter(([n]) => !wanted.length || wanted.some((w) => n.includes(w)))
let bad = 0
const began = Date.now()
await Promise.all(named.map(async ([name, run]) => {
  const dir = mkdtempSync(join(tmpdir(), 'tsubasa-flights-')), s = await serve(), e = new Engine(dir), t = Date.now()
  try {
    await run(e, s, dir)
    e.quit()
    const code = await e.gone
    assert(code === 0 || code === 'SIGKILL', 'the engine ended with ' + code)
    console.log(`ok    ${name} (${((Date.now() - t) / 1000).toFixed(1)} s)`)
  } catch (x) {
    ++bad
    console.log(`FAIL  ${name}: ${x.stack?.split('\n').slice(0, 4).join('\n      ')}`)
    e.kill()
  }
  s.stop()
  rmSync(dir, { recursive: true, force: true })
}))
console.log(`${named.length - bad} of ${named.length} in ${((Date.now() - began) / 1000).toFixed(1)} s`)
process.exit(bad ? 1 : 0)
