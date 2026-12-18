use std::fs;
use std::path::{Path, PathBuf};

const CANDIDATES: &[&str] = &[
    ".xenon/icon.svg",
    ".xenon/icon.png",
    "icon.svg",
    "icon.png",
    "favicon.svg",
    "favicon.png",
    "assets/icon.svg",
    "assets/icon.png",
    "assets/xenon-icon-512.png",
    "site/favicon.svg",
    "public/favicon.svg",
    "frontend/public/favicon.svg",
];

pub fn resolve_project_icon(root: &Path) -> Option<PathBuf> {
    for rel in CANDIDATES {
        let path = root.join(rel);
        if path.is_file() {
            return Some(path);
        }
    }
    directory_icon(root)
}

fn directory_icon(root: &Path) -> Option<PathBuf> {
    let text = fs::read_to_string(root.join(".directory")).ok()?;
    for line in text.lines() {
        let trimmed = line.trim();
        if let Some(val) = trimmed.strip_prefix("Icon=") {
            let val = val.trim();
            if val.is_empty() {
                continue;
            }
            let p = Path::new(val);
            let full = if p.is_absolute() {
                p.to_path_buf()
            } else {
                root.join(p)
            };
            if full.is_file() {
                return Some(full);
            }
        }
    }
    None
}
