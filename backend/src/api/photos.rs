//! Photo timeline, albums, folders and favourites.
use super::{as_json, hot, music, ok, JsonResult, Query};
use crate::{db, error::AppError, media_processing::dates, state::AppState};
use axum::{
    extract::{Path, State},
    Json,
};
use chrono::{Datelike, NaiveDate, NaiveDateTime, NaiveTime, Timelike};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sqlx::{Postgres, QueryBuilder};

/// Leaves out the clips of Live Photos, which are part of their photo.
pub const SHOWN: &str = "p.still_id IS NULL";

/// Compact grid item; short keys because timelines contain many of them. Undated photos
/// (see `photo_undated_rules`) have no `t` and sort as day 0001-01-01. `l` is the clip of a Live Photo.
pub const ITEM: &str =
    "p.file_id AS id, CASE WHEN p.sort_at >= '0002-01-01' THEN p.sort_at END AS t, p.width AS w, p.height AS h, p.placeholder AS p,
    p.is_video AS v, f.duration_ms AS d, p.favorite AS f, f.rotation AS r,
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
    fn push(&self, b: &mut QueryBuilder<Postgres>) {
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

/// Months and days that are remembered on a date, as 1231 for December 31. The 29th of
/// February has its turn every year.
fn remembered(day: NaiveDate) -> Vec<i32> {
    let mut days = vec![(day.month() * 100 + day.day()) as i32];
    if days[0] == 228 && !day.leap_year() {
        days.push(229);
    }
    days
}

impl Filter {
    fn push(&self, b: &mut QueryBuilder<Postgres>) {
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
                b.push(" OR f.dir LIKE ")
                    .push_bind(format!("{}/%", db::like_escape(&d)));
            }
            b.push(")");
        }
        if let Some(day) = self.memories {
            b.push(" AND p.sort_at >= '0002-01-01' AND p.sort_at < make_date(")
                .push_bind(day.year())
                .push(", 1, 1) AND EXTRACT(MONTH FROM p.sort_day) * 100 + EXTRACT(DAY FROM p.sort_day) = ANY(")
                .push_bind(remembered(day))
                .push(")");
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
        let from = if f.dir.is_some() {
            "photos p JOIN files f ON f.id = p.file_id"
        } else {
            "photos p"
        };
        let mut b = QueryBuilder::new(format!(
            "SELECT to_jsonb(ARRAY[to_jsonb(p.sort_day), to_jsonb(count(*))]) FROM {from}"
        ));
        f.push(&mut b);
        b.push(" GROUP BY p.sort_day ORDER BY p.sort_day DESC");
        let rows: Vec<Value> = b.build_query_scalar().fetch_all(&app.db).await?;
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
    let mut b = QueryBuilder::new(format!("SELECT to_jsonb(x) FROM (SELECT {ITEM}"));
    f.push(&mut b);
    b.push(" AND p.sort_at >= ")
        .push_bind(r.from.and_time(Default::default()))
        .push(" AND p.sort_at < ")
        .push_bind(r.to.succ_opt().unwrap_or(r.to).and_time(Default::default()))
        .push(" ORDER BY p.sort_at DESC, p.file_id DESC LIMIT ")
        .push_bind(r.limit.unwrap_or(500).clamp(1, 2000))
        .push(" OFFSET ")
        .push_bind(r.offset.max(0))
        .push(") x");
    let rows: Vec<Value> = b.build_query_scalar().fetch_all(&app.db).await?;
    Ok(Json(json!(rows)))
}

/// Ids of a whole selection, for slideshows and downloads.
pub async fn ids(State(app): State<AppState>, Query(f): Query<Filter>) -> JsonResult {
    let mut b = QueryBuilder::new(
        "SELECT p.file_id, p.is_video, f.rotation FROM photos p JOIN files f ON f.id = p.file_id",
    );
    f.push(&mut b);
    b.push(" ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 100000");
    let rows: Vec<(i64, bool, i16)> = b.build_query_as().fetch_all(&app.db).await?;
    Ok(Json(json!(rows)))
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
            "SELECT jsonb_build_object('year', year, 'count', max(n), 'items', jsonb_agg(item ORDER BY pos))
             FROM (SELECT to_jsonb(i) - 'year' AS item, year, row_number() OVER w AS pos, count(*) OVER (PARTITION BY year) AS n
                FROM (SELECT EXTRACT(YEAR FROM i.t::date)::int AS year, i.* FROM (SELECT {ITEM}"
        ));
        filter.push(&mut b);
        b.push(
            ") i) i WINDOW w AS (PARTITION BY year ORDER BY f DESC, t, id)) x WHERE pos <= 12
             GROUP BY year ORDER BY year DESC",
        );
        let rows: Vec<Value> = b.build_query_scalar().fetch_all(&app.db).await?;
        Ok(json!(rows))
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
    let mut b = QueryBuilder::new(
        "SELECT jsonb_build_object('count', count(*), 'latitude', avg(p.latitude), 'longitude', avg(p.longitude),
            'area', concat_ws(',', min(p.latitude), min(p.longitude), max(p.latitude), max(p.longitude)),
            'cover', (array_agg(p.file_id ORDER BY p.sort_at DESC, p.file_id DESC))[1],
            'rotation', (array_agg(f.rotation ORDER BY p.sort_at DESC, p.file_id DESC))[1])
         FROM photos p JOIN files f ON f.id = p.file_id WHERE p.still_id IS NULL",
    );
    q.area.push(&mut b);
    b.push(" GROUP BY floor(p.latitude / ")
        .push_bind(cell)
        .push("), floor(p.longitude / ")
        .push_bind(cell)
        .push(") ORDER BY count(*) DESC LIMIT 1000");
    let groups: Vec<Value> = b.build_query_scalar().fetch_all(&app.db).await?;
    let all: Value = sqlx::query_scalar(
        "SELECT jsonb_build_object('total', count(*),
            'area', CASE WHEN count(*) > 0 THEN concat_ws(',', min(latitude), min(longitude), max(latitude), max(longitude)) END)
         FROM photos WHERE still_id IS NULL AND latitude IS NOT NULL AND longitude IS NOT NULL AND (latitude <> 0 OR longitude <> 0)",
    )
    .fetch_one(&app.db)
    .await?;
    Ok(Json(
        json!({ "total": all["total"], "area": all["area"], "groups": groups }),
    ))
}

