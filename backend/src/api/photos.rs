//! Photo timeline, albums, folders and favourites.
use super::{hot, music, ok, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    media_processing::dates,
    now,
    state::AppState,
};
use axum::{
    extract::{Path, State},
    http::header,
    response::{IntoResponse, Response},
    Json,
};
use chrono::{Datelike, NaiveDate, NaiveDateTime, NaiveTime, Timelike};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sqlx::{QueryBuilder, Sqlite};
use std::{collections::HashMap, fmt::Write};

/// Leaves out the clips of Live Photos, which are part of their photo.
pub const SHOWN: &str = "p.still_id IS NULL";

/// Compact grid item; short keys because timelines contain many of them. Undated photos
/// (see `photo_undated_rules`) have no `t` and sort as day 0001-01-01. `l` is the clip of a Live Photo.
pub const ITEM: &str =
    "p.file_id AS id, CASE WHEN p.sort_at >= '0002-01-01' THEN p.sort_at END AS t, p.width AS w, p.height AS h, p.placeholder AS p,
    p.is_video AS \"v:bool\", f.duration_ms AS d, p.favorite AS \"f:bool\", f.rotation AS r,
    (SELECT m.file_id FROM photos m WHERE m.still_id = p.file_id LIMIT 1) AS l
    FROM photos p JOIN files f ON f.id = p.file_id";

#[derive(Debug, Deserialize, Serialize, Default)]
pub struct Filter {
    album: Option<i64>,
    favorite: Option<bool>,
    dir: Option<String>,
    /// Include sub-folders of `dir`.
    recursive: Option<bool>,
    library: Option<i64>,
    video: Option<bool>,
    /// Only photos without a meaningful date.
    undated: Option<bool>,
    /// Photos of this day in earlier years.
    memories: Option<NaiveDate>,
    area: Option<Area>,
}

/// Part of the map, as `south,west,north,east`.
#[derive(Debug, Deserialize, Serialize, Clone, Copy)]
#[serde(try_from = "String", into = "String")]
pub struct Area {
    south: f64,
    west: f64,
    north: f64,
    east: f64,
}

impl TryFrom<String> for Area {
    type Error = &'static str;
    fn try_from(s: String) -> Result<Self, Self::Error> {
        let sides: Vec<f64> = s
            .split(',')
            .filter_map(|v| v.trim().parse().ok())
            .filter(|v: &f64| v.is_finite())
            .collect();
        match sides[..] {
            [south, west, north, east] => Ok(Self {
                south,
                west,
                north,
                east,
            }),
            _ => Err("invalid area"),
        }
    }
}
impl From<Area> for String {
    fn from(a: Area) -> Self {
        format!("{},{},{},{}", a.south, a.west, a.north, a.east)
    }
}

impl Area {
    fn push(&self, b: &mut QueryBuilder<Sqlite>) {
        b.push(" AND p.latitude BETWEEN ")
            .push_bind(self.south)
            .push(" AND ")
            .push_bind(self.north);
        // An area across the date line starts in the east and ends in the west.
        let join = if self.west <= self.east { "AND" } else { "OR" };
        b.push(" AND (p.longitude >= ")
            .push_bind(self.west)
            .push(format!(" {join} p.longitude <= "))
            .push_bind(self.east)
            // Written by cameras that don't know where they are.
            .push(") AND (p.latitude <> 0 OR p.longitude <> 0)");
    }
}

/// Months and days that are remembered on a date, such as 12-31. The 29th of February has its
/// turn every year.
fn remembered(day: NaiveDate) -> Vec<String> {
    let mut days = vec![day.format("%m-%d").to_string()];
    if days[0] == "02-28" && !day.leap_year() {
        days.push("02-29".into());
    }
    days
}

