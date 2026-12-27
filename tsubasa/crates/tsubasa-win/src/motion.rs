//! How Tsubasa moves: Core Animation's curves and springs, by the numbers the Mac's code gives
//! them; and what comes and goes over the window (the panel, popovers, the switcher), which grows
//! in on a spring and leaves the way it came.

use std::time::{Duration, Instant};

use windows::Win32::Graphics::Direct2D::ID2D1CommandList;

use crate::gfx::R;
use crate::win::State;

/// A timing curve's two handles (CSS's cubic-bezier).
pub type Curve = (f32, f32, f32, f32);
/// What NSAnimationContext eases by when it isn't told.
pub const SMOOTH: Curve = (0.42, 0.0, 0.58, 1.0);
pub const EASE_IN: Curve = (0.42, 0.0, 1.0, 1.0);
/// A little past where it's going and back (the lens of a choice).
pub const OVER: Curve = (0.25, 1.35, 0.4, 1.0);

/// How far along a curve is at `t` (0 to 1) of its time.
pub fn bez(t: f32, c: Curve) -> f32 {
    if t <= 0.0 || t >= 1.0 {
        return t.clamp(0.0, 1.0);
    }
    let at = |a: f32, b: f32, s: f32| ((1.0 - 3.0 * b + 3.0 * a) * s + 3.0 * b - 6.0 * a) * s * s + 3.0 * a * s;
    // Where along the curve its time is `t`: halving finds it however flat the curve is.
    let (mut lo, mut hi) = (0.0f32, 1.0f32);
    for _ in 0..22 {
        let mid = (lo + hi) / 2.0;
        if at(c.0, c.2, mid) < t { lo = mid } else { hi = mid }
    }
    at(c.1, c.3, (lo + hi) / 2.0)
}

/// A spring let go at 0 on its way to 1 (its mass 1), `t` seconds later.
pub fn spring(t: f32, stiffness: f32, damping: f32) -> f32 {
    let half = damping / 2.0;
    let d = stiffness - half * half;
    let e = (-half * t).exp();
    if d > 0.01 {
        let w = d.sqrt();
        1.0 - e * ((w * t).cos() + half / w * (w * t).sin())
    } else {
        1.0 - e * (1.0 + half * t)
    }
}

/// When a spring has as good as stopped.
pub fn settled(t: f32, damping: f32) -> bool { t * damping / 2.0 > 7.6 }

/// A value on its way from where it was when it was last sent somewhere else.
#[derive(Clone, Copy)]
pub struct Glide {
    from: f32,
    to: f32,
    since: Instant,
}

/// How something comes and goes: how much smaller it starts (across, down) and how far above its place, on what
/// spring, and how long it takes to show and to go.
#[derive(Clone, Copy)]
pub struct Way {
    pub scale: (f32, f32),
    pub up: f32,
    pub spring: (f32, f32),
    pub come: f32,
    pub go: f32,
}

impl Way {
    /// How large it is when it's come this far.
    fn size(&self, k: f32) -> (f32, f32) { (1.0 - (1.0 - self.scale.0) * (1.0 - k), 1.0 - (1.0 - self.scale.1) * (1.0 - k)) }
}

/// The command panel's (tsubasa_panel.mm).
pub const PANEL: Way = Way { scale: (0.975, 0.975), up: 8.0, spring: (420.0, 34.0), come: 0.22, go: 0.16 };
/// The chat's (tsubasa_agent_chat.mm).
pub const CHAT: Way = Way { scale: (0.985, 0.985), up: 4.0, spring: (420.0, 34.0), come: 0.2, go: 0.16 };
/// A popover's, from its button.
pub const POPOVER: Way = Way { scale: (0.94, 0.94), up: 0.0, spring: (520.0, 40.0), come: 0.14, go: 0.16 };
/// The switcher's: only a fade.
pub const SWITCHER: Way = Way { scale: (1.0, 1.0), up: 0.0, spring: (420.0, 34.0), come: 0.16, go: 0.12 };
/// What dims the window behind the panel.
pub const SCRIM: Way = Way { scale: (1.0, 1.0), up: 0.0, spring: (420.0, 34.0), come: 0.22, go: 0.16 };

/// A card's that grows out of the grip above it (tsubasa_strip.mm's TsubasaPromptCard).
pub const PROMPT: Way = Way { scale: (0.125, 0.12), up: 24.0, spring: (320.0, 24.0), come: 0.18, go: 0.2 };
/// Peek's card, and what dims the strip behind it (tsubasa_overlays.mm's showPeek).
pub const PEEK: Way = Way { scale: (0.94, 0.94), up: -16.0, spring: (320.0, 28.0), come: 0.24, go: 0.18 };
pub const DIM: Way = Way { scale: (1.0, 1.0), up: 0.0, spring: (420.0, 34.0), come: 0.28, go: 0.18 };
/// Words for a moment over the window.
pub const TOAST: Way = Way { scale: (0.9, 0.9), up: -8.0, spring: (420.0, 34.0), come: 0.18, go: 0.2 };

pub struct Up {
    since: Instant,
    going: Option<Instant>,
    /// How much of it showed when it started to go.
    showed: f32,
    /// Which of several it is (a popover for another button starts over).
    which: u64,
    last: Option<ID2D1CommandList>,
    about: (f32, f32),
}

