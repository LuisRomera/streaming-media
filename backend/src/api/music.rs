//! Music library and playlists.
use super::{hot, ok, page, titles, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    metadata::music as mb,
    scanner::parser::sort_key,
    state::AppState,
};
use axum::{
    body::Bytes,
    extract::{Path, State},
    Json,
};
use serde::Deserialize;
use serde_json::{json, Value};
use sqlx::{QueryBuilder, Sqlite};

pub const ARTIST: &str = "r.id, r.name, r.image,
    (SELECT count(*) FROM albums b WHERE b.artist_id = r.id) AS albums,
    (SELECT b.cover FROM albums b WHERE b.artist_id = r.id AND b.cover IS NOT NULL ORDER BY b.year DESC LIMIT 1) AS cover
    FROM artists r";
pub const ALBUM: &str = "a.id, a.title, a.year, a.genre, a.cover, a.artist_id, r.name AS artist
    FROM albums a JOIN artists r ON r.id = a.artist_id";
pub const TRACK: &str =
    "t.file_id AS id, t.title, t.track_no, t.disc_no, t.year, t.genre, t.artist_id,
    r.name AS artist, t.album_id, a.title AS album, a.cover, f.duration_ms,
    lower(substr(f.name, length(rtrim(f.name, replace(f.name, '.', ''))) + 1)) AS ext
    FROM tracks t JOIN files f ON f.id = t.file_id JOIN artists r ON r.id = t.artist_id
    JOIN albums a ON a.id = t.album_id";

#[derive(Deserialize)]
pub struct List {
    #[serde(default)]
    sort: String,
    genre: Option<String>,
    cursor: Option<String>,
    limit: Option<i64>,
}

/// One keyset page of `select` ordered by `(col, id_col)`.
#[allow(clippy::too_many_arguments)]
async fn keyset(
    app: &AppState,
    select: &str,
    condition: &str,
    genre: Option<(&str, &str)>,
    (col, desc): (&str, bool),
    id_col: &str,
    cursor: Option<&str>,
    limit: i64,
) -> JsonResult {
    let (cmp, dir) = if desc { ("<", "DESC") } else { (">", "ASC") };
    // The constants above may contain sub-selects; the main FROM is always the last one.
    let (head, from) = select
        .rsplit_once("FROM ")
        .ok_or_else(|| anyhow::anyhow!("select without FROM"))?;
    let mut b: QueryBuilder<Sqlite> = QueryBuilder::new(format!(
        "SELECT {head}, {col} AS sort_value FROM {from} WHERE {condition}"
    ));
    if let Some((column, value)) = genre {
        b.push(format!(" AND {column} = "))
            .push_bind(value.to_string());
    }
    if let Some(c) = cursor {
        b.push(format!(" AND ({col}, {id_col}) {cmp} "));
        titles::after(&mut b, c)?;
    }
    b.push(format!(" ORDER BY {col} {dir}, {id_col} {dir} LIMIT "))
        .push_bind(limit);
    let mut items = b.build().try_map(db::object).fetch_all(&app.db).await?;
    let next = titles::next_cursor(&mut items, limit);
    Ok(Json(json!({ "next": next, "items": items })))
}

pub async fn artists(State(app): State<AppState>, Query(q): Query<List>) -> JsonResult {
    // Guests that only appear on single tracks are reachable through search.
    let own = "EXISTS (SELECT 1 FROM albums b WHERE b.artist_id = r.id)";
    let sort = ("r.sort_name", false);
    keyset(
        &app,
        ARTIST,
        own,
        None,
        sort,
        "r.id",
        q.cursor.as_deref(),
        page(q.limit),
    )
    .await
}

pub async fn albums(State(app): State<AppState>, Query(q): Query<List>) -> JsonResult {
    let sort = match q.sort.as_str() {
        "added" => ("a.added_at", true),
        "year" => ("a.year", true),
        _ => ("a.sort_title", false),
    };
    let genre = q.genre.as_deref().map(|g| ("a.genre", g));
    keyset(
        &app,
        ALBUM,
        "true",
        genre,
        sort,
        "a.id",
        q.cursor.as_deref(),
        page(q.limit),
    )
    .await
}

