use std::path::Path;
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gio, glib};
use sourceview::prelude::*;
use xenon_core::{MAX_EDITOR_BYTES, TabId, WorkspaceId};

use super::EditorView;
use crate::commands::Cmd;

const DISK_SETTLE: std::time::Duration = std::time::Duration::from_millis(250);
const MAX_HIGHLIGHT_LINE: usize = 4_096;

pub(super) type DiskStamp = (u64, Option<std::time::SystemTime>);

fn disk_stamp(path: &Path) -> Option<DiskStamp> {
    let meta = std::fs::metadata(path).ok()?;
    Some((meta.len(), meta.modified().ok()))
}

fn limits(regular: bool, len: u64) -> Result<(), String> {
    if !regular {
        return Err("not a regular file".into());
    }
    if len > MAX_EDITOR_BYTES {
        return Err("larger than 4 MB".into());
    }
    Ok(())
}

pub(crate) fn check(path: &Path) -> Result<(), String> {
    let meta = std::fs::metadata(path).map_err(|e| e.to_string())?;
    limits(meta.is_file(), meta.len())
}

impl EditorView {
    pub(super) fn watch_disk(self: &Rc<Self>) {
        let file = gio::File::for_path(&self.path);
        let Ok(monitor) = file.monitor_file(
            gio::FileMonitorFlags::WATCH_MOVES,
            None::<&gio::Cancellable>,
        ) else {
            return;
        };
        let this = Rc::downgrade(self);
        monitor.connect_changed(move |_, _, _, _| {
            let Some(this) = this.upgrade() else { return };
            if this.sync_pending.replace(true) {
                return;
            }
            let this = Rc::downgrade(&this);
            glib::timeout_add_local_once(DISK_SETTLE, move || {
                if let Some(this) = this.upgrade() {
                    this.sync_pending.set(false);
                    this.sync_from_disk();
                    this.refresh_list();
                }
            });
        });
        *self.monitor.borrow_mut() = Some(monitor);
    }

    pub(super) fn sync_from_disk(self: &Rc<Self>) {
        if self.loading.get() {
            self.stale.set(true);
            return;
        }
        if self.is_html_preview() && !self.buffer.is_modified() {
            if self.path.exists() {
                self.loaded.set(false);
                self.refresh_html();
            }
            return;
        }
        if !self.loaded.get() {
            return;
        }
        match disk_stamp(&self.path) {
            None => {
                self.deleted.set(true);
                self.show_bar(
                    "File was deleted on disk. Your buffer is still open.",
                    false,
                );
                self.buffer.set_modified(true);
            }
            Some(stamp) if self.disk_stamp.get() == Some(stamp) => {
                self.deleted.set(false);
                self.bar.set_revealed(false);
            }
            Some(_) if self.buffer.is_modified() => {
                self.deleted.set(false);
                let save_as = Cmd::SaveAs
                    .chord()
                    .map_or_else(String::new, |c| format!(" ({c})"));
                self.show_bar(
                    &format!("File changed on disk. Load it, or save yours with Save As{save_as}."),
                    true,
                );
            }
            Some(_) => {
                self.deleted.set(false);
                self.load();
            }
        }
    }

    async fn read(&self) -> Result<(String, Option<DiskStamp>), String> {
        let file = gio::File::for_path(&self.path);
        let info = file
            .query_info_future(
                "standard::type,standard::size",
                gio::FileQueryInfoFlags::NONE,
                glib::Priority::DEFAULT,
            )
            .await
            .map_err(|e| e.message().to_string())?;
        limits(
            info.file_type() == gio::FileType::Regular,
            info.size() as u64,
        )?;
        let (bytes, _) = file
            .load_contents_future()
            .await
            .map_err(|e| e.message().to_string())?;
        limits(true, bytes.len() as u64)?;
        if bytes.contains(&0) {
            return Err("xenon cannot edit this binary file".into());
        }
        let text = std::str::from_utf8(&bytes)
            .map(str::to_owned)
            .map_err(|_| "xenon cannot edit this binary file".to_string())?;
        Ok((text, disk_stamp(&self.path)))
    }

