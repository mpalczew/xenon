use std::cell::{Cell, OnceCell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};

use adw::prelude::*;
use gtk::{gdk, gio, glib};
use sourceview::prelude::*;
use xenon_core::{TabId, WorkspaceId};
use xenon_settings::{MarkdownMode, prose_file_prefs, set_prose_file_prefs};

use crate::app::{App, defer};
use crate::prose::{self, Prose};
use crate::worklist::WorklistList;

mod html;
mod io;
mod list;
mod switch;
mod vim;

pub(crate) use html::is_html;
pub(crate) use io::check;

pub(crate) struct EditorView {
    pub root: gtk::Widget,
    pub view: sourceview::View,
    pub buffer: sourceview::Buffer,
    pub path: PathBuf,
    loading: Cell<bool>,
    loaded: Cell<bool>,
    long_lines: Cell<bool>,
    vim: RefCell<
        Option<(
            sourceview::VimIMContext,
            gtk::EventControllerKey,
            gtk::Label,
        )>,
    >,
    pub(crate) prose: Option<Rc<Prose>>,
    mode: Cell<MarkdownMode>,
    switch: Option<adw::ToggleGroup>,
    syncing: Cell<bool>,
    list: OnceCell<Rc<WorklistList>>,
    stack: Option<gtk::Stack>,
    html: Option<html::HtmlPreview>,
    app: Weak<App>,
    scroller: gtk::ScrolledWindow,
    bar: adw::Banner,
    monitor: RefCell<Option<gio::FileMonitor>>,
    sync_pending: Cell<bool>,
    stale: Cell<bool>,
    file: sourceview::File,
}

fn disk_file(path: &Path) -> sourceview::File {
    sourceview::File::builder()
        .location(&gio::File::for_path(path))
        .build()
}

impl EditorView {
    pub(crate) fn new(app: &Rc<App>, ws: WorkspaceId, tab: TabId, path: &Path) -> Rc<Self> {
        let buffer = sourceview::Buffer::new(None);
        buffer.set_highlight_syntax(true);
        if let Some(lang) = crate::theme::language(path) {
            buffer.set_language(Some(&lang));
        }
        let view = sourceview::View::with_buffer(&buffer);
        view.add_css_class("xeditor");
        view.set_editable(false);
        view.set_monospace(true);
        view.set_hexpand(true);
        view.set_vexpand(true);
        view.set_top_margin(6);
        view.set_bottom_margin(6);
        view.set_left_margin(8);
        view.set_right_margin(12);
        let scroller = gtk::ScrolledWindow::new();
        scroller.set_child(Some(&view));
        let prose = prose::is_markdown(path).then(|| Prose::new(app, ws, &view, &scroller, path));
        let mode = prose
            .as_ref()
            .map_or(MarkdownMode::Source, |_| prose_file_prefs(path).mode);
        let bar = adw::Banner::new("");
        let root = gtk::Box::new(gtk::Orientation::Vertical, 0);
        root.append(&bar);
        let switch = prose.as_ref().map(|_| switch::add_row(path, &root));
        let html = html::HtmlPreview::build(app, path, &root, &scroller);
        let stack = if html.is_none() {
            list::pages(path, &root, &scroller)
        } else {
            None
        };
        let editor = Rc::new(Self {
            root: root.upcast(),
            scroller,
            bar,
            monitor: RefCell::new(None),
            sync_pending: Cell::new(false),
            stale: Cell::new(false),
            file: disk_file(path),
            view,
            buffer,
            path: path.to_path_buf(),
            loading: Cell::new(false),
            loaded: Cell::new(false),
            long_lines: Cell::new(false),
            vim: RefCell::new(None),
            prose,
            mode: Cell::new(mode),
            switch,
            syncing: Cell::new(false),
            list: OnceCell::new(),
            stack,
            html,
            app: Rc::downgrade(app),
        });
        editor.attach_list();
        editor.connect_switch();
        editor.connect_html();
        let this = Rc::downgrade(&editor);
        editor.bar.connect_button_clicked(move |_| {
            defer(&this, move |this| {
                if this.file.is_deleted() {
                    this.bar.set_revealed(false);
                } else {
                    this.load();
                }
            });
        });
        editor.sync_switch();
        editor.restyle(app);
        let weak: Weak<App> = Rc::downgrade(app);
        {
            let weak = weak.clone();
            let this = Rc::downgrade(&editor);
            editor.buffer.connect_modified_changed(move |b| {
                if let (Some(app), Some(_)) = (weak.upgrade(), this.upgrade()) {
                    let modified = b.is_modified();
                    glib::idle_add_local_once(move || app.editor_modified(ws, tab, modified));
                }
            });
        }
        let keys = gtk::EventControllerKey::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        let this = Rc::downgrade(&editor);
        // sync: answer or ordering before return: Return and Alt+1/3 must say at once whether the key was consumed (Ctrl+S is deferred).
        keys.connect_key_pressed(move |_, key, _, state| {
            let Some(this) = this.upgrade() else {
                return glib::Propagation::Proceed;
            };
            let ctrl = state.contains(gdk::ModifierType::CONTROL_MASK);
            let alt = state.contains(gdk::ModifierType::ALT_MASK);
            if ctrl
                && !state.contains(gdk::ModifierType::SHIFT_MASK)
                && matches!(key, gdk::Key::s | gdk::Key::S)
            {
                glib::idle_add_local_once(move || this.save());
                return glib::Propagation::Stop;
            }
            if ctrl
                && !alt
                && !state.contains(gdk::ModifierType::SHIFT_MASK)
                && matches!(key, gdk::Key::a | gdk::Key::A)
                && this.view.has_focus()
            {
                glib::idle_add_local_once(move || {
                    let (start, end) = this.buffer.bounds();
                    this.buffer.select_range(&start, &end);
                });
                return glib::Propagation::Stop;
            }
            let handled = match key {
                gdk::Key::_1 if alt => this.set_mode(MarkdownMode::Prose),
                gdk::Key::_3 if alt => this.set_mode(MarkdownMode::Source),
                gdk::Key::Return | gdk::Key::KP_Enter => {
                    let plain = state.is_empty() && this.vim.borrow().is_none();
                    this.prose.as_ref().is_some_and(|p| p.enter(ctrl, plain))
                }
                _ => false,
            };
            if handled {
                glib::Propagation::Stop
            } else {
                glib::Propagation::Proceed
            }
        });
        editor.root.add_controller(keys);
        editor.buffer.set_modified(false);
        editor.watch_disk();
        if editor.is_html_preview() {
            editor.refresh_html();
        } else {
            editor.load();
        }
        editor
    }

