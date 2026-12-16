use std::collections::HashMap;
use std::path::{Path, PathBuf};

use xenon_core::{
    ContentLayout, PaneContent, PaneLeaf, PaneNode, PaneTab, PaneTree, Registry, SessionState,
    TabId, TabState, TermId, WorkspaceId, WorkspaceRec, terminal_tab_label,
};
use xenon_term::TermStatus;

#[derive(Clone)]
pub(crate) enum TabKind {
    Terminal,
    Diff { path: String },
    Editor { path: PathBuf },
    Web { uri: Option<String> },
}

#[derive(Clone)]
pub(crate) struct Tab {
    pub id: TabId,
    pub kind: TabKind,
    pub term: Option<TermId>,
    pub title: String,
    pub exited: Option<i32>,
    pub modified: bool,
    pub phone_device: Option<String>,
}

impl PaneTab for Tab {
    fn tab_id(&self) -> TabId {
        self.id
    }
}

impl Tab {
    pub(crate) fn new(id: TabId, kind: TabKind) -> Self {
        let title = match kind {
            TabKind::Terminal => "terminal".into(),
            _ => String::new(),
        };
        Self {
            id,
            kind,
            term: None,
            title,
            exited: None,
            modified: false,
            phone_device: None,
        }
    }

    pub(crate) fn label(&self, index: usize) -> String {
        match &self.kind {
            TabKind::Terminal => {
                let label = terminal_tab_label(&self.title, index);
                match &self.phone_device {
                    Some(device) => format!("{label} \u{b7} {device}"),
                    None => label,
                }
            }
            TabKind::Editor { path } => {
                let name = path
                    .file_name()
                    .map_or_else(|| "file".into(), |n| n.to_string_lossy().into_owned());
                if self.modified {
                    format!("{name} \u{25cf}")
                } else {
                    name
                }
            }
            TabKind::Diff { path } => path.rsplit('/').next().unwrap_or(path).to_string(),
            TabKind::Web { uri } => {
                if !self.title.is_empty() {
                    return self.title.clone();
                }
                match uri {
                    Some(uri) => host_port(uri).unwrap_or_else(|| uri.clone()),
                    None => "New Tab".into(),
                }
            }
        }
    }

    fn state(&self) -> Option<TabState> {
        match &self.kind {
            TabKind::Terminal => Some(TabState::Terminal {
                id: self.id,
                cwd: ".".into(),
                term: self.term,
            }),
            TabKind::Diff { path } => Some(TabState::Diff {
                id: self.id,
                path: path.clone(),
            }),
            TabKind::Editor { path } => Some(TabState::Editor {
                id: self.id,
                path: path.clone(),
                cursor: Default::default(),
                scroll_top: 0,
            }),
            TabKind::Web { uri } => Some(TabState::Web {
                id: self.id,
                uri: uri.clone(),
            }),
        }
    }
}

fn host_port(uri: &str) -> Option<String> {
    let parsed = gtk::glib::Uri::parse(uri, gtk::glib::UriFlags::NONE).ok()?;
    let host = parsed.host()?;
    Some(match parsed.port() {
        port if port > 0 => format!("{host}:{port}"),
        _ => host.to_string(),
    })
}

#[derive(Clone)]
pub(crate) struct ClosedTab {
    pub pane: xenon_core::PaneId,
    pub kind: TabKind,
}

pub(crate) struct Space {
    pub content: PaneContent<Tab>,
    pub saved: SessionState,
    pub live: bool,
    pub closed_tabs: Vec<ClosedTab>,
}

pub(crate) struct Model {
    pub registry: Registry,
    pub spaces: HashMap<WorkspaceId, Space>,
    pub status: HashMap<(WorkspaceId, TabId), TermStatus>,
    pub window_active: bool,
}