impl State {
    /// `to`, on its way there over `secs` by `curve` from wherever it was. The first time, there.
    pub fn glide(&mut self, k: u64, to: f32, secs: f32, curve: Curve) -> f32 {
        let now = Instant::now();
        let long_ago = now.checked_sub(Duration::from_secs(9)).unwrap_or(now);
        let g = self.glides.entry(k).or_insert(Glide { from: to, to, since: long_ago });
        let at = |g: &Glide| {
            let t = now.duration_since(g.since).as_secs_f32() / secs;
            (g.from + (g.to - g.from) * bez(t, curve), t < 1.0)
        };
        if (g.to - to).abs() > 0.01 {
            let from = at(g).0;
            *g = Glide { from, to, since: now };
        }
        let (v, moving) = at(g);
        self.drew_moving |= moving && g.from != g.to;
        if self.calm { to } else { v }
    }

    /// It isn't shown now: the next time it's placed, not moved.
    pub fn unglide(&mut self, k: u64) { self.glides.remove(&k); }

    /// How far a spring let go when something was first drawn has got (0 to 1, and a little past).
    pub fn popped(&mut self, since: Instant, stiffness: f32, damping: f32) -> f32 {
        let t = since.elapsed().as_secs_f32();
        if self.calm || settled(t, damping) {
            return 1.0;
        }
        self.drew_moving = true;
        spring(t, stiffness, damping)
    }
}

/// Draws what comes and goes: while it's `on`, `draw` does (and gives what it grows about). Its last
/// drawing is kept, for when it goes: by then what it showed may be gone.
pub fn come(st: &mut State, name: &'static str, on: bool, which: u64, way: Way, draw: impl FnOnce(&mut State) -> (f32, f32)) { come_at(st, crate::ui::key(name), on, which, way, draw) }

/// The same for one of several, by its key.
pub fn come_at(st: &mut State, name: u64, on: bool, which: u64, way: Way, draw: impl FnOnce(&mut State) -> (f32, f32)) {
    let now = Instant::now();
    if !on {
        let calm = st.calm;
        let Some(up) = st.ups.get_mut(&name) else { return };
        let going = *up.going.get_or_insert_with(|| {
            up.showed = bez(now.duration_since(up.since).as_secs_f32() / way.come, SMOOTH);
            now
        });
        let t = now.duration_since(going).as_secs_f32() / way.go;
        if t >= 1.0 || calm || up.last.is_none() {
            st.ups.remove(&name);
            return;
        }
        let up = &st.ups[&name];
        let k = bez(t, EASE_IN);
        if let Some(l) = &up.last {
            st.g.replay(l, R::new(0.0, 0.0, st.w, st.h), up.showed * (1.0 - bez(t, SMOOTH)), way.size(1.0 - k), up.about, -way.up * k);
        }
        st.drew_moving = true;
        return;
    }
    let up = st.ups.entry(name).or_insert_with(|| Up { since: now, going: None, showed: 1.0, which, last: None, about: (0.0, 0.0) });
    if up.which != which || up.going.take().is_some() {
        (up.which, up.since) = (which, now);
    }
    let t = now.duration_since(up.since).as_secs_f32();
    let record = st.g.record();
    let about = draw(st);
    // (Nothing to keep it in: it's been drawn, and just goes.)
    let Some(list) = record.and_then(|r| st.g.recorded(r)) else { return };
    let whole = st.calm || t > way.come && settled(t, way.spring.1);
    let (a, k) = if whole { (1.0, 1.0) } else { (bez(t / way.come, SMOOTH), spring(t, way.spring.0, way.spring.1)) };
    st.g.replay(&list, R::new(0.0, 0.0, st.w, st.h), a, way.size(k), about, -way.up * (1.0 - k));
    st.drew_moving |= !whole;
    if let Some(up) = st.ups.get_mut(&name) {
        (up.last, up.about) = (Some(list), about);
    }
}

/// What's shown of something as it goes, when that isn't what it looked like last.
pub fn leave_as(st: &mut State, name: u64, list: Option<ID2D1CommandList>) {
    if let (Some(up), Some(_)) = (st.ups.get_mut(&name), &list) {
        up.last = list;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn curves_start_and_end_where_they_should() {
        for c in [SMOOTH, EASE_IN, OVER] {
            assert_eq!((bez(0.0, c), bez(1.0, c)), (0.0, 1.0));
        }
        assert!((bez(0.5, SMOOTH) - 0.5).abs() < 0.001);
        assert!((bez(0.5, EASE_IN) - 0.3154).abs() < 0.002);
        // Past the end, and back.
        assert!((1..100).any(|i| bez(i as f32 / 100.0, OVER) > 1.02));
    }

    #[test]
    fn springs_arrive() {
        for (s, d) in [(420.0, 34.0), (340.0, 26.0), (100.0, 40.0)] {
            assert!(spring(0.0, s, d).abs() < 1e-6);
            let t = (0..400).map(|i| i as f32 / 100.0).find(|t| settled(*t, d)).unwrap();
            assert!((spring(t, s, d) - 1.0).abs() < 0.01, "{s} {d} {t}: {}", spring(t, s, d));
        }
    }
}
