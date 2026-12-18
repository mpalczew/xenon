use std::fs;
use std::path::Path;

use crate::Phone;

use super::{FileError, RawFile, canon_workspace, map_io, resolve_read};

const MAX_RAW_BYTES: u64 = 20 * 1024 * 1024;

pub(super) fn content_type_for(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
        .as_str()
    {
        "html" | "htm" => "text/html; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "js" | "mjs" => "text/javascript; charset=utf-8",
        "json" => "application/json; charset=utf-8",
        "txt" | "md" => "text/plain; charset=utf-8",
        "xml" => "application/xml; charset=utf-8",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "ico" => "image/x-icon",
        "woff" => "font/woff",
        "woff2" => "font/woff2",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        "pdf" => "application/pdf",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        _ => "application/octet-stream",
    }
}

impl Phone {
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

    pub(crate) fn workspace_icon(&self, workspace_id: &str) -> Result<RawFile, FileError> {
        let canon_root = canon_workspace(workspace_id)?;
        let path = xenon_store::resolve_project_icon(&canon_root)
            .ok_or_else(|| FileError::NotFound("no workspace icon".into()))?;
        let canon_path = fs::canonicalize(&path).map_err(map_io)?;
        if !canon_path.starts_with(&canon_root) {
            return Err(FileError::NotFound("icon outside workspace".into()));
        }
        let meta = fs::metadata(&canon_path).map_err(map_io)?;
        if !meta.is_file() || meta.len() > 2 * 1024 * 1024 {
            return Err(FileError::NotFound("invalid workspace icon".into()));
        }
        let bytes = fs::read(&canon_path).map_err(map_io)?;
        Ok(RawFile {
            bytes,
            content_type: content_type_for(&canon_path),
        })
    }
}
