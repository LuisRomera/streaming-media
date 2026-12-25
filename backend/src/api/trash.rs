//! Deleted files: list, recover and delete for good.
use super::{as_json, JsonResult};
use crate::{
    error::AppError,
    state::AppState,
    trash::{self, DAYS},
};
use axum::{extract::State, Json};
use serde::Deserialize;
use serde_json::{json, Value};
use std::path::Path;
use uuid::Uuid;

pub async fn list(State(app): State<AppState>) -> JsonResult {
    let items: Vec<Value> = sqlx::query_scalar(&as_json(
        "SELECT id, path, regexp_replace(path, '^.*/', '') AS name, regexp_replace(path, '/[^/]*$', '') AS dir,
            is_dir, size, files, deleted_at, deleted_at + make_interval(days => $1) AS expires_at, stored
         FROM trash ORDER BY deleted_at DESC, path LIMIT 5000",
    ))
    .bind(DAYS)
    .fetch_all(&app.db)
    .await?;
    let items = tokio::task::spawn_blocking(move || {
        items
            .into_iter()
            .filter_map(|mut item| {
                let stored = item.as_object_mut()?.remove("stored")?;
                // Being restored right now, or on a disk that isn't there.
                std::fs::symlink_metadata(stored.as_str()?).ok()?;
                let name = item["name"].as_str().unwrap_or_default();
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
    let paths: Vec<_> = restored.iter().map(|r| r.1.clone()).collect();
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
