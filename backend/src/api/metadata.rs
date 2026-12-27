//! One form for the details of any file, movie, episode or album, with the names of its files.
//! The server says which fields there are, so that the web and the apps only have to draw them.
use super::{files, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    events::Event,
    media_processing::edits::{self, Edits},
    scanner::{self, parser},
    state::AppState,
};
use axum::{
    extract::{Path, State},
    Json,
};
use chrono::{Datelike, NaiveDate, NaiveDateTime, Timelike};
use nix::unistd::{access, AccessFlags};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sqlx::{QueryBuilder, Sqlite, Transaction};
use std::{
    collections::HashMap,
    path::{Path as FsPath, PathBuf},
};

#[derive(Debug, Clone, Copy, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum What {
    File,
    Title,
    Episode,
    Album,
}

/// How a field is written. All travel as text, or null when they are empty.
#[derive(Serialize)]
#[serde(rename_all = "lowercase")]
enum Kind {
    Text,
    Multiline,
    Number,
    Date,
    Moment,
    Place,
}

#[derive(Serialize)]
struct Field {
    key: &'static str,
    label: &'static str,
    kind: Kind,
    value: Option<String>,
    required: bool,
}

fn field(key: &'static str, label: &'static str, kind: Kind, value: Option<String>) -> Field {
    let value = value.filter(|v| !v.is_empty());
    Field {
        key,
        label,
        kind,
        value,
        required: matches!(key, "title" | "artist" | "album" | "album_artist"),
    }
}

/// Zero is "unknown" in these columns.
fn known(n: i64) -> Option<String> {
    (n > 0).then(|| n.to_string())
}
/// Without the noise of the numbers stored with less precision.
fn decimal(n: f64) -> String {
    ((n * 100.0).round() / 100.0).to_string()
}

fn can_write(path: &FsPath) -> bool {
    access(path, AccessFlags::W_OK).is_ok()
}
fn can_rename(path: &FsPath) -> bool {
    path.parent().is_some_and(can_write)
}

async fn names(app: &AppState, condition: &str, id: i64) -> ApiResult<Vec<Value>> {
    let rows: Vec<(i64, String)> = sqlx::query_as(&format!(
        "SELECT f.id, f.path FROM files f WHERE {condition} ORDER BY f.size DESC, f.id"
    ))
    .bind(id)
    .fetch_all(&app.db)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(id, path)| {
            let path = PathBuf::from(path);
            let part =
                |p: Option<&std::ffi::OsStr>| p.unwrap_or_default().to_string_lossy().into_owned();
            let ext = part(path.extension());
            json!({
                "id": id, "name": part(path.file_stem()),
                "ext": if ext.is_empty() { ext } else { format!(".{ext}") },
                "can_rename": can_rename(&path),
            })
        })
        .collect())
}

/// What a file is: the details of a film or an episode belong to it, and not to its files.
async fn target(app: &AppState, what: What, id: i64) -> ApiResult<(What, i64)> {
    if what != What::File {
        return Ok((what, id));
    }
    let row: Option<(i64, Option<i64>)> = sqlx::query_as(
        "SELECT t.title_id, t.episode_id FROM title_files t
         LEFT JOIN episodes e ON e.id = t.episode_id WHERE t.file_id = $1 ORDER BY e.season, e.number LIMIT 1",
    )
    .bind(id)
    .fetch_optional(&app.db)
    .await?;
    Ok(match row {
        Some((_, Some(episode))) => (What::Episode, episode),
        Some((title, None)) => (What::Title, title),
        None => (What::File, id),
    })
}

