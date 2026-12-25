//! Dashboard, search, server info and the event stream.
use super::{as_json, hot, titles, JsonResult, Query};
use crate::{db, scanner::parser::match_key, state::AppState};
use axum::{
    extract::State,
    response::sse::{Event, KeepAlive, Sse},
    Json,
};
use futures::{Stream, StreamExt};
use serde::Deserialize;
use serde_json::{json, Value};
use std::convert::Infallible;
use tokio_stream::wrappers::BroadcastStream;

pub async fn health(State(app): State<AppState>) -> JsonResult {
    sqlx::query("SELECT 1").execute(&app.db).await?;
    Ok(super::ok())
}

pub async fn events(
    State(app): State<AppState>,
) -> Sse<impl Stream<Item = Result<Event, Infallible>>> {
    let active: Vec<_> = app
        .scanner
        .active()
        .into_iter()
        .map(crate::events::Event::Job)
        .collect();
    let live = BroadcastStream::new(app.events.subscribe())
        // Lagging only loses intermediate progress.
        .filter_map(|e| async move { e.ok() });
    let stream = futures::stream::iter(active)
        .chain(live)
        .filter_map(|e| async move { Event::default().json_data(e).ok().map(Ok) });
    Sse::new(stream).keep_alive(KeepAlive::default())
}

pub async fn system(State(app): State<AppState>) -> JsonResult {
    let counts: Value = sqlx::query_scalar(&as_json(
        "SELECT (SELECT count(*) FROM titles WHERE category = 'movies') AS movies,
                (SELECT count(*) FROM titles WHERE category = 'shows') AS shows,
                (SELECT count(*) FROM titles WHERE category = 'documentaries') AS documentaries,
                (SELECT count(*) FROM tracks) AS tracks,
                (SELECT count(*) FROM photos WHERE still_id IS NULL) AS photos,
                (SELECT COALESCE(sum(size), 0)::bigint FROM files) AS bytes",
    ))
    .fetch_one(&app.db)
    .await?;
    Ok(Json(json!({
        "version": env!("CARGO_PKG_VERSION"),
        "tmdb": app.tmdb().key.is_some(),
        "music_metadata": app.cfg.music_metadata,
        "ffmpeg": app.ffmpeg_ok,
        "auth_enabled": app.auth_enabled(),
        "watch_errors": app.scanner.watcher.errors(),
        "counts": counts,
    })))
}

/// Unfinished videos, joined with their title and episode.
const PLAYABLE: &str =
    "f.id AS file_id, f.duration_ms, t.id AS title_id, t.title, t.kind, t.poster, t.backdrop,
    e.season, e.number, e.name AS episode, e.still";

pub async fn home(State(app): State<AppState>) -> JsonResult {
    hot(&app, "home".into(), async {
        let db = &app.db;
        let cards = |filter: &str| {
            as_json(&format!(
                "SELECT {} FROM titles t {} WHERE {filter} ORDER BY t.added_at DESC, t.id DESC LIMIT 20",
                titles::CARD, titles::CARD_JOIN
            ))
        };
        let progress = as_json(&format!(
            "SELECT DISTINCT ON (p.updated_at, f.id) p.updated_at, p.position_ms, {PLAYABLE}
             FROM playback_progress p JOIN files f ON f.id = p.file_id
             JOIN title_files tf ON tf.file_id = f.id JOIN titles t ON t.id = tf.title_id
             LEFT JOIN episodes e ON e.id = tf.episode_id
             WHERE NOT p.watched AND p.position_ms > 0
             ORDER BY p.updated_at DESC, f.id LIMIT 20"
        ));
        // The episode after the last watched one of each show.
        let next_up = as_json(&format!(
            "WITH last AS (
                SELECT DISTINCT ON (e.title_id) e.title_id, e.season, e.number, p.updated_at
                FROM playback_progress p JOIN title_files tf ON tf.file_id = p.file_id
                JOIN episodes e ON e.id = tf.episode_id
                WHERE p.watched ORDER BY e.title_id, p.updated_at DESC, e.season DESC, e.number DESC)
             SELECT last.updated_at, 0 AS position_ms, {PLAYABLE}
             FROM last JOIN titles t ON t.id = last.title_id
             JOIN LATERAL (
                SELECT e.*, tf.file_id FROM episodes e JOIN title_files tf ON tf.episode_id = e.id
                WHERE e.title_id = last.title_id AND (e.season, e.number) > (last.season, last.number)
                ORDER BY e.season, e.number, tf.id LIMIT 1) e ON true
             JOIN files f ON f.id = e.file_id
             LEFT JOIN playback_progress p ON p.file_id = f.id
             WHERE COALESCE(p.position_ms, 0) = 0 AND COALESCE(p.watched, false) = false
             ORDER BY last.updated_at DESC LIMIT 20"
        ));
        let (sql_movies, sql_shows, sql_docs) = (
            cards("t.category = 'movies'"),
            cards("t.category = 'shows'"),
            cards("t.category = 'documentaries'"),
        );
        let sql_albums = as_json(&format!(
            "SELECT {} ORDER BY a.added_at DESC, a.id DESC LIMIT 20", super::music::ALBUM
        ));
        // Without what has already been watched.
        let sql_watchlist = as_json(&format!(
            "SELECT {} FROM titles t {} WHERE t.watchlist_at IS NOT NULL AND c.watched < c.total
             ORDER BY t.watchlist_at DESC, t.id DESC LIMIT 20",
            titles::CARD, titles::CARD_JOIN
        ));
        // A selection for the top of the page that changes every day.
        let sql_featured = as_json(&format!(
            "SELECT t.id, t.kind, t.title, t.year, t.rating, t.runtime, t.genres, t.overview, t.poster,
                    t.backdrop, c.total, c.thumb_file AS file_id
             FROM titles t {}
             WHERE t.backdrop IS NOT NULL AND t.overview <> '' AND c.watched < c.total
             ORDER BY t.rating >= 6.5 DESC, md5(t.id::text || current_date::text) LIMIT 6",
            titles::CARD_JOIN
        ));
        let sql_photos = as_json(&format!(
            "SELECT {} WHERE p.still_id IS NULL AND p.sort_at >= '0002-01-01' ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 24", super::photos::ITEM
        ));
        let (progress, next, movies, shows, docs, albums, photos, featured, watchlist) = tokio::try_join!(
            sqlx::query_scalar::<_, Value>(&progress).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&next_up).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_movies).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_shows).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_docs).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_albums).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_photos).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_featured).fetch_all(db),
            sqlx::query_scalar::<_, Value>(&sql_watchlist).fetch_all(db),
        )?;
        Ok(json!({ "continue": progress, "next_up": next, "movies": movies, "shows": shows,
                   "documentaries": docs, "albums": albums, "photos": photos, "featured": featured,
                   "watchlist": watchlist }))
    })
    .await
}

