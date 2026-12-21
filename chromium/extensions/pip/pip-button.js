// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's picture in picture button: a small round button on the video under the pointer, at
// its top right, or wherever the site has nothing of its own: a corner where the site shows a
// control (YouTube's Watch later on a preview) is left alone, and with no clear spot there's no
// button (the grip's site card can still float the video). A click floats the video (or brings it
// back). Tsubasa's own floating when you
// leave a page (the grip's PiP setting) never brings back a video floated from here: that one
// stays out until you put it back or close it.
(() => {
  if (window.__tsubasaPip) return;
  window.__tsubasaPip = true;
  if (!document.pictureInPictureEnabled) return;

  const SIZE = 34;
  const INSET = 10;
  let host = null;
  let button = null;
  let target = null;  // the video the button is on
  let hideTimer = 0;
  let frame = 0;
  let lastX = -1;
  let lastY = -1;
  let spot = 0;        // the candidate spot it's in (index into spots())
  let recheck = 0;     // while shown: sites fade their own controls in late, so it looks again

  const PIP_IN =
    '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.8" ' +
    'stroke-linecap="round" stroke-linejoin="round"><rect x="2.5" y="4.5" width="19" height="15" rx="3"/>' +
    '<rect x="12" y="11.5" width="7" height="5.5" rx="1.4" fill="currentColor" stroke="none"/></svg>';
  const PIP_OUT =
    '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.8" ' +
    'stroke-linecap="round" stroke-linejoin="round"><rect x="2.5" y="4.5" width="19" height="15" rx="3"/>' +
    '<path d="M15.5 15.5 9 9M9 13.5V9h4.5"/></svg>';

  function make() {
    host = document.createElement('tsubasa-pip');
    host.style.cssText = 'all: initial; position: fixed; z-index: 2147483647; left: 0; top: 0; width: 0; height: 0;';
    const root = host.attachShadow({ mode: 'closed' });
    const style = document.createElement('style');
    style.textContent = `
      button {
        all: unset; box-sizing: border-box; position: fixed; width: ${SIZE}px; height: ${SIZE}px;
        border-radius: 50%; display: grid; place-items: center; cursor: pointer; color: #fff;
        background: rgba(22, 22, 24, 0.55); -webkit-backdrop-filter: blur(14px) saturate(1.6);
        backdrop-filter: blur(14px) saturate(1.6);
        box-shadow: inset 0 0 0 0.5px rgba(255, 255, 255, 0.28), 0 4px 14px rgba(0, 0, 0, 0.28);
        opacity: 0; transform: scale(0.88); pointer-events: none;
        transition: opacity 160ms ease, transform 220ms cubic-bezier(0.2, 0.9, 0.3, 1.25), background 120ms ease;
      }
      button.shown { opacity: 1; transform: scale(1); pointer-events: auto; }
      button:hover { background: rgba(40, 40, 44, 0.72); }
      button:active { transform: scale(0.92); }
      button:focus-visible { box-shadow: inset 0 0 0 2px rgba(255, 255, 255, 0.8); }
      svg { display: block; }
    `;
    button = document.createElement('button');
    button.type = 'button';
    button.addEventListener('pointerdown', (e) => e.stopPropagation(), true);
    button.addEventListener('mousedown', (e) => e.stopPropagation(), true);
    button.addEventListener('click', async (e) => {
      e.preventDefault();
      e.stopPropagation();
      const video = target;
      if (!video) return;
      try {
        if (document.pictureInPictureElement === video) {
          await document.exitPictureInPicture();
        } else {
          await video.requestPictureInPicture();
        }
      } catch (_) {
        // The site turned picture in picture off, or the video isn't ready.
      }
      paint();
    }, true);
    root.append(style, button);
    (document.documentElement || document.body).append(host);
  }

  function usable(v) {
    if (!(v instanceof HTMLVideoElement) || v.disablePictureInPicture) return false;
    if (v.readyState < 1 && !v.currentSrc) return false;
    const r = v.getBoundingClientRect();
    return r.width >= 180 && r.height >= 100;
  }

  // The video under a point: the topmost one there, even under a site's overlay of controls.
  function videoAt(x, y) {
    for (const el of document.elementsFromPoint(x, y)) {
      if (el instanceof HTMLVideoElement) return usable(el) ? el : null;
    }
    return null;
  }

  function paint() {
    if (!button || !target) return;
    const inPip = document.pictureInPictureElement === target;
    button.innerHTML = inPip ? PIP_OUT : PIP_IN;
    const label = inPip ? 'Back from picture in picture' : 'Picture in picture';
    button.title = label;
    button.setAttribute('aria-label', label);
  }

  // Where the button may go on a video's visible part, best first: the top right corner, the top
  // left, then down the right side and the left (never the bottom: sites' control bars are there).
  function spots(r) {
    const left = Math.max(r.left, 0), right = Math.min(r.right, window.innerWidth);
    const top = Math.max(r.top, 0), bottom = Math.min(r.bottom, window.innerHeight);
    const out = [];
    const step = SIZE + 6;
    const rows = Math.max(1, Math.floor((bottom - top - 2 * INSET - SIZE) * 0.5 / step) + 1);
    for (let k = 0; k < Math.min(rows, 3); ++k) {
      const y = top + INSET + k * step;
      out.push({ x: right - SIZE - INSET, y });
      out.push({ x: left + INSET, y });
    }
    return out;
  }

  // Whether the site shows something of its own where the button would go: the topmost thing at a
  // few points there is visible, and is a control (a button, a link) or something small (an icon,
  // a title, a duration). Not the video itself, nor a layer spread across it (YouTube's controls
  // overlay, a bar along its top); shadings let the pointer through, so they never count.
  function taken(s, video, vr) {
    const pts = [[SIZE / 2, SIZE / 2], [3, 3], [SIZE - 3, 3], [3, SIZE - 3], [SIZE - 3, SIZE - 3]];
    for (const [dx, dy] of pts) {
      const top = document.elementsFromPoint(s.x + dx, s.y + dy).find((el) => el !== host);
      if (!top || top === video || top === document.documentElement || top === document.body) continue;
      const tr = top.getBoundingClientRect();
      const spread = tr.width >= vr.width * 0.6 || tr.height >= vr.height * 0.6;
      const control = top.closest('button, a[href], input, select, [role="button"], [role="link"], [onclick]');
      const smallControl = control && control.getBoundingClientRect().width < vr.width * 0.6;
      if (spread && !smallControl) continue;
      if (!visible(top)) continue;
      return true;
    }
    return false;
  }

  // Shown (not faded out, nor hidden) up to the root.
  function visible(el) {
    for (let e = el; e && e.nodeType === 1; e = e.parentElement) {
      const cs = getComputedStyle(e);
      if (cs.visibility === 'hidden' || cs.display === 'none' || parseFloat(cs.opacity) < 0.15) return false;
      if (e === target) break;
    }
    return true;
  }

  // Places the button in the first free spot (the one it's in, if that's still free); none free: no
  // button. YES if it's placed.
  function place() {
    if (!target || !target.isConnected) {
      hide();
      return false;
    }
    const r = target.getBoundingClientRect();
    const all = spots(r);
    const order = [spot, ...all.keys()].filter((i, n, a) => i < all.length && a.indexOf(i) === n);
    const free = order.find((i) => !taken(all[i], target, r));
    if (free === undefined) {
      button.classList.remove('shown');
      return false;
    }
    spot = free;
    button.style.left = `${all[free].x}px`;
    button.style.top = `${all[free].y}px`;
    return true;
  }

  function show(video) {
    if (!host || !host.isConnected) make();
    clearTimeout(hideTimer);
    if (target !== video) {
      target = video;
      spot = 0;
      paint();
    }
    if (place()) button.classList.add('shown');
    if (!recheck) {
      recheck = setInterval(() => {
        if (target && place()) button.classList.add('shown');
      }, 350);
    }
  }

  function hide() {
    if (button) button.classList.remove('shown');
    target = null;
    clearInterval(recheck);
    recheck = 0;
  }

  function check() {
    frame = 0;
    if (document.fullscreenElement) return hide();
    // Over the button itself: keep it.
    if (button && button.classList.contains('shown')) {
      const b = button.getBoundingClientRect();
      if (lastX >= b.left && lastX <= b.right && lastY >= b.top && lastY <= b.bottom) return;
    }
    const video = videoAt(lastX, lastY);
    if (video) {
      show(video);
    } else if (target) {
      clearTimeout(hideTimer);
      hideTimer = setTimeout(hide, 250);
    }
  }

  document.addEventListener('pointermove', (e) => {
    if (e.pointerType !== 'mouse') return;
    lastX = e.clientX;
    lastY = e.clientY;
    if (!frame) frame = requestAnimationFrame(check);
  }, { capture: true, passive: true });
  document.documentElement.addEventListener('mouseleave', () => {
    clearTimeout(hideTimer);
    hideTimer = setTimeout(hide, 250);
  });
  window.addEventListener('scroll', () => { if (target) place(); }, { capture: true, passive: true });
  window.addEventListener('resize', () => { if (target) place(); }, { passive: true });
  document.addEventListener('enterpictureinpicture', paint, true);
  document.addEventListener('leavepictureinpicture', paint, true);
  document.addEventListener('fullscreenchange', () => { if (document.fullscreenElement) hide(); });
})();
