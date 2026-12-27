//! Photos and videos stored more than once with exactly the same content.
use super::JsonResult;
use crate::{
    db,
    error::{ApiResult, AppError},
    scanner,
    state::AppState,
    trash,
};
use anyhow::Result;
use axum::{extract::State, Json};
use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{self, Read},
    path::{Path, PathBuf},
    sync::PoisonError,
};

/// Files of which there may be a copy, because another one has the same size. A file that
/// belongs to two libraries is still one file.
const CANDIDATES: &str = "FROM files f JOIN photos p ON p.file_id = f.id
    WHERE f.content_hash IS NULL AND f.size > 0 AND p.still_id IS NULL AND EXISTS (
        SELECT 1 FROM files o JOIN photos q ON q.file_id = o.id WHERE q.still_id IS NULL AND o.size = f.size AND o.path <> f.path)";

/// Compares what is new since the last time, in the background.
pub async fn scan(State(app): State<AppState>) -> JsonResult {
    let files: Vec<(i64, String, i64, DateTime<Utc>)> = sqlx::query_as(&format!(
        "SELECT f.id, f.path, f.size, f.mtime {CANDIDATES} ORDER BY f.id"
    ))
    .fetch_all(&app.db)
    .await?;
    let start = {
        let mut running = app.hashing.lock().unwrap_or_else(PoisonError::into_inner);
        let start = running.is_none() && !files.is_empty();
        if start {
            *running = Some((0, files.len()));
        }
        start
    };
    if start {
        let app = app.clone();
        tokio::spawn(async move {
            for (id, path, size, mtime) in files {
                if let Err(e) = hash_one(&app, id, &path, size, mtime).await {
                    tracing::warn!("comparing {path}: {e:#}");
                }
                if let Some(r) = app
                    .hashing
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .as_mut()
                {
                    r.0 += 1;
                }
            }
            *app.hashing.lock().unwrap_or_else(PoisonError::into_inner) = None;
        });
    }
    list(State(app)).await
}

async fn hash_one(
    app: &AppState,
    id: i64,
    path: &str,
    size: i64,
    mtime: DateTime<Utc>,
) -> Result<()> {
    let path = app
        .roots
        .existing(path)
        .map_err(|e| anyhow::anyhow!(e.message()))?;
    let hash = tokio::task::spawn_blocking(move || -> io::Result<Vec<u8>> {
        let mut file = File::open(path)?;
        let mut hasher = Sha256::new();
        let mut buffer = vec![0; 1 << 20];
        loop {
            match file.read(&mut buffer)? {
                0 => return Ok(hasher.finalize().to_vec()),
                n => hasher.update(&buffer[..n]),
            }
        }
    })
    .await??;
    // Not if it was indexed again with other content meanwhile.
    sqlx::query("UPDATE files SET content_hash = $2 WHERE id = $1 AND size = $3 AND mtime = $4")
        .bind(id)
        .bind(hash)
        .bind(size)
        .bind(db::utc(mtime))
        .execute(&app.db)
        .await?;
    Ok(())
}

/// Groups of identical files. The first of each is the one worth keeping: what the user has
/// organised, else the one that was there first.
pub async fn list(State(app): State<AppState>) -> JsonResult {
    let running = *app.hashing.lock().unwrap_or_else(PoisonError::into_inner);
    let mut found = sqlx::query(
        "WITH files_once AS (
            SELECT f.id, f.path, f.name, f.dir, f.size, f.content_hash, f.rotation, f.added_at, f.edits IS NOT NULL AS edited,
                p.sort_at, p.is_video, p.favorite, p.corrected_at,
                (SELECT count(*) FROM photo_album_items i WHERE i.file_id = f.id) AS albums,
                EXISTS (SELECT 1 FROM photos m WHERE m.still_id = f.id) AS live,
                row_number() OVER (PARTITION BY f.path ORDER BY f.id) AS again
            FROM files f JOIN photos p ON p.file_id = f.id WHERE f.content_hash IS NOT NULL AND p.still_id IS NULL),
         sets AS MATERIALIZED (
            SELECT max(size) AS size, count(*) AS n, max(sort_at) AS newest,
                json_group_array(json_object('id', id, 'name', name, 'path', path, 'dir', dir, 'rotation', rotation,
                    'is_video', json(iif(is_video, 'true', 'false')), 'favorite', json(iif(favorite, 'true', 'false')), 'albums', albums,
                    'taken_at', CASE WHEN sort_at >= '0002-01-01' THEN sort_at END)
                    ORDER BY live DESC, favorite DESC, albums > 0 DESC, rotation <> 0 DESC, corrected_at IS NOT NULL DESC, edited DESC, added_at, id) AS files
            FROM files_once WHERE again = 1 GROUP BY content_hash HAVING count(*) > 1)
         SELECT
            (SELECT json_group_array(json_object('size', size, 'files', json(files)) ORDER BY newest DESC, files)
                FROM (SELECT * FROM sets ORDER BY newest DESC, files LIMIT 100)) AS \"groups:json\",
            (SELECT count(*) FROM sets) AS total,
            (SELECT COALESCE(sum(n - 1), 0) FROM sets) AS copies,
            (SELECT COALESCE(sum((n - 1) * size), 0) FROM sets) AS bytes",
    )
    .try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    found["running"] = running
        .map(|(done, total)| json!({ "done": done, "total": total }))
        .into();
    Ok(Json(found))
}

#[derive(Deserialize)]
pub struct Choice {
    keep: i64,
    remove: Vec<i64>,
}

