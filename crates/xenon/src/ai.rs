use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::{Rc, Weak};

use adw::prelude::*;
use gtk::{gdk, glib};
use xenon_store::{AiInventory, AiItem, scan_ai};

use crate::app::{App, defer};
use crate::sidebar_ui::Row;

enum Entry {
    Header,
    GlobalToggle,
    File(PathBuf),
}

pub(crate) struct AiView {
    pub root: gtk::Box,
    scroll: gtk::ScrolledWindow,
    list: gtk::ListBox,
    empty: adw::StatusPage,
    app: Weak<App>,
    root_dir: RefCell<Option<PathBuf>>,
    rows: RefCell<Vec<Entry>>,
    scanned: Cell<bool>,
    global_open: Cell<bool>,
    inventory: RefCell<AiInventory>,
}

impl AiView {
    pub(crate) fn new(app: Weak<App>) -> Rc<Self> {
        let list = gtk::ListBox::new();
        list.set_selection_mode(gtk::SelectionMode::Single);
        list.set_activate_on_single_click(true);
        list.add_css_class("navigation-sidebar");
        list.add_css_class("xai-list");
        let scroll = gtk::ScrolledWindow::new();
        scroll.set_child(Some(&list));
        scroll.set_policy(gtk::PolicyType::Never, gtk::PolicyType::Automatic);
        scroll.set_vexpand(true);
        let empty = adw::StatusPage::new();
        empty.set_icon_name(Some("xenon-ai-symbolic"));
        empty.set_title("No AI files");
        empty.set_description(Some(
            "Skills and rules in .agents/, .claude/, or AGENTS.md appear here.",
        ));
        empty.set_vexpand(true);
        empty.set_visible(false);
        let root = gtk::Box::new(gtk::Orientation::Vertical, 0);
        root.append(&scroll);
        root.append(&empty);
        let this = Rc::new(Self {
            root,
            scroll,
            list,
            empty,
            app,
            root_dir: RefCell::new(None),
            rows: RefCell::default(),
            scanned: Cell::new(false),
            global_open: Cell::new(false),
            inventory: RefCell::default(),
        });
        this.wire();
        this
    }

