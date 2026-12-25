//! Movies, shows and documentaries.
use super::{hot, ok, page, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    media_processing::images,
    metadata::{artwork, tmdb},
    now,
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

/// Episodes of the title `t`, 1 for a movie.
pub const TOTAL: &str =
    "(SELECT count(DISTINCT COALESCE(x.episode_id, 0)) FROM title_files x WHERE x.title_id = t.id)";
/// Those that have been watched, in any of their files.
pub const WATCHED: &str = "(SELECT count(DISTINCT COALESCE(x.episode_id, 0)) FROM title_files x
    JOIN playback_progress y ON y.file_id = x.file_id WHERE x.title_id = t.id AND y.watched)";
pub const FIRST_FILE: &str = "(SELECT min(x.file_id) FROM title_files x WHERE x.title_id = t.id)";
/// Columns of a poster card, from `titles t`. `total` and `watched` can also be used to filter.
pub const CARD: &str = "t.id, t.kind, t.category, t.title, t.year, t.rating, t.poster, t.match_state,
    (SELECT count(DISTINCT COALESCE(x.episode_id, 0)) FROM title_files x WHERE x.title_id = t.id) AS total,
    (SELECT count(DISTINCT COALESCE(x.episode_id, 0)) FROM title_files x
        JOIN playback_progress y ON y.file_id = x.file_id WHERE x.title_id = t.id AND y.watched) AS watched,
    (SELECT min(x.file_id) FROM title_files x WHERE x.title_id = t.id) AS thumb_file";

#[derive(Deserialize)]
pub struct List {
    category: String,
    library: Option<i64>,
    #[serde(default)]
    sort: Sort,
    genre: Option<String>,
    #[serde(default)]
    unwatched: bool,
    cursor: Option<String>,
    limit: Option<i64>,
}

#[derive(Deserialize, Default, Clone, Copy)]
#[serde(rename_all = "snake_case")]
pub enum Sort {
    #[default]
    Title,
    Added,
    Year,
    Rating,
}

impl Sort {
    /// Column, comparison and direction for keyset pagination.
    fn keyset(self) -> (&'static str, &'static str, &'static str) {
        match self {
            Self::Title => ("t.sort_title", ">", "ASC"),
            Self::Added => ("t.added_at", "<", "DESC"),
            Self::Year => ("t.year", "<", "DESC"),
            Self::Rating => ("t.rating", "<", "DESC"),
        }
    }
}

pub async fn list(State(app): State<AppState>, Query(q): Query<List>) -> JsonResult {
    let limit = page(q.limit);
    let (col, cmp, dir) = q.sort.keyset();
    let filters = |b: &mut QueryBuilder<Sqlite>| {
        b.push(" WHERE t.category = ").push_bind(q.category.clone());
        if let Some(l) = q.library {
            b.push(" AND t.library_id = ").push_bind(l);
        }
        if let Some(g) = &q.genre {
            b.push(" AND EXISTS (SELECT 1 FROM json_each(t.genres) WHERE value = ")
                .push_bind(g.clone())
                .push(")");
        }
        if q.unwatched {
            b.push(
                " AND EXISTS (SELECT 1 FROM title_files f LEFT JOIN playback_progress p ON p.file_id = f.file_id
                   WHERE f.title_id = t.id AND p.watched IS NOT TRUE)",
            );
        }
    };
    let mut b = QueryBuilder::new(format!("SELECT {CARD}, {col} AS sort_value FROM titles t"));
    filters(&mut b);
    if let Some(c) = &q.cursor {
        b.push(format!(" AND ({col}, t.id) {cmp} "));
        after(&mut b, c)?;
    }
    b.push(format!(" ORDER BY {col} {dir}, t.id {dir} LIMIT "))
        .push_bind(limit);
    let mut items = b.build().try_map(db::object).fetch_all(&app.db).await?;
    let next = next_cursor(&mut items, limit);

    let total: Option<i64> = if q.cursor.is_none() {
        let mut b = QueryBuilder::new("SELECT count(*) FROM titles t");
        filters(&mut b);
        Some(b.build_query_scalar().fetch_one(&app.db).await?)
    } else {
        None
    };
    Ok(Json(
        json!({ "next": next, "items": items, "total": total }),
    ))
}