pub async fn tracks(State(app): State<AppState>, Query(q): Query<List>) -> JsonResult {
    let sort = ("t.sort_title", false);
    let genre = q.genre.as_deref().map(|g| ("t.genre", g));
    keyset(
        &app,
        TRACK,
        "true",
        genre,
        sort,
        "t.file_id",
        q.cursor.as_deref(),
        page(q.limit),
    )
    .await
}

pub async fn artist(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let mut artist: Value = sqlx::query(
        "SELECT id, name, mbid, bio, image, discography AS \"discography:json\" FROM artists WHERE id = $1")
    .bind(id).try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    let albums = format!(
        "SELECT {ALBUM} WHERE a.artist_id = $1 OR a.id IN (SELECT album_id FROM tracks WHERE artist_id = $1)
         ORDER BY a.year DESC, a.sort_title"
    );
    let tracks = format!(
        "SELECT {TRACK} WHERE t.artist_id = $1 ORDER BY a.year DESC, a.id, t.disc_no, t.track_no LIMIT 1000"
    );
    let (albums, tracks) = tokio::try_join!(
        sqlx::query(&albums)
            .bind(id)
            .try_map(db::object)
            .fetch_all(&app.db),
        sqlx::query(&tracks)
            .bind(id)
            .try_map(db::object)
            .fetch_all(&app.db)
    )?;
    artist["albums"] = albums.into();
    artist["tracks"] = tracks.into();
    Ok(Json(artist))
}

pub async fn album(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let mut album: Value =
        sqlx::query(&format!("SELECT a.mbid, a.locked, {ALBUM} WHERE a.id = $1"))
            .bind(id)
            .try_map(db::object)
            .fetch_one(&app.db)
            .await?;
    let tracks: Vec<Value> = sqlx::query(&format!(
        "SELECT {TRACK} WHERE t.album_id = $1 ORDER BY t.disc_no, t.track_no, t.sort_title"
    ))
    .bind(id)
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    album["tracks"] = tracks.into();
    Ok(Json(album))
}

#[derive(Deserialize)]
pub struct EditAlbum {
    title: String,
    year: Option<i32>,
    genre: Option<String>,
}

pub async fn edit_album(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<EditAlbum>,
) -> JsonResult {
    let title = b.title.trim();
    if title.is_empty() {
        return Err(AppError::bad("The title can't be empty"));
    }
    let n = sqlx::query(
        "UPDATE albums SET title = $2, sort_title = $3, year = $4, genre = NULLIF(trim($5), ''), locked = true
         WHERE id = $1",
    )
    .bind(id)
    .bind(title)
    .bind(sort_key(title))
    .bind(b.year.unwrap_or(0).clamp(0, 9999))
    .bind(b.genre)
    .execute(&app.db)
    .await?
    .rows_affected();
    if n == 0 {
        return Err(AppError::NotFound);
    }
    app.invalidate();
    Ok(ok())
}

#[derive(Deserialize)]
pub struct Candidates {
    #[serde(default)]
    artist: String,
    album: String,
}

pub async fn candidates(
    State(app): State<AppState>,
    Path(_): Path<i64>,
    Query(q): Query<Candidates>,
) -> JsonResult {
    Ok(Json(json!(
        mb::search_albums(&app, q.artist.trim(), q.album.trim()).await?
    )))
}

#[derive(Deserialize)]
pub struct FixMatch {
    mbid: String,
}

pub async fn fix_match(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<FixMatch>,
) -> JsonResult {
    mb::apply_album(&app, id, &b.mbid, true).await?;
    Ok(ok())
}

pub async fn cover(State(app): State<AppState>, Path(id): Path<i64>, body: Bytes) -> JsonResult {
    let name = titles::save_upload(&app, "cover", body).await?;
    let n = sqlx::query("UPDATE albums SET cover = $2, locked = true WHERE id = $1")
        .bind(id)
        .bind(&name)
        .execute(&app.db)
        .await?
        .rows_affected();
    if n == 0 {
        return Err(AppError::NotFound);
    }
    app.invalidate();
    Ok(Json(json!({ "cover": name })))
}

pub async fn genres(State(app): State<AppState>) -> JsonResult {
    hot(&app, "music-genres".into(), async {
        let g: Vec<Value> = sqlx::query(
            "SELECT genre AS name, count(*) AS tracks FROM tracks WHERE genre IS NOT NULL GROUP BY genre ORDER BY genre").try_map(db::object)
        .fetch_all(&app.db)
        .await?;
        Ok(json!(g))
    })
    .await
}

