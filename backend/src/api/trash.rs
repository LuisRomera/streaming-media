//! Deleted files: list, recover and delete for good.
use super::JsonResult;
use crate::{
    db,
    error::{ApiResult, AppError},
    os, scanner,
    state::AppState,
    trash::{self, DAYS},
};
use axum::{extract::State, Json};
use chrono::{DateTime, TimeDelta, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    io::ErrorKind,
    path::{Path, PathBuf},
};
use uuid::Uuid;

pub async fn list(State(app): State<AppState>) -> JsonResult {
    let items: Vec<Value> = sqlx::query(
        "SELECT id, path, is_dir, size, files, deleted_at, stored FROM trash ORDER BY deleted_at DESC, path LIMIT 5000",
    )
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    let items = tokio::task::spawn_blocking(move || {
        items
            .into_iter()
            .filter_map(|mut item| {
                let stored = item.as_object_mut()?.remove("stored")?;
                // Being restored right now, or on a disk that isn't there.
                std::fs::symlink_metadata(stored.as_str()?).ok()?;
                let deleted: DateTime<Utc> = item["deleted_at"].as_str()?.parse().ok()?;
                item["expires_at"] = db::utc(deleted + TimeDelta::days(DAYS)).into();
                let path = item["path"].as_str()?.to_string();
                let (dir, name) = path.rsplit_once('/')?;
                item["dir"] = dir.into();
                item["name"] = name.into();
                let kind = if item["is_dir"] == true {
                    "folder"
                } else {
                    crate::file_manager::file_kind(Path::new(name))
                };
                item["kind"] = kind.into();
                Some(item)
            })
            .collect::<Vec<_>>()
    })
    .await?;
    let size: i64 = items.iter().filter_map(|i| i["size"].as_i64()).sum();
    Ok(Json(json!({ "items": items, "size": size, "days": DAYS })))
}

#[derive(Deserialize)]
pub struct Ids {
    ids: Vec<Uuid>,
}
impl Ids {
    fn get(self) -> Result<Vec<Uuid>, AppError> {
        match self.ids.len() {
            0 => Err(AppError::bad("Nothing selected")),
            1..=5000 => Ok(self.ids),
            _ => Err(AppError::bad("Too many files in one request")),
        }
    }
}

/// The files are back when this answers; what they had (albums, progress...) follows once
/// they have been indexed.
pub async fn restore(State(app): State<AppState>, Json(b): Json<Ids>) -> JsonResult {
    let _guard = app.lock("trash".into()).await;
    let (mut restored, mut failed) = (Vec::new(), Vec::new());
    for id in b.get()? {
        match trash::restore(&app, id).await {
            Ok(r) => restored.push(r),
            Err(e) => failed.push(json!({ "id": id, "error": e.message() })),
        }
    }
    let paths: Vec<_> = restored.iter().map(|r| os::text(&r.1)).collect();
    if !restored.is_empty() {
        tokio::spawn(async move {
            if let Err(e) = trash::reindex(&app, restored).await {
                tracing::error!("indexing restored files: {}", e.message());
            }
        });
    }
    Ok(Json(json!({ "restored": paths, "failed": failed })))
}

pub async fn erase(State(app): State<AppState>, Json(b): Json<Ids>) -> JsonResult {
    let _guard = app.lock("trash".into()).await;
    let (mut erased, mut failed) = (0, Vec::new());
    for id in b.get()? {
        match trash::erase(&app, id).await {
            Ok(()) => erased += 1,
            Err(e) => failed.push(json!({ "id": id, "error": e.message() })),
        }
    }
    Ok(Json(json!({ "erased": erased, "failed": failed })))
}

#[derive(Deserialize)]
pub struct Files {
    ids: Vec<i64>,
}

/// Moves photos and videos to the trash, each Live Photo with its clip. They are no longer in
/// the library when this answers.
pub async fn delete_files(State(app): State<AppState>, Json(b): Json<Files>) -> JsonResult {
    if b.ids.is_empty() {
        return Err(AppError::bad("Nothing selected"));
    }
    if b.ids.len() > 1000 {
        return Err(AppError::bad("Too many files in one request"));
    }
    let known: HashMap<i64, (String, Vec<String>)> =
        sqlx::query_as::<_, (i64, String, sqlx::types::Json<Vec<String>>)>(
            "SELECT f.id, f.path, (SELECT json_group_array(c.path) FROM photos m JOIN files c ON c.id = m.file_id WHERE m.still_id = f.id)
             FROM files f WHERE f.id IN (SELECT value FROM json_each($1))",
        )
        .bind(db::list(&b.ids))
        .fetch_all(&app.db)
        .await?
        .into_iter()
        .map(|(id, path, clips)| (id, (path, clips.0)))
        .collect();
    // A file that belongs to two libraries is still one file.
    let mut results: HashMap<&str, Result<(), String>> = HashMap::new();
    let mut gone = Vec::new();
    let (mut deleted, mut failed) = (Vec::new(), Vec::new());
    for id in &b.ids {
        // Somebody else deleted it before.
        let Some((path, clips)) = known.get(id) else {
            deleted.push(*id);
            continue;
        };
        if !results.contains_key(path.as_str()) {
            let result = discard(&app, path, &mut gone).await;
            if result.is_ok() {
                for clip in clips {
                    if let Err(e) = discard(&app, clip, &mut gone).await {
                        tracing::warn!("deleting {clip}: {}", e.message());
                    }
                }
            }
            results.insert(path, result.map_err(|e| e.message()));
        }
        match &results[path.as_str()] {
            Ok(()) => deleted.push(*id),
            Err(e) => failed.push(json!({ "id": id, "error": e })),
        }
    }
    if !gone.is_empty() {
        scanner::refresh_paths(&app, gone).await?;
        app.invalidate();
    }
    Ok(Json(json!({ "deleted": deleted, "failed": failed })))
}

pub async fn discard(app: &AppState, path: &str, gone: &mut Vec<PathBuf>) -> ApiResult<()> {
    let entry = app.roots.entry(path)?;
    trash::discard(app, &entry).await.map_err(|e| match e.kind() {
        ErrorKind::ReadOnlyFilesystem | ErrorKind::PermissionDenied => AppError::Forbidden(
            "The server can only read this folder. With Docker, set PHOTOS_MODE=rw (only photos) or MEDIA_MODE=rw (everything) in its .env file and start it again."
                .into(),
        ),
        _ => e.into(),
    })?;
    gone.push(entry);
    Ok(())
}
