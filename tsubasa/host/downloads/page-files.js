// Every file a page links to, shows or plays, for "Get files from this page" (tsubasa_downloads.mm).
// Runs in Tsubasa's own world in the page; what it returns: [{u: address, n: a name, k: a kind it
// must be, t: the words by it, w: a picture's width}].
(() => {
  const seen = new Map()
  const add = (u, more = {}) => {
    let url
    try { url = new URL(u, document.baseURI) } catch { return }
    if (!/^https?:$/.test(url.protocol)) return
    url.hash = ''
    const had = seen.get(url.href)
    if (had) {
      for (const k in more) if (!had[k] && more[k]) had[k] = more[k]
      return
    }
    if (seen.size < 3000) seen.set(url.href, { u: url.href, ...more })
  }
  const words = (e) => (e.getAttribute('download') || e.getAttribute('aria-label') || e.alt || e.title || e.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 120)
  // The largest of a srcset.
  const largest = (set) => {
    let best, most = -1
    for (const part of (set || '').split(/,\s+/)) {
      const [u, size] = part.trim().split(/\s+/)
      const n = parseFloat(size) || 1
      if (u && n > most) [best, most] = [u, n]
    }
    return [best, most]
  }
  const file = /\.(jpe?g|png|gif|webp|avif|heic|svg|tiff?|bmp|psd|dng|cr2|nef|arw|mp4|m4v|mov|mkv|webm|avi|mpe?g|mp3|m4a|aac|flac|wav|aiff|ogg|opus|m4b|pdf|epub|mobi|docx?|xlsx?|pptx?|pages|numbers|key|txt|md|rtf|csv|json|xml|ics|zip|gz|tgz|bz2|xz|zst|7z|rar|tar|dmg|pkg|iso|img|exe|msi|deb|apk|ipa|jar|appimage|ttf|otf|woff2?|gguf|safetensors|bin)$/i
  const roots = [document]
  for (let i = 0; i < roots.length && i < 400; i++) {
    for (const e of roots[i].querySelectorAll('*')) {
      if (e.shadowRoot) roots.push(e.shadowRoot)
      const tag = e.localName
      if (tag === 'a' || tag === 'area') {
        if (!e.href) continue
        let path = ''
        try { path = new URL(e.href, document.baseURI).pathname } catch { continue }
        if (e.hasAttribute('download') || file.test(path)) add(e.href, { n: e.getAttribute('download') || '', t: words(e) })
      } else if (tag === 'img') {
        const [big, wide] = largest(e.srcset)
        // A page's furniture (icons, spacers) isn't a file anybody's after.
        const w = e.naturalWidth || e.width, h = e.naturalHeight || e.height
        if (w && h && (w < 64 || h < 64)) continue
        // (a density, 2x, says little of how wide it is)
        add(big || e.currentSrc || e.src, { k: 'picture', t: words(e), w: Math.max(w, wide > 8 ? wide : 0) })
      } else if (tag === 'video' || tag === 'audio') {
        const k = tag === 'video' ? 'film' : 'music'
        if (e.currentSrc || e.src) add(e.currentSrc || e.src, { k, t: words(e) })
        if (e.poster) add(e.poster, { k: 'picture', t: 'Poster' })
      } else if (tag === 'source') {
        const media = e.closest('video, audio')
        if (media && e.src) add(e.src, { k: media.localName === 'video' ? 'film' : 'music' })
      } else if (tag === 'link') {
        if (e.relList?.contains('enclosure') && e.href) add(e.href, { t: e.title })
      } else if (e.getAttribute('style')?.includes('url(')) {
        for (const m of e.getAttribute('style').matchAll(/url\(\s*["']?([^"')]+)/g)) if (e.clientWidth >= 64 && e.clientHeight >= 64) add(m[1], { k: 'picture' })
      }
    }
  }
  // Films and songs the page's own scripts fetched whole.
  for (const e of performance.getEntriesByType('resource')) {
    if (/\.(mp4|m4v|mov|webm|mp3|m4a|flac|ogg|wav)(\?|$)/i.test(e.name)) add(e.name)
  }
  return [...seen.values()]
})()