async fn load(app: &AppState, what: What, id: i64) -> ApiResult<Value> {
    use Kind::*;
    let (what, id) = target(app, what, id).await?;
    // Whether they can also be written inside the file, and whether there is something to undo.
    let (mut inside, mut edited) = (false, false);
    let (heading, fields, files) = match what {
        What::File => {
            let (path, kind, saved, corrected): (String, String, Option<String>, bool) =
                sqlx::query_as(
                    "SELECT f.path, f.kind, f.edits, EXISTS (SELECT 1 FROM photos p WHERE p.file_id = f.id AND p.corrected_at IS NOT NULL)
                     FROM files f WHERE f.id = $1",
                )
                .bind(id)
                .fetch_one(&app.db)
                .await?;
            let path = PathBuf::from(path);
            inside = edits::is_supported(&path) && can_write(&path) && can_rename(&path);
            edited = saved.is_some() || corrected;
            let (heading, fields) = if kind == "audio" {
                ("Song", track(app, id).await?)
            } else {
                let saved = edits::parse(saved.as_deref());
                let heading = if kind == "video" { "Video" } else { "Photo" };
                (heading, photo(app, id, &saved).await?)
            };
            (heading, fields, names(app, "f.id = $1", id).await?)
        }
        What::Title => {
            let t: TitleRow = sqlx::query_as(
                "SELECT kind, title, year, rating, certification, tagline, overview,
                    (SELECT group_concat(value, ', ') FROM json_each(genres)) AS genres
                 FROM titles WHERE id = $1",
            )
            .bind(id)
            .fetch_one(&app.db)
            .await?;
            let show = t.kind == "show";
            let rating = (t.rating > 0.0).then(|| decimal(t.rating));
            let fields = vec![
                field("title", "Title", Text, Some(t.title)),
                field("year", "Year", Number, known(t.year)),
                field("rating", "Rating", Number, rating),
                field("certification", "Certification", Text, t.certification),
                field("genres", "Genres, separated by commas", Text, t.genres),
                field("tagline", "Tagline", Text, t.tagline),
                field("overview", "Overview", Multiline, t.overview),
            ];
            let own = "f.id IN (SELECT file_id FROM title_files WHERE title_id = $1)";
            // Those of a show are in its episodes.
            let files = if show {
                Vec::new()
            } else {
                names(app, own, id).await?
            };
            (if show { "Show" } else { "Movie" }, fields, files)
        }
        What::Episode => {
            let (name, overview, date): (Option<String>, Option<String>, Option<String>) =
                sqlx::query_as("SELECT name, overview, air_date FROM episodes WHERE id = $1")
                    .bind(id)
                    .fetch_one(&app.db)
                    .await?;
            let fields = vec![
                field("title", "Title", Text, name),
                field("date", "Date", Date, date),
                field("overview", "Overview", Multiline, overview),
            ];
            let own = "f.id IN (SELECT file_id FROM title_files WHERE episode_id = $1)";
            ("Episode", fields, names(app, own, id).await?)
        }
        What::Album => {
            let (title, artist, year, genre): (String, String, i64, Option<String>) =
                sqlx::query_as(
                    "SELECT a.title, r.name, a.year, a.genre FROM albums a JOIN artists r ON r.id = a.artist_id WHERE a.id = $1",
                )
                .bind(id)
                .fetch_one(&app.db)
                .await?;
            let fields = vec![
                field("title", "Title", Text, Some(title)),
                field("artist", "Artist", Text, Some(artist)),
                field("year", "Year", Number, known(year)),
                field("genre", "Genre", Text, genre),
            ];
            ("Album", fields, Vec::new())
        }
    };
    Ok(json!({
        "what": what, "id": id, "heading": heading, "fields": fields, "files": files,
        "can_write": inside, "edited": edited,
    }))
}

async fn track(app: &AppState, id: i64) -> ApiResult<Vec<Field>> {
    use Kind::*;
    let t: (String, String, String, String, i64, i64, i64, Option<String>) = sqlx::query_as(
        "SELECT t.title, r.name, a.title, b.name, t.track_no, t.disc_no, t.year, t.genre FROM tracks t
         JOIN artists r ON r.id = t.artist_id JOIN albums a ON a.id = t.album_id JOIN artists b ON b.id = a.artist_id
         WHERE t.file_id = $1",
    )
    .bind(id)
    .fetch_one(&app.db)
    .await?;
    Ok(vec![
        field("title", "Title", Text, Some(t.0)),
        field("artist", "Artist", Text, Some(t.1)),
        field("album", "Album", Text, Some(t.2)),
        field("album_artist", "Album artist", Text, Some(t.3)),
        field("track_no", "Track", Number, known(t.4)),
        field("disc_no", "Disc", Number, known(t.5)),
        field("year", "Year", Number, known(t.6)),
        field("genre", "Genre", Text, t.7),
    ])
}

