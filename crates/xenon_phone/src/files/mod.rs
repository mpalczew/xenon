mod write;

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use xenon_core::MAX_EDITOR_BYTES;
use xenon_finder::{FileIndex, IgnoreMatcher};
use xenon_git::status::ChangeKind;

use crate::Phone;
use crate::remote::{
    FileConflictReason, FileConflictWire, FileDocumentWire, FileEntryKind, FileEntryWire,
    FileGitStatus, FileListWire,
};

pub(crate) const MAX_WRITE_BODY: usize = 8 * 1024 * 1024;
const MAX_RAW_BYTES: u64 = 20 * 1024 * 1024;
const MAX_DIR_ENTRIES: usize = 2_000;
const MAX_SEARCH_ENTRIES: usize = 100;

pub(crate) enum FileError {
    BadRequest(String),
    Forbidden(String),
    NotFound(String),
    Conflict(Box<FileConflictWire>),
    TooLarge(String),
    Binary(String),
    Io(String),
}

pub(crate) struct RawFile {
    pub(crate) bytes: Vec<u8>,
    pub(crate) content_type: &'static str,
}

pub(super) struct RelPath(pub(super) String);

impl RelPath {
    pub(super) fn parse(raw: &str, allow_empty: bool) -> Result<Self, FileError> {
        if raw.is_empty() {
            return if allow_empty {
                Ok(Self(String::new()))
            } else {
                Err(FileError::BadRequest("path is required".into()))
            };
        }
        if raw.starts_with('/') || raw.contains('\0') {
            return Err(FileError::BadRequest("invalid path".into()));
        }
        for seg in raw.split('/') {
            if seg.is_empty() || seg == "." || seg == ".." {
                return Err(FileError::BadRequest("invalid path".into()));
            }
        }
        Ok(Self(raw.to_string()))
    }
}

pub(super) fn map_io(err: std::io::Error) -> FileError {
    match err.kind() {
        std::io::ErrorKind::NotFound => FileError::NotFound("not found".into()),
        std::io::ErrorKind::PermissionDenied => FileError::Forbidden("permission denied".into()),
        _ => FileError::Io(err.to_string()),
    }
}

pub(super) fn canon_workspace(workspace_id: &str) -> Result<PathBuf, FileError> {
    let (_, root) = Phone::workspace_root(workspace_id).map_err(FileError::NotFound)?;
    fs::canonicalize(&root).map_err(map_io)
}

pub(super) fn resolve_read(
    canon_root: &Path,
    raw: &str,
) -> Result<(String, PathBuf, bool), FileError> {
    if raw.starts_with('/') || raw.starts_with("~/") {
        if raw.contains('\0') {
            return Err(FileError::BadRequest("invalid path".into()));
        }
        let expanded = xenon_finder::discover::expand_user_path(raw)
            .ok_or_else(|| FileError::BadRequest("invalid path".into()))?;
        let canon = fs::canonicalize(&expanded).map_err(map_io)?;
        if let Ok(rel) = canon.strip_prefix(canon_root)
            && !rel.as_os_str().is_empty()
            && let Some(rel_str) = rel.to_str()
        {
            return Ok((rel_str.to_string(), canon, false));
        }
        return Ok((raw.to_string(), canon, true));
    }
    let rel = RelPath::parse(raw, false)?;
    let target = confine_existing(canon_root, &rel)?;
    Ok((rel.0, target, false))
}

pub(super) fn confine_existing(canon_root: &Path, rel: &RelPath) -> Result<PathBuf, FileError> {
    let joined = if rel.0.is_empty() {
        canon_root.to_path_buf()
    } else {
        canon_root.join(&rel.0)
    };
    let canon = fs::canonicalize(&joined).map_err(map_io)?;
    if !canon.starts_with(canon_root) {
        return Err(FileError::Forbidden("outside workspace".into()));
    }
    Ok(canon)
}

pub(super) fn confine_entry(canon_root: &Path, rel: &RelPath) -> Result<PathBuf, FileError> {
    let target = canon_root.join(&rel.0);
    let parent = target
        .parent()
        .ok_or_else(|| FileError::BadRequest("invalid path".into()))?;
    let canon_parent = fs::canonicalize(parent).map_err(map_io)?;
    if !canon_parent.starts_with(canon_root) {
        return Err(FileError::Forbidden("outside workspace".into()));
    }
    let name = target
        .file_name()
        .ok_or_else(|| FileError::BadRequest("invalid path".into()))?;
    let entry = canon_parent.join(name);
    fs::symlink_metadata(&entry).map_err(map_io)?;
    Ok(entry)
}