/// Cursor for the page after `items`, whose rows carry `sort_value` and `id`. The value is sent
/// as text, whatever it is.
pub fn next_cursor(items: &mut [Value], limit: i64) -> Option<String> {
    let last = items.last().filter(|_| items.len() as i64 == limit);
    let next = last.and_then(|l| db::encode_cursor(&(&l["sort_value"], l["id"].as_i64()?)));
    for item in items {
        if !item["sort_value"].is_string() {
            item["sort_value"] = item["sort_value"].to_string().into();
        }
    }
    next
}

/// Adds the value and the id of a cursor to a comparison.
pub fn after(b: &mut QueryBuilder<Sqlite>, cursor: &str) -> ApiResult<()> {
    let invalid = || AppError::bad("Invalid cursor");
    let (value, id): (Value, i64) = db::decode_cursor(cursor).ok_or_else(invalid)?;
    b.push("(");
    match value {
        Value::String(s) => b.push_bind(s),
        Value::Number(n) if n.is_i64() => b.push_bind(n.as_i64()),
        // Ratings are short numbers: 7.3 has to be the same 7.3 that is stored.
        Value::Number(n) => b.push_bind(n.as_f64().map(|n| f64::from(n as f32))),
        _ => return Err(invalid()),
    };
    b.push(", ").push_bind(id).push(")");
    Ok(())
}

#[derive(Deserialize)]
pub struct Category {
    category: String,
}

pub async fn genres(State(app): State<AppState>, Query(q): Query<Category>) -> JsonResult {
    hot(&app, format!("genres:{}", q.category), async {
        let g: Vec<String> = sqlx::query_scalar(
            "SELECT DISTINCT g.value FROM titles, json_each(genres) g WHERE category = $1 ORDER BY 1",
        )
        .bind(&q.category)
        .fetch_all(&app.db)
        .await?;
        Ok(json!(g))
    })
    .await
}

pub async fn detail(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let mut title: Value = sqlx::query(
        "SELECT t.id, t.library_id, t.category, t.kind, t.parsed_title, t.parsed_year, t.title, t.original_title,
            t.year, t.overview, t.tagline, t.runtime, t.rating, t.certification, t.release_date,
            t.genres AS \"genres:json\", t.cast_members AS \"cast:json\", t.poster, t.backdrop, t.tmdb_id, t.match_state, t.locked,
            t.watchlist_at IS NOT NULL AS \"watchlist:bool\"
         FROM titles t WHERE t.id = $1")
    .bind(id).try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    let rows = |sql: &'static str| {
        sqlx::query(sql)
            .bind(id)
            .try_map(db::object)
            .fetch_all(&app.db)
    };
    let (seasons, episodes, files) = tokio::try_join!(
        rows("SELECT number, name, overview, poster FROM seasons WHERE title_id = $1 ORDER BY number"),
        rows(
            "SELECT id, season, number, name, overview, still, air_date, runtime, rating
             FROM episodes WHERE title_id = $1 ORDER BY season, number"
        ),
        rows(
            "SELECT f.id, f.path, f.size, f.duration_ms, f.streams AS \"streams:json\", f.scan_error AS error,
                tf.episode_id, tf.quality, COALESCE(p.position_ms, 0) AS position_ms,
                COALESCE(p.watched, false) AS \"watched:bool\"
             FROM title_files tf JOIN files f ON f.id = tf.file_id
             LEFT JOIN playback_progress p ON p.file_id = f.id
             WHERE tf.title_id = $1 ORDER BY f.size DESC, f.id"
        ),
    )?;
    title["seasons"] = seasons.into();
    title["episodes"] = episodes.into();
    title["files"] = files.into();
    Ok(Json(title))
}

#[derive(Deserialize)]
pub struct Edit {
    title: String,
    year: Option<i32>,
    overview: Option<String>,
    tagline: Option<String>,
    certification: Option<String>,
    rating: Option<f32>,
    genres: Vec<String>,
}

