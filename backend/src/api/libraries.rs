//! Library management.
use super::{ok, JsonResult};
use crate::{
    db,
    error::{ApiResult, AppError},
    events::Event,
    scanner::{self, watcher, Mode},
    state::AppState,
};
use axum::{
    extract::{Path, State},
    Json,
};
use serde::Deserialize;
use serde_json::{json, Value};

pub async fn list(State(app): State<AppState>) -> JsonResult {
    let mut libs: Vec<Value> = sqlx::query(
        "SELECT l.id, l.name, l.kind, l.watch, l.last_scan_at,
            (SELECT json_group_array(path ORDER BY path) FROM library_folders f WHERE f.library_id = l.id) AS \"folders:json\",
            count(f.id) AS files, COALESCE(sum(f.size), 0) AS bytes,
            count(*) FILTER (WHERE f.scan_status = 'error') AS errors
         FROM libraries l LEFT JOIN files f ON f.library_id = l.id
         GROUP BY l.id ORDER BY l.name, l.id").try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    let active = app.scanner.active();
    for l in &mut libs {
        let job = active.iter().find(|j| l["id"] == j.library_id);
        l["job"] = json!(job);
    }
    Ok(Json(Value::Array(libs)))
}

fn check_folders(app: &AppState, folders: &[String]) -> ApiResult<Vec<String>> {
    if folders.is_empty() {
        return Err(AppError::bad("Choose at least one folder"));
    }
    let mut out: Vec<String> = Vec::new();
    for f in folders {
        let p = app.roots.existing_dir(f)?;
        out.push(
            p.to_str()
                .ok_or_else(|| AppError::bad("Unsupported folder name"))?
                .to_string(),
        );
    }
    out.sort();
    // Nested folders would index the same files twice.
    out.dedup_by(|b, a| std::path::Path::new(b.as_str()).starts_with(a.as_str()));
    Ok(out)
}

fn check_name(name: &str) -> ApiResult<&str> {
    let name = name.trim();
    if name.is_empty() || name.len() > 200 || name.contains('\0') {
        return Err(AppError::bad("Enter a name"));
    }
    Ok(name)
}

fn resync(app: &AppState) {
    let app = app.clone();
    tokio::spawn(async move {
        if let Err(e) = watcher::sync(&app).await {
            tracing::error!("cannot update folder watching: {e:#}");
        }
    });
}

#[derive(Deserialize)]
pub struct Create {
    name: String,
    kind: String,
    folders: Vec<String>,
    #[serde(default = "yes")]
    watch: bool,
}
fn yes() -> bool {
    true
}

pub async fn create(State(app): State<AppState>, Json(b): Json<Create>) -> JsonResult {
    if !["movies", "shows", "documentaries", "music", "photos"].contains(&b.kind.as_str()) {
        return Err(AppError::bad("Unknown library type"));
    }
    let name = check_name(&b.name)?;
    let folders = check_folders(&app, &b.folders)?;
    let mut tx = app.db.begin().await?;
    let id: i64 = sqlx::query_scalar(
        "INSERT INTO libraries (name, kind, watch) VALUES ($1,$2,$3) RETURNING id",
    )
    .bind(name)
    .bind(&b.kind)
    .bind(b.watch)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query(
        "INSERT INTO library_folders (library_id, path) SELECT $1, value FROM json_each($2)",
    )
    .bind(id)
    .bind(db::list(&folders))
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    scanner::start(&app, db::library(&app.db, id).await?, Mode::Scan)?;
    resync(&app);
    Ok(Json(json!({ "id": id })))
}

#[derive(Deserialize)]
pub struct Update {
    name: Option<String>,
    watch: Option<bool>,
    folders: Option<Vec<String>>,
}

pub async fn update(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Update>,
) -> JsonResult {
    db::library(&app.db, id).await?;
    let name = b.name.as_deref().map(check_name).transpose()?;
    let folders = b
        .folders
        .as_deref()
        .map(|f| check_folders(&app, f))
        .transpose()?;
    let mut tx = app.db.begin().await?;
    sqlx::query(
        "UPDATE libraries SET name = COALESCE($2, name), watch = COALESCE($3, watch) WHERE id = $1",
    )
    .bind(id)
    .bind(name)
    .bind(b.watch)
    .execute(&mut *tx)
    .await?;
    let mut gone: Vec<i64> = Vec::new();
    if let Some(folders) = &folders {
        sqlx::query("DELETE FROM library_folders WHERE library_id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO library_folders (library_id, path) SELECT $1, value FROM json_each($2)",
        )
        .bind(id)
        .bind(db::list(folders))
        .execute(&mut *tx)
        .await?;
        gone = sqlx::query_scalar(
            "DELETE FROM files AS f WHERE library_id = $1 AND NOT EXISTS (
                SELECT 1 FROM library_folders l WHERE l.library_id = $1 AND f.path >= l.path || '/' AND f.path < l.path || '0')
             RETURNING id",
        )
        .bind(id)
        .fetch_all(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    scanner::forget_files(&app, gone).await;
    if folders.is_some() {
        db::prune_orphans(&app.db).await?;
        // If a scan is running the user is told through its own progress.
        let _ = scanner::start(&app, db::library(&app.db, id).await?, Mode::Scan);
    }
    if folders.is_some() || b.watch.is_some() {
        resync(&app);
    }
    app.invalidate();
    Ok(ok())
}

/// Removes the library from the catalogue. Media files are never touched.
pub async fn remove(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    app.scanner.cancel(id);
    let ids: Vec<i64> = sqlx::query_scalar("DELETE FROM files WHERE library_id = $1 RETURNING id")
        .bind(id)
        .fetch_all(&app.db)
        .await?;
    let n = sqlx::query("DELETE FROM libraries WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?
        .rows_affected();
    if n == 0 {
        return Err(AppError::NotFound);
    }
    scanner::forget_files(&app, ids).await;
    db::prune_orphans(&app.db).await?;
    app.invalidate();
    app.events.send(Event::LibraryChanged { library_id: id });
    resync(&app);
    Ok(ok())
}

#[derive(Deserialize)]
pub struct Scan {
    mode: Mode,
}

pub async fn scan(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Scan>,
) -> JsonResult {
    let lib = db::library(&app.db, id).await?;
    if b.mode == Mode::Metadata
        && !matches!(lib.kind.as_str(), "music" | "photos")
        && app.tmdb().key.is_none()
    {
        return Err(AppError::bad(crate::metadata::tmdb::NOT_CONFIGURED));
    }
    scanner::start(&app, lib, b.mode)?;
    Ok(ok())
}

pub async fn cancel(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    app.scanner.cancel(id);
    Ok(ok())
}

pub async fn errors(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query(
        "SELECT path, scan_error AS error FROM files WHERE library_id = $1 AND scan_status = 'error'
         ORDER BY path LIMIT 500")
    .bind(id).try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(Value::Array(rows)))
}