pub(super) fn confine_write_target(
    canon_root: &Path,
    rel: &RelPath,
    create_parents: bool,
) -> Result<PathBuf, FileError> {
    let target = canon_root.join(&rel.0);
    let parent = target
        .parent()
        .ok_or_else(|| FileError::BadRequest("invalid path".into()))?;
    if create_parents {
        let mut cursor = canon_root.to_path_buf();
        if let Some(rel_parent) = Path::new(&rel.0).parent() {
            for comp in rel_parent.components() {
                cursor.push(comp);
                if cursor.exists() {
                    let canon = fs::canonicalize(&cursor).map_err(map_io)?;
                    if !canon.starts_with(canon_root) {
                        return Err(FileError::Forbidden("outside workspace".into()));
                    }
                } else {
                    fs::create_dir(&cursor).map_err(map_io)?;
                }
            }
        }
    }
    let canon_parent = fs::canonicalize(parent).map_err(map_io)?;
    if !canon_parent.starts_with(canon_root) {
        return Err(FileError::Forbidden("outside workspace".into()));
    }
    if let Ok(meta) = fs::symlink_metadata(&target)
        && meta.file_type().is_symlink()
    {
        let resolved = fs::canonicalize(&target).map_err(map_io)?;
        if !resolved.starts_with(canon_root) {
            return Err(FileError::Forbidden("outside workspace".into()));
        }
        return Ok(resolved);
    }
    let name = target
        .file_name()
        .ok_or_else(|| FileError::BadRequest("invalid path".into()))?;
    Ok(canon_parent.join(name))
}

pub(super) fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut out = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

pub(super) fn modified_ms(meta: &fs::Metadata) -> Option<u64> {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as u64)
}

fn content_type_for(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
        .as_str()
    {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "pdf" => "application/pdf",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        _ => "application/octet-stream",
    }
}

const GIT_CACHE_TTL: Duration = Duration::from_secs(2);

#[derive(Default)]
struct GitCacheEntry {
    generation: u64,
    refreshed_at: Option<Instant>,
    index_mtime: Option<SystemTime>,
    map: HashMap<String, FileGitStatus>,
}

type GitCache = HashMap<PathBuf, GitCacheEntry>;

fn git_cache() -> &'static Mutex<GitCache> {
    static CACHE: OnceLock<Mutex<GitCache>> = OnceLock::new();
    CACHE.get_or_init(Mutex::default)
}

pub(super) fn invalidate_git_cache(canon_root: &Path) {
    let mut cache = git_cache().lock().unwrap_or_else(|e| e.into_inner());
    let entry = cache.entry(canon_root.to_path_buf()).or_default();
    entry.generation = entry.generation.wrapping_add(1);
    entry.refreshed_at = None;
}

fn git_index_mtime(canon_root: &Path) -> Option<SystemTime> {
    fs::metadata(canon_root.join(".git/index"))
        .ok()
        .and_then(|m| m.modified().ok())
}

fn git_status_map(canon_root: &Path) -> HashMap<String, FileGitStatus> {
    let now = Instant::now();
    let index_mtime = git_index_mtime(canon_root);
    let start_gen = {
        let mut cache = git_cache().lock().unwrap_or_else(|e| e.into_inner());
        let entry = cache.entry(canon_root.to_path_buf()).or_default();
        if let Some(at) = entry.refreshed_at
            && now.duration_since(at) < GIT_CACHE_TTL
            && entry.index_mtime == index_mtime
        {
            return entry.map.clone();
        }
        entry.generation
    };
    let map: HashMap<String, FileGitStatus> = xenon_git::measure::measure(canon_root)
        .map(|status| {
            status
                .files
                .into_iter()
                .map(|f| {
                    let s = match f.kind() {
                        ChangeKind::Modified => FileGitStatus::Modified,
                        ChangeKind::Added => FileGitStatus::Added,
                        ChangeKind::Deleted => FileGitStatus::Deleted,
                        ChangeKind::Renamed => FileGitStatus::Renamed,
                        ChangeKind::Untracked => FileGitStatus::Untracked,
                        ChangeKind::Conflict => FileGitStatus::Conflict,
                    };
                    (f.path, s)
                })
                .collect()
        })
        .unwrap_or_default();
    let mut cache = git_cache().lock().unwrap_or_else(|e| e.into_inner());
    let entry = cache.entry(canon_root.to_path_buf()).or_default();
    if entry.generation == start_gen {
        entry.refreshed_at = Some(Instant::now());
        entry.index_mtime = index_mtime;
        entry.map = map.clone();
    }
    map
}

fn read_document_at(rel: &str, target: &Path) -> Result<FileDocumentWire, FileError> {
    let meta = fs::metadata(target).map_err(map_io)?;
    if !meta.is_file() {
        return Err(FileError::BadRequest(
            if meta.is_dir() {
                "path is a directory"
            } else {
                "not a regular file"
            }
            .into(),
        ));
    }
    if meta.len() > MAX_EDITOR_BYTES {
        return Err(FileError::TooLarge("file is larger than 4 MB".into()));
    }
    let bytes = fs::read(target).map_err(map_io)?;
    if bytes.len() as u64 > MAX_EDITOR_BYTES {
        return Err(FileError::TooLarge("file is larger than 4 MB".into()));
    }
    if bytes.contains(&0) {
        return Err(FileError::Binary("binary file".into()));
    }
    let content = String::from_utf8(bytes).map_err(|_| FileError::Binary("binary file".into()))?;
    let sha256 = sha256_hex(content.as_bytes());
    let name = Path::new(rel)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or(rel)
        .to_string();
    Ok(FileDocumentWire {
        path: rel.to_string(),
        name,
        bytes: content.len() as u64,
        content,
        sha256,
        modified_ms: modified_ms(&meta),
        readonly: meta.permissions().readonly(),
    })
}