#[derive(sqlx::FromRow)]
struct TitleRow {
    kind: String,
    title: String,
    year: i64,
    rating: f64,
    certification: Option<String>,
    tagline: Option<String>,
    overview: Option<String>,
    genres: Option<String>,
}

#[derive(sqlx::FromRow)]
struct PhotoRow {
    is_video: bool,
    date: Option<String>,
    camera_make: Option<String>,
    camera_model: Option<String>,
    lens: Option<String>,
    iso: Option<i64>,
    aperture: Option<f64>,
    exposure: Option<String>,
    focal_length: Option<f64>,
    latitude: Option<f64>,
    longitude: Option<f64>,
}

async fn photo(app: &AppState, id: i64, saved: &Edits) -> ApiResult<Vec<Field>> {
    use Kind::*;
    let p: PhotoRow = sqlx::query_as(
        "SELECT is_video, CASE WHEN sort_at >= '0002-01-01' THEN substr(sort_at, 1, 19) END AS date, camera_make,
            camera_model, lens, iso, aperture, exposure, focal_length, latitude, longitude
         FROM photos WHERE file_id = $1",
    )
    .bind(id)
    .fetch_one(&app.db)
    .await?;
    let own = |key: &str| saved.get(key).cloned().flatten();
    let place = p.latitude.zip(p.longitude).map(|(a, b)| {
        let short = |n: f64| (n * 1e6).round() / 1e6;
        format!("{}, {}", short(a), short(b))
    });
    let mut fields = vec![
        field("title", "Title", Text, own("title")),
        field("description", "Description", Multiline, own("description")),
        field("taken", "Date", Moment, p.date),
        field("location", "Location (latitude, longitude)", Place, place),
    ];
    if !p.is_video {
        fields.extend([
            field("camera_make", "Camera brand", Text, p.camera_make),
            field("camera_model", "Camera", Text, p.camera_model),
            field("lens", "Lens", Text, p.lens),
            field("iso", "ISO", Number, p.iso.map(|n| n.to_string())),
            field("aperture", "Aperture (f/)", Number, p.aperture.map(decimal)),
            field("exposure", "Exposure (seconds)", Text, p.exposure),
            field(
                "focal_length",
                "Focal length (mm)",
                Number,
                p.focal_length.map(decimal),
            ),
        ]);
    }
    for f in &mut fields {
        f.required = false;
    }
    Ok(fields)
}

pub async fn get(State(app): State<AppState>, Path((what, id)): Path<(What, i64)>) -> JsonResult {
    Ok(Json(load(&app, what, id).await?))
}

#[derive(Deserialize)]
pub struct ByPath {
    path: String,
}

/// From the file manager, which knows paths.
pub async fn by_path(State(app): State<AppState>, Query(q): Query<ByPath>) -> JsonResult {
    let path = app.roots.entry(&q.path)?;
    let id: Option<i64> =
        sqlx::query_scalar("SELECT id FROM files WHERE path = $1 ORDER BY id LIMIT 1")
            .bind(path.to_str())
            .fetch_optional(&app.db)
            .await?;
    let id = id.ok_or_else(|| {
        AppError::bad(
            "This file isn't in any library, so it has no details to edit. It can be renamed.",
        )
    })?;
    Ok(Json(load(&app, What::File, id).await?))
}

#[derive(Deserialize)]
pub struct Change {
    /// Only the fields that were changed.
    #[serde(default)]
    changes: Edits,
    /// New names by file, without the extension.
    #[serde(default)]
    names: HashMap<i64, String>,
    /// Also keep them inside the file.
    #[serde(default)]
    write: bool,
}