    fn wire(self: &Rc<Self>) {
        let weak = Rc::downgrade(self);
        self.list.connect_row_activated(move |_, row| {
            let index = row.index().max(0) as usize;
            defer(&weak, move |this| {
                this.activate_row(index);
            });
        });
        let keys = gtk::EventControllerKey::new();
        let weak = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, _, state| {
            let Some(this) = weak.upgrade() else {
                return glib::Propagation::Proceed;
            };
            if key == gdk::Key::Escape
                && !state.intersects(gdk::ModifierType::CONTROL_MASK | gdk::ModifierType::ALT_MASK)
            {
                defer(&this.app, move |app| app.focus_terminal());
                return glib::Propagation::Stop;
            }
            glib::Propagation::Proceed
        });
        self.root.add_controller(keys);
    }

    pub(crate) fn set_root(&self, root: Option<PathBuf>) {
        if self.scanned.get() && *self.root_dir.borrow() == root {
            return;
        }
        *self.root_dir.borrow_mut() = root;
        self.refresh();
    }

    pub(crate) fn refresh(&self) {
        let next = scan_ai(self.root_dir.borrow().as_deref());
        let already = self.scanned.replace(true);
        if already && *self.inventory.borrow() == next {
            return;
        }
        *self.inventory.borrow_mut() = next;
        self.rebuild();
    }

    pub(crate) fn focus(&self) {
        if let Some(row) = self
            .list
            .selected_row()
            .or_else(|| self.list.row_at_index(0))
        {
            row.grab_focus();
        } else {
            self.list.grab_focus();
        }
    }

    fn activate_row(&self, index: usize) {
        let action = match self.rows.borrow().get(index) {
            Some(Entry::File(path)) => Some(Ok(path.clone())),
            Some(Entry::GlobalToggle) => Some(Err(())),
            _ => None,
        };
        match action {
            Some(Ok(path)) => {
                if let Some(app) = self.app.upgrade() {
                    let ws = app.model.borrow().active();
                    if let Some(ws) = ws {
                        app.open_editor(ws, &path);
                    }
                }
            }
            Some(Err(())) => {
                self.global_open.set(!self.global_open.get());
                self.rebuild();
                let toggle_idx = self
                    .rows
                    .borrow()
                    .iter()
                    .position(|e| matches!(e, Entry::GlobalToggle));
                if let Some(row) = toggle_idx.and_then(|i| self.list.row_at_index(i as i32)) {
                    row.grab_focus();
                }
            }
            None => {}
        }
    }

    fn rebuild(&self) {
        while let Some(child) = self.list.first_child() {
            self.list.remove(&child);
        }
        let mut entries = Vec::new();
        let inv = self.inventory.borrow().clone();
        let has_any = inv.has_repo_items() || !inv.global_skills.is_empty();
        self.scroll.set_visible(has_any);
        self.empty.set_visible(!has_any);
        if !has_any {
            *self.rows.borrow_mut() = entries;
            return;
        }
        if !inv.skills.is_empty() {
            self.append_header("Skills", inv.skills.len(), false, &mut entries);
            for item in &inv.skills {
                self.append_item(item, &mut entries);
            }
        }
        if !inv.instructions.is_empty() {
            self.append_header("Instructions", inv.instructions.len(), false, &mut entries);
            for item in &inv.instructions {
                self.append_item(item, &mut entries);
            }
        }
        if !inv.config.is_empty() {
            self.append_header("Config", inv.config.len(), false, &mut entries);
            for item in &inv.config {
                self.append_item(item, &mut entries);
            }
        }
        if !inv.global_skills.is_empty() {
            let open = self.global_open.get();
            let title = if open {
                "\u{25be} Global (~)"
            } else {
                "\u{25b8} Global (~)"
            };
            self.append_header(title, inv.global_skills.len(), true, &mut entries);
            if open {
                for item in &inv.global_skills {
                    self.append_item(item, &mut entries);
                }
            }
        }
        *self.rows.borrow_mut() = entries;
    }

    fn append_header(&self, title: &str, count: usize, toggle: bool, entries: &mut Vec<Entry>) {
        let head = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        head.add_css_class("xai-sec");
        let label = gtk::Label::new(Some(title));
        label.add_css_class("dim-label");
        label.add_css_class("caption-heading");
        label.set_xalign(0.0);
        label.set_hexpand(true);
        let num = gtk::Label::new(Some(&count.to_string()));
        num.add_css_class("dim-label");
        num.add_css_class("caption");
        num.add_css_class("numeric");
        head.append(&label);
        head.append(&num);
        let row = gtk::ListBoxRow::new();
        row.set_child(Some(&head));
        row.set_activatable(toggle);
        row.set_selectable(false);
        if toggle {
            row.add_css_class("xai-global-toggle");
        }
        self.list.append(&row);
        entries.push(if toggle {
            Entry::GlobalToggle
        } else {
            Entry::Header
        });
    }

    fn append_item(&self, item: &AiItem, entries: &mut Vec<Entry>) {
        let line = Row::new();
        line.stack();
        line.title.set_text(&item.name);
        line.title.add_css_class("xai-title");
        let show_path = item.display_path != item.name;
        line.detail.set_visible(show_path);
        if show_path {
            line.detail.set_text(&item.display_path);
            line.detail.add_css_class("monospace");
            line.detail.add_css_class("xai-path");
        }
        let tip = match &item.description {
            Some(desc) => format!("{desc}\n{}", item.display_path),
            None => item.display_path.clone(),
        };
        line.root.set_tooltip_text(Some(&tip));
        if let Some(cmd) = &item.command {
            let btn = gtk::Button::with_label(cmd);
            btn.add_css_class("flat");
            btn.add_css_class("monospace");
            btn.add_css_class("xai-cmd");
            btn.set_focusable(false);
            btn.set_valign(gtk::Align::Center);
            btn.set_tooltip_text(Some(&format!("Insert {cmd} into terminal")));
            let weak = self.app.clone();
            let text = format!("{cmd} ");
            btn.connect_clicked(move |_| {
                let text = text.clone();
                defer(&weak, move |app| {
                    app.insert_terminal_text(&text);
                });
            });
            let spacer = gtk::Box::new(gtk::Orientation::Horizontal, 0);
            line.swap_on_hover(&spacer, &btn);
        }
        let row = gtk::ListBoxRow::new();
        row.set_child(Some(&line.root));
        self.list.append(&row);
        entries.push(Entry::File(item.abs_path.clone()));
    }
}
