//! Deleted files stay in a hidden folder of the same disk for a while and can be recovered.
use crate::{
    db,
    error::{ApiResult, AppError},
    file_manager::{self as fm, TRASH_DIR},
    scanner,
    state::AppState,
};
use serde_json::Value;
use std::{
    ffi::OsStr,
    fs, io,
    path::{Path, PathBuf},
    sync::atomic::AtomicBool,
};
use uuid::Uuid;

pub const DAYS: i32 = 30;

/// What the user has done with each file, by its path below `$1`.
const KEPT: &str = "SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'path', substr(f.path, length($1) + 1), 'library', f.library_id, 'rotation', f.rotation, 'added_at', f.added_at,
        'favorite', p.favorite, 'corrected_at', p.corrected_at,
        'albums', (SELECT jsonb_agg(jsonb_build_object('id', album_id, 'at', added_at)) FROM photo_album_items WHERE file_id = f.id),
        'playlists', (SELECT jsonb_agg(jsonb_build_object('id', playlist_id, 'position', position)) FROM playlist_items WHERE file_id = f.id),
        'plays', (SELECT jsonb_agg(played_at) FROM plays WHERE file_id = f.id),
        'progress', (SELECT jsonb_build_object('position', position_ms, 'watched', watched, 'at', updated_at)
            FROM playback_progress WHERE file_id = f.id),
        'watchlist_at', (SELECT max(t.watchlist_at) FROM title_files x JOIN titles t ON t.id = x.title_id WHERE x.file_id = f.id)
     )), '[]') FROM files f LEFT JOIN photos p ON p.file_id = f.id WHERE f.path = $1 OR f.path LIKE $2";

/// Puts it back on the files that were indexed again below `$2`.
const RESTORE: [&str; 7] = [
    "UPDATE files f SET added_at = k.added_at FROM k WHERE f.id = k.id",
    "UPDATE photos p SET favorite = k.favorite, corrected_at = COALESCE(k.corrected_at, p.corrected_at)
     FROM k WHERE p.file_id = k.id AND k.favorite IS NOT NULL",
    "INSERT INTO photo_album_items (album_id, file_id, added_at)
     SELECT a.id, p.file_id, x.at FROM k CROSS JOIN jsonb_to_recordset(k.albums) AS x(id bigint, at timestamptz)
     JOIN photo_albums a ON a.id = x.id JOIN photos p ON p.file_id = k.id ON CONFLICT DO NOTHING",
    "INSERT INTO playlist_items (playlist_id, file_id, position)
     SELECT l.id, t.file_id, x.position FROM k CROSS JOIN jsonb_to_recordset(k.playlists) AS x(id bigint, position int)
     JOIN playlists l ON l.id = x.id JOIN tracks t ON t.file_id = k.id",
    "INSERT INTO plays (file_id, played_at)
     SELECT t.file_id, x.at::timestamptz FROM k CROSS JOIN jsonb_array_elements_text(k.plays) AS x(at)
     JOIN tracks t ON t.file_id = k.id ON CONFLICT DO NOTHING",
    "INSERT INTO playback_progress (file_id, position_ms, watched, updated_at)
     SELECT k.id, (k.progress->>'position')::bigint, (k.progress->>'watched')::boolean, (k.progress->>'at')::timestamptz
     FROM k WHERE k.progress IS NOT NULL ON CONFLICT DO NOTHING",
    "UPDATE titles t SET watchlist_at = COALESCE(t.watchlist_at, k.watchlist_at)
     FROM k JOIN title_files x ON x.file_id = k.id WHERE t.id = x.title_id AND k.watchlist_at IS NOT NULL",
];

/// Folder where something at `path` can be kept: that of its root, which usually is on the
/// same disk, or the first one below it that can be written.
fn folder(app: &AppState, path: &Path) -> io::Result<PathBuf> {
    let root = app
        .roots
        .list()
        .iter()
        .find(|r| path.starts_with(r))
        .ok_or_else(|| io::Error::other("outside the media folders"))?;
    let parent = path.parent().unwrap_or(root);
    let mut candidates: Vec<&Path> = parent
        .ancestors()
        .take_while(|p| p.starts_with(root))
        .collect();
    candidates.reverse();
    let mut result = Err(io::ErrorKind::NotFound.into());
    for dir in candidates {
        let trash = dir.join(TRASH_DIR);
        result = match fs::create_dir(&trash) {
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => Ok(()),
            r => r,
        }
        .and_then(|()| {
            // A link here would take the files somewhere else.
            if fs::symlink_metadata(&trash)?.is_dir() {
                Ok(trash.join(Uuid::new_v4().to_string()))
            } else {
                Err(io::Error::other("the trash isn't a folder"))
            }
        })
        .and_then(|own| fs::create_dir(&own).map(|()| own));
        if result.is_ok() {
            break;
        }
    }
    result
}

