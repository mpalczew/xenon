//! Persistence for Xenon: the workspace registry and per-workspace session files,
//! stored as JSON under `data_dir()` (`~/.xenon`). Writes are atomic (temp file
//! plus rename); a corrupt file is backed up and defaults are returned so a bad
//! file never blocks startup.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde::Serialize;
use serde::de::DeserializeOwned;
use xenon_core::{Registry, SessionState, WorkspaceId};

mod ai;
mod cli;
mod icon;
mod ipc;
mod prose;
mod remote_devices;
mod services;
mod settings;
mod skill;
mod task_trust;
mod terminal;
mod web_history;
pub use ai::{AiInventory, AiItem, scan_ai};
pub use cli::parse_cli;
pub use icon::resolve_project_icon;
pub use ipc::{Handoff, IpcRequest, OpenFileSpec, bind_server, serve_forever, try_handoff_request};
pub use prose::{
    MarkdownMode, ProseFilePrefs, ProseFont, ProseMarkers, ProseSettings, prose_file_prefs,
    set_prose_file_prefs,
};
pub use remote_devices::{RemoteDevice, RemoteDevices, load_remote_devices, save_remote_devices};
pub use services::{
    DEFAULT_REMOTE_PORT, DEFAULT_SCROLLBACK_LINES, ServiceSettings, load_service_settings,
    service_settings_path, update_service_settings,
};
pub use settings::{
    AppSettings, DEFAULT_FONT_FAMILY, SidebarPage, ThemeMode, WindowGeometry, WindowState,
};
pub use skill::{SKILL_HOMES, SkillStatus, install_skill, remove_skill, skill_status};
pub use task_trust::{TaskTrust, set_task_trust, task_trust};
pub use terminal::TerminalAutoClose;
pub use web_history::{load_web_history, record_web_url, remove_web_url};

static SETTINGS_WRITE_LOCK: Mutex<()> = Mutex::new(());

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error(transparent)]
    Io(#[from] io::Error),
    #[error("{path} was corrupt; backed up to {backup}")]
    Corrupt { path: PathBuf, backup: PathBuf },
}

pub fn data_dir() -> PathBuf {
    if let Some(dir) = std::env::var_os("XENON_DATA_DIR") {
        return PathBuf::from(dir);
    }
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default();
    home.join(".xenon")
}

fn registry_path() -> PathBuf {
    data_dir().join("workspaces.json")
}

fn settings_path() -> PathBuf {
    data_dir().join("settings.json")
}

pub fn load_settings() -> Result<AppSettings, StoreError> {
    load_or_default(&settings_path())
}

/// Atomically load, mutate, and save settings while preserving fields the
/// caller does not own.
pub fn update_settings(update: impl FnOnce(&mut AppSettings)) -> Result<AppSettings, StoreError> {
    let _guard = SETTINGS_WRITE_LOCK
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let mut settings = load_settings()?;
    update(&mut settings);
    save_settings_unlocked(&settings)?;
    Ok(settings)
}

fn save_settings_unlocked(settings: &AppSettings) -> Result<(), StoreError> {
    write_atomic(&settings_path(), settings)
}

fn session_path(workspace: WorkspaceId) -> PathBuf {
    data_dir()
        .join("sessions")
        .join(format!("{workspace}.json"))
}

/// Load the registry, or a default if none exists. A corrupt file is preserved
/// as `*.corrupt` and a default is returned alongside the error's backup path.
pub fn load_registry() -> Result<Registry, StoreError> {
    load_or_default(&registry_path())
}

pub fn save_registry(registry: &Registry) -> Result<(), StoreError> {
    write_atomic(&registry_path(), registry)
}

pub fn load_session(workspace: WorkspaceId) -> Result<SessionState, StoreError> {
    let path = session_path(workspace);
    if path.exists() {
        return read_json(&path);
    }
    Err(StoreError::Io(io::Error::new(
        io::ErrorKind::NotFound,
        "session not found",
    )))
}

pub fn save_session(workspace: WorkspaceId, session: &SessionState) -> Result<(), StoreError> {
    write_atomic(&session_path(workspace), session)
}

pub(crate) fn load_or_default<T: DeserializeOwned + Default>(path: &Path) -> Result<T, StoreError> {
    if !path.exists() {
        return Ok(T::default());
    }
    match read_json(path) {
        Ok(value) => Ok(value),
        Err(StoreError::Corrupt { .. }) => Ok(T::default()),
        Err(other) => Err(other),
    }
}

fn read_json<T: DeserializeOwned>(path: &Path) -> Result<T, StoreError> {
    let contents = fs::read_to_string(path)?;
    serde_json::from_str(&contents).map_err(|_| {
        let backup = path.with_extension("corrupt");
        let _ = fs::rename(path, &backup);
        StoreError::Corrupt {
            path: path.to_path_buf(),
            backup,
        }
    })
}

fn write_atomic<T: Serialize>(path: &Path, value: &T) -> Result<(), StoreError> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let json = serde_json::to_string_pretty(value).expect("serializable state");
    let temp = path.with_extension("tmp");
    fs::write(&temp, json)?;
    fs::rename(&temp, path)?;
    Ok(())
}
