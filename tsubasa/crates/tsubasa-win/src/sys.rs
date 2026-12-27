//! Small Win32 helpers: wide strings, the clipboard, decoding images (WIC).

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::*;
use windows::Win32::System::Ole::CF_UNICODETEXT;
use windows::core::*;

pub fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain(Some(0)).collect() }

pub fn from_wide(p: &[u16]) -> String {
    let n = p.iter().position(|c| *c == 0).unwrap_or(p.len());
    String::from_utf16_lossy(&p[..n])
}

/// The folder this DLL (or program) is in.
pub fn own_folder() -> Option<std::path::PathBuf> {
    use windows::Win32::System::LibraryLoader::*;
    unsafe {
        let mut m = HMODULE::default();
        GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, PCWSTR(own_folder as *const () as *const u16), &mut m).ok()?;
        let mut buf = vec![0u16; 32768];
        let n = GetModuleFileNameW(Some(m), &mut buf) as usize;
        std::path::PathBuf::from(String::from_utf16_lossy(&buf[..n])).parent().map(|p| p.to_path_buf())
    }
}

pub fn clipboard_text(hwnd: HWND) -> Option<String> {
    unsafe {
        OpenClipboard(Some(hwnd)).ok()?;
        let mut out = None;
        if let Ok(h) = GetClipboardData(CF_UNICODETEXT.0 as u32) {
            let g = HGLOBAL(h.0);
            let p = GlobalLock(g) as *const u16;
            if !p.is_null() {
                let mut n = 0;
                while *p.add(n) != 0 {
                    n += 1;
                }
                out = Some(String::from_utf16_lossy(std::slice::from_raw_parts(p, n)));
                let _ = GlobalUnlock(g);
            }
        }
        let _ = CloseClipboard();
        out
    }
}

pub fn set_clipboard_text(hwnd: HWND, text: &str) -> bool {
    unsafe {
        if OpenClipboard(Some(hwnd)).is_err() {
            return false;
        }
        let _ = EmptyClipboard();
        let w = wide(text);
        let mut ok = false;
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, w.len() * 2) {
            let p = GlobalLock(g) as *mut u16;
            if !p.is_null() {
                std::ptr::copy_nonoverlapping(w.as_ptr(), p, w.len());
                let _ = GlobalUnlock(g);
                ok = SetClipboardData(CF_UNICODETEXT.0 as u32, Some(HANDLE(g.0))).is_ok();
            }
        }
        let _ = CloseClipboard();
        ok
    }
}

/// A web link in the clipboard (what ⌘T offers to open), if that's all it holds.
pub fn clipboard_link(hwnd: HWND) -> Option<String> {
    let t = clipboard_text(hwnd)?;
    let t = t.trim();
    let lower = t.to_ascii_lowercase();
    ((lower.starts_with("https://") || lower.starts_with("http://")) && !t.contains(char::is_whitespace) && t.len() < 4096).then(|| t.to_string())
}

/// Decodes an image file to straight RGBA, scaled to fill about `w` × `h` (keeping its aspect, the
/// overflow cropped by the core). Any thread.
pub fn decode_image(path: &str, w: u32, h: u32) -> Option<(Vec<u8>, u32, u32)> {
    // The built-in sky (the website's; tsubasa_core's BUILTIN_SKY).
    static SKY: &[u8] = include_bytes!("../../../branding/wallpapers/sky.jpg");
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let factory: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
        let decoder = if path == tsubasa_core::model::BUILTIN_SKY {
            let stream = factory.CreateStream().ok()?;
            stream.InitializeFromMemory(SKY).ok()?;
            factory.CreateDecoderFromStream(&stream, std::ptr::null(), WICDecodeMetadataCacheOnDemand).ok()?
        } else {
            let wpath = wide(path);
            factory.CreateDecoderFromFilename(PCWSTR(wpath.as_ptr()), None, GENERIC_READ, WICDecodeMetadataCacheOnDemand).ok()?
        };
        let frame = decoder.GetFrame(0).ok()?;
        let (mut sw, mut sh) = (0u32, 0u32);
        frame.GetSize(&mut sw, &mut sh).ok()?;
        if sw == 0 || sh == 0 {
            return None;
        }
        // Fill: the image's smaller scale that still covers w × h.
        let s = (w as f32 / sw as f32).max(h as f32 / sh as f32).min(1.0);
        let (tw, th) = (((sw as f32 * s).round() as u32).max(1), ((sh as f32 * s).round() as u32).max(1));
        let scaler = factory.CreateBitmapScaler().ok()?;
        scaler.Initialize(&frame, tw, th, WICBitmapInterpolationModeFant).ok()?;
        let conv = factory.CreateFormatConverter().ok()?;
        conv.Initialize(&scaler, &GUID_WICPixelFormat32bppRGBA, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeCustom).ok()?;
        let mut px = vec![0u8; (tw * th * 4) as usize];
        conv.CopyPixels(std::ptr::null(), tw * 4, &mut px).ok()?;
        Some((px, tw, th))
    }
}

