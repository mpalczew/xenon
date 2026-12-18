use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

use adw::prelude::*;
use gtk::{gio, glib};

use crate::app::{App, defer};
use crate::model::Model;

const CACHE_TTL: Duration = Duration::from_secs(30);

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

thread_local! {
    static CACHE: RefCell<HashMap<PathBuf, (Instant, Option<PathBuf>)>> = RefCell::new(HashMap::new());
}

pub(crate) fn resolve(root: &Path) -> Option<PathBuf> {
    let now = Instant::now();
    CACHE.with(|cache| {
        if let Some((at, hit)) = cache.borrow().get(root)
            && now.duration_since(*at) < CACHE_TTL
            && hit.as_ref().is_none_or(|p| p.is_file())
        {
            return hit.clone();
        }
        let found = probe(root);
        cache
            .borrow_mut()
            .insert(root.to_path_buf(), (now, found.clone()));
        found
    })
}

pub(crate) fn invalidate(root: &Path) {
    CACHE.with(|cache| {
        cache.borrow_mut().remove(root);
    });
}

fn is_icon_event(file: &gio::File) -> bool {
    let Some(name) = file.basename() else {
        return false;
    };
    matches!(
        name.to_str(),
        Some(".xenon" | "icon.svg" | "icon.png" | "favicon.svg" | "favicon.png" | ".directory")
    )
}

#[derive(Default)]
pub(crate) struct Watcher {
    monitors: RefCell<HashMap<PathBuf, gio::FileMonitor>>,
    pending: Rc<Cell<bool>>,
}

impl Watcher {
    pub(crate) fn watch(&self, model: &Model, app: &Weak<App>) {
        let mut desired: Vec<(PathBuf, PathBuf)> = Vec::new();
        for rec in &model.registry.workspaces {
            if rec.root.is_dir() {
                desired.push((rec.root.clone(), rec.root.clone()));
            }
            let xenon_dir = rec.root.join(".xenon");
            if xenon_dir.is_dir() {
                desired.push((xenon_dir, rec.root.clone()));
            }
        }
        let wanted: HashSet<PathBuf> = desired.iter().map(|(d, _)| d.clone()).collect();
        let mut monitors = self.monitors.borrow_mut();
        monitors.retain(|dir, _| wanted.contains(dir));
        let weak = app.clone();
        let pending = self.pending.clone();
        let on_change: Rc<dyn Fn()> = Rc::new(move || {
            if pending.replace(true) {
                return;
            }
            let pending = pending.clone();
            defer(&weak, move |app| {
                pending.set(false);
                let model = app.model.borrow();
                app.sidebar.rebuild(&model);
                app.sidebar.paint(&model, &app.git);
            });
        });
        for (dir, root) in desired {
            if monitors.contains_key(&dir) {
                continue;
            }
            if let Some(mon) = watch_dir(&dir, &root, on_change.clone()) {
                monitors.insert(dir, mon);
            }
        }
    }
}

fn watch_dir(dir: &Path, root: &Path, on_change: Rc<dyn Fn()>) -> Option<gio::FileMonitor> {
    let mon = gio::File::for_path(dir)
        .monitor_directory(gio::FileMonitorFlags::WATCH_MOVES, gio::Cancellable::NONE)
        .ok()?;
    let root_owned = root.to_path_buf();
    mon.connect_changed(move |_, file, other, event| {
        let relevant = matches!(
            event,
            gio::FileMonitorEvent::Created
                | gio::FileMonitorEvent::Deleted
                | gio::FileMonitorEvent::ChangesDoneHint
                | gio::FileMonitorEvent::MovedIn
                | gio::FileMonitorEvent::MovedOut
                | gio::FileMonitorEvent::Renamed
        );
        if !relevant {
            return;
        }
        if !is_icon_event(file) && !other.is_some_and(is_icon_event) {
            return;
        }
        let root_owned = root_owned.clone();
        let on_change = on_change.clone();
        glib::idle_add_local_once(move || {
            invalidate(&root_owned);
            on_change();
        });
    });
    Some(mon)
}

fn probe(root: &Path) -> Option<PathBuf> {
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

pub(crate) fn monogram(name: &str) -> String {
    let words: Vec<&str> = name
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();
    if words.len() >= 2 {
        let a = words[0].chars().next();
        let b = words[1].chars().next();
        if let (Some(a), Some(b)) = (a, b) {
            return format!("{a}{b}").to_uppercase();
        }
    }
    name.chars().take(2).collect::<String>().to_uppercase()
}

pub(crate) fn widget(root: &Path, name: &str, size: i32) -> (gtk::Widget, bool) {
    if let Some(path) = resolve(root) {
        let img = gtk::Image::from_file(&path);
        img.set_pixel_size(size);
        img.set_halign(gtk::Align::Center);
        img.set_valign(gtk::Align::Center);
        let frame = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        frame.add_css_class("xws-art");
        frame.set_size_request(size, size);
        frame.set_overflow(gtk::Overflow::Hidden);
        frame.set_halign(gtk::Align::Center);
        frame.set_valign(gtk::Align::Center);
        frame.append(&img);
        return (frame.upcast(), true);
    }
    let label = gtk::Label::new(Some(&monogram(name)));
    label.add_css_class(if size >= 32 { "xrail-mono" } else { "xws-mono" });
    label.set_hexpand(true);
    label.set_vexpand(true);
    label.set_halign(gtk::Align::Center);
    label.set_valign(gtk::Align::Center);
    label.set_xalign(0.5);
    label.set_yalign(0.5);
    (label.upcast(), false)
}