fn measure(path: &Path) -> io::Result<(bool, i64, i64)> {
    let meta = fs::symlink_metadata(path)?;
    if !meta.is_dir() {
        return Ok((false, meta.len() as i64, 1));
    }
    let (mut size, mut files) = (0, 0);
    for e in walkdir::WalkDir::new(path).into_iter().flatten() {
        if e.file_type().is_file() {
            files += 1;
            size += e.metadata().map_or(0, |m| m.len() as i64);
        }
    }
    Ok((true, size, files))
}

/// Moves a file or folder, already checked to be inside the media folders, to the trash.
/// The caller updates the index afterwards.
pub async fn discard(app: &AppState, path: &Path) -> io::Result<()> {
    let text = path
        .to_str()
        .ok_or_else(|| io::Error::other("unsupported name"))?
        .to_string();
    let name = path.file_name().unwrap_or_default().to_os_string();
    let (from, state) = (path.to_path_buf(), app.clone());
    let ((is_dir, size, files), own) = tokio::task::spawn_blocking(move || {
        Ok::<_, io::Error>((measure(&from)?, folder(&state, &from)?))
    })
    .await??;
    let stored = own.join(name);
    let id = Uuid::new_v4();
    let saved = async {
        // Read before the file goes away: the watcher removes it from the index at once.
        let kept: Value = sqlx::query_scalar(KEPT)
            .bind(&text)
            .bind(format!("{}/%", db::like_escape(&text)))
            .fetch_one(&app.db)
            .await?;
        // Written first, so that nothing can end up in the folder without being known.
        sqlx::query(
            "INSERT INTO trash (id, path, stored, is_dir, size, files, kept) VALUES ($1,$2,$3,$4,$5,$6,$7)",
        )
        .bind(id)
        .bind(&text)
        .bind(stored.to_str())
        .bind(is_dir)
        .bind(size)
        .bind(files)
        .bind(kept)
        .execute(&app.db)
        .await?;
        if is_dir {
            // It may contain a trash of its own.
            db::move_trash(&app.db, &text, &stored.to_string_lossy()).await?;
        }
        Ok(())
    };
    let saved: sqlx::Result<()> = saved.await;
    let moved = match saved {
        Ok(()) => {
            let (from, to) = (path.to_path_buf(), stored.clone());
            tokio::task::spawn_blocking(move || {
                fm::relocate(&from, &to, &AtomicBool::new(false), &mut |_| ())
            })
            .await?
        }
        Err(e) => Err(io::Error::other(e)),
    };
    if let Err(e) = moved {
        let _ = fs::remove_dir(&own);
        let _ = sqlx::query("DELETE FROM trash WHERE id = $1")
            .bind(id)
            .execute(&app.db)
            .await;
        if is_dir {
            let _ = db::move_trash(&app.db, &stored.to_string_lossy(), &text).await;
        }
        return Err(e);
    }
    Ok(())
}

/// The stored file, provided that it is where the server puts them.
fn stored(app: &AppState, raw: &str) -> ApiResult<PathBuf> {
    let path = PathBuf::from(raw);
    let own = path.parent().and_then(Path::parent);
    let inside = app.roots.list().iter().any(|r| path.starts_with(r))
        && own.and_then(Path::file_name) == Some(OsStr::new(TRASH_DIR));
    if !inside {
        return Err(AppError::Conflict(
            "The disk it was on isn't available".into(),
        ));
    }
    fs::symlink_metadata(&path)?;
    Ok(path)
}

/// `Photo.jpg`, or `Photo (2).jpg` if something else took its place.
fn free_name(path: &Path) -> PathBuf {
    let (stem, ext) = (
        path.file_stem().unwrap_or_default().to_string_lossy(),
        path.extension()
            .map(|e| format!(".{}", e.to_string_lossy()))
            .unwrap_or_default(),
    );
    std::iter::once(path.to_path_buf())
        .chain((2..).map(|n| path.with_file_name(format!("{stem} ({n}){ext}"))))
        .find(|p| fs::symlink_metadata(p).is_err())
        .unwrap_or_else(|| path.to_path_buf())
}