/// Manual edits lock the title so that automatic refreshes don't undo them.
pub async fn edit(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Edit>,
) -> JsonResult {
    let title = b.title.trim();
    if title.is_empty() {
        return Err(AppError::bad("The title can't be empty"));
    }
    let genres: Vec<&str> = b
        .genres
        .iter()
        .map(|g| g.trim())
        .filter(|g| !g.is_empty())
        .collect();
    let n = sqlx::query(
        "UPDATE titles SET title = $2, sort_title = $3, year = $4, overview = NULLIF($5, ''),
            tagline = NULLIF($6, ''), certification = NULLIF($7, ''), rating = $8, genres = $9, locked = true
         WHERE id = $1",
    )
    .bind(id)
    .bind(title)
    .bind(sort_key(title))
    .bind(b.year.unwrap_or(0).clamp(0, 9999))
    .bind(b.overview)
    .bind(b.tagline)
    .bind(b.certification)
    .bind(b.rating.unwrap_or(0.0).clamp(0.0, 10.0))
    .bind(db::list(&genres))
    .execute(&app.db)
    .await?
    .rows_affected();
    if n == 0 {
        return Err(AppError::NotFound);
    }
    app.invalidate();
    Ok(ok())
}

/// Titles saved to watch later, the latest first.
pub async fn watchlist(State(app): State<AppState>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query(&format!(
        "SELECT {CARD} FROM titles t WHERE t.watchlist_at IS NOT NULL
         ORDER BY t.watchlist_at DESC, t.id DESC"
    ))
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(rows)))
}

#[derive(Deserialize)]
pub struct Listed {
    listed: bool,
}

pub async fn set_watchlist(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Listed>,
) -> JsonResult {
    let n = sqlx::query(
        "UPDATE titles SET watchlist_at = CASE WHEN $2 THEN COALESCE(watchlist_at, $3) END WHERE id = $1",
    )
    .bind(id)
    .bind(b.listed)
    .bind(db::utc(chrono::Utc::now()))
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
    q: String,
    year: Option<i32>,
}

async fn kind(app: &AppState, id: i64) -> ApiResult<String> {
    Ok(sqlx::query_scalar("SELECT kind FROM titles WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?)
}

pub async fn candidates(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Query(q): Query<Candidates>,
) -> JsonResult {
    let kind = kind(&app, id).await?;
    Ok(Json(json!(
        tmdb::search(&app, &kind, q.q.trim(), q.year).await?
    )))
}

#[derive(Deserialize)]
pub struct FixMatch {
    tmdb_id: i64,
}

pub async fn fix_match(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<FixMatch>,
) -> JsonResult {
    tmdb::apply(&app, id, b.tmdb_id).await?;
    Ok(ok())
}

pub async fn refresh(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    tmdb::identify(&app, id).await?;
    app.invalidate();
    Ok(ok())
}

#[derive(Deserialize)]
pub struct Watched {
    watched: bool,
    season: Option<i32>,
    episode_id: Option<i64>,
}

pub async fn watched(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Watched>,
) -> JsonResult {
    sqlx::query(
        concat!("INSERT INTO playback_progress (file_id, watched)
         SELECT DISTINCT tf.file_id, $2 FROM title_files tf LEFT JOIN episodes e ON e.id = tf.episode_id
         WHERE tf.title_id = $1 AND ($3 IS NULL OR e.season = $3) AND ($4 IS NULL OR e.id = $4)
         ON CONFLICT (file_id) DO UPDATE SET watched = EXCLUDED.watched, position_ms = 0, updated_at = ", now!()),
    )
    .bind(id)
    .bind(b.watched)
    .bind(b.season)
    .bind(b.episode_id)
    .execute(&app.db)
    .await?;
    app.invalidate();
    Ok(ok())
}

/// Stores an uploaded image and returns its artwork name.
pub async fn save_upload(app: &AppState, prefix: &str, body: Bytes) -> ApiResult<String> {
    // A new name each time, because artwork is cached as immutable.
    let name = format!("{prefix}-{}.webp", uuid::Uuid::new_v4());
    let dest = artwork::path(app, &name);
    tokio::task::spawn_blocking(move || images::save_artwork(&body, 1000, &dest))
        .await?
        .map_err(|_| AppError::bad("The file is not a supported image"))?;
    Ok(name)
}

pub async fn poster(State(app): State<AppState>, Path(id): Path<i64>, body: Bytes) -> JsonResult {
    kind(&app, id).await?;
    let name = save_upload(&app, "poster", body).await?;
    sqlx::query("UPDATE titles SET poster = $2, locked = true WHERE id = $1")
        .bind(id)
        .bind(&name)
        .execute(&app.db)
        .await?;
    app.invalidate();
    Ok(Json(json!({ "poster": name })))
}