impl Filter {
    fn push(&self, b: &mut QueryBuilder<Sqlite>) {
        b.push(format!(" WHERE {SHOWN}"));
        if let Some(a) = self.album {
            b.push(" AND p.file_id IN (SELECT file_id FROM photo_album_items WHERE album_id = ")
                .push_bind(a)
                .push(")");
        }
        if self.favorite == Some(true) {
            b.push(" AND p.favorite");
        }
        if let Some(l) = self.library {
            b.push(" AND p.library_id = ").push_bind(l);
        }
        if let Some(v) = self.video {
            b.push(" AND p.is_video = ").push_bind(v);
        }
        if let Some(d) = &self.dir {
            let d = d.trim_end_matches('/').to_string();
            b.push(" AND (f.dir = ").push_bind(d.clone());
            if self.recursive == Some(true) {
                b.push(" OR f.dir >= ")
                    .push_bind(format!("{d}/"))
                    .push(" AND f.dir < ")
                    .push_bind(format!("{d}0"));
            }
            b.push(")");
        }
        if let Some(day) = self.memories {
            b.push(" AND p.sort_at >= '0002-01-01' AND p.sort_at < ")
                .push_bind(format!("{:04}-01-01", day.year()))
                .push(" AND substr(p.sort_day, 6) IN (");
            let mut days = b.separated(", ");
            for d in remembered(day) {
                days.push_bind(d);
            }
            b.push(")");
        }
        if let Some(a) = &self.area {
            a.push(b);
        }
        if self.undated == Some(true) {
            b.push(" AND p.sort_at < '0002-01-01'");
        } else if self.album.is_none()
            && self.dir.is_none()
            && self.area.is_none()
            && self.favorite != Some(true)
        {
            // Hiding only affects the timeline; they stay in their folders and albums.
            b.push(
                " AND (p.sort_at >= '0002-01-01' OR NOT (SELECT undated_hidden FROM photo_settings))",
            );
        }
    }
    /// Tables that the conditions need.
    fn tables(&self) -> &'static str {
        if self.dir.is_some() {
            "photos p JOIN files f ON f.id = p.file_id"
        } else {
            "photos p"
        }
    }
    fn key(&self, prefix: &str) -> String {
        format!(
            "{prefix}:{}",
            serde_json::to_string(self).unwrap_or_default()
        )
    }
}

/// Items per day. The client derives the exact layout (and scroll height) of the whole
/// timeline from this, so any date can be reached without loading what's in between.
pub async fn buckets(State(app): State<AppState>, Query(f): Query<Filter>) -> JsonResult {
    hot(&app, f.key("buckets"), async {
        let mut b = QueryBuilder::new(format!("SELECT p.sort_day, count(*) FROM {}", f.tables()));
        f.push(&mut b);
        b.push(" GROUP BY p.sort_day ORDER BY p.sort_day DESC");
        let rows: Vec<(String, i64)> = b.build_query_as().fetch_all(&app.db).await?;
        Ok(json!(rows))
    })
    .await
}

#[derive(Deserialize)]
pub struct Range {
    from: NaiveDate,
    to: NaiveDate,
    #[serde(default)]
    offset: i64,
    limit: Option<i64>,
}

/// Items between two days (inclusive), newest first. `offset` only pages inside that
/// range, which the client keeps small.
pub async fn items(
    State(app): State<AppState>,
    Query(f): Query<Filter>,
    Query(r): Query<Range>,
) -> JsonResult {
    // Dates are compared as text, so they need a year of four digits.
    let day = |d: NaiveDate| match d.year() {
        ..=0 => "0001-01-01".into(),
        10_000.. => "9999-12-31".into(),
        _ => d.to_string(),
    };
    let mut b = QueryBuilder::new(format!("SELECT {ITEM}"));
    f.push(&mut b);
    // What comes after the day is a T and the time.
    b.push(" AND p.sort_at >= ")
        .push_bind(day(r.from))
        .push(" AND p.sort_at < ")
        .push_bind(day(r.to) + "U")
        .push(" ORDER BY p.sort_at DESC, p.file_id DESC LIMIT ")
        .push_bind(r.limit.unwrap_or(500).clamp(1, 2000))
        .push(" OFFSET ")
        .push_bind(r.offset.max(0));
    let rows = b.build().try_map(db::object).fetch_all(&app.db).await?;
    Ok(Json(json!(rows)))
}