#[derive(Deserialize)]
pub struct Remove {
    groups: Vec<Choice>,
}

/// Moves copies to the trash. Each one is compared with the file that stays right before, so
/// the last copy of a photo can't be lost.
pub async fn remove(State(app): State<AppState>, Json(b): Json<Remove>) -> JsonResult {
    if b.groups.iter().map(|g| g.remove.len()).sum::<usize>() > 1000 {
        return Err(AppError::bad("Too many photos in one request"));
    }
    // Two requests at once could each delete the file the other one keeps.
    let _guard = app.lock("duplicates".into()).await;
    let (mut removed, mut failed) = (0, Vec::new());
    let mut gone = Vec::new();
    for group in &b.groups {
        for &id in &group.remove {
            match remove_one(&app, group.keep, id).await {
                Ok(paths) => {
                    removed += 1;
                    let kept: Option<String> = sqlx::query_scalar(
                        "SELECT path FROM files WHERE id = $1 AND scan_status = 'pending'",
                    )
                    .bind(group.keep)
                    .fetch_optional(&app.db)
                    .await?;
                    gone.extend(kept.map(PathBuf::from));
                    gone.extend(paths);
                }
                Err(e) => failed.push(json!({ "id": id, "error": e.message() })),
            }
        }
    }
    if !gone.is_empty() {
        scanner::refresh_paths(&app, gone).await?;
        app.invalidate();
    }
    Ok(Json(json!({ "removed": removed, "failed": failed })))
}

async fn remove_one(app: &AppState, keep: i64, id: i64) -> ApiResult<Vec<PathBuf>> {
    // Not from the cache of paths: this one has to be right.
    let path = |id: i64| async move {
        let raw: String = sqlx::query_scalar(
            "SELECT f.path FROM files f JOIN photos p ON p.file_id = f.id WHERE f.id = $1",
        )
        .bind(id)
        .fetch_one(&app.db)
        .await?;
        let real = app.roots.existing(&raw)?;
        ApiResult::Ok((app.roots.entry(&raw)?, real))
    };
    let ((_, kept), (entry, copy)) = (path(keep).await?, path(id).await?);
    let same = tokio::task::spawn_blocking({
        let copy = copy.clone();
        move || identical(&kept, &copy)
    })
    .await?
    .map_err(|e| AppError::Conflict(format!("The files can't be compared: {e}")))?;
    if !same {
        return Err(AppError::Conflict(
            "It is no longer an identical copy".into(),
        ));
    }
    trash::discard(app, &entry).await.map_err(|e| {
        let name = entry.file_name().unwrap_or_default().to_string_lossy();
        AppError::Conflict(format!("{name}: {e}"))
    })?;
    // The clip of a Live Photo goes with it if the other one has its own.
    let clip: Option<String> = sqlx::query_scalar(
        "SELECT f.path FROM photos m JOIN files f ON f.id = m.file_id WHERE m.still_id = $1
         AND EXISTS (SELECT 1 FROM photos WHERE still_id = $2) LIMIT 1",
    )
    .bind(id)
    .bind(keep)
    .fetch_optional(&app.db)
    .await?;
    let mut gone = vec![entry];
    if let Some(clip) = clip.and_then(|c| app.roots.entry(&c).ok()) {
        match trash::discard(app, &clip).await {
            Ok(()) => gone.push(clip),
            Err(e) => tracing::warn!("removing {clip:?}: {e}"),
        }
    }
    // What was done with the copy now belongs to the one that stays.
    let mut tx = app.db.begin().await?;
    sqlx::query(
        "INSERT INTO photo_album_items (album_id, file_id, added_at)
         SELECT album_id, $1, added_at FROM photo_album_items WHERE file_id = $2 ON CONFLICT DO NOTHING",
    )
    .bind(keep)
    .bind(id)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "UPDATE photos AS k SET favorite = k.favorite OR c.favorite, corrected_at = COALESCE(k.corrected_at, c.corrected_at)
         FROM photos c WHERE k.file_id = $1 AND c.file_id = $2",
    )
    .bind(keep)
    .bind(id)
    .execute(&mut *tx)
    .await?;
    // Read again with them when the index is brought up to date.
    sqlx::query(
        "UPDATE files AS k SET edits = c.edits, scan_status = 'pending'
         FROM files c WHERE k.id = $1 AND c.id = $2 AND k.edits IS NULL AND c.edits IS NOT NULL",
    )
    .bind(keep)
    .bind(id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(gone)
}

/// Whether they are two files with the same bytes.
fn identical(a: &Path, b: &Path) -> io::Result<bool> {
    use std::os::unix::fs::MetadataExt;
    if a == b {
        return Ok(false);
    }
    let (mut a, mut b) = (File::open(a)?, File::open(b)?);
    let (ma, mb) = (a.metadata()?, b.metadata()?);
    // The same file reached through two folders isn't a copy; a hard link frees no space.
    if (ma.dev(), ma.ino()) == (mb.dev(), mb.ino()) || ma.len() != mb.len() || !ma.is_file() {
        return Ok(false);
    }
    let (mut x, mut y) = (vec![0; 1 << 18], vec![0; 1 << 18]);
    let mut left = ma.len();
    while left > 0 {
        let n = left.min(x.len() as u64) as usize;
        a.read_exact(&mut x[..n])?;
        b.read_exact(&mut y[..n])?;
        if x[..n] != y[..n] {
            return Ok(false);
        }
        left -= n as u64;
    }
    Ok(true)
}