pub async fn edit(
    State(app): State<AppState>,
    Path((what, id)): Path<(What, i64)>,
    Json(b): Json<Change>,
) -> JsonResult {
    let (what, id) = target(&app, what, id).await?;
    let _guard = app.lock("metadata".into()).await;
    let now = load(&app, what, id).await?;
    let changes = checked(&now, b.changes)?;
    let known: Vec<i64> = now["files"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|f| f["id"].as_i64())
        .collect();
    if b.names.keys().any(|k| !known.contains(k)) {
        return Err(AppError::NotFound);
    }
    // First, because it is what may fail: then nothing has changed.
    let mut renamed = Vec::new();
    for (file, name) in &b.names {
        renamed.extend(rename(&app, *file, name).await?);
    }
    let mut warning = None;
    if !changes.is_empty() {
        match what {
            What::Title => save_title(&app, id, &changes).await?,
            What::Episode => save_episode(&app, id, &changes).await?,
            What::Album => save_album(&app, id, &changes).await?,
            What::File => save_file(&app, id, &changes).await?,
        }
    }
    if what == What::File {
        let (raw, kind): (String, String) =
            sqlx::query_as("SELECT path, kind FROM files WHERE id = $1")
                .bind(id)
                .fetch_one(&app.db)
                .await?;
        let song = kind == "audio";
        let mut again = !renamed.is_empty();
        if !changes.is_empty() {
            if b.write {
                warning = write(&app, &raw, song, &changes).await.err();
                again = true;
            }
            if song {
                // It may belong to another album now.
                again = true;
                pending(&app, id).await?;
            }
        }
        if again {
            renamed.push(raw.into());
            scanner::refresh_paths(&app, renamed).await?;
        }
        if song {
            same_names(&app, id, &changes).await?;
        }
    } else if !renamed.is_empty() {
        // Looking the new name up may take a while.
        files::reindex(&app, renamed);
    }
    db::prune_orphans(&app.db).await?;
    app.invalidate();
    app.events.send(Event::LibraryChanged { library_id: 0 });
    let mut now = load(&app, what, id).await?;
    now["warning"] = json!(warning);
    Ok(Json(now))
}