/// Ids of a whole selection, for slideshows and downloads: `[[id, is it a video, rotation]]`.
pub async fn ids(State(app): State<AppState>, Query(f): Query<Filter>) -> ApiResult<Response> {
    // Few are rotated, so it is quicker to look at them apart.
    let turned: HashMap<i64, i64> =
        sqlx::query_as("SELECT id, rotation FROM files WHERE rotation <> 0")
            .fetch_all(&app.db)
            .await?
            .into_iter()
            .collect();
    // There can be a hundred thousand: a single text is several times quicker than as many rows.
    // The videos are the negative ones.
    let mut b = QueryBuilder::new(format!(
        "SELECT group_concat(CASE WHEN is_video THEN -file_id ELSE file_id END) FROM (
            SELECT p.file_id, p.is_video FROM {}",
        f.tables()
    ));
    f.push(&mut b);
    b.push(" ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 100000)");
    let ids: Option<String> = b.build_query_scalar().fetch_one(&app.db).await?;
    Ok((
        [(header::CONTENT_TYPE, "application/json")],
        id_list(ids.as_deref().unwrap_or_default(), &turned),
    )
        .into_response())
}

fn id_list(ids: &str, turned: &HashMap<i64, i64>) -> String {
    let mut json = String::with_capacity(ids.len() * 3 + 2);
    json.push('[');
    for id in ids.split(',').filter_map(|id| id.parse::<i64>().ok()) {
        if json.len() > 1 {
            json.push(',');
        }
        let file = id.abs();
        let rotation = turned.get(&file).copied().unwrap_or(0);
        // Writing to a text doesn't fail.
        let _ = write!(json, "[{file},{},{rotation}]", id < 0);
    }
    json.push(']');
    json
}

#[derive(Deserialize)]
pub struct Today {
    /// The client's day, which may not be the server's.
    date: NaiveDate,
}

