use std::path::Path;
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gio, glib};
use sourceview::prelude::*;
use xenon_core::{MAX_EDITOR_BYTES, TabId, WorkspaceId};

use super::EditorView;
use crate::commands::Cmd;

const DISK_SETTLE: std::time::Duration = std::time::Duration::from_millis(250);
const MAX_HIGHLIGHT_LINE: i32 = 4_096;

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

async fn looks_binary(file: &gio::File) -> bool {
    let Ok(stream) = file.read_future(glib::Priority::DEFAULT).await else {
        return false;
    };
    let Ok(bytes) = stream
        .read_bytes_future(8192, glib::Priority::DEFAULT)
        .await
    else {
        return false;
    };
    bytes.as_ref().contains(&0)
}

fn buffer_bytes(buffer: &sourceview::Buffer) -> u64 {
    let mut total = 0u64;
    let mut iter = buffer.start_iter();
    loop {
        total += iter.bytes_in_line() as u64;
        if !iter.forward_line() {
            return total;
        }
    }
}

fn has_long_line(buffer: &sourceview::Buffer) -> bool {
    let mut iter = buffer.start_iter();
    loop {
        if iter.chars_in_line() > MAX_HIGHLIGHT_LINE {
            return true;
        }
        if !iter.forward_line() {
            return false;
        }
    }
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
        self.file.check_file_on_disk();
        if self.file.is_deleted() {
            self.show_bar(
                "File was deleted on disk. Your buffer is still open.",
                false,
            );
            self.buffer.set_modified(true);
        } else if !self.file.is_externally_modified() {
            self.bar.set_revealed(false);
        } else if self.buffer.is_modified() {
            let save_as = Cmd::SaveAs
                .chord()
                .map_or_else(String::new, |c| format!(" ({c})"));
            self.show_bar(
                &format!("File changed on disk. Load it, or save yours with Save As{save_as}."),
                true,
            );
        } else {
            self.load();
        }
    }

    async fn read(&self) -> Result<(), String> {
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
        if looks_binary(&file).await {
            return Err("xenon cannot edit this binary file".into());
        }
        let loader = sourceview::FileLoader::new(&self.buffer, &self.file);
        loader
            .load_future(glib::Priority::DEFAULT)
            .0
            .await
            .map_err(|e| {
                if e.matches(sourceview::FileLoaderError::ConversionFallback) {
                    "xenon cannot edit this binary file".into()
                } else {
                    e.message().to_string()
                }
            })?;
        limits(true, buffer_bytes(&self.buffer))?;
        Ok(())
    }

    pub(super) fn load(self: &Rc<Self>) {
        if self.loading.replace(true) {
            self.stale.set(true);
            return;
        }
        let cursor = self.buffer.iter_at_offset(self.buffer.cursor_position());
        let (line, col) = (cursor.line(), cursor.line_offset());
        let scroll = self.scroller.vadjustment().value();
        // The loader deletes every mark; the Vim input method keeps its own and
        // would delete them again, so it starts over on the new text.
        let vim = self.vim.borrow().is_some();
        if vim {
            self.detach_vim();
        }
        self.buffer.set_highlight_syntax(false);
        self.buffer.set_language(None);
        self.view.set_buffer(Some(&gtk::TextBuffer::new(None)));
        let this = self.clone();
        glib::spawn_future_local(async move {
            let result = this.read().await;
            let long_lines = if let Err(why) = &result {
                this.buffer.begin_irreversible_action();
                this.buffer.set_text(&format!("{why}\n"));
                this.buffer.end_irreversible_action();
                false
            } else {
                this.view.set_editable(true);
                has_long_line(&this.buffer)
            };
            this.long_lines.set(long_lines);
            if !long_lines && result.is_ok() {
                this.buffer
                    .set_language(crate::theme::language(&this.path).as_ref());
            }
            if long_lines {
                this.view.set_wrap_mode(gtk::WrapMode::None);
            }
            this.view.set_buffer(Some(&this.buffer));
            this.buffer.set_modified(false);
            this.loading.set(result.is_err());
            if result.is_ok() {
                this.loaded.set(true);
                if let Some(app) = this.app.upgrade() {
                    this.restyle(&app);
                }
            }
            if let Some(prose) = &this.prose {
                prose.refit_column();
            }
            let at = this
                .buffer
                .iter_at_line_offset(line, col)
                .unwrap_or_else(|| this.buffer.end_iter());
            this.buffer.place_cursor(&at);
            if vim && this.vim.borrow().is_none() {
                this.attach_vim();
            }
            this.bar.set_revealed(false);
            if result.is_ok() {
                this.refresh_html();
            }
            let adjustment = this.scroller.vadjustment();
            glib::idle_add_local_once(move || adjustment.set_value(scroll));
            if result.is_ok() && this.stale.replace(false) {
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