#[derive(Deserialize)]
pub struct Folder {
    path: Option<String>,
}
impl Folder {
    pub fn path(&self) -> Option<&str> {
        self.path.as_deref()
    }
}

/// Immediate sub-folders of `path` that contain files joined through `table`.
pub async fn subfolders(
    app: &AppState,
    table: &str,
    library_kind: &str,
    path: Option<&str>,
) -> ApiResult<Vec<Value>> {
    let rows = match path {
        None => {
            let mut rows = sqlx::query(
                "SELECT lf.path, l.name,
                    (SELECT count(*) FROM files f WHERE f.library_id = l.id AND f.path >= lf.path || '/' AND f.path < lf.path || '0') AS count,
                    (SELECT min(f.id) FROM files f WHERE f.library_id = l.id AND f.path >= lf.path || '/' AND f.path < lf.path || '0') AS cover
                 FROM library_folders lf JOIN libraries l ON l.id = lf.library_id WHERE l.kind = $1",
            )
            .bind(library_kind)
            .try_map(db::object)
            .fetch_all(&app.db)
            .await?;
            for row in &mut rows {
                let path = row["path"].as_str().unwrap_or_default();
                let base = path.rsplit('/').next().unwrap_or_default();
                let library = row["name"].as_str().unwrap_or_default();
                if library.to_lowercase() != base.to_lowercase() {
                    row["name"] = format!("{library} · {base}").into();
                }
            }
            rows.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
            rows
        }
        Some(p) => {
            let p = p.trim_end_matches('/');
            sqlx::query(&format!(
                "SELECT $1 || '/' || name AS path, name, sum(n) AS count, min(id) AS cover FROM (
                    SELECT substr(f.dir, length($1) + 2, instr(substr(f.dir, length($1) + 2) || '/', '/') - 1) AS name, count(*) AS n, min(f.id) AS id
                    FROM files f JOIN {table} x ON x.file_id = f.id WHERE f.dir >= $1 || '/' AND f.dir < $1 || '0' GROUP BY f.dir) s
                 GROUP BY name ORDER BY name"
            ))
            .bind(p)
            .try_map(db::object)
            .fetch_all(&app.db)
            .await?
        }
    };
    Ok(rows)
}

pub async fn folders(State(app): State<AppState>, Query(q): Query<Folder>) -> JsonResult {
    let folders = subfolders(&app, "tracks", "music", q.path.as_deref()).await?;
    let tracks: Vec<Value> = match &q.path {
        Some(p) => {
            sqlx::query(&format!(
                "SELECT {TRACK} WHERE f.dir = $1 ORDER BY t.disc_no, t.track_no, f.name LIMIT 5000"
            ))
            .bind(p.trim_end_matches('/'))
            .try_map(db::object)
            .fetch_all(&app.db)
            .await?
        }
        None => vec![],
    };
    Ok(Json(json!({ "folders": folders, "tracks": tracks })))
}

// Playlists -----------------------------------------------------------------

pub async fn playlists(State(app): State<AppState>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query(
        "SELECT p.id, p.name, p.favorites, count(i.id) AS tracks, COALESCE(sum(f.duration_ms), 0) AS duration_ms,
            (SELECT a.cover FROM playlist_items x JOIN tracks t ON t.file_id = x.file_id JOIN albums a ON a.id = t.album_id
             WHERE x.playlist_id = p.id AND a.cover IS NOT NULL ORDER BY x.position LIMIT 1) AS cover
         FROM playlists p LEFT JOIN playlist_items i ON i.playlist_id = p.id LEFT JOIN files f ON f.id = i.file_id
         GROUP BY p.id ORDER BY p.favorites DESC, p.name").try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(rows)))
}

#[derive(Deserialize)]
pub struct Name {
    name: String,
}
impl Name {
    pub fn get(&self) -> ApiResult<&str> {
        let n = self.name.trim();
        if n.is_empty() || n.len() > 200 {
            return Err(AppError::bad("Enter a name"));
        }
        Ok(n)
    }
}

pub async fn create_playlist(State(app): State<AppState>, Json(b): Json<Name>) -> JsonResult {
    let id: i64 = sqlx::query_scalar("INSERT INTO playlists (name) VALUES ($1) RETURNING id")
        .bind(b.get()?)
        .fetch_one(&app.db)
        .await?;
    Ok(Json(json!({ "id": id })))
}

pub async fn playlist(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let name: String = sqlx::query_scalar("SELECT name FROM playlists WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let tracks: Vec<Value> = sqlx::query(&format!(
        "SELECT i.position, i.id AS item_id, {TRACK} JOIN playlist_items i ON i.file_id = t.file_id
         WHERE i.playlist_id = $1 ORDER BY i.position, i.id"
    ))
    .bind(id)
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!({ "id": id, "name": name, "tracks": tracks })))
}