/// What was photographed on this day in earlier years, with a few items of each.
pub async fn memories(State(app): State<AppState>, Query(q): Query<Today>) -> JsonResult {
    if !(1..=9999).contains(&q.date.year()) {
        return Err(AppError::bad("Invalid date"));
    }
    let filter = Filter {
        memories: Some(q.date),
        ..Default::default()
    };
    hot(&app, filter.key("memories"), async {
        let mut b = QueryBuilder::new(format!(
            "SELECT * FROM (SELECT i.*, substr(i.t, 1, 4) AS year, row_number() OVER w AS pos,
                count(*) OVER (PARTITION BY substr(i.t, 1, 4)) AS total FROM (SELECT {ITEM}"
        ));
        filter.push(&mut b);
        b.push(
            ") i WINDOW w AS (PARTITION BY substr(i.t, 1, 4) ORDER BY i.\"f:bool\" DESC, i.t, i.id))
             WHERE pos <= 12 ORDER BY year DESC, pos",
        );
        let rows = b.build().try_map(db::object).fetch_all(&app.db).await?;
        let mut years: Vec<Value> = Vec::new();
        for mut item in rows {
            let Some(fields) = item.as_object_mut() else {
                continue;
            };
            let mut take = |name| fields.remove(name).unwrap_or_default();
            let (year, total, _) = (take("year"), take("total"), take("pos"));
            let year: i32 = year.as_str().and_then(|y| y.parse().ok()).unwrap_or(0);
            if years.last().is_none_or(|y| y["year"] != year) {
                years.push(json!({ "year": year, "count": total, "items": [] }));
            }
            if let Some(items) = years.last_mut().and_then(|y| y["items"].as_array_mut()) {
                items.push(item);
            }
        }
        Ok(json!(years))
    })
    .await
}

#[derive(Deserialize)]
pub struct MapView {
    area: Area,
    zoom: f64,
}

/// Photos of part of the map, grouped so that their pictures don't cover each other.
pub async fn map(State(app): State<AppState>, Query(q): Query<MapView>) -> JsonResult {
    if !q.zoom.is_finite() {
        return Err(AppError::bad("Invalid zoom"));
    }
    // At each level the world is twice as wide, starting from 256 points; a picture takes 64.
    let cell = 360.0 / 2f64.powf(q.zoom.clamp(0.0, 20.0)) / 4.0;
    // Whole numbers of cells, also below zero.
    let mut b = QueryBuilder::new(
        "SELECT x.*, f.rotation FROM (
            SELECT count(*) AS n, avg(p.latitude), avg(p.longitude), min(p.latitude), min(p.longitude),
                max(p.latitude), max(p.longitude), CAST(substr(max(p.sort_at || ' ' || p.file_id), instr(max(p.sort_at || ' ' || p.file_id), ' ')) AS integer) AS cover
            FROM photos p WHERE p.still_id IS NULL",
    );
    q.area.push(&mut b);
    b.push(" GROUP BY CAST((p.latitude + 360) / ")
        .push_bind(cell)
        .push(" AS integer), CAST((p.longitude + 360) / ")
        .push_bind(cell)
        .push(
            " AS integer) ORDER BY n DESC, max(p.sort_at) DESC LIMIT 1000) x
             JOIN files f ON f.id = x.cover ORDER BY x.n DESC",
        );
    type Group = (i64, f64, f64, f64, f64, f64, f64, i64, i64);
    let groups: Vec<Group> = b.build_query_as().fetch_all(&app.db).await?;
    let groups: Vec<Value> = groups
        .into_iter()
        .map(
            |(count, latitude, longitude, south, west, north, east, cover, rotation)| {
                json!({ "count": count, "latitude": latitude, "longitude": longitude,
                    "area": Area { south, west, north, east }, "cover": cover, "rotation": rotation })
            },
        )
        .collect();
    type All = (i64, Option<f64>, Option<f64>, Option<f64>, Option<f64>);
    let (total, south, west, north, east): All = sqlx::query_as(
        "SELECT count(*), min(latitude), min(longitude), max(latitude), max(longitude) FROM photos
         WHERE still_id IS NULL AND latitude IS NOT NULL AND longitude IS NOT NULL AND (latitude <> 0 OR longitude <> 0)",
    )
    .fetch_one(&app.db)
    .await?;
    let area = match (south, west, north, east) {
        (Some(south), Some(west), Some(north), Some(east)) => Some(Area {
            south,
            west,
            north,
            east,
        }),
        _ => None,
    };
    Ok(Json(
        json!({ "total": total, "area": area, "groups": groups }),
    ))
}

pub async fn detail(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let row: Value = sqlx::query(
        "SELECT p.file_id AS id, f.name, f.path, f.dir, f.size, f.mtime, f.duration_ms, p.taken_at, p.corrected_at,
            p.sort_at < '0002-01-01' AS \"undated:bool\", p.is_video,
            p.width, p.height, p.camera_make, p.camera_model, p.lens, p.iso, p.aperture, p.exposure,
            p.focal_length, p.latitude, p.longitude, p.favorite, f.rotation,
            f.edits ->> 'title' AS title, f.edits ->> 'description' AS description,
            (SELECT m.file_id FROM photos m WHERE m.still_id = p.file_id LIMIT 1) AS motion,
            (SELECT json_group_array(json_object('id', a.id, 'name', a.name) ORDER BY a.id)
             FROM photo_album_items i JOIN photo_albums a ON a.id = i.album_id WHERE i.file_id = p.file_id) AS \"albums:json\"
         FROM photos p JOIN files f ON f.id = p.file_id WHERE p.file_id = $1")
    .bind(id).try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    Ok(Json(row))
}

#[derive(Deserialize)]
pub struct DayRange {
    from: NaiveDate,
    to: NaiveDate,
}

#[derive(Deserialize)]
pub struct Undated {
    hidden: bool,
    rules: Vec<DayRange>,
}

/// Date ranges whose photos count as undated, and what the timeline does with them.
pub async fn undated(State(app): State<AppState>) -> JsonResult {
    let row = sqlx::query(
        "SELECT undated_hidden AS hidden,
            (SELECT count(*) FROM photos WHERE sort_at < '0002-01-01' AND still_id IS NULL) AS total,
            (SELECT json_group_array(json_object('from', r.from_day, 'to', r.to_day, 'photos',
                (SELECT count(*) FROM photos p WHERE p.corrected_at IS NULL AND p.taken_at >= r.from_day AND p.taken_at < r.to_day || 'U'))
                ORDER BY r.from_day DESC, r.to_day DESC) FROM photo_undated_rules r) AS \"rules:json\"
         FROM photo_settings",
    )
    .try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    Ok(Json(row))
}

pub async fn set_undated(State(app): State<AppState>, Json(b): Json<Undated>) -> JsonResult {
    if b.rules.len() > 200 {
        return Err(AppError::bad("Too many date ranges"));
    }
    if b.rules
        .iter()
        .any(|r| r.from > r.to || r.from.year() < 1800 || r.to.year() > 9999)
    {
        return Err(AppError::bad("Invalid date range"));
    }
    let rules: Vec<_> = b.rules.iter().map(|r| (r.from, r.to)).collect();
    let mut tx = app.db.begin().await?;
    sqlx::query("UPDATE photo_settings SET undated_hidden = $1")
        .bind(b.hidden)
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM photo_undated_rules")
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO photo_undated_rules (from_day, to_day)
         SELECT value ->> 0, value ->> 1 FROM json_each($1) WHERE true ON CONFLICT DO NOTHING",
    )
    .bind(db::list(&rules))
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "UPDATE photos AS p SET sort_at = x.sort_at FROM (
            SELECT file_id, CASE WHEN EXISTS (
                SELECT 1 FROM photo_undated_rules WHERE substr(taken_at, 1, 10) BETWEEN from_day AND to_day)
                THEN '0001-01-01' || substr(taken_at, 11) ELSE taken_at END AS sort_at
            FROM photos WHERE corrected_at IS NULL) x
         WHERE p.file_id = x.file_id AND p.sort_at <> x.sort_at",
    )
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    app.invalidate();
    undated(State(app)).await
}

