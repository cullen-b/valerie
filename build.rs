//! Extracts toast strings from `src/app.rs` at build time so the ~1 MB source file isn't embedded in the binary.
use std::collections::BTreeSet;
use std::path::PathBuf;

fn main() {
    println!("cargo::rerun-if-changed=src/app.rs");
    let src = std::fs::read_to_string("src/app.rs").unwrap_or_default();
    let mut out = BTreeSet::new();
    for part in src.split("toast(").skip(1) {
        let p = part.trim_start().trim_start_matches('&').trim_start_matches("format!(").trim_start();
        let Some(rest) = p.strip_prefix('"') else { continue };
        let Some(end) = rest.find('"') else { continue };
        let mut s = String::new();
        let mut depth = 0i32;
        for c in rest[..end].chars() {
            match c {
                '{' => {
                    if depth == 0 {
                        s.push_str("{}");
                    }
                    depth += 1;
                }
                '}' => depth -= 1,
                c if depth == 0 => s.push(c),
                _ => {}
            }
        }
        if s.chars().any(|c| c.is_alphabetic()) && !s.contains('\\') {
            out.insert(s);
        }
    }
    let dest = PathBuf::from(std::env::var("OUT_DIR").expect("OUT_DIR")).join("toast_strings.txt");
    let joined: String = out.into_iter().map(|s| s + "\n").collect();
    let _ = std::fs::write(dest, joined);
}