#[derive(Deserialize)]
pub struct Search {
    q: String,
}

pub async fn search(State(app): State<AppState>, Query(s): Query<Search>) -> JsonResult {
    let q: String = s.q.trim().chars().take(200).collect();
    let empty = json!({ "titles": [], "artists": [], "albums": [], "tracks": [], "photos": [] });
    if q.is_empty() || q.contains('\0') {
        return Ok(Json(empty));
    }
    let ts = db::prefix_query(&q);
    let key = match_key(&q);
    let run = |sql: String, text: &str| {
        let (db, ts, q) = (app.db.clone(), ts.clone(), text.to_string());
        async move {
            sqlx::query_scalar::<_, Value>(&as_json(&sql))
                .bind(ts)
                .bind(q)
                .fetch_all(&db)
                .await
        }
    };
    // Full-text prefix match first, trigram similarity to forgive typos.
    let rank = |alias: &str, col: &str| {
        format!(
            "({alias}.search @@ to_tsquery('simple', $1) OR $2 <% {alias}.{col})
             ORDER BY ts_rank({alias}.search, to_tsquery('simple', $1)) + word_similarity($2, {alias}.{col}) DESC, {alias}.{col}"
        )
    };
    let (titles, artists, albums, tracks, photos) = tokio::try_join!(
        run(format!("SELECT {} FROM titles t {} WHERE {} LIMIT 30", titles::CARD, titles::CARD_JOIN, rank("t", "sort_title")), &key),
        run(format!("SELECT {} WHERE {} LIMIT 12", super::music::ARTIST, rank("r", "sort_name")), &key),
        run(format!("SELECT {} WHERE {} LIMIT 18", super::music::ALBUM, rank("a", "sort_title")), &key),
        run(format!("SELECT {} WHERE {} LIMIT 30", super::music::TRACK, rank("t", "sort_title")), &key),
        run(format!(
            // By file or folder name, ignoring the part above the library's own folder.
            "SELECT {} CROSS JOIN LATERAL (SELECT '%' || replace(replace(replace($2, '\\', '\\\\'), '%', '\\%'), '_', '\\_') || '%' AS pat) x
             WHERE $1::text IS NOT NULL AND p.still_id IS NULL AND f.path ILIKE x.pat AND EXISTS (
                SELECT 1 FROM library_folders lf WHERE lf.library_id = f.library_id
                AND starts_with(f.path, lf.path || '/') AND substr(f.path, length(lf.path) + 2) ILIKE x.pat)
             ORDER BY p.sort_at DESC LIMIT 30",
            super::photos::ITEM
        ), &q),
    )?;
    Ok(Json(
        json!({ "titles": titles, "artists": artists, "albums": albums, "tracks": tracks, "photos": photos }),
    ))
}
