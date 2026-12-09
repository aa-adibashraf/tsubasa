//! Renders each sample space's wallpaper at 2880×1800 to /tmp-ish PPM files, with timings.
//!   cargo run -p tsubasa-core --release --example wall -- OUT_DIR
fn main() {
    let dir = std::env::args().nth(1).unwrap_or_else(|| ".".into());
    for s in tsubasa_core::sample::spaces(0.0) {
        let t = std::time::Instant::now();
        let px = tsubasa_core::wallpaper::render_final(&s.theme, 2880, 1800);
        eprintln!("{}: {:.0} ms", s.name, t.elapsed().as_secs_f64() * 1e3);
        let mut ppm = format!("P6 2880 1800 255\n").into_bytes();
        ppm.extend(px.chunks(4).flat_map(|p| p[..3].to_vec()));
        std::fs::write(format!("{dir}/wall-{}.ppm", s.name), ppm).unwrap();
    }
}
