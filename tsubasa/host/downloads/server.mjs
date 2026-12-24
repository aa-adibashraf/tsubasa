// A server that behaves in all the ways servers do, for the downloads' tests. A path's first part says
// how: /plain/<bytes>/name, /norange/…, /chunked/…, /drop/… and so on (below).
import http from 'node:http'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { basename, extname, join } from 'node:path'
import { gzipSync } from 'node:zlib'

// The byte at any place in any file: so what came down can be checked without keeping files.
export function bytes(seed, from, to) {
  const b = Buffer.allocUnsafe(to - from)
  for (let i = from; i < to; i++) b[i - from] = (Math.imul(i ^ (i >>> 11), 2654435761) >>> 13) + seed & 255
  return b
}
export const sha256 = (seed, size) => {
  const h = createHash('sha256')
  for (let at = 0; at < size; at += 1 << 20) h.update(bytes(seed, at, Math.min(size, at + (1 << 20))))
  return h.digest('hex')
}

// `folder`: real files too, at /real/<name> (to look at; the tests' own are made up)
export function serve(folder) {
  const s = { seen: [], open: {}, most: {}, count: {}, change: {}, down: false }
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://x')
    const [, how, size0, name = 'file.bin'] = url.pathname.split('/')
    const size = Number(size0), key = url.pathname
    const n = (s.count[key] = (s.count[key] ?? 0) + 1)
    const m = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? '')
    s.seen.push({ key, how, range: req.headers.range, cookie: req.headers.cookie, agent: req.headers['user-agent'], referer: req.headers.referer, host: req.headers.host, auth: req.headers.authorization })
    s.open[key] = (s.open[key] ?? 0) + 1
    s.most[key] = Math.max(s.most[key] ?? 0, s.open[key])
    res.on('close', () => s.open[key]--)
    if (s.down) return req.socket.destroy()
    if (how === 'real' && folder) {
      const file = decodeURIComponent(basename(url.pathname)), body = readFileSync(join(folder, file))
      res.writeHead(200, { 'content-type': { '.jpg': 'image/jpeg', '.png': 'image/png' }[extname(file)] ?? 'application/octet-stream', 'content-length': body.length })
      return res.end(body)
    }
    const status = (code, headers = {}, body = '') => { res.writeHead(code, headers); res.end(body) }
    const etag = `"${size}-${s.change[key] ?? 0}"`
    let rate = Number(url.searchParams.get('rate') ?? 0), cut = Infinity
    const headers = { 'content-type': url.searchParams.get('type') ?? 'application/octet-stream', etag }
    if (url.searchParams.get('cd')) headers['content-disposition'] = url.searchParams.get('cd')
    switch (how) {
      case 'redirect': return status(302, { location: `http://localhost:${server.address().port}/plain/${size}/${name}${url.search}` })
      case 'loop': return status(302, { location: req.url })
      case 'missing': return status(404, {}, 'no')
      case 'html': return status(200, { 'content-type': 'text/html' }, '<p>Sign in</p>')
      case 'empty': return m ? status(416, { 'content-range': 'bytes */0' }) : status(200, { 'content-length': 0 })
      case 'login':
        if (req.headers.authorization !== 'Basic ' + Buffer.from('me:secret').toString('base64')) return status(401, { 'www-authenticate': 'Basic realm="x"' }, 'who?')
        break
      case 'few':  // no more than two at a time
        if (s.open[key] > 2) return status(503, { 'retry-after': '1' }, 'busy')
        break
      case 'busy':  // not the first two times
        if (n <= 2) return status(503, { 'retry-after': '1' })
        break
      case 'expires':  // good for a while, then a page
        if (s.change[key]) return status(200, { 'content-type': 'text/html' }, '<p>Expired</p>')
        break
      case 'drop':  // every connection goes after half a megabyte
        cut = 1 << 19
        break
      case 'cuts':  // whole only, and never all of it
        cut = 1 << 20
        break
      case 'dated':  // no tag; the day it last changed
        delete headers.etag
        headers['last-modified'] = new Date(1.7e12 + (s.change[key] ?? 0) * 1e7).toUTCString()
        break
      case 'today':  // no tag, and changed just now, it says every time
        delete headers.etag
        headers['last-modified'] = new Date(1.7e12 + n * 1e6).toUTCString()
        break
      case 'packed': {  // kept compressed, and sent that way, in parts too
        const all = gzipSync(bytes(0, 0, size)), a = m ? Number(m[1]) : 0, b = m && m[2] ? Math.min(all.length, Number(m[2]) + 1) : all.length
        res.writeHead(m ? 206 : 200, { ...headers, 'content-encoding': 'gzip', 'content-length': b - a, ...(m ? { 'content-range': `bytes ${a}-${b - 1}/${all.length}` } : {}) })
        return res.end(all.subarray(a, b))
      }
      case 'hang': return void setTimeout(() => res.destroy(), 60000)
    }
    // 'late' has nothing to say of its size the first time, and sends parts from then on.
    const parts = !['norange', 'chunked', 'cuts'].includes(how) && !(how === 'late' && n === 1), ranged = m && parts
    const from = ranged ? Number(m[1]) : 0, to = ranged && m[2] ? Math.min(size, Number(m[2]) + 1) : size
    if (ranged && from >= size) return status(416, { 'content-range': `bytes */${size}` })
    if (ranged) headers['content-range'] = `bytes ${from}-${to - 1}/${size}`
    if (how !== 'chunked' && !(how === 'late' && n === 1)) headers['content-length'] = to - from
    if (parts) headers['accept-ranges'] = 'bytes'
    res.writeHead(ranged ? 206 : 200, headers)
    let at = from
    const seed = how === 'wrong' ? 9 : s.change[key] ?? 0
    const step = rate ? Math.max(4096, Math.min(65536, Math.floor(rate / 20))) : 1 << 18
    const send = () => {
      if (res.destroyed) return
      if (at >= to) return res.end()
      if (at - from >= cut) return res.destroy()
      const next = Math.min(to, at + step)
      const more = res.write(bytes(seed, at, next))
      at = next
      if (rate) setTimeout(send, (step / rate) * 1000)
      else if (more) setImmediate(send)
      else res.once('drain', send)
    }
    send()
  })
  return new Promise((ok) => server.listen(0, () => ok(Object.assign(s, { port: server.address().port, at: (path) => `http://127.0.0.1:${server.address().port}${path}`, stop: () => { server.closeAllConnections(); server.close() } }))))
}
