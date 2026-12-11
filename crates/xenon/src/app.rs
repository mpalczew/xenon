use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::{Rc, Weak};
use std::time::Instant;

use adw::prelude::*;
use gtk::glib;
use xenon_core::{PaneId, TabId, TermId, WorkspaceId};
use xenon_settings::UiSettings;

use crate::diff_view::DiffView;
use crate::editor::EditorView;
use crate::git::GitHub;
use crate::layout;
use crate::model::{Model, TabKind};
use crate::palette::Palette as Launcher;
use crate::pane::PaneView;
use crate::sidebar::Sidebar;
use crate::term::TermView;

pub(crate) fn defer<T: 'static>(weak: &Weak<T>, f: impl FnOnce(Rc<T>) + 'static) {
    let weak = weak.clone();
    glib::idle_add_local_once(move || {
        if let Some(strong) = weak.upgrade() {
            f(strong);
        }
    });
}

pub(crate) struct Slot {
    pub holder: gtk::Box,
    pub panes: HashMap<PaneId, Rc<PaneView>>,
    pub shape: String,
    pub busy: Rc<Cell<bool>>,
}

pub(crate) struct Body {
    pub widget: gtk::Widget,
    pub term: Option<TermId>,
}

pub(crate) struct App {
    pub gtk: adw::Application,
    pub win: adw::ApplicationWindow,
    pub model: RefCell<Model>,
    pub settings: RefCell<UiSettings>,
    pub css: gtk::CssProvider,
    pub sidebar: Sidebar,
    pub split: gtk::Paned,
    pub stack: gtk::Stack,
    pub toasts: adw::ToastOverlay,
    pub title: adw::WindowTitle,
    pub slots: RefCell<HashMap<WorkspaceId, Slot>>,
    pub terms: RefCell<HashMap<TermId, Rc<TermView>>>,
    pub bodies: RefCell<HashMap<(WorkspaceId, TabId), Body>>,
    pub launcher: Rc<Launcher>,
    pub recents: RefCell<HashMap<WorkspaceId, Vec<std::path::PathBuf>>>,
    pub file_indexes: RefCell<HashMap<WorkspaceId, std::sync::Arc<xenon_finder::FileIndex>>>,
    pub editors: RefCell<HashMap<(WorkspaceId, TabId), Rc<EditorView>>>,
    pub images: RefCell<HashMap<(WorkspaceId, TabId), gtk::gio::FileMonitor>>,
    pub diffs: RefCell<HashMap<(WorkspaceId, TabId), Rc<DiffView>>>,
    pub git: GitHub,
    pub pulse_source: RefCell<Option<glib::SourceId>>,
    pub pulse_level: Cell<i32>,
    pub started: Instant,
    pub tab_sync: Cell<bool>,
    pub transfer_queued: Cell<bool>,
    pub off_bar: Cell<bool>,
    pub save_pending: Cell<bool>,
    pub ended: RefCell<std::collections::HashSet<TermId>>,
    pub save_button: gtk::Button,
    pub remote: crate::remote::Remote,
    pub holders: xenon_term::Terminals,
    pub tasks: crate::tasks::Tasks,
    pub trust_card: crate::tasks_ui::TrustCard,
    pub worklist: crate::worklist::Worklist,
}

impl App {
    pub(crate) fn sync(self: &Rc<Self>, ws: WorkspaceId) {
        let Some(content) = self
            .model
            .borrow()
            .spaces
            .get(&ws)
            .map(|s| s.content.clone())
        else {
            return;
        };
        let was = self.tab_sync.replace(true);
        self.sync_inner(ws, &content);
        self.tab_sync.set(was);
        self.paint_all();
    }