pub async fn detail(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let row: Value = sqlx::query_scalar(&as_json(
        "SELECT p.file_id AS id, f.name, f.path, f.dir, f.size, f.mtime, f.duration_ms, p.taken_at, p.corrected_at,
            p.sort_at < '0002-01-01' AS undated, p.is_video,
            p.width, p.height, p.camera_make, p.camera_model, p.lens, p.iso, p.aperture, p.exposure,
            p.focal_length, p.latitude, p.longitude, p.favorite, f.rotation,
            (SELECT m.file_id FROM photos m WHERE m.still_id = p.file_id LIMIT 1) AS motion,
            (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name)), '[]')
             FROM photo_album_items i JOIN photo_albums a ON a.id = i.album_id WHERE i.file_id = p.file_id) AS albums
         FROM photos p JOIN files f ON f.id = p.file_id WHERE p.file_id = $1",
    ))
    .bind(id)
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
    let row: Value = sqlx::query_scalar(
        "SELECT jsonb_build_object(
            'hidden', (SELECT undated_hidden FROM photo_settings),
            'total', (SELECT count(*) FROM photos WHERE sort_at < '0002-01-01' AND still_id IS NULL),
            'rules', (SELECT COALESCE(jsonb_agg(jsonb_build_object('from', r.from_day, 'to', r.to_day, 'photos',
                (SELECT count(*) FROM photos p WHERE p.corrected_at IS NULL AND p.taken_at >= r.from_day AND p.taken_at < r.to_day + 1))
                ORDER BY r.from_day DESC, r.to_day DESC), '[]') FROM photo_undated_rules r))",
    )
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
    let (from, to): (Vec<_>, Vec<_>) = b.rules.iter().map(|r| (r.from, r.to)).unzip();
    let mut tx = app.db.begin().await?;
    // Photos indexed meanwhile wait, so that none is stored with the previous rules.
    sqlx::query("LOCK TABLE photos IN SHARE ROW EXCLUSIVE MODE")
        .execute(&mut *tx)
        .await?;
    sqlx::query("UPDATE photo_settings SET undated_hidden = $1")
        .bind(b.hidden)
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM photo_undated_rules")
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO photo_undated_rules (from_day, to_day)
         SELECT * FROM unnest($1::date[], $2::date[]) ON CONFLICT DO NOTHING",
    )
    .bind(from)
    .bind(to)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "UPDATE photos SET sort_at = photo_sort_at(taken_at)
         WHERE corrected_at IS NULL AND sort_at <> photo_sort_at(taken_at)",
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
             WHERE file_id = ANY($1) AND corrected_at IS NOT NULL",
        )
        .bind(&b.ids)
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
         FROM photos p JOIN files f ON f.id = p.file_id WHERE p.file_id = ANY($1)",
    )
    .bind(&b.ids)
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
    let (ids, stamps): (Vec<i64>, Vec<NaiveDateTime>) = changes.iter().map(|c| (c.0, c.3)).unzip();
    sqlx::query(
        "UPDATE photos p SET corrected_at = u.at FROM unnest($1::bigint[], $2::timestamp[]) u(id, at)
         WHERE p.file_id = u.id",
    )
    .bind(ids)
    .bind(stamps)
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
    sqlx::query("UPDATE photos SET favorite = $2 WHERE file_id = ANY($1)")
        .bind(&b.ids)
        .bind(b.favorite)
        .execute(&app.db)
        .await?;
    app.invalidate();
    Ok(ok())
}

pub async fn albums(State(app): State<AppState>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query_scalar(&as_json(
        "SELECT a.id, a.name, count(i.file_id) AS count, min(p.sort_at) FILTER (WHERE p.sort_at >= '0002-01-01') AS start,
            max(p.sort_at) FILTER (WHERE p.sort_at >= '0002-01-01') AS finish,
            (array_agg(p.file_id ORDER BY p.sort_at DESC))[1] AS cover
         FROM photo_albums a LEFT JOIN photo_album_items i ON i.album_id = a.id
         LEFT JOIN photos p ON p.file_id = i.file_id
         GROUP BY a.id ORDER BY a.updated_at DESC, a.id DESC",
    ))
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
    SELECT $1, file_id FROM photos WHERE file_id = ANY($2) ON CONFLICT DO NOTHING";

pub async fn create_album(State(app): State<AppState>, Json(b): Json<NewAlbum>) -> JsonResult {
    let mut tx = app.db.begin().await?;
    let id: i64 = sqlx::query_scalar("INSERT INTO photo_albums (name) VALUES ($1) RETURNING id")
        .bind(b.name.get()?)
        .fetch_one(&mut *tx)
        .await?;
    sqlx::query(ADD)
        .bind(id)
        .bind(&b.ids)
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
    let r = sqlx::query("UPDATE photo_albums SET updated_at = now() WHERE id = $1")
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
        .bind(&b.ids)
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
    sqlx::query("DELETE FROM photo_album_items WHERE album_id = $1 AND file_id = ANY($2)")
        .bind(id)
        .bind(&b.ids)
        .execute(&app.db)
        .await?;
    app.invalidate();
    Ok(ok())
}