pub(super) fn conflict(
    reason: FileConflictReason,
    msg: &str,
    rel: &str,
    target: &Path,
) -> FileError {
    let current = if matches!(reason, FileConflictReason::DeletedOnDisk) {
        None
    } else {
        read_document_at(rel, target).ok()
    };
    FileError::Conflict(Box::new(FileConflictWire {
        error: msg.to_string(),
        reason,
        current,
    }))
}

impl Phone {
    pub(crate) fn list_files(
        &self,
        workspace_id: &str,
        rel_dir: &str,
        include_hidden: bool,
    ) -> Result<FileListWire, FileError> {
        let canon_root = canon_workspace(workspace_id)?;
        let rel = RelPath::parse(rel_dir, true)?;
        let dir = confine_existing(&canon_root, &rel)?;
        if !dir.is_dir() {
            return Err(FileError::BadRequest("not a directory".into()));
        }
        let matcher = IgnoreMatcher::new(&canon_root);
        let git_map = git_status_map(&canon_root);
        let mut entries = Vec::new();
        for item in fs::read_dir(&dir).map_err(map_io)? {
            let Ok(item) = item else { continue };
            let name = item.file_name().to_string_lossy().into_owned();
            let path = item.path();
            let Ok(resolved) = fs::canonicalize(&path) else {
                continue;
            };
            if !resolved.starts_with(&canon_root) {
                continue;
            }
            let Ok(meta) = fs::metadata(&resolved) else {
                continue;
            };
            let is_dir = meta.is_dir();
            if !is_dir && !meta.is_file() {
                continue;
            }
            let hidden = name.starts_with('.') || matcher.is_ignored(&path, is_dir);
            if !include_hidden && hidden {
                continue;
            }
            let entry_rel = if rel.0.is_empty() {
                name.clone()
            } else {
                format!("{}/{name}", rel.0)
            };
            entries.push(FileEntryWire {
                git_status: git_map.get(&entry_rel).copied(),
                path: entry_rel,
                name,
                kind: if is_dir {
                    FileEntryKind::Directory
                } else {
                    FileEntryKind::File
                },
                bytes: (!is_dir).then_some(meta.len()),
                hidden,
            });
        }
        entries.sort_by(|a, b| {
            let ka = matches!(a.kind, FileEntryKind::File);
            let kb = matches!(b.kind, FileEntryKind::File);
            ka.cmp(&kb)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });
        let truncated = entries.len() > MAX_DIR_ENTRIES;
        entries.truncate(MAX_DIR_ENTRIES);
        Ok(FileListWire {
            dir: rel.0,
            entries,
            truncated,
        })
    }

    pub(crate) fn search_files(
        &self,
        workspace_id: &str,
        query: &str,
        include_hidden: bool,
    ) -> Result<FileListWire, FileError> {
        let canon_root = canon_workspace(workspace_id)?;
        let index = FileIndex::build(&canon_root);
        let git_map = git_status_map(&canon_root);
        let mut entries = Vec::new();
        for m in index.query(query, &[]) {
            let rel = m.path.to_string_lossy().into_owned();
            let name = m
                .path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or(&rel)
                .to_string();
            let hidden = m
                .path
                .components()
                .any(|c| c.as_os_str().to_string_lossy().starts_with('.'));
            if !include_hidden && hidden {
                continue;
            }
            entries.push(FileEntryWire {
                git_status: git_map.get(&rel).copied(),
                path: rel,
                name,
                kind: if m.is_dir {
                    FileEntryKind::Directory
                } else {
                    FileEntryKind::File
                },
                bytes: None,
                hidden,
            });
            if entries.len() >= MAX_SEARCH_ENTRIES {
                break;
            }
        }
        Ok(FileListWire {
            dir: String::new(),
            entries,
            truncated: false,
        })
    }

    pub(crate) fn read_file(
        &self,
        workspace_id: &str,
        rel_path: &str,
    ) -> Result<FileDocumentWire, FileError> {
        let canon_root = canon_workspace(workspace_id)?;
        let (display, target, external) = resolve_read(&canon_root, rel_path)?;
        let mut doc = read_document_at(&display, &target)?;
        if external {
            doc.readonly = true;
        }
        Ok(doc)
    }

    pub(crate) fn read_raw_file(
        &self,
        workspace_id: &str,
        rel_path: &str,
    ) -> Result<RawFile, FileError> {
        let canon_root = canon_workspace(workspace_id)?;
        let (_, target, _) = resolve_read(&canon_root, rel_path)?;
        let meta = fs::metadata(&target).map_err(map_io)?;
        if !meta.is_file() {
            return Err(FileError::BadRequest("not a regular file".into()));
        }
        if meta.len() > MAX_RAW_BYTES {
            return Err(FileError::TooLarge("file is larger than 20 MB".into()));
        }
        let bytes = fs::read(&target).map_err(map_io)?;
        Ok(RawFile {
            bytes,
            content_type: content_type_for(&target),
        })
    }
}