/// Encodes premultiplied BGRA, no wider than `max_w`: a JPEG of that `quality` (0-1), or a PNG.
pub fn encode_image(bgra: &[u8], w: u32, h: u32, max_w: u32, quality: Option<f32>) -> Option<Vec<u8>> {
    use windows::Win32::System::Com::StructuredStorage::{CreateStreamOnHGlobal, GetHGlobalFromStream, IPropertyBag2, PROPBAG2};
    use windows::Win32::System::Com::{STATFLAG_NONAME, STATSTG};
    use windows::Win32::System::Memory::{GlobalLock, GlobalUnlock};
    use windows::Win32::System::Variant::VARIANT;
    if w == 0 || h == 0 || bgra.len() < (w * h * 4) as usize {
        return None;
    }
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        let factory: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
        let source = factory.CreateBitmapFromMemory(w, h, &GUID_WICPixelFormat32bppPBGRA, w * 4, &bgra[..(w * h * 4) as usize]).ok()?;
        let s = (max_w as f32 / w as f32).min(1.0);
        let (tw, th) = (((w as f32 * s).round() as u32).max(1), ((h as f32 * s).round() as u32).max(1));
        let scaler = factory.CreateBitmapScaler().ok()?;
        scaler.Initialize(&source, tw, th, WICBitmapInterpolationModeFant).ok()?;
        // (JPEG has no see-through; pages are opaque.)
        let mut format = if quality.is_some() { GUID_WICPixelFormat24bppBGR } else { GUID_WICPixelFormat32bppBGRA };
        let conv = factory.CreateFormatConverter().ok()?;
        conv.Initialize(&scaler, &format, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeCustom).ok()?;
        let stream = CreateStreamOnHGlobal(Default::default(), true).ok()?;
        let encoder = factory.CreateEncoder(if quality.is_some() { &GUID_ContainerFormatJpeg } else { &GUID_ContainerFormatPng }, std::ptr::null()).ok()?;
        encoder.Initialize(&stream, WICBitmapEncoderNoCache).ok()?;
        let (mut frame, mut bag): (Option<IWICBitmapFrameEncode>, Option<IPropertyBag2>) = (None, None);
        encoder.CreateNewFrame(&mut frame, &mut bag).ok()?;
        let frame = frame?;
        if let (Some(q), Some(bag)) = (quality, &bag) {
            let mut name = wide("ImageQuality");
            let option = PROPBAG2 { pstrName: windows::core::PWSTR(name.as_mut_ptr()), ..Default::default() };
            let _ = bag.Write(1, &option, &VARIANT::from(q));
        }
        frame.Initialize(bag.as_ref()).ok()?;
        frame.SetSize(tw, th).ok()?;
        frame.SetPixelFormat(&mut format).ok()?;
        frame.WriteSource(&conv, std::ptr::null()).ok()?;
        frame.Commit().ok()?;
        encoder.Commit().ok()?;
        let mut stat = STATSTG::default();
        stream.Stat(&mut stat, STATFLAG_NONAME).ok()?;
        let memory = GetHGlobalFromStream(&stream).ok()?;
        let p = GlobalLock(memory) as *const u8;
        if p.is_null() {
            return None;
        }
        let out = std::slice::from_raw_parts(p, stat.cbSize as usize).to_vec();
        let _ = GlobalUnlock(memory);
        Some(out)
    }
}

/// `data` that only this Windows account on this PC can read back (`unlock`), or read back.
pub fn lock_to_account(data: &[u8], unlock: bool) -> Option<Vec<u8>> {
    use windows::Win32::Foundation::{HLOCAL, LocalFree};
    use windows::Win32::Security::Cryptography::{CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptProtectData, CryptUnprotectData};
    let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
    let mut out = CRYPT_INTEGER_BLOB::default();
    unsafe {
        if unlock {
            CryptUnprotectData(&input, None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out).ok()?;
        } else {
            CryptProtectData(&input, PCWSTR::null(), None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out).ok()?;
        }
        let v = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        std::ptr::write_bytes(out.pbData, 0, out.cbData as usize);
        let _ = LocalFree(Some(HLOCAL(out.pbData as *mut _)));
        Some(v)
    }
}

/// `n` random bytes from Windows.
pub fn random_bytes(n: usize) -> Option<Vec<u8>> {
    use windows::Win32::Security::Cryptography::{BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom};
    let mut v = vec![0u8; n];
    unsafe { BCryptGenRandom(None, &mut v, BCRYPT_USE_SYSTEM_PREFERRED_RNG) }.is_ok().then_some(v)
}

/// Whether Windows is set to show no animations.
pub fn calm() -> bool {
    use windows::Win32::UI::WindowsAndMessaging::{SPI_GETCLIENTAREAANIMATION, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS, SystemParametersInfoW};
    let mut on = BOOL(1);
    let _ = unsafe { SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, Some(&mut on as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)) };
    !on.as_bool()
}

