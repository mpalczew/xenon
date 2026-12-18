use std::path::PathBuf;
use std::sync::Mutex;

use crate::{data_dir, load_or_default, write_atomic};

const MAX_URLS: usize = 200;
static HISTORY_WRITE_LOCK: Mutex<()> = Mutex::new(());

fn history_path() -> PathBuf {
    data_dir().join("web_history.json")
}

pub fn load_web_history() -> Vec<String> {
    load_or_default(&history_path()).unwrap_or_default()
}

pub fn record_web_url(url: &str) {
    let trimmed = url.trim();
    if trimmed.is_empty() || !(trimmed.starts_with("http://") || trimmed.starts_with("https://")) {
        return;
    }
    let _guard = HISTORY_WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut urls = load_web_history();
    urls.retain(|u| u != trimmed);
    urls.insert(0, trimmed.to_string());
    urls.truncate(MAX_URLS);
    let _ = write_atomic(&history_path(), &urls);
}

pub fn remove_web_url(url: &str) {
    let _guard = HISTORY_WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut urls = load_web_history();
    let before = urls.len();
    urls.retain(|u| u != url);
    if urls.len() != before {
        let _ = write_atomic(&history_path(), &urls);
    }
}