    fn show_bar(&self, message: &str, can_load: bool) {
        self.bar.set_title(message);
        self.bar
            .set_button_label(Some(if can_load { "Load disk" } else { "Dismiss" }));
        self.bar.set_revealed(true);
    }

    pub(crate) fn goto_line(&self, line: u32, column: u32) {
        let Some(mut iter) = self.buffer.iter_at_line(line.saturating_sub(1) as i32) else {
            return;
        };
        let offset = column.saturating_sub(1) as i32;
        if offset > 0 && !iter.ends_line() {
            iter.forward_chars(offset);
            if !iter.ends_line() && iter.line() != line.saturating_sub(1) as i32 {
                iter.backward_char();
            }
        }
        self.buffer.place_cursor(&iter);
        let mark = self.buffer.get_insert();
        let view = self.view.clone();
        glib::idle_add_local_once(move || {
            view.scroll_to_mark(&mark, 0.1, true, 0.0, 0.3);
            if view.is_mapped() {
                view.grab_focus();
            }
        });
    }

    pub(crate) fn restyle(self: &Rc<Self>, app: &App) {
        self.buffer
            .set_style_scheme(crate::theme::scheme(crate::theme::dark()).as_ref());
        let prose_on = self.prose.is_some() && self.mode.get() != MarkdownMode::Source;
        if let Some(prose) = &self.prose {
            prose.set_on(prose_on, app);
        }
        let settings = app.settings.borrow();
        if prose_on {
            self.view.set_wrap_mode(gtk::WrapMode::WordChar);
        } else {
            self.view.set_monospace(true);
            self.view.set_show_line_numbers(settings.show_line_numbers);
            self.view.set_highlight_current_line(false);
            let long_lines = self.long_lines.get();
            self.buffer.set_highlight_syntax(!long_lines);
            self.view
                .set_wrap_mode(if !long_lines && settings.editor_wraps(&self.path) {
                    gtk::WrapMode::WordChar
                } else {
                    gtk::WrapMode::None
                });
        }
        let vim_mode = settings.vim_mode;
        drop(settings);
        if vim_mode && self.vim.borrow().is_none() {
            self.attach_vim();
        } else if !vim_mode {
            self.detach_vim();
        }
    }

    fn set_mode(self: &Rc<Self>, mode: MarkdownMode) -> bool {
        if self.prose.is_none() {
            return false;
        }
        if self.mode.replace(mode) != mode {
            let mut prefs = prose_file_prefs(&self.path);
            prefs.mode = mode;
            if let Err(error) = set_prose_file_prefs(&self.path, prefs) {
                eprintln!("[xg] could not remember the Markdown mode: {error}");
            }
            if let Some(app) = self.app.upgrade() {
                self.restyle(&app);
            }
        }
        self.sync_switch();
        true
    }
}

impl Drop for EditorView {
    fn drop(&mut self) {
        // The Vim input method pops its state off the buffer when it is freed.
        // Detach now, while the view and buffer are still alive.
        self.detach_vim();
        if let Some(monitor) = self.monitor.take() {
            monitor.cancel();
        }
    }
}