/// Forgets what was changed in a photo or song, which again has what its file says.
pub async fn undo(State(app): State<AppState>, Path((what, id)): Path<(What, i64)>) -> JsonResult {
    if what != What::File {
        return Err(AppError::bad(
            "Only photos and songs can go back to what their file says",
        ));
    }
    let _guard = app.lock("metadata".into()).await;
    let path: String = sqlx::query_scalar("SELECT path FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    app.roots.existing(&path)?;
    let mut tx = app.db.begin().await?;
    sqlx::query("UPDATE files SET edits = NULL WHERE id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    sqlx::query("UPDATE photos SET corrected_at = NULL WHERE file_id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    pending(&app, id).await?;
    scanner::refresh_paths(&app, vec![path.into()]).await?;
    app.invalidate();
    Ok(Json(load(&app, what, id).await?))
}

/// The file will be read again although it is the same.
async fn pending(app: &AppState, id: i64) -> ApiResult<()> {
    sqlx::query("UPDATE files SET scan_status = 'pending' WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?;
    Ok(())
}

/// The changes as they are stored, or what is wrong with them.
fn checked(now: &Value, changes: Edits) -> ApiResult<Edits> {
    let mut result = Edits::new();
    for (key, value) in changes {
        let field = now["fields"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|f| f["key"] == json!(key))
            .ok_or_else(|| AppError::bad(format!("Unknown field: {key}")))?;
        let label = field["label"].as_str().unwrap_or_default();
        let value = value
            .map(|v| v.replace('\0', "").trim().to_string())
            .filter(|v| !v.is_empty());
        let Some(text) = value else {
            if field["required"] == json!(true) {
                return Err(AppError::bad(format!("{label} can't be empty")));
            }
            result.insert(key, None);
            continue;
        };
        let bad = || AppError::bad(format!("{label}: “{text}” isn't valid"));
        let text = match key.as_str() {
            _ if text.len() > 10_000 => return Err(AppError::bad(format!("{label} is too long"))),
            "taken" => {
                // Browsers leave the seconds out when they are zero.
                let date = ["%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M"]
                    .iter()
                    .find_map(|f| NaiveDateTime::parse_from_str(&text, f).ok())
                    .filter(|d| (1800..=9999).contains(&d.year()))
                    .ok_or_else(bad)?;
                db::local(date.with_nanosecond(0).unwrap_or(date))
            }
            "date" => NaiveDate::parse_from_str(&text, "%Y-%m-%d")
                .ok()
                .filter(|d| (1800..=9999).contains(&d.year()))
                .ok_or_else(bad)?
                .to_string(),
            "location" => {
                let (lat, lon) = edits::place(&text).ok_or_else(bad)?;
                format!("{lat}, {lon}")
            }
            "year" | "track_no" | "disc_no" | "iso" => {
                let max = match key.as_str() {
                    "year" | "track_no" => 9999,
                    "disc_no" => 999,
                    _ => 10_000_000,
                };
                let n = text.parse::<i64>().ok().filter(|n| (0..=max).contains(n));
                n.ok_or_else(bad)?.to_string()
            }
            "rating" | "aperture" | "focal_length" => {
                let max = if key == "rating" { 10.0 } else { 100_000.0 };
                let n = text.replace(',', ".").parse::<f64>().ok();
                n.filter(|n| (0.0..=max).contains(n))
                    .ok_or_else(bad)?
                    .to_string()
            }
            "exposure" => {
                let text = text.replace(',', ".");
                let (a, b) = text.split_once('/').unwrap_or((&text, "1"));
                let positive = |n: &str| {
                    n.trim()
                        .parse::<f64>()
                        .is_ok_and(|n| n > 0.0 && n.is_finite())
                };
                if !positive(a) || !positive(b) {
                    return Err(bad());
                }
                text
            }
            // Only descriptions have several lines.
            "description" | "overview" => text,
            _ => text.replace(['\n', '\r'], " "),
        };
        result.insert(key, Some(text));
    }
    Ok(result)
}

/// Text in every column: SQLite turns it into the type that the column has.
type Columns<'a> = Vec<(&'a str, Option<String>)>;

async fn save(app: &AppState, table: &str, id: i64, columns: Columns<'_>) -> ApiResult<()> {
    let mut b = QueryBuilder::<Sqlite>::new(format!("UPDATE {table} SET locked = true"));
    for (name, value) in columns {
        b.push(format!(", {name} = ")).push_bind(value);
    }
    b.push(" WHERE id = ").push_bind(id);
    b.build().execute(&app.db).await?;
    Ok(())
}

fn zero(value: &Option<String>) -> Option<String> {
    value.clone().or(Some("0".into()))
}

/// Manual edits lock the title so that automatic refreshes don't undo them.
async fn save_title(app: &AppState, id: i64, changes: &Edits) -> ApiResult<()> {
    let mut columns: Columns = Vec::new();
    for (key, value) in changes {
        match key.as_str() {
            "title" => {
                columns.push(("title", value.clone()));
                columns.push(("sort_title", value.as_deref().map(parser::sort_key)));
            }
            "year" => columns.push(("year", zero(value))),
            "rating" => columns.push(("rating", zero(value))),
            "genres" => {
                let genres: Vec<&str> = value
                    .iter()
                    .flat_map(|v| v.split(','))
                    .map(str::trim)
                    .filter(|g| !g.is_empty())
                    .collect();
                columns.push(("genres", Some(json!(genres).to_string())));
            }
            "certification" => columns.push(("certification", value.clone())),
            "tagline" => columns.push(("tagline", value.clone())),
            "overview" => columns.push(("overview", value.clone())),
            _ => {}
        }
    }
    save(app, "titles", id, columns).await
}

async fn save_episode(app: &AppState, id: i64, changes: &Edits) -> ApiResult<()> {
    let columns = changes
        .iter()
        .filter_map(|(key, value)| {
            let column = match key.as_str() {
                "title" => "name",
                "date" => "air_date",
                "overview" => "overview",
                _ => return None,
            };
            Some((column, value.clone()))
        })
        .collect();
    save(app, "episodes", id, columns).await
}

async fn save_album(app: &AppState, id: i64, changes: &Edits) -> ApiResult<()> {
    if let Some(Some(artist)) = changes.get("artist") {
        let mut tx = app.db.begin().await?;
        move_album(&mut tx, id, artist).await?;
        tx.commit().await?;
    }
    let mut columns: Columns = Vec::new();
    for (key, value) in changes {
        match key.as_str() {
            "title" => {
                columns.push(("title", value.clone()));
                columns.push(("sort_title", value.as_deref().map(parser::sort_key)));
            }
            "year" => columns.push(("year", zero(value))),
            "genre" => columns.push(("genre", value.clone())),
            _ => {}
        }
    }
    save(app, "albums", id, columns).await
}

/// Gives the album, and the songs that are of its artist, to another one.
async fn move_album(tx: &mut Transaction<'static, Sqlite>, id: i64, artist: &str) -> ApiResult<()> {
    let (old, key): (i64, String) =
        sqlx::query_as("SELECT artist_id, match_key FROM albums WHERE id = $1")
            .bind(id)
            .fetch_one(&mut **tx)
            .await?;
    let new = scanner::upsert_artist(tx, artist).await?;
    if new == old {
        return rename_artist(tx, artist).await;
    }
    let taken: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM albums WHERE artist_id = $1 AND match_key = $2)",
    )
    .bind(new)
    .bind(key)
    .fetch_one(&mut **tx)
    .await?;
    if taken {
        return Err(AppError::Conflict(format!(
            "{artist} already has an album with this name. Change the album of its songs instead."
        )));
    }
    // Kept in the songs, so that the album isn't made again with the earlier artist.
    sqlx::query(
        "UPDATE files SET edits = json_set(COALESCE(edits, '{}'), '$.album_artist', $2)
         WHERE id IN (SELECT file_id FROM tracks WHERE album_id = $1)",
    )
    .bind(id)
    .bind(artist)
    .execute(&mut **tx)
    .await?;
    sqlx::query(
        "UPDATE files SET edits = json_set(edits, '$.artist', $2)
         WHERE id IN (SELECT file_id FROM tracks WHERE album_id = $1 AND artist_id = $3)",
    )
    .bind(id)
    .bind(artist)
    .bind(old)
    .execute(&mut **tx)
    .await?;
    sqlx::query("UPDATE tracks SET artist_id = $2 WHERE album_id = $1 AND artist_id = $3")
        .bind(id)
        .bind(new)
        .bind(old)
        .execute(&mut **tx)
        .await?;
    sqlx::query("UPDATE albums SET artist_id = $2 WHERE id = $1")
        .bind(id)
        .bind(new)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

/// The same name with other capitals or accents.
async fn rename_artist(tx: &mut Transaction<'static, Sqlite>, name: &str) -> ApiResult<()> {
    sqlx::query("UPDATE artists SET name = $1 WHERE name_key = $2 AND name <> $1")
        .bind(name)
        .bind(parser::match_key(name))
        .execute(&mut **tx)
        .await?;
    Ok(())
}

/// Artists and albums are found without looking at capitals or accents, so a change that is only
/// in them would otherwise not be seen.
async fn same_names(app: &AppState, id: i64, changes: &Edits) -> ApiResult<()> {
    let mut tx = app.db.begin().await?;
    for key in ["artist", "album_artist"] {
        if let Some(Some(name)) = changes.get(key) {
            rename_artist(&mut tx, name).await?;
        }
    }
    if let Some(Some(album)) = changes.get("album") {
        sqlx::query(
            "UPDATE albums SET title = $2, sort_title = $3
             WHERE id = (SELECT album_id FROM tracks WHERE file_id = $1) AND match_key = $4 AND title <> $2",
        )
        .bind(id)
        .bind(album)
        .bind(parser::sort_key(album))
        .bind(parser::match_key(album))
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(())
}

async fn save_file(app: &AppState, id: i64, changes: &Edits) -> ApiResult<()> {
    let mut tx = app.db.begin().await?;
    let saved: Option<String> = sqlx::query_scalar("SELECT edits FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let mut all = edits::parse(saved.as_deref());
    let mut columns: Columns = Vec::new();
    for (key, value) in changes {
        // The date has a column of its own, which is also changed for many photos at once.
        if key == "taken" {
            columns.push(("corrected_at", value.clone()));
            continue;
        }
        all.insert(key.clone(), value.clone());
        match key.as_str() {
            "location" => {
                let place = value.as_deref().and_then(edits::place);
                columns.push(("latitude", place.map(|p| p.0.to_string())));
                columns.push(("longitude", place.map(|p| p.1.to_string())));
            }
            "camera_make" | "camera_model" | "lens" | "iso" | "aperture" | "exposure"
            | "focal_length" => columns.push((key, value.clone())),
            _ => {}
        }
    }
    if !all.is_empty() {
        sqlx::query("UPDATE files SET edits = $2 WHERE id = $1")
            .bind(id)
            .bind(json!(all).to_string())
            .execute(&mut *tx)
            .await?;
    }
    // Songs are read again with their changes; there is nothing to do for them here.
    let mut b = QueryBuilder::<Sqlite>::new("UPDATE photos SET file_id = file_id");
    for (name, value) in columns {
        b.push(format!(", {name} = ")).push_bind(value);
    }
    b.push(" WHERE file_id = ").push_bind(id);
    b.build().execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(())
}

/// Writes the changes inside the file. They are already kept in the server, so an error only is
/// something to tell.
async fn write(app: &AppState, raw: &str, song: bool, changes: &Edits) -> Result<(), String> {
    let path = app.roots.existing(raw).map_err(|e| e.message())?;
    let done = if song {
        let changes = changes.clone();
        tokio::task::spawn_blocking(move || edits::write_track(&path, &changes))
            .await
            .map_err(|e| e.to_string())?
    } else {
        edits::write_photo(&path, changes).await
    };
    done.map_err(|e| {
        tracing::warn!("writing the details of {raw:?}: {e:#}");
        format!("Saved in the server, but not inside the file: {e}")
    })
}

/// Changes the name of a file, and of those that go with it. Returns the new paths.
async fn rename(app: &AppState, id: i64, stem: &str) -> ApiResult<Vec<PathBuf>> {
    let stem = stem.trim();
    if stem.is_empty() || stem.starts_with('.') {
        return Err(AppError::bad("Invalid name"));
    }
    let raw: String = sqlx::query_scalar("SELECT path FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let from = app.roots.entry(&raw)?;
    let old = from
        .file_stem()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    if old == stem {
        return Ok(Vec::new());
    }
    let ext = from.extension().unwrap_or_default().to_string_lossy();
    let name = if ext.is_empty() {
        stem.to_string()
    } else {
        format!("{stem}.{ext}")
    };
    // The clip of a Live Photo is found by its name.
    let clip: Option<String> = sqlx::query_scalar(
        "SELECT f.path FROM photos m JOIN files f ON f.id = m.file_id WHERE m.still_id = $1 LIMIT 1",
    )
    .bind(id)
    .fetch_optional(&app.db)
    .await?;
    let others = companions(&from, &old, clip.as_deref());
    let mut done = vec![files::rename_entry(app, raw, name).await?];
    for path in others {
        let rest = path.file_name().unwrap_or_default().to_string_lossy()[old.len()..].to_string();
        let raw = path.to_string_lossy().into_owned();
        match files::rename_entry(app, raw, format!("{stem}{rest}")).await {
            Ok(to) => done.push(to),
            Err(e) => tracing::warn!("renaming {path:?}: {}", e.message()),
        }
    }
    Ok(done)
}

/// Subtitles, notes and Live Photo clips beside a file, which have its same name.
fn companions(path: &FsPath, stem: &str, clip: Option<&str>) -> Vec<PathBuf> {
    let Some(entries) = path.parent().and_then(|d| std::fs::read_dir(d).ok()) else {
        return Vec::new();
    };
    let mut found = Vec::new();
    for other in entries.flatten().map(|e| e.path()).filter(|p| p != path) {
        let name = other.file_name().unwrap_or_default().to_string_lossy();
        if !name
            .strip_prefix(stem)
            .is_some_and(|rest| rest.starts_with('.'))
        {
            continue;
        }
        let ext = other
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .to_lowercase();
        let goes_along = matches!(
            ext.as_str(),
            "srt" | "vtt" | "ass" | "ssa" | "sub" | "idx" | "nfo" | "xmp" | "aae" | "lrc"
        );
        if goes_along || clip.is_some_and(|c| FsPath::new(c) == other) {
            found.push(other);
        } else if scanner::MediaKind::of(&other).is_some()
            && other
                .file_stem()
                .is_some_and(|s| s == path.file_stem().unwrap_or_default())
        {
            // Another file with the same name also uses them.
            return Vec::new();
        }
    }
    found
}

pub fn router() -> axum::Router<AppState> {
    use axum::routing;
    axum::Router::new()
        .route("/metadata", routing::get(by_path))
        .route(
            "/metadata/{what}/{id}",
            routing::get(get).patch(edit).delete(undo),
        )
}