impl Model {
    pub(crate) fn load() -> Self {
        let registry = xenon_store::load_registry().unwrap_or_else(|error| {
            eprintln!("[xg] registry: {error}");
            Registry::default()
        });
        let spaces = registry
            .workspaces
            .iter()
            .map(|rec| {
                let saved = xenon_store::load_session(rec.id).unwrap_or_default();
                let space = Space {
                    content: PaneContent::default(),
                    saved,
                    live: false,
                    closed_tabs: Vec::new(),
                };
                (rec.id, space)
            })
            .collect();
        Self {
            registry,
            spaces,
            status: HashMap::new(),
            window_active: true,
        }
    }

    pub(crate) fn active(&self) -> Option<WorkspaceId> {
        let id = self.registry.active?.workspace;
        self.registry.workspace(id).map(|rec| rec.id)
    }

    pub(crate) fn rec(&self, id: WorkspaceId) -> Option<&WorkspaceRec> {
        self.registry.workspace(id)
    }

    pub(crate) fn materialize(&mut self, id: WorkspaceId) {
        let Some(space) = self.spaces.get_mut(&id) else {
            return;
        };
        if space.live {
            return;
        }
        space.live = true;
        let layout = &space.saved.content;
        let root = layout.root.as_ref().map(live_node);
        let mut content = PaneContent {
            root,
            focused: layout.focused,
        };
        let leaves = content.leaf_ids();
        if content.focused.is_none_or(|f| !leaves.contains(&f)) {
            content.focused = leaves.first().copied();
        }
        space.content = content;
    }

    pub(crate) fn snapshot(&self, id: WorkspaceId) -> Option<SessionState> {
        let space = self.spaces.get(&id)?;
        if !space.live {
            return Some(space.saved.clone());
        }
        let content: ContentLayout = space.content.snapshot(&|tab: &Tab| tab.state());
        Some(SessionState { content })
    }

    pub(crate) fn open_dir(&mut self, path: &Path) -> WorkspaceId {
        let root = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
        if let Some(rec) = self.registry.workspaces.iter().find(|r| r.root == root) {
            return rec.id;
        }
        let rec = match self
            .registry
            .closed_workspaces
            .iter()
            .position(|r| r.root == root)
        {
            Some(i) => self.registry.closed_workspaces.remove(i),
            None => WorkspaceRec::new(root),
        };
        let id = rec.id;
        let saved = xenon_store::load_session(id).unwrap_or_default();
        self.registry.workspaces.push(rec);
        self.spaces.insert(
            id,
            Space {
                content: PaneContent::default(),
                saved,
                live: false,
                closed_tabs: Vec::new(),
            },
        );
        id
    }

    pub(crate) fn activate(&mut self, id: WorkspaceId) -> bool {
        let Some(rec) = self.registry.workspace_mut(id) else {
            return false;
        };
        rec.touch_opened();
        self.registry.active = Some(xenon_core::Active { workspace: id });
        self.materialize(id);
        true
    }

    pub(crate) fn move_workspace(&mut self, id: WorkspaceId, before: Option<WorkspaceId>) -> bool {
        if before == Some(id) {
            return false;
        }
        let list = &mut self.registry.workspaces;
        let Some(from) = list.iter().position(|r| r.id == id) else {
            return false;
        };
        if before.is_none() && from + 1 == list.len() {
            return false;
        }
        let rec = list.remove(from);
        let to = before
            .and_then(|b| list.iter().position(|r| r.id == b))
            .unwrap_or(list.len());
        list.insert(to, rec);
        true
    }

    pub(crate) fn shift_workspace(&mut self, id: WorkspaceId, delta: isize) -> bool {
        let list = &self.registry.workspaces;
        let Some(from) = list.iter().position(|r| r.id == id) else {
            return false;
        };
        let to = from as isize + delta;
        if to < 0 || to >= list.len() as isize {
            return false;
        }
        let before = list.get(to as usize + usize::from(delta > 0)).map(|r| r.id);
        self.move_workspace(id, before)
    }

