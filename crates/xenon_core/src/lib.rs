mod activity;
mod agent;
mod attention;
mod clean_output;
mod content;
mod ids;
mod palette;
mod pane_content;
mod pane_find;
mod pane_moves;
mod pane_new_splits;
mod pane_split;
mod pane_tree;
mod paste;
mod route;
mod session;
mod split;
mod tab_label;
pub mod tasks;
mod workspace;

pub use activity::TerminalActivity;
pub use agent::IDLE_AFTER;
pub use attention::{AttentionReason, WorkspaceDot, workspace_dot, workspace_dot_from_tabs};
pub use clean_output::{clean_agent_output, extract_code};
pub use content::{ContentLayout, DropEdge, PaneId, PaneNode, SplitAxis, TabId, TabState};
pub use ids::{TermId, WorkspaceId};
pub use palette::terminal_palette;
pub use pane_content::{CloseOutcome, PaneContent, ParkOutcome};
pub use pane_tree::{PaneLeaf, PaneTab, PaneTree};
pub use paste::{clipboard_image_path, shell_path, terminal_paths_text};
pub use route::FileRoute;
pub use session::{Point, SessionState};

pub use tab_label::{clean_terminal_title, terminal_tab_label};
pub use tasks::{
    Action, EditorInfo, Orchestrator, Panel, ResolvedTask, Reveal, TaskSet, folder_open_hash,
};
pub use workspace::{Active, Registry, WorkspaceRec};

pub const MAX_EDITOR_BYTES: u64 = 4 * 1024 * 1024;

pub fn shorten_home(path: &str) -> String {
    match std::env::var("HOME") {
        Ok(home) if !home.is_empty() => match path.strip_prefix(&home) {
            Some(rest) if rest.is_empty() || rest.starts_with('/') => format!("~{rest}"),
            _ => path.to_string(),
        },
        _ => path.to_string(),
    }
}