    fn sync_inner(
        self: &Rc<Self>,
        ws: WorkspaceId,
        content: &xenon_core::PaneContent<crate::model::Tab>,
    ) {
        self.ensure_slot(ws);
        self.sync_bodies(ws, content);
        let ids = content.leaf_ids();
        let bodies = self.bodies_of(ws);
        let mut slots = self.slots.borrow_mut();
        let Some(slot) = slots.get_mut(&ws) else {
            return;
        };
        slot.panes.retain(|id, _| ids.contains(id));
        for id in &ids {
            slot.panes
                .entry(*id)
                .or_insert_with(|| PaneView::new(self, ws, *id));
        }
        let multi = ids.len() > 1;
        if let Some(root) = content.root.as_ref() {
            root.for_each_leaf(&mut |leaf| {
                if let Some(pane) = slot.panes.get(&leaf.id) {
                    pane.set_multi(multi);
                    pane.sync(self, leaf, &bodies);
                }
            });
        }
        let shape = content.root.as_ref().map(layout::shape).unwrap_or_default();
        if shape != slot.shape || slot.holder.first_child().is_none() {
            while let Some(old) = slot.holder.first_child() {
                layout::detach(&old);
                slot.holder.remove(&old);
            }
            let widget = match content.root.as_ref() {
                Some(root) => {
                    let ctx = layout::Ctx {
                        app: self,
                        ws,
                        panes: &slot.panes,
                        busy: &slot.busy,
                    };
                    layout::build(&ctx, root)
                }
                None => crate::empty::all_clear(true),
            };
            widget.set_vexpand(true);
            slot.holder.append(&widget);
            slot.shape = shape;
        }
    }

    pub(crate) fn ensure_slot(&self, ws: WorkspaceId) {
        let mut slots = self.slots.borrow_mut();
        if slots.contains_key(&ws) {
            return;
        }
        let holder = gtk::Box::new(gtk::Orientation::Vertical, 0);
        self.stack.add_named(&holder, Some(&ws.to_string()));
        slots.insert(
            ws,
            Slot {
                holder,
                panes: HashMap::new(),
                shape: String::new(),
                busy: Rc::new(Cell::new(false)),
            },
        );
    }

    fn sync_bodies(
        self: &Rc<Self>,
        ws: WorkspaceId,
        content: &xenon_core::PaneContent<crate::model::Tab>,
    ) {
        let mut wanted = Vec::new();
        let cwd = self
            .model
            .borrow()
            .rec(ws)
            .map(|r| r.root.clone())
            .unwrap_or_default();
        if let Some(root) = content.root.as_ref() {
            root.for_each_leaf(&mut |leaf| wanted.extend(leaf.tabs.iter().cloned()));
        }
        let stale: Vec<(WorkspaceId, TabId)> = self
            .bodies
            .borrow()
            .keys()
            .filter(|(w, t)| *w == ws && !wanted.iter().any(|tab| tab.id == *t))
            .copied()
            .collect();
        for key in stale {
            self.end_term(key);
            self.task_tab_gone(key.0, key.1);
            self.editors.borrow_mut().remove(&key);
            self.images.borrow_mut().remove(&key);
            self.diffs.borrow_mut().remove(&key);
        }
        for tab in wanted {
            let key = (ws, tab.id);
            if self.bodies.borrow().contains_key(&key) {
                continue;
            }
            let mut term = None;
            let widget: gtk::Widget = match &tab.kind {
                TabKind::Terminal => {
                    let (root, id) = self.terminal_body(ws, &tab, &cwd);
                    term = Some(id);
                    root
                }
                TabKind::Editor { path } if crate::image::is_image(path) => {
                    let (root, monitor) = crate::image::view(path);
                    if let Some(monitor) = monitor {
                        self.images.borrow_mut().insert(key, monitor);
                    }
                    root
                }
                TabKind::Editor { path } => {
                    let editor = EditorView::new(self, ws, tab.id, path);
                    let root = editor.root.clone();
                    self.editors.borrow_mut().insert(key, editor);
                    root
                }
                TabKind::Web { uri } => crate::web::body(self, ws, tab.id, uri.as_deref()),
                TabKind::Diff { path } => {
                    let file = self
                        .git
                        .status_of(ws)
                        .and_then(|s| s.files.into_iter().find(|f| &f.path == path))
                        .unwrap_or_else(|| xenon_git::status::GitFile {
                            index: ' ',
                            worktree: 'M',
                            path: path.clone(),
                            from: None,
                            added: 0,
                            removed: 0,
                        });
                    let view = DiffView::new(self, ws, cwd.clone(), file);
                    let root = view.root.clone().upcast();
                    self.diffs.borrow_mut().insert(key, view);
                    root
                }
            };
            self.bodies.borrow_mut().insert(key, Body { widget, term });
        }
    }

