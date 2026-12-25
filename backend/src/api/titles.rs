//! Movies, shows and documentaries.
use super::{as_json, hot, ok, page, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    media_processing::images,
    metadata::{artwork, tmdb},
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
use sqlx::{Postgres, QueryBuilder};

/// Columns of a poster card. `total`/`watched` count episodes (1 for a movie).
pub const CARD: &str =
    "t.id, t.kind, t.category, t.title, t.year, t.rating, t.poster, t.match_state,
    c.total, c.watched, c.thumb_file";
pub const CARD_JOIN: &str = "LEFT JOIN LATERAL (
    SELECT count(DISTINCT COALESCE(f.episode_id, 0)) AS total,
           count(DISTINCT COALESCE(f.episode_id, 0)) FILTER (WHERE p.watched) AS watched,
           min(f.file_id) AS thumb_file
    FROM title_files f LEFT JOIN playback_progress p ON p.file_id = f.file_id
    WHERE f.title_id = t.id) c ON true";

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
    /// Column, SQL type, comparison and direction for keyset pagination.
    fn keyset(self) -> (&'static str, &'static str, &'static str, &'static str) {
        match self {
            Self::Title => ("t.sort_title", "text", ">", "ASC"),
            Self::Added => ("t.added_at", "timestamptz", "<", "DESC"),
            Self::Year => ("t.year", "int", "<", "DESC"),
            Self::Rating => ("t.rating", "real", "<", "DESC"),
        }
    }
}

pub async fn list(State(app): State<AppState>, Query(q): Query<List>) -> JsonResult {
    let limit = page(q.limit);
    let (col, ty, cmp, dir) = q.sort.keyset();
    let filters = |b: &mut QueryBuilder<Postgres>| {
        b.push(" WHERE t.category = ").push_bind(q.category.clone());
        if let Some(l) = q.library {
            b.push(" AND t.library_id = ").push_bind(l);
        }
        if let Some(g) = &q.genre {
            b.push(" AND t.genres @> ").push_bind(vec![g.clone()]);
        }
        if q.unwatched {
            b.push(
                " AND EXISTS (SELECT 1 FROM title_files f LEFT JOIN playback_progress p ON p.file_id = f.file_id
                   WHERE f.title_id = t.id AND p.watched IS NOT TRUE)",
            );
        }
    };
    let mut b = QueryBuilder::new(format!(
        "SELECT to_jsonb(x) FROM (SELECT {CARD}, ({col})::text AS sort_value FROM titles t {CARD_JOIN}"
    ));
    filters(&mut b);
    if let Some(c) = &q.cursor {
        let (value, id): (String, i64) =
            db::decode_cursor(c).ok_or_else(|| AppError::bad("Invalid cursor"))?;
        b.push(format!(" AND ({col}, t.id) {cmp} ("))
            .push_bind(value)
            .push(format!("::{ty}, "))
            .push_bind(id)
            .push(")");
    }
    b.push(format!(" ORDER BY {col} {dir}, t.id {dir} LIMIT "))
        .push_bind(limit)
        .push(") x");
    let items: Vec<Value> = b.build_query_scalar().fetch_all(&app.db).await?;

    let total: Option<i64> = if q.cursor.is_none() {
        let mut b = QueryBuilder::new("SELECT count(*) FROM titles t");
        filters(&mut b);
        Some(b.build_query_scalar().fetch_one(&app.db).await?)
    } else {
        None
    };
    Ok(Json(
        json!({ "next": next_cursor(&items, limit), "items": items, "total": total }),
    ))
}

/// Cursor for the page after `items`, whose rows carry `sort_value` and `id`.
pub fn next_cursor(items: &[Value], limit: i64) -> Option<String> {
    let last = items.last().filter(|_| items.len() as i64 == limit)?;
    db::encode_cursor(&(last["sort_value"].as_str()?, last["id"].as_i64()?))
}

#[derive(Deserialize)]
pub struct Category {
    category: String,
}

pub async fn genres(State(app): State<AppState>, Query(q): Query<Category>) -> JsonResult {
    hot(&app, format!("genres:{}", q.category), async {
        let g: Vec<String> = sqlx::query_scalar(
            "SELECT DISTINCT unnest(genres) AS g FROM titles WHERE category = $1 ORDER BY g",
        )
        .bind(&q.category)
        .fetch_all(&app.db)
        .await?;
        Ok(json!(g))
    })
    .await
}

pub async fn detail(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let mut title: Value = sqlx::query_scalar(&as_json(
        "SELECT t.id, t.library_id, t.category, t.kind, t.parsed_title, t.parsed_year, t.title, t.original_title,
            t.year, t.overview, t.tagline, t.runtime, t.rating, t.certification, t.release_date, t.genres,
            t.cast_members AS cast, t.poster, t.backdrop, t.tmdb_id, t.match_state, t.locked,
            t.watchlist_at IS NOT NULL AS watchlist
         FROM titles t WHERE t.id = $1",
    ))
    .bind(id)
    .fetch_one(&app.db)
    .await?;
    let seasons = as_json(
        "SELECT number, name, overview, poster FROM seasons WHERE title_id = $1 ORDER BY number",
    );
    let episodes = as_json(
        "SELECT id, season, number, name, overview, still, air_date, runtime, rating
         FROM episodes WHERE title_id = $1 ORDER BY season, number",
    );
    let files = as_json(
        "SELECT f.id, f.path, f.size, f.duration_ms, f.streams, f.scan_error AS error, tf.episode_id, tf.quality,
            COALESCE(p.position_ms, 0) AS position_ms, COALESCE(p.watched, false) AS watched
         FROM title_files tf JOIN files f ON f.id = tf.file_id
         LEFT JOIN playback_progress p ON p.file_id = f.id
         WHERE tf.title_id = $1 ORDER BY f.size DESC",
    );
    let (seasons, episodes, files) = tokio::try_join!(
        sqlx::query_scalar::<_, Value>(&seasons)
            .bind(id)
            .fetch_all(&app.db),
        sqlx::query_scalar::<_, Value>(&episodes)
            .bind(id)
            .fetch_all(&app.db),
        sqlx::query_scalar::<_, Value>(&files)
            .bind(id)
            .fetch_all(&app.db),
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
    .bind(genres)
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
    let rows: Vec<Value> = sqlx::query_scalar(&as_json(&format!(
        "SELECT {CARD} FROM titles t {CARD_JOIN} WHERE t.watchlist_at IS NOT NULL
         ORDER BY t.watchlist_at DESC, t.id DESC"
    )))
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
        "UPDATE titles SET watchlist_at = CASE WHEN $2 THEN COALESCE(watchlist_at, now()) END WHERE id = $1",
    )
    .bind(id)
    .bind(b.listed)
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
        "INSERT INTO playback_progress (file_id, watched)
         SELECT DISTINCT tf.file_id, $2 FROM title_files tf LEFT JOIN episodes e ON e.id = tf.episode_id
         WHERE tf.title_id = $1 AND ($3::int IS NULL OR e.season = $3) AND ($4::bigint IS NULL OR e.id = $4)
         ON CONFLICT (file_id) DO UPDATE SET watched = EXCLUDED.watched, position_ms = 0, updated_at = now()",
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
