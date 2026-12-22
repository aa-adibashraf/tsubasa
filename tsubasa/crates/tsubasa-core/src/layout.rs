//! Where everything on the strip goes, in strip coordinates (x from the strip's left edge before
//! scrolling, y from the strip area's top). Pure maths, shared by both hosts: tsubasa-dev draws
//! stand-in pages at these rects; Helium moves each page's native view to them.

use crate::model::{COMFORT_WIDTH, FolderId, Metrics, PageId, Space, Width, drawer_width};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub fn right(&self) -> f32 { self.x + self.w }
    pub fn bottom(&self) -> f32 { self.y + self.h }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Col {
    pub id: PageId,
    pub rect: Rect,
    /// Room after the page for its developer pane (0: none).
    pub dev: f32,
    /// Folded away inside a collapsed folder.
    pub hidden: bool,
}

fn gone(p: &crate::model::Page) -> bool { p.closing }

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct FoldBox {
    pub id: FolderId,
    pub rect: Rect,
    pub collapsed: bool,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Layout {
    pub cols: Vec<Col>,
    pub folds: Vec<FoldBox>,
    /// The strip's full width, padding included.
    pub content_w: f32,
    /// Where the pins end (the x of the gap after the last pin), if there are pins and pages after them.
    pub pins_end: Option<f32>,
    /// The space's board, before the first page.
    pub board: Option<Rect>,
    /// How far the strip scrolls for its first page to be at its start: past the board (0: none).
    /// Pages are shown from there; the board only when it's gone to.
    pub home: f32,
}

impl Layout {
    pub fn col(&self, id: PageId) -> Option<&Col> { self.cols.iter().find(|c| c.id == id) }
    pub fn max_scroll(&self, strip_w: f32) -> f32 { (self.content_w - strip_w).max(0.0) }
    /// A scroll that shows pages: not into the board.
    pub fn on_pages(&self, scroll: f32, strip_w: f32) -> f32 {
        let max = self.max_scroll(strip_w);
        scroll.clamp(self.home.min(max), max)
    }
}

/// A page's width in points for a strip `avail` points wide (window minus padding). Thirds and
/// halves tile exactly with the gaps. A share never comes out narrower than `COMFORT_WIDTH` (or
/// the strip): a preset that would is shown as the next one up, so pages still tile, and a dragged
/// share stops there. The page keeps its share, so on a wider screen it's a third again.
pub fn col_width(w: Width, avail: f32, gap: f32) -> f32 {
    let floor = COMFORT_WIDTH.min(avail);
    let unit = |n: f32| (avail - gap * (n - 1.0)) / n;
    let preset = |w: Width| match w {
        Width::Half => unit(2.0),
        Width::Third => unit(3.0),
        Width::TwoThirds => unit(3.0) * 2.0 + gap,
        _ => avail,
    };
    match w {
        Width::Custom(p) => (avail * f32::from(p) / 1000.0).clamp(floor, avail).round(),
        Width::Points(p) => f32::from(p).min(avail).round(),
        Width::Fit(0) => avail,
        Width::Fit(p) => f32::from(p).clamp(floor, avail).round(),
        w => {
            let at = Width::ALL.iter().position(|x| *x == w).unwrap_or(3);
            let v = Width::ALL[at..].iter().map(|w| preset(*w)).find(|v| *v >= floor - 0.5).unwrap_or(avail);
            v.round()
        }
    }
}

/// Lays out a space's strip `strip_w` × `strip_h` points (the window less the tab bar band).
pub fn layout(space: &Space, m: &Metrics, strip_w: f32, strip_h: f32) -> Layout {
    let avail = strip_w - 2.0 * m.pad;
    let (top, bottom) = (m.pad, strip_h);
    let mut out = Layout::default();
    let mut x = m.pad;
    let mut i = 0;
    // Pages above the strip (Peek, the mini window) take no room in it.
    let pages: Vec<&crate::model::Page> = space.pages.iter().filter(|p| p.float == crate::model::Float::None).collect();
    if space.board {
        // Two thirds of the strip, the first page looking in beside it; all of it with no pages.
        let w = if pages.is_empty() { avail } else { (avail * 0.66).max(560.0_f32.min(avail)).round() };
        out.board = Some(Rect { x, y: top, w, h: bottom - top });
        if !pages.is_empty() {
            out.home = w + m.gap;
            x += out.home;
        }
    }
    while i < pages.len() {
        let p = &pages[i];
        if let Some(fid) = p.folder {
            let collapsed = space.folder(fid).is_some_and(|f| f.collapsed);
            let box_x = x;
            x += m.fold_pad;
            if m.spine > 0.0 {
                x += m.spine + 3.0;
            }
            let (y, h) = (top + m.fold_pad, bottom - top - 2.0 * m.fold_pad);
            let mut first = true;
            while i < pages.len() && pages[i].folder == Some(fid) {
                let q = &pages[i];
                if collapsed {
                    out.cols.push(Col { id: q.id, rect: Rect { x, y, w: 0.0, h }, hidden: true, dev: 0.0 });
                } else if gone(q) {
                    out.cols.push(Col { id: q.id, rect: Rect { x, y, w: 0.0, h }, hidden: false, dev: 0.0 });
                } else {
                    if !first {
                        x += m.gap;
                    }
                    let w = col_width(q.width, avail, m.gap);
                    let dev = drawer_width(q, avail);
                    out.cols.push(Col { id: q.id, rect: Rect { x, y, w, h }, hidden: false, dev });
                    x += w + dev;
                }
                first = false;
                i += 1;
            }
            // Collapsed: one column, its pages' icons under its name (a little wider than the spine).
            if collapsed {
                x += if m.spine > 0.0 { 4.0 } else { m.deck };
            }
            x += m.fold_pad;
            out.folds.push(FoldBox { id: fid, rect: Rect { x: box_x, y: top, w: x - box_x, h: bottom - top }, collapsed });
            x += m.gap;
        } else if gone(p) {
            out.cols.push(Col { id: p.id, rect: Rect { x, y: top, w: 0.0, h: bottom - top }, hidden: false, dev: 0.0 });
            i += 1;
            continue;
        } else {
            let w = col_width(p.width, avail, m.gap);
            let dev = drawer_width(p, avail);
            out.cols.push(Col { id: p.id, rect: Rect { x, y: top, w, h: bottom - top }, hidden: false, dev });
            x += w + dev + m.gap;
            if p.pinned && pages.get(i + 1).is_some_and(|n| !n.pinned) {
                out.pins_end = Some(x - m.gap / 2.0);
            }
            i += 1;
        }
    }
    // Once the pages run past the window, some room after the last one, so its far edge can be
    // grabbed (and dragged) away from the window's edge.
    let end = x - m.gap + m.pad;
    out.content_w = if pages.is_empty() { strip_w } else if end - out.home > strip_w + 0.5 { end + END_ROOM } else { end.max(out.home + if out.home > 0.0 { strip_w } else { 0.0 }) };
    out
}

/// Room after the last page once the strip scrolls.
pub const END_ROOM: f32 = 64.0;

/// The smallest scroll change that shows page `id` whole (or its left edge, if it's wider than
/// the strip), clamped to the strip's ends.
pub fn scroll_to_show(l: &Layout, id: PageId, scroll: f32, strip_w: f32, pad: f32) -> f32 {
    let Some(c) = l.col(id).filter(|c| !c.hidden) else { return scroll };
    let (mut left, mut right) = (c.rect.x - pad, c.rect.right() + c.dev + pad);
    // A folder's first page shows the folder's edge (its spine) too, and its last the far edge.
    if let Some(f) = l.folds.iter().find(|f| f.rect.x <= c.rect.x && c.rect.x < f.rect.right()) {
        let inside = |o: &Col| o.id != id && !o.hidden && o.rect.w > 0.0 && o.rect.x >= f.rect.x && o.rect.x < f.rect.right();
        if !l.cols.iter().any(|o| inside(o) && o.rect.x < c.rect.x) {
            left = f.rect.x - pad;
        }
        if !l.cols.iter().any(|o| inside(o) && o.rect.x > c.rect.x) {
            right = right.max(f.rect.right() + pad);
        }
    }
    let s = if left < scroll || right - left > strip_w {
        left
    } else if right > scroll + strip_w {
        right - strip_w
    } else {
        scroll
    };
    l.on_pages(s, strip_w)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Settings, Width};
    use crate::sample;

    fn metrics() -> Metrics { Metrics::new(&Settings::default()) }

    #[test]
    fn halves_and_thirds_tile_the_window() {
        let (avail, gap) = (2400.0, 6.0);
        assert_eq!(col_width(Width::Half, avail, gap) * 2.0 + gap, avail);
        assert_eq!(col_width(Width::Third, avail, gap) * 3.0 + 2.0 * gap, avail);
        assert_eq!(col_width(Width::TwoThirds, avail, gap) + gap + col_width(Width::Third, avail, gap), avail);
    }

    #[test]
    fn small_screens_promote_shares_that_would_be_too_narrow() {
        let gap = 6.0;
        // An ultrawide: every preset is its own share.
        let wide = 3420.0;
        assert_eq!(col_width(Width::Third, wide, gap) * 3.0 + 2.0 * gap, wide);
        // A laptop: a third would be ~490 pt, so it shows as a half (and halves still tile).
        let laptop = 1488.0;
        assert_eq!(col_width(Width::Third, laptop, gap), col_width(Width::Half, laptop, gap));
        assert_eq!(col_width(Width::Half, laptop, gap) * 2.0 + gap, laptop);
        assert_eq!(Width::Third.shown(laptop, gap), Width::Half);
        assert_eq!(Width::Third.shown(wide, gap), Width::Third);
        // Narrower than the floor: everything is the whole strip.
        assert_eq!(col_width(Width::Third, 500.0, gap), 500.0);
        // A dragged share stops at the floor; a dragged narrow width keeps its points.
        assert_eq!(col_width(Width::Custom(200), laptop, gap), crate::model::COMFORT_WIDTH);
        assert_eq!(col_width(Width::Custom(200), wide, gap), 684.0);
        assert_eq!(col_width(Width::Points(400), wide, gap), 400.0);
        assert_eq!(col_width(Width::Points(400), laptop, gap), 400.0);
    }

    #[test]
    fn measured_memory_replaces_the_guess() {
        let mut m = crate::sample::model((1440.0, 900.0));
        let guess = m.memory_mb();
        assert!(guess >= 180);
        let first = m.spaces[0].pages[0].id;
        m.set_memory(612, &[(first, 140)]);
        assert_eq!(m.memory_mb(), 612);
        assert_eq!(m.spaces[0].pages[0].mem_mb, 140);
        // Pages the browser didn't name (asleep, not loaded) take none.
        assert_eq!(m.spaces[0].pages[1].mem_mb, 0);
    }

    #[test]
    fn stepping_skips_presets_that_look_the_same() {
        let (laptop, wide, gap) = (1488.0, 3420.0, 6.0);
        // On the laptop a half is as narrow as it gets: a step down leaves it, a step up is ⅔.
        assert_eq!(Width::Half.step(-1, laptop, gap), Width::Half);
        assert_eq!(Width::Third.step(1, laptop, gap), Width::TwoThirds);
        assert_eq!(Width::Half.step(-1, wide, gap), Width::Third);
        assert_eq!(Width::Full.step(1, wide, gap), Width::Full);
        // A dragged width goes to the next preset.
        assert_eq!(Width::Custom(420).step(1, wide, gap), Width::Half);
        assert_eq!(Width::Points(400).step(1, wide, gap), Width::Third);
    }

    #[test]
    fn pages_sit_a_gap_apart_and_folders_wrap_theirs() {
        let model = sample::model((1440.0, 900.0));
        let s = &model.spaces[0];
        let m = metrics();
        let l = layout(s, &m, 1440.0, 868.0);
        assert_eq!(l.cols.len(), s.pages.len());
        assert_eq!(l.cols[0].rect.x, m.pad);
        // The first folder starts a gap after the pinned page and holds its pages inside it.
        let f = l.folds[0];
        assert_eq!(f.rect.x, l.cols[0].rect.right() + m.gap);
        for c in l.cols.iter().filter(|c| s.page(c.id).unwrap().folder == Some(f.id)) {
            assert!(c.rect.x >= f.rect.x + m.fold_pad + m.spine && c.rect.right() <= f.rect.right() - m.fold_pad);
        }
        assert!(l.pins_end.is_some());
    }

    #[test]
    fn showing_a_folders_first_page_shows_its_edge() {
        let m = metrics();
        let mut sp = sample::spaces(0.0).remove(0);
        // Every page in a row of halves; the third one starts a folder.
        for p in &mut sp.pages {
            p.width = Width::Half;
            p.folder = None;
        }
        sp.pages.truncate(4);
        let fid = sp.pages[2].id;
        sp.folders.push(crate::model::Folder { id: fid, uid: crate::sync::uid(), name: "F".into(), hue: 120.0, collapsed: false });
        sp.pages[2].folder = Some(fid);
        sp.pages[3].folder = Some(fid);
        let l = layout(&sp, &m, 1440.0, 900.0);
        let f = l.folds[0].rect;
        let third = l.cols[2].id;
        // From the far left, revealing the folder's first page brings its edge in too.
        let s = scroll_to_show(&l, third, 0.0, 1440.0, m.pad);
        let page = l.col(third).unwrap().rect;
        assert!(page.right() + m.pad - s <= 1440.5);
        // Scrolled past it, the reveal stops at the folder's edge, not the page's.
        let s = scroll_to_show(&l, third, page.x + 200.0, 1440.0, m.pad);
        assert_eq!(s, f.x - m.pad);
    }

    #[test]
    fn a_collapsed_folder_is_a_narrow_column() {
        let mut model = sample::model((1440.0, 900.0));
        let fid = model.spaces[0].folders[0].id;
        model.toggle_folder(fid);
        let l = layout(model.space(), &metrics(), 1440.0, 868.0);
        let f = l.folds.iter().find(|f| f.id == fid).unwrap();
        assert!(f.collapsed && f.rect.w < 70.0);
        assert!(l.cols.iter().filter(|c| c.hidden).count() >= 2);
    }

    #[test]
    fn scrolling_shows_the_whole_page_with_the_least_movement() {
        let model = sample::model((1440.0, 900.0));
        let m = metrics();
        let l = layout(model.space(), &m, 1440.0, 868.0);
        let last = l.cols.last().unwrap();
        let s = scroll_to_show(&l, last.id, 0.0, 1440.0, m.pad);
        // Its right edge (or, as a folder's last page, its folder's) just in view.
        let edge = l.folds.iter().find(|f| f.rect.x <= last.rect.x && last.rect.x < f.rect.right()).map_or(last.rect.right(), |f| f.rect.right());
        assert!((s + 1440.0 - (edge + m.pad)).abs() < 0.5 || s == l.max_scroll(1440.0));
        assert_eq!(scroll_to_show(&l, l.cols[0].id, s, 1440.0, m.pad), 0.0);
    }
}