    pub(crate) fn close_workspace(&mut self, id: WorkspaceId) -> Option<WorkspaceId> {
        let index = self.registry.workspaces.iter().position(|r| r.id == id)?;
        let rec = self.registry.workspaces.remove(index);
        self.registry
            .closed_workspaces
            .retain(|r| r.root != rec.root);
        self.registry.closed_workspaces.insert(0, rec);
        self.registry.closed_workspaces.truncate(50);
        self.spaces.remove(&id);
        self.status.retain(|(ws, _), _| *ws != id);
        let next = self
            .registry
            .workspaces
            .get(index.min(self.registry.workspaces.len().saturating_sub(1)))
            .map(|r| r.id);
        self.registry.active = next.map(|workspace| xenon_core::Active { workspace });
        next
    }

    pub(crate) fn workspace_offset(&self, delta: isize) -> Option<WorkspaceId> {
        let list = &self.registry.workspaces;
        let current = self
            .active()
            .and_then(|id| list.iter().position(|r| r.id == id))?;
        let n = list.len() as isize;
        let next = (current as isize + delta).rem_euclid(n);
        list.get(next as usize).map(|r| r.id)
    }

    pub(crate) fn reopen_closed_tab(
        &mut self,
        ws: WorkspaceId,
        accept: impl Fn(&TabKind) -> bool,
    ) -> Option<TabKind> {
        let closed = {
            let space = self.spaces.get_mut(&ws)?;
            loop {
                let entry = space.closed_tabs.pop()?;
                let already_open =
                    matches!(&entry.kind, TabKind::Editor { .. } | TabKind::Diff { .. })
                        && space.content.root.as_ref().is_some_and(|root| {
                            let mut found = false;
                            root.for_each_leaf(&mut |leaf| {
                                if leaf.tabs.iter().any(|t| match (&t.kind, &entry.kind) {
                                    (TabKind::Editor { path: a }, TabKind::Editor { path: b }) => {
                                        a == b
                                    }
                                    (TabKind::Diff { path: a }, TabKind::Diff { path: b }) => {
                                        a == b
                                    }
                                    _ => false,
                                }) {
                                    found = true;
                                }
                            });
                            found
                        });
                if !already_open && accept(&entry.kind) {
                    break entry;
                }
            }
        };
        if let Some(content) = self.space_content(ws)
            && content
                .root
                .as_ref()
                .and_then(|r| r.find_leaf(closed.pane))
                .is_some()
        {
            content.focused = Some(closed.pane);
        }
        let kind = closed.kind.clone();
        let opened = match closed.kind {
            TabKind::Terminal => self.new_terminal(ws),
            TabKind::Editor { path } => self.open_editor(ws, &path),
            TabKind::Diff { path } => self.open_diff(ws, &path).map(|(id, _)| id),
            TabKind::Web { uri } => self.open_web(ws, uri),
        };
        opened.map(|_| kind)
    }
}

fn live_node(node: &PaneNode) -> PaneTree<Tab> {
    match node {
        PaneNode::Leaf(leaf) => {
            let tabs: Vec<Tab> = leaf
                .tabs
                .iter()
                .map(|state| match state {
                    TabState::Terminal { id, term, .. } => {
                        let mut tab = Tab::new(*id, TabKind::Terminal);
                        tab.term = *term;
                        tab
                    }
                    TabState::Diff { id, path } => {
                        Tab::new(*id, TabKind::Diff { path: path.clone() })
                    }
                    TabState::Editor { id, path, .. } => {
                        Tab::new(*id, TabKind::Editor { path: path.clone() })
                    }
                    TabState::Web { id, uri } => Tab::new(*id, TabKind::Web { uri: uri.clone() }),
                })
                .collect();
            let active = leaf.active.min(tabs.len().saturating_sub(1));
            PaneTree::Leaf(PaneLeaf {
                id: leaf.id,
                tabs,
                active,
                parked: leaf.parked,
            })
        }
        PaneNode::Split {
            axis,
            children,
            sizes,
        } => PaneTree::Split {
            axis: *axis,
            children: children.iter().map(live_node).collect(),
            sizes: sizes.clone(),
        },
    }
}