/// Whether dates can also be written into the files of the photo libraries.
pub async fn writable(State(app): State<AppState>) -> JsonResult {
    let folders: Vec<String> = sqlx::query_scalar(
        "SELECT f.path FROM library_folders f JOIN libraries l ON l.id = f.library_id
         WHERE l.kind = 'photos'",
    )
    .fetch_all(&app.db)
    .await?;
    let writable = folders
        .iter()
        .any(|p| nix::unistd::access(p.as_str(), nix::unistd::AccessFlags::W_OK).is_ok());
    Ok(Json(json!({ "writable": writable })))
}

#[derive(Deserialize, Clone, Copy, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum DateSource {
    /// The given date, and time if there is one; otherwise each photo keeps its time.
    Date,
    /// The date in the file name.
    Name,
    /// The file's own date, undoing a correction.
    File,
}

#[derive(Deserialize)]
pub struct DateChange {
    ids: Vec<i64>,
    source: DateSource,
    date: Option<NaiveDate>,
    time: Option<NaiveTime>,
    /// Also store the date inside the files.
    #[serde(default)]
    write: bool,
}

pub async fn set_dates(State(app): State<AppState>, Json(b): Json<DateChange>) -> JsonResult {
    if b.ids.len() > 1000 {
        return Err(AppError::bad("Too many photos in one request"));
    }
    if b.source == DateSource::File {
        let changed = sqlx::query(
            "UPDATE photos SET corrected_at = NULL
             WHERE file_id IN (SELECT value FROM json_each($1)) AND corrected_at IS NOT NULL",
        )
        .bind(db::list(&b.ids))
        .execute(&app.db)
        .await?
        .rows_affected();
        app.invalidate();
        return Ok(Json(
            json!({ "changed": changed, "skipped": b.ids.len() as u64 - changed, "written": 0, "failed": [] }),
        ));
    }
    let fixed = match (b.source, b.date) {
        (DateSource::Date, None) => return Err(AppError::bad("Choose a date")),
        (DateSource::Date, Some(d)) if !(1800..=9999).contains(&d.year()) => {
            return Err(AppError::bad("Invalid date"))
        }
        (DateSource::Date, d) => d,
        _ => None,
    };
    let rows: Vec<(i64, String, String, NaiveDateTime)> = sqlx::query_as(
        "SELECT p.file_id, f.path, f.name, COALESCE(p.corrected_at, p.taken_at)
         FROM photos p JOIN files f ON f.id = p.file_id WHERE p.file_id IN (SELECT value FROM json_each($1))",
    )
    .bind(db::list(&b.ids))
    .fetch_all(&app.db)
    .await?;
    let changes: Vec<(i64, String, String, NaiveDateTime)> = rows
        .into_iter()
        .filter_map(|(id, path, name, current)| {
            let (date, time) = match fixed {
                Some(d) => (d, b.time),
                None => dates::from_name(&name)?,
            };
            // EXIF has no fractions of a second.
            let time = time.unwrap_or_else(|| current.time());
            let date = date.and_time(time.with_nanosecond(0).unwrap_or(time));
            Some((id, path, name, date))
        })
        .collect();
    let stamps: Vec<(i64, String)> = changes.iter().map(|c| (c.0, db::local(c.3))).collect();
    sqlx::query(
        "UPDATE photos AS p SET corrected_at = u.value ->> 1 FROM json_each($1) u
         WHERE p.file_id = u.value ->> 0",
    )
    .bind(db::list(&stamps))
    .execute(&app.db)
    .await?;
    app.invalidate();

    let (mut written, mut failed) = (0, Vec::new());
    if b.write {
        let mut files = Vec::new();
        let mut names = Vec::new();
        for (_, path, name, date) in &changes {
            match app.roots.existing(path) {
                Ok(p) => {
                    files.push((p, *date));
                    names.push(name);
                }
                Err(e) => failed.push(json!({ "name": name, "error": e.message() })),
            }
        }
        match dates::write(&files).await {
            Ok(results) => {
                for (name, r) in names.iter().zip(results) {
                    match r {
                        Ok(()) => written += 1,
                        Err(error) => failed.push(json!({ "name": name, "error": error })),
                    }
                }
            }
            Err(e) => {
                tracing::warn!("writing photo dates: {e:#}");
                failed.extend(
                    names
                        .iter()
                        .map(|name| json!({ "name": name, "error": e.to_string() })),
                );
            }
        }
    }
    Ok(Json(json!({
        "changed": changes.len(),
        "skipped": b.ids.len().saturating_sub(changes.len()),
        "written": written,
        "failed": failed,
    })))
}