/// Puts one item back. Returns where it is now; [`reindex`] must be called with it.
pub async fn restore(app: &AppState, id: Uuid) -> ApiResult<(Uuid, PathBuf)> {
    let (path, raw): (String, String) =
        sqlx::query_as("SELECT path, stored FROM trash WHERE id = $1")
            .bind(id)
            .fetch_one(&app.db)
            .await?;
    let state = app.clone();
    let from = raw.clone();
    let to = tokio::task::spawn_blocking(move || -> ApiResult<PathBuf> {
        let from = stored(&state, &from)?;
        let to = PathBuf::from(&path);
        let (Some(dir), Some(root)) = (
            to.parent(),
            state.roots.list().iter().find(|r| to.starts_with(r)),
        ) else {
            return Err(AppError::Conflict(
                "Its folder is no longer available".into(),
            ));
        };
        // Its folder may have been deleted or renamed since then.
        let nested = dir.strip_prefix(root).unwrap_or(dir).join("x");
        let to = if dir == root {
            to
        } else {
            state
                .roots
                .prepare_nested(&root.to_string_lossy(), &nested.to_string_lossy())?
                .with_file_name(to.file_name().unwrap_or_default())
        };
        let to = free_name(&to);
        fm::relocate(&from, &to, &AtomicBool::new(false), &mut |_| ())?;
        let _ = fs::remove_dir(from.parent().unwrap_or(&from));
        Ok(to)
    })
    .await??;
    db::move_trash(&app.db, &raw, &to.to_string_lossy()).await?;
    Ok((id, to))
}

/// Indexes what was restored and gives it back its albums, favourites, progress...
pub async fn reindex(app: &AppState, restored: Vec<(Uuid, PathBuf)>) -> ApiResult<()> {
    scanner::refresh_paths(app, restored.iter().map(|r| r.1.clone()).collect()).await?;
    for (id, path) in restored {
        let base = path.to_string_lossy();
        const K: &str = "WITH k AS (SELECT f.id, x.* FROM trash t
            CROSS JOIN jsonb_to_recordset(t.kept) AS x(path text, library bigint, rotation smallint, added_at timestamptz,
                favorite boolean, corrected_at timestamp, albums jsonb, playlists jsonb, plays jsonb, progress jsonb, watchlist_at timestamptz)
            JOIN files f ON f.path = $2 || x.path AND f.library_id = x.library WHERE t.id = $1)";
        let turned: Vec<(i64, i16)> = sqlx::query_as(&format!(
            "{K} SELECT id, rotation FROM k WHERE rotation <> 0"
        ))
        .bind(id)
        .bind(&*base)
        .fetch_all(&app.db)
        .await?;
        for (file, degrees) in turned {
            scanner::rotate(app, file, degrees).await?;
        }
        let mut tx = app.db.begin().await?;
        for sql in RESTORE {
            sqlx::query(&format!("{K} {sql}"))
                .bind(id)
                .bind(&*base)
                .execute(&mut *tx)
                .await?;
        }
        sqlx::query("DELETE FROM trash WHERE id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
    }
    app.invalidate();
    app.events
        .send(crate::events::Event::LibraryChanged { library_id: 0 });
    Ok(())
}

/// Deletes one item for good.
pub async fn erase(app: &AppState, id: Uuid) -> ApiResult<()> {
    let raw: String = sqlx::query_scalar("SELECT stored FROM trash WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let state = app.clone();
    tokio::task::spawn_blocking(move || {
        let path = match stored(&state, &raw) {
            // Somebody deleted it by other means.
            Err(AppError::NotFound) => return Ok(()),
            r => r?,
        };
        fm::delete(&path)?;
        let _ = fs::remove_dir(path.parent().unwrap_or(&path));
        ApiResult::Ok(())
    })
    .await??;
    sqlx::query("DELETE FROM trash WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?;
    Ok(())
}

/// Deletes for good what has been in the trash for too long.
pub async fn purge(app: &AppState) -> sqlx::Result<()> {
    let old: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM trash WHERE deleted_at < now() - make_interval(days => $1)",
    )
    .bind(DAYS)
    .fetch_all(&app.db)
    .await?;
    for id in old {
        if let Err(e) = erase(app, id).await {
            tracing::warn!("emptying the trash: {}", e.message());
        }
    }
    Ok(())
}
