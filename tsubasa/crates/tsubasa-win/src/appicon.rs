//! App icons (the Mac's `tsubasa_appicon.mm`): the globe with the white wing in eight colourways,
//! on the taskbar and in Alt+Tab while Tsubasa is open. `icons/` has the tiles of
//! `branding/icons`, without the margin macOS leaves round them, at 256 px.

use std::rc::Rc;

use windows::Win32::Foundation::{LPARAM, WPARAM};
use windows::Win32::Graphics::Gdi::{CreateBitmap, DeleteObject};
use windows::Win32::UI::HiDpi::GetSystemMetricsForDpi;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::gfx::{C, R};
use crate::settings::Control;
use crate::win::State;

const KEY: &str = "appIcon";
const ICONS: [(&str, &str, &[u8]); 8] = [
    ("sky", "Sky", include_bytes!("../icons/sky.png")),
    ("midnight", "Midnight", include_bytes!("../icons/midnight.png")),
    ("amethyst", "Amethyst", include_bytes!("../icons/amethyst.png")),
    ("rose", "Rose", include_bytes!("../icons/rose.png")),
    ("sunset", "Sunset", include_bytes!("../icons/sunset.png")),
    ("jade", "Jade", include_bytes!("../icons/jade.png")),
    ("graphite", "Graphite", include_bytes!("../icons/graphite.png")),
    ("noir", "Noir", include_bytes!("../icons/noir.png")),
];

/// The colourway as Windows' own icon, `size` pixels a side.
fn icon(png: &[u8], size: i32) -> Option<HICON> {
    let (mut px, w, h) = crate::sys::decode_bytes_bgra(png, size.max(1) as u32)?;
    // An icon's colours aren't multiplied by its alpha.
    for p in px.chunks_exact_mut(4) {
        let a = u32::from(p[3]);
        if a > 0 {
            for c in &mut p[..3] {
                *c = (u32::from(*c) * 255 / a).min(255) as u8;
            }
        }
    }
    let mask = vec![0u8; (w.div_ceil(16) * 2 * h) as usize];
    unsafe {
        let colour = CreateBitmap(w as i32, h as i32, 1, 32, Some(px.as_ptr().cast()));
        let mask = CreateBitmap(w as i32, h as i32, 1, 1, Some(mask.as_ptr().cast()));
        let made = CreateIconIndirect(&ICONINFO { fIcon: true.into(), xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: colour });
        let _ = DeleteObject(colour.into());
        let _ = DeleteObject(mask.into());
        made.ok()
    }
}

impl State {
    pub fn app_icon(&self) -> usize { self.prefs.text(KEY).and_then(|n| ICONS.iter().position(|i| i.0 == n)).unwrap_or(0) }

    /// On the window, and so on the taskbar.
    pub fn app_icon_ready(&mut self) {
        let png = ICONS[self.app_icon()].2;
        for (kind, metric) in [(ICON_BIG, SM_CXICON), (ICON_SMALL, SM_CXSMICON)] {
            let Some(i) = icon(png, unsafe { GetSystemMetricsForDpi(metric, self.dpi as u32) }) else { continue };
            unsafe {
                SendMessageW(self.hwnd, WM_SETICON, Some(WPARAM(kind as usize)), Some(LPARAM(i.0 as isize)));
            }
            // The last one, now that the window has let it go. (What a window started with is its class's.)
            if let Some(old) = self.icons.insert(kind, i) {
                unsafe {
                    let _ = DestroyIcon(old);
                }
            }
        }
    }

    pub fn set_app_icon(&mut self, i: usize) {
        self.prefs.set(KEY, ICONS[i.min(ICONS.len() - 1)].0);
        self.app_icon_ready();
    }
}

/// Side by side, the chosen one ringed in the accent colour; a click sets it.
pub fn picker() -> Control {
    const SIZE: f32 = 26.0;
    const GAP: f32 = 9.0;
    Control::Own(
        ICONS.len() as f32 * (SIZE + GAP) - GAP,
        Rc::new(|st, r| {
            let chosen = st.app_icon();
            for (i, (name, title, png)) in ICONS.iter().enumerate() {
                let c = R::new(r.x + i as f32 * (SIZE + GAP), r.cy() - SIZE / 2.0, SIZE, SIZE);
                let k = format!("appicon/{name}");
                if !st.ex.images.contains_key(&k) {
                    if let Some(b) = crate::sys::decode_bytes_bgra(png, (SIZE * st.scale).round() as u32).and_then(|(px, w, h)| st.g.bitmap(&px, w, h)) {
                        st.ex.images.insert(k.clone(), b);
                    }
                }
                if let Some(b) = st.ex.images.get(&k) {
                    st.g.draw_bitmap(b, c, 1.0, false);
                }
                if i == chosen {
                    st.g.stroke_round(c.inset(-3.0, -3.0), SIZE * 0.235 + 3.0, C::rgb(st.look.accent, 1.0), 2.0);
                }
                let hit = crate::ui::act(st, c.inset(-3.0, -3.0), &k, move |st| st.set_app_icon(i));
                crate::ui::tip(st, hit, *title);
                st.ui.states.insert(crate::ui::key(&k), i == chosen);
            }
        }),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_colourway_makes_an_icon() {
        for (name, _, png) in ICONS {
            for size in [16, 48] {
                let i = icon(png, size).unwrap_or_else(|| panic!("{name} at {size}"));
                unsafe { DestroyIcon(i) }.unwrap();
            }
        }
    }
}