pub async fn folders(State(app): State<AppState>, Query(q): Query<music::Folder>) -> JsonResult {
    Ok(Json(json!(
        music::subfolders(&app, "photos", "photos", q.path()).await?
    )))
}

#[derive(Deserialize)]
pub struct Favorite {
    ids: Vec<i64>,
    favorite: bool,
}

pub async fn favorite(State(app): State<AppState>, Json(b): Json<Favorite>) -> JsonResult {
    sqlx::query(
        "UPDATE photos SET favorite = $2 WHERE file_id IN (SELECT value FROM json_each($1))",
    )
    .bind(db::list(&b.ids))
    .bind(b.favorite)
    .execute(&app.db)
    .await?;
    app.invalidate();
    Ok(ok())
}

pub async fn albums(State(app): State<AppState>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query(
        "SELECT a.id, a.name, count(i.file_id) AS count, min(p.sort_at) FILTER (WHERE p.sort_at >= '0002-01-01') AS start,
            max(p.sort_at) FILTER (WHERE p.sort_at >= '0002-01-01') AS finish,
            (SELECT x.file_id FROM photo_album_items x JOIN photos y ON y.file_id = x.file_id
             WHERE x.album_id = a.id ORDER BY y.sort_at DESC, y.file_id DESC LIMIT 1) AS cover
         FROM photo_albums a LEFT JOIN photo_album_items i ON i.album_id = a.id
         LEFT JOIN photos p ON p.file_id = i.file_id
         GROUP BY a.id ORDER BY a.updated_at DESC, a.id DESC").try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(rows)))
}

#[derive(Deserialize)]
pub struct NewAlbum {
    #[serde(flatten)]
    name: music::Name,
    #[serde(default)]
    ids: Vec<i64>,
}

const ADD: &str = "INSERT INTO photo_album_items (album_id, file_id)
    SELECT $1, file_id FROM photos WHERE file_id IN (SELECT value FROM json_each($2)) ON CONFLICT DO NOTHING";

pub async fn create_album(State(app): State<AppState>, Json(b): Json<NewAlbum>) -> JsonResult {
    let mut tx = app.db.begin().await?;
    let id: i64 = sqlx::query_scalar("INSERT INTO photo_albums (name) VALUES ($1) RETURNING id")
        .bind(b.name.get()?)
        .fetch_one(&mut *tx)
        .await?;
    sqlx::query(ADD)
        .bind(id)
        .bind(db::list(&b.ids))
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(json!({ "id": id })))
}