pub async fn rename_playlist(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Name>,
) -> JsonResult {
    let n = sqlx::query("UPDATE playlists SET name = $2 WHERE id = $1")
        .bind(id)
        .bind(b.get()?)
        .execute(&app.db)
        .await?;
    if n.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    Ok(ok())
}

pub async fn delete_playlist(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    sqlx::query("DELETE FROM playlists WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?;
    Ok(ok())
}

#[derive(Deserialize)]
pub struct Tracks {
    tracks: Vec<i64>,
}

const INSERT_ITEMS: &str = "INSERT INTO playlist_items (playlist_id, file_id, position)
    SELECT $1, t.file_id, $3 + i.key + 1 FROM json_each($2) i
    JOIN tracks t ON t.file_id = i.value";

pub async fn add_to_playlist(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Tracks>,
) -> JsonResult {
    let mut tx = app.db.begin().await?;
    sqlx::query("SELECT id FROM playlists WHERE id = $1")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let last: i32 = sqlx::query_scalar(
        "SELECT COALESCE(max(position), 0) FROM playlist_items WHERE playlist_id = $1",
    )
    .bind(id)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query(INSERT_ITEMS)
        .bind(id)
        .bind(db::list(&b.tracks))
        .bind(last)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(ok())
}

/// Replaces the content: used for reordering and removing.
pub async fn set_playlist(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Tracks>,
) -> JsonResult {
    let mut tx = app.db.begin().await?;
    sqlx::query("SELECT id FROM playlists WHERE id = $1")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM playlist_items WHERE playlist_id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    sqlx::query(INSERT_ITEMS)
        .bind(id)
        .bind(db::list(&b.tracks))
        .bind(0)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(ok())
}

/// Songs with a heart, in the order of their playlist.
pub async fn favorites(State(app): State<AppState>) -> JsonResult {
    let ids: Vec<i64> = sqlx::query_scalar(
        "SELECT i.file_id FROM playlist_items i JOIN playlists p ON p.id = i.playlist_id
         WHERE p.favorites ORDER BY i.position, i.id",
    )
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(ids)))
}

#[derive(Deserialize)]
pub struct Favorite {
    tracks: Vec<i64>,
    favorite: bool,
}

/// Adds songs to the playlist of favorites or removes them. Each one is there only once.
pub async fn favorite(State(app): State<AppState>, Json(b): Json<Favorite>) -> JsonResult {
    if !b.favorite {
        sqlx::query(
            "DELETE FROM playlist_items WHERE playlist_id IN (SELECT id FROM playlists WHERE favorites)
             AND file_id IN (SELECT value FROM json_each($1))",
        )
        .bind(db::list(&b.tracks))
        .execute(&app.db)
        .await?;
        return Ok(ok());
    }
    let mut tx = app.db.begin().await?;
    let id: i64 = sqlx::query_scalar(
        "INSERT INTO playlists (name, favorites) VALUES ('Favorites', true)
         ON CONFLICT (favorites) WHERE favorites DO UPDATE SET favorites = true RETURNING id",
    )
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query(
        "INSERT INTO playlist_items (playlist_id, file_id, position)
         SELECT $1, n.file_id, last.position + n.n
         FROM (SELECT value AS file_id, min(key) + 1 AS n FROM json_each($2) GROUP BY value) n
         JOIN tracks t ON t.file_id = n.file_id,
         (SELECT COALESCE(max(position), 0) AS position FROM playlist_items WHERE playlist_id = $1) last
         WHERE NOT EXISTS (SELECT 1 FROM playlist_items i WHERE i.playlist_id = $1 AND i.file_id = n.file_id)",
    )
    .bind(id)
    .bind(db::list(&b.tracks))
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(ok())
}