    fn bodies_of(&self, ws: WorkspaceId) -> HashMap<TabId, gtk::Widget> {
        self.bodies
            .borrow()
            .iter()
            .filter(|((w, _), _)| *w == ws)
            .map(|((_, t), b)| (*t, b.widget.clone()))
            .collect()
    }

    pub(crate) fn restyle_term(&self, view: &TermView) {
        let (family, size) = {
            let s = self.settings.borrow();
            (self.mono(), s.terminal.size)
        };
        view.restyle(&family, size, crate::theme::dark());
    }

    fn tab_full_path(
        &self,
        model: &Model,
        ws: WorkspaceId,
        tab: &crate::model::Tab,
    ) -> Option<String> {
        let rec = model.rec(ws)?;
        match &tab.kind {
            TabKind::Editor { path } => Some(path.display().to_string()),
            TabKind::Diff { path } => Some(rec.root.join(path).display().to_string()),
            TabKind::Web { uri } => uri.clone(),
            TabKind::Terminal => self
                .term_view(ws, tab.id)
                .map(|v| v.live_cwd().display().to_string()),
        }
    }

    pub(crate) fn paint_all(self: &Rc<Self>) {
        let model = self.model.borrow();
        self.sidebar.paint(&model, &self.git);
        let notes = self.build_notes();
        if let Some(ws) = model.active() {
            if let Some(space) = model.spaces.get(&ws) {
                let slots = self.slots.borrow();
                if let (Some(root), Some(slot)) = (space.content.root.as_ref(), slots.get(&ws)) {
                    root.for_each_leaf(&mut |leaf| {
                        let Some(pane) = slot.panes.get(&leaf.id) else {
                            return;
                        };
                        for (index, tab) in leaf.tabs.iter().enumerate() {
                            let dot = model.tab_dot(ws, tab.id);
                            let path = self.tab_full_path(&model, ws, tab);
                            let dot = if index == leaf.active { None } else { dot };
                            let older = tab.term.and_then(|id| notes.get(&id));
                            let older = older.map(String::as_str);
                            pane.paint(tab, index, dot, crate::pane::TabNotes { path, older });
                        }
                    });
                }
            }
            let (name, root) = model
                .rec(ws)
                .map(|r| (r.name.clone(), r.root.clone()))
                .unwrap_or_default();
            let open_file = model
                .spaces
                .get(&ws)
                .and_then(|s| s.content.active_tab())
                .and_then(|t| match &t.kind {
                    TabKind::Editor { path } => Some(path.clone()),
                    _ => None,
                });
            self.sidebar.files.set_root(Some(root.clone()));
            if self.sidebar.files.mark_open(open_file)
                && self.sidebar.root.is_visible()
                && self.sidebar.page() == crate::sidebar::SidebarPage::Files
            {
                self.sidebar.files.reveal_open();
            }
            self.sidebar.ai.set_root(Some(root.clone()));
            let status = self.git.status_of(ws);
            self.sidebar.git.set(
                Some(ws),
                status.as_ref(),
                self.shown_diff_in(&model, ws),
                &root,
            );
            self.title.set_title(&name);
            let label = space_label(&model, ws);
            self.title.set_subtitle(&label);
            self.win.set_title(Some(&format!("{name} — Xenon")));
        } else {
            self.sidebar.files.set_root(None);
            self.sidebar.ai.set_root(None);
            self.sidebar
                .git
                .set(None, None, None, std::path::Path::new(""));
            self.title.set_title("Xenon");
            self.title.set_subtitle("");
        }
        drop(model);
        self.refresh_save_button();
        self.sync_git_roots();
        self.pulse_level.set(-1);
        self.ensure_pulse();
    }
}

pub(crate) fn space_label(model: &crate::model::Model, ws: WorkspaceId) -> String {
    model
        .spaces
        .get(&ws)
        .and_then(|s| s.content.focused_leaf())
        .and_then(|leaf| leaf.active_tab().map(|t| t.label(leaf.active)))
        .unwrap_or_default()
}

impl App {
    pub(crate) fn toast(&self, text: &str) {
        match crate::prefs::open_dialog() {
            Some(dialog) => dialog.add_toast(adw::Toast::new(text)),
            None => self.toasts.add_toast(adw::Toast::new(text)),
        }
    }
}