pub async fn rename_album(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<music::Name>,
) -> JsonResult {
    let r = sqlx::query("UPDATE photo_albums SET name = $2 WHERE id = $1")
        .bind(id)
        .bind(b.get()?)
        .execute(&app.db)
        .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    Ok(ok())
}

pub async fn delete_album(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    sqlx::query("DELETE FROM photo_albums WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?;
    app.invalidate();
    Ok(ok())
}

#[derive(Deserialize)]
pub struct Ids {
    ids: Vec<i64>,
}

async fn touch(app: &AppState, id: i64) -> Result<(), AppError> {
    let r = sqlx::query(concat!(
        "UPDATE photo_albums SET updated_at = ",
        now!(),
        " WHERE id = $1"
    ))
    .bind(id)
    .execute(&app.db)
    .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    Ok(())
}

pub async fn add_to_album(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Ids>,
) -> JsonResult {
    touch(&app, id).await?;
    let added = sqlx::query(ADD)
        .bind(id)
        .bind(db::list(&b.ids))
        .execute(&app.db)
        .await?
        .rows_affected();
    app.invalidate();
    Ok(Json(json!({ "added": added })))
}

pub async fn remove_from_album(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Ids>,
) -> JsonResult {
    touch(&app, id).await?;
    sqlx::query("DELETE FROM photo_album_items WHERE album_id = $1 AND file_id IN (SELECT value FROM json_each($2))")
        .bind(id)
        .bind(db::list(&b.ids))
        .execute(&app.db)
        .await?;
    app.invalidate();
    Ok(ok())
}

#[cfg(test)]
mod id_tests {
    use super::id_list;

    #[test]
    fn lists_of_ids() {
        let turned = [(7, 90), (9, 270)].into();
        assert_eq!(id_list("", &turned), "[]");
        assert_eq!(
            id_list("12,-7,9,8", &turned),
            "[[12,false,0],[7,true,90],[9,false,270],[8,false,0]]"
        );
    }
}
