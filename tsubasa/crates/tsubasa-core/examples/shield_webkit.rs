//! The shield's lists for WebKit, at build time (tsubasa/ios/build-shield.sh runs it).
//!
//!   shield_webkit urls                 each list as "file url", one per line
//!   shield_webkit rules <lists> <out>  rule lists from the lists in <lists> into <out>
//!   shield_webkit engine <lists>       builds the WebKit engine there and says what it loaded

use std::path::Path;

use tsubasa_core::{shield, webkit};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["urls"] => {
            for l in shield::LISTS {
                println!("{} {}", l.file, l.url);
            }
        }
        ["rules", lists, out] => {
            let t = std::time::Instant::now();
            let r = webkit::write_rule_lists(Path::new(lists), Path::new(out), webkit::MAX_RULES).expect("write rule lists");
            let bytes: usize = r.parts.iter().map(String::len).sum();
            println!(
                "{} parts, {} rules ({} exceptions in each part), {} filters used, {} KB, {:?}",
                r.parts.len(),
                r.rules,
                r.exceptions,
                r.filters_used,
                bytes / 1024,
                t.elapsed()
            );
        }
        ["engine", lists] => {
            shield::set_on(true);
            let t = std::time::Instant::now();
            let l = webkit::load(Path::new(lists), true);
            println!("{l:?} in {:?}", t.elapsed());
        }
        _ => {
            eprintln!("usage: shield_webkit urls | rules <lists> <out> | engine <lists>");
            std::process::exit(2);
        }
    }
}