    pub(super) fn load(self: &Rc<Self>) {
        if self.loading.replace(true) {
            self.stale.set(true);
            return;
        }
        let cursor = self.buffer.iter_at_offset(self.buffer.cursor_position());
        let (line, col) = (cursor.line(), cursor.line_offset());
        let scroll = self.scroller.vadjustment().value();
        // `set_text` clears marks; the Vim input method keeps its own, so reattach it.
        let vim = self.vim.borrow().is_some();
        if vim {
            self.detach_vim();
        }
        let this = self.clone();
        glib::spawn_future_local(async move {
            let result = this.read().await;
            let ok = match result {
                Ok((text, stamp)) => {
                    let long_lines = text.lines().any(|l| l.len() > MAX_HIGHLIGHT_LINE);
                    this.long_lines.set(long_lines);
                    this.buffer.set_highlight_syntax(!long_lines);
                    this.buffer.set_language(
                        if long_lines {
                            None
                        } else {
                            crate::theme::language(&this.path)
                        }
                        .as_ref(),
                    );
                    if long_lines {
                        this.view.set_wrap_mode(gtk::WrapMode::None);
                    }
                    this.buffer.begin_irreversible_action();
                    this.buffer.set_text(&text);
                    this.buffer.end_irreversible_action();
                    this.disk_stamp.set(stamp);
                    this.deleted.set(false);
                    this.view.set_editable(true);
                    if !long_lines && let Some(app) = this.app.upgrade() {
                        this.restyle(&app);
                    }
                    true
                }
                Err(why) => {
                    this.buffer.begin_irreversible_action();
                    this.buffer.set_text(&format!("{why}\n"));
                    this.buffer.end_irreversible_action();
                    false
                }
            };
            this.buffer.set_modified(false);
            this.loading.set(!ok);
            if ok {
                this.loaded.set(true);
            }
            if let Some(prose) = &this.prose {
                prose.refit_column();
            }
            let at = this
                .buffer
                .iter_at_line_offset(line, col)
                .unwrap_or_else(|| this.buffer.end_iter());
            this.buffer.place_cursor(&at);
            if vim {
                this.attach_vim();
            }
            this.bar.set_revealed(false);
            if ok {
                this.refresh_html();
            }
            let adjustment = this.scroller.vadjustment();
            glib::idle_add_local_once(move || adjustment.set_value(scroll));
            if ok && this.stale.replace(false) {
                this.sync_from_disk();
            }
        });
    }

    pub(crate) fn save_as(self: &Rc<Self>, ws: WorkspaceId, tab: TabId) {
        let Some(app) = self.app.upgrade() else {
            return;
        };
        if self.loading.get() || !self.loaded.get() {
            return;
        }
        let dialog = gtk::FileDialog::new();
        dialog.set_title("Save As");
        dialog.set_initial_file(Some(&gio::File::for_path(&self.path)));
        let this = self.clone();
        glib::spawn_future_local(async move {
            let Ok(target) = dialog.save_future(Some(&app.win)).await else {
                return;
            };
            let Some(path) = target.path() else { return };
            let saver = sourceview::FileSaver::with_target(&this.buffer, &this.file, &target);
            saver.set_flags(sourceview::FileSaverFlags::IGNORE_MODIFICATION_TIME);
            match saver.save_future(glib::Priority::DEFAULT).0.await {
                Ok(()) => app.editor_saved_as(ws, tab, &path),
                Err(error) => app.toast(&format!("Couldn\u{2019}t save: {}", error.message())),
            }
        });
    }

    pub(crate) fn save(self: &Rc<Self>) {
        if self.loading.get() || !self.loaded.get() {
            return;
        }
        let saver = sourceview::FileSaver::new(&self.buffer, &self.file);
        saver.set_flags(sourceview::FileSaverFlags::IGNORE_MODIFICATION_TIME);
        let (this, app) = (self.clone(), self.app.clone());
        glib::spawn_future_local(async move {
            let result = saver.save_future(glib::Priority::DEFAULT).0.await;
            let name = this
                .path
                .file_name()
                .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
            if let Some(app) = app.upgrade() {
                match result {
                    Ok(()) => {
                        this.disk_stamp.set(disk_stamp(&this.path));
                        this.deleted.set(false);
                        this.bar.set_revealed(false);
                        app.toast(&format!("Saved {name}"));
                    }
                    Err(error) => {
                        app.toast(&format!("Couldn\u{2019}t save {name}: {}", error.message()))
                    }
                }
            }
        });
    }
}
