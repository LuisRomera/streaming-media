//! Connection pool, migrations and shared queries.
use anyhow::{Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::{de::DeserializeOwned, Serialize};
use sqlx::{postgres::PgPoolOptions, PgPool};
use std::time::Duration;

pub static MIGRATOR: sqlx::migrate::Migrator = sqlx::migrate!("./migrations");

/// Connects (waiting for a database that is still starting) and migrates.
pub async fn connect(url: &str, max_connections: u32) -> Result<PgPool> {
    let options = PgPoolOptions::new()
        .max_connections(max_connections.max(2))
        .acquire_timeout(Duration::from_secs(15));
    let mut attempt = 0;
    let pool = loop {
        match options.clone().connect(url).await {
            Ok(p) => break p,
            Err(e @ (sqlx::Error::Io(_) | sqlx::Error::PoolTimedOut)) if attempt < 10 => {
                attempt += 1;
                tracing::warn!("database not reachable yet ({e}); retry {attempt}/10");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
            Err(e) => return Err(e).context("connecting to PostgreSQL (check DATABASE_URL)"),
        }
    };
    MIGRATOR
        .run(&pool)
        .await
        .context("running database migrations")?;
    Ok(pool)
}

#[derive(Debug, Clone, sqlx::FromRow, Serialize)]
pub struct Library {
    pub id: i64,
    pub name: String,
    pub kind: String,
    pub watch: bool,
    pub last_scan_at: Option<chrono::DateTime<chrono::Utc>>,
    pub folders: Vec<String>,
}

const LIBRARY_SQL: &str = "SELECT l.id, l.name, l.kind, l.watch, l.last_scan_at,
    ARRAY(SELECT path FROM library_folders f WHERE f.library_id = l.id ORDER BY path) AS folders
    FROM libraries l";

pub async fn libraries(db: &PgPool) -> sqlx::Result<Vec<Library>> {
    sqlx::query_as(&format!("{LIBRARY_SQL} ORDER BY l.name, l.id"))
        .fetch_all(db)
        .await
}

pub async fn library(db: &PgPool, id: i64) -> sqlx::Result<Library> {
    sqlx::query_as(&format!("{LIBRARY_SQL} WHERE l.id = $1"))
        .bind(id)
        .fetch_one(db)
        .await
}

/// Removes catalogue entries that no longer have any file.
pub async fn prune_orphans(db: &PgPool) -> sqlx::Result<()> {
    for sql in [
        "DELETE FROM episodes e WHERE NOT EXISTS (SELECT 1 FROM title_files f WHERE f.episode_id = e.id)",
        "DELETE FROM titles t WHERE NOT EXISTS (SELECT 1 FROM title_files f WHERE f.title_id = t.id)",
        "DELETE FROM seasons s WHERE NOT EXISTS (SELECT 1 FROM episodes e WHERE e.title_id = s.title_id AND e.season = s.number)",
        "DELETE FROM albums a WHERE NOT EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = a.id)",
        "DELETE FROM artists a WHERE NOT EXISTS (SELECT 1 FROM tracks t WHERE t.artist_id = a.id)
            AND NOT EXISTS (SELECT 1 FROM albums b WHERE b.artist_id = a.id)",
    ] {
        sqlx::query(sql).execute(db).await?;
    }
    Ok(())
}

/// Removes the file rows at `path` or below it; returns their ids.
pub async fn remove_path(
    db: &PgPool,
    library_id: Option<i64>,
    path: &str,
) -> sqlx::Result<Vec<i64>> {
    sqlx::query_scalar(
        "DELETE FROM files WHERE (path = $1 OR path LIKE $2) AND ($3::bigint IS NULL OR library_id = $3)
         RETURNING id",
    )
    .bind(path)
    .bind(format!("{}/%", like_escape(path.trim_end_matches('/'))))
    .bind(library_id)
    .fetch_all(db)
    .await
}

/// Carries index entries over to a new path after a rename or move made in the app, so
/// that ids (and with them progress, albums, playlists and favourites) survive.
pub async fn move_entries(db: &PgPool, from: &str, to: &str) -> sqlx::Result<()> {
    if from == to {
        return Ok(());
    }
    let below = format!("{}/%", like_escape(from));
    let mut tx = db.begin().await?;
    // Stale rows at the destination would collide with the moved ones.
    sqlx::query("DELETE FROM files WHERE path = $1 OR path LIKE $2")
        .bind(to)
        .bind(format!("{}/%", like_escape(to)))
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "UPDATE library_folders SET path = $2 || substr(path, length($1) + 1) WHERE path = $1 OR path LIKE $3",
    )
    .bind(from)
    .bind(to)
    .bind(&below)
    .execute(&mut *tx)
    .await?;
    // Videos are identified by their name, so they are marked to be parsed again.
    sqlx::query(
        "UPDATE files SET
            path = $2 || substr(path, length($1) + 1),
            dir  = CASE WHEN path = $1 THEN regexp_replace($2, '/[^/]*$', '')
                        ELSE $2 || substr(dir, length($1) + 1) END,
            name = CASE WHEN path = $1 THEN regexp_replace($2, '^.*/', '') ELSE name END,
            scan_status = CASE WHEN kind = 'video' THEN 'pending' ELSE scan_status END
         WHERE path = $1 OR path LIKE $3",
    )
    .bind(from)
    .bind(to)
    .bind(&below)
    .execute(&mut *tx)
    .await?;
    // Moved out of its library: the destination library, if any, indexes it anew.
    sqlx::query(
        "DELETE FROM files f WHERE (path = $1 OR path LIKE $2) AND NOT EXISTS (
            SELECT 1 FROM library_folders l WHERE l.library_id = f.library_id AND starts_with(f.path, l.path || '/'))",
    )
    .bind(to)
    .bind(format!("{}/%", like_escape(to)))
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    move_trash(db, from, to).await?;
    prune_orphans(db).await
}

