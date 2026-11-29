use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::Path;

use uuid::Uuid;
use xenon_core::MAX_EDITOR_BYTES;

use super::{
    FileError, RelPath, canon_workspace, confine_entry, confine_write_target, conflict,
    invalidate_git_cache, map_io, modified_ms, sha256_hex,
};
use crate::Phone;
use crate::remote::{
    FileConflictReason, FileOpRequest, WriteFileRequest, WriteFileResponse, WritePrecondition,
};

impl Phone {
    pub(crate) fn write_file(
        &self,
        workspace_id: &str,
        req: WriteFileRequest,
    ) -> Result<WriteFileResponse, FileError> {
        if req.content.len() as u64 > MAX_EDITOR_BYTES {
            return Err(FileError::TooLarge("file is larger than 4 MB".into()));
        }
        let canon_root = canon_workspace(workspace_id)?;
        let rel = RelPath::parse(&req.path, false)?;
        let create_parents = matches!(req.precondition, WritePrecondition::CreateNew);
        let target = confine_write_target(&canon_root, &rel, create_parents)?;
        let existing_perms = check_precondition(&req.precondition, &rel.0, &target)?;

        let parent = target
            .parent()
            .ok_or_else(|| FileError::BadRequest("invalid path".into()))?;
        let tmp = parent.join(format!(".xenon-tmp-{}", Uuid::new_v4()));
        let write_result = (|| -> std::io::Result<()> {
            let mut f = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
            f.write_all(req.content.as_bytes())?;
            f.sync_all()?;
            if let Some(perms) = existing_perms {
                let _ = fs::set_permissions(&tmp, perms);
            }
            if matches!(req.precondition, WritePrecondition::CreateNew) {
                fs::hard_link(&tmp, &target)?;
                let _ = fs::remove_file(&tmp);
            } else {
                fs::rename(&tmp, &target)?;
            }
            Ok(())
        })();
        if let Err(err) = write_result {
            let _ = fs::remove_file(&tmp);
            if matches!(req.precondition, WritePrecondition::CreateNew)
                && err.kind() == std::io::ErrorKind::AlreadyExists
            {
                return Err(conflict(
                    FileConflictReason::AlreadyExists,
                    "file already exists",
                    &rel.0,
                    &target,
                ));
            }
            return Err(map_io(err));
        }

        invalidate_git_cache(&canon_root);
        let meta = fs::metadata(&target).ok();
        Ok(WriteFileResponse {
            path: rel.0,
            sha256: sha256_hex(req.content.as_bytes()),
            bytes: req.content.len() as u64,
            modified_ms: meta.as_ref().and_then(modified_ms),
        })
    }

    pub(crate) fn file_op(&self, workspace_id: &str, op: FileOpRequest) -> Result<(), FileError> {
        let canon_root = canon_workspace(workspace_id)?;
        let res = match op {
            FileOpRequest::Mkdir { path } => {
                let rel = RelPath::parse(&path, false)?;
                let target = confine_write_target(&canon_root, &rel, true)?;
                fs::create_dir(&target).map_err(map_io)
            }
            FileOpRequest::Rename { from, to } => {
                let from_rel = RelPath::parse(&from, false)?;
                let to_rel = RelPath::parse(&to, false)?;
                let src = confine_entry(&canon_root, &from_rel)?;
                let dst = confine_write_target(&canon_root, &to_rel, true)?;
                if fs::symlink_metadata(&dst).is_ok() {
                    return Err(FileError::BadRequest("destination already exists".into()));
                }
                fs::rename(&src, &dst).map_err(map_io)
            }
            FileOpRequest::Delete { path } => {
                let rel = RelPath::parse(&path, false)?;
                let target = confine_entry(&canon_root, &rel)?;
                if target == canon_root {
                    return Err(FileError::Forbidden("cannot delete workspace root".into()));
                }
                let meta = fs::symlink_metadata(&target).map_err(map_io)?;
                if meta.is_dir() {
                    fs::remove_dir_all(&target).map_err(map_io)
                } else {
                    fs::remove_file(&target).map_err(map_io)
                }
            }
        };
        if res.is_ok() {
            invalidate_git_cache(&canon_root);
        }
        res
    }
}

fn check_precondition(
    precondition: &WritePrecondition,
    rel: &str,
    target: &Path,
) -> Result<Option<fs::Permissions>, FileError> {
    match fs::metadata(target) {
        Ok(meta) => {
            if meta.is_dir() {
                return Err(FileError::BadRequest("path is a directory".into()));
            }
            match precondition {
                WritePrecondition::CreateNew => Err(conflict(
                    FileConflictReason::AlreadyExists,
                    "file already exists",
                    rel,
                    target,
                )),
                WritePrecondition::Match { sha256 } => {
                    let disk_bytes = fs::read(target).map_err(map_io)?;
                    if sha256_hex(&disk_bytes) != *sha256 {
                        return Err(conflict(
                            FileConflictReason::ModifiedOnDisk,
                            "file changed on disk",
                            rel,
                            target,
                        ));
                    }
                    Ok(Some(meta.permissions()))
                }
                WritePrecondition::Force => Ok(Some(meta.permissions())),
            }
        }
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            if matches!(precondition, WritePrecondition::Match { .. }) {
                return Err(conflict(
                    FileConflictReason::DeletedOnDisk,
                    "file was deleted on disk",
                    rel,
                    target,
                ));
            }
            Ok(None)
        }
        Err(err) => Err(map_io(err)),
    }
}