/// Windows' "Always show scrollbars" (Settings, Accessibility, Visual effects), as it was at the start.
pub fn bars_stay() -> bool {
    static STAY: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *STAY.get_or_init(|| {
        use windows::Win32::System::Registry::{HKEY_CURRENT_USER, RRF_RT_REG_DWORD, RegGetValueW};
        let (mut v, mut n) = (1u32, 4u32);
        let r = unsafe { RegGetValueW(HKEY_CURRENT_USER, windows::core::w!("Control Panel\\Accessibility"), windows::core::w!("DynamicScrollbars"), RRF_RT_REG_DWORD, None, Some(&mut v as *mut u32 as *mut _), Some(&mut n)) };
        r.is_ok() && v == 0
    })
}

/// Now, in seconds since 1970.
pub fn now() -> f64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64()) }

/// A moment by this computer's clock.
pub fn local(at: f64) -> SYSTEMTIME {
    use windows::Win32::System::Time::{FileTimeToSystemTime, SystemTimeToTzSpecificLocalTime};
    // Hundreds of nanoseconds since 1601.
    let n = ((at + 11_644_473_600.0).max(0.0) * 1e7) as u64;
    let ft = FILETIME { dwLowDateTime: n as u32, dwHighDateTime: (n >> 32) as u32 };
    let (mut utc, mut here) = (SYSTEMTIME::default(), SYSTEMTIME::default());
    unsafe {
        let _ = FileTimeToSystemTime(&ft, &mut utc);
        let _ = SystemTimeToTzSpecificLocalTime(None, &utc, &mut here);
    }
    here
}

/// Whether two moments are on one day here.
pub fn same_day(a: &SYSTEMTIME, b: &SYSTEMTIME) -> bool { (a.wYear, a.wMonth, a.wDay) == (b.wYear, b.wMonth, b.wDay) }

/// The time, as Windows is set to show it ("14:02", "2:02 PM").
pub fn time_words(t: &SYSTEMTIME) -> String {
    use windows::Win32::Globalization::{GetTimeFormatEx, TIME_NOSECONDS};
    let mut buf = [0u16; 64];
    let n = unsafe { GetTimeFormatEx(PCWSTR::null(), TIME_NOSECONDS, Some(t), PCWSTR::null(), Some(&mut buf)) };
    from_wide(&buf[..(n.max(1) - 1) as usize])
}

/// The date by a Windows picture ("dddd", "d MMMM"), in Windows' language.
pub fn date_words(t: &SYSTEMTIME, picture: &str) -> String {
    use windows::Win32::Globalization::{ENUM_DATE_FORMATS_FLAGS, GetDateFormatEx};
    let mut buf = [0u16; 96];
    let p = wide(picture);
    let n = unsafe { GetDateFormatEx(PCWSTR::null(), ENUM_DATE_FORMATS_FLAGS(0), Some(t), PCWSTR(p.as_ptr()), Some(&mut buf), PCWSTR::null()) };
    from_wide(&buf[..(n.max(1) - 1) as usize])
}

/// "14:02", "yesterday, 21:04", "Friday, 09:10", "3 December".
pub fn when(at: f64) -> String {
    let (t, today) = (local(at), now());
    if same_day(&t, &local(today)) {
        time_words(&t)
    } else if same_day(&t, &local(today - 86400.0)) {
        format!("yesterday, {}", time_words(&t))
    } else if today - at < 6.0 * 86400.0 {
        format!("{}, {}", date_words(&t, "dddd"), time_words(&t))
    } else {
        date_words(&t, "d MMMM")
    }
}

/// Decodes encoded image bytes (a PNG favicon) to premultiplied BGRA.
pub fn decode_bytes_bgra(bytes: &[u8], max: u32) -> Option<(Vec<u8>, u32, u32)> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        let factory: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
        let stream = factory.CreateStream().ok()?;
        stream.InitializeFromMemory(bytes).ok()?;
        let decoder = factory.CreateDecoderFromStream(&stream, std::ptr::null(), WICDecodeMetadataCacheOnDemand).ok()?;
        let frame = decoder.GetFrame(0).ok()?;
        let (mut sw, mut sh) = (0u32, 0u32);
        frame.GetSize(&mut sw, &mut sh).ok()?;
        if sw == 0 || sh == 0 {
            return None;
        }
        let s = (max as f32 / sw.max(sh) as f32).min(1.0);
        let (tw, th) = (((sw as f32 * s).round() as u32).max(1), ((sh as f32 * s).round() as u32).max(1));
        let scaler = factory.CreateBitmapScaler().ok()?;
        scaler.Initialize(&frame, tw, th, WICBitmapInterpolationModeFant).ok()?;
        let conv = factory.CreateFormatConverter().ok()?;
        conv.Initialize(&scaler, &GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeCustom).ok()?;
        let mut px = vec![0u8; (tw * th * 4) as usize];
        conv.CopyPixels(std::ptr::null(), tw * 4, &mut px).ok()?;
        Some((px, tw, th))
    }
}