/// What was deleted from inside a folder that is now somewhere else.
pub async fn move_trash(db: &PgPool, from: &str, to: &str) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE trash SET stored = $2 || substr(stored, length($1) + 1) WHERE stored LIKE $3",
    )
    .bind(from)
    .bind(to)
    .bind(format!("{}/%", like_escape(from)))
    .execute(db)
    .await?;
    Ok(())
}

/// Joins the clips of Live Photos with their photos: the same folder and name, and a few
/// seconds long. Undoes it for those that no longer are together.
pub async fn pair_live_photos(db: &PgPool, library_id: i64) -> sqlx::Result<()> {
    sqlx::query(
        r"WITH clips AS (
            SELECT c.file_id, f.dir, lower(regexp_replace(f.name, '\.[^.]*$', '')) AS stem,
                f.duration_ms BETWEEN 1 AND 6000 AND f.name ~* '\.(mov|mp4)$' AS short
            FROM photos c JOIN files f ON f.id = c.file_id WHERE c.library_id = $1 AND c.is_video),
         pairs AS (
            SELECT DISTINCT ON (c.file_id) c.file_id, s.file_id AS still
            FROM clips c JOIN files f ON f.library_id = $1 AND f.kind = 'photo' AND f.dir = c.dir
                AND lower(regexp_replace(f.name, '\.[^.]*$', '')) = c.stem
            JOIN photos s ON s.file_id = f.id
            WHERE c.short ORDER BY c.file_id, f.name !~* '\.(heic|heif|jpe?g)$', s.file_id)
         UPDATE photos p SET still_id = x.still
         FROM clips c LEFT JOIN pairs x USING (file_id)
         WHERE p.file_id = c.file_id AND p.still_id IS DISTINCT FROM x.still",
    )
    .bind(library_id)
    .execute(db)
    .await?;
    Ok(())
}

pub fn like_escape(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

/// Builds a prefix tsquery from user input: `star wa` -> `star:* & wa:*`.
pub fn prefix_query(input: &str) -> String {
    crate::scanner::parser::match_key(input)
        .split_whitespace()
        .filter(|w| w.chars().any(char::is_alphanumeric))
        .map(|w| format!("{w}:*"))
        .collect::<Vec<_>>()
        .join(" & ")
}

/// Opaque keyset cursors.
pub fn encode_cursor<T: Serialize>(v: &T) -> Option<String> {
    Some(URL_SAFE_NO_PAD.encode(serde_json::to_vec(v).ok()?))
}
pub fn decode_cursor<T: DeserializeOwned>(s: &str) -> Option<T> {
    serde_json::from_slice(&URL_SAFE_NO_PAD.decode(s).ok()?).ok()
}
