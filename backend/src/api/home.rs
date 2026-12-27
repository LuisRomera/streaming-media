//! Dashboard, search, server info and the event stream.
use super::{hot, titles, JsonResult, Query};
use crate::{
    config::Config,
    daily,
    db::{self, Db},
    search,
    state::AppState,
};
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

/// Where the apps can find this server away from home: what the settings say, or Tailscale.
/// Inside Docker its network can't be seen, so there it has to be in the settings.
fn remote_url(cfg: &Config) -> Option<String> {
    cfg.remote_url.clone().or_else(|| {
        let ip = crate::os::tailscale().filter(|_| !cfg.bind_addr.ip().is_loopback())?;
        Some(format!("http://{ip}:{}", cfg.bind_addr.port()))
    })
}

/// The exit nodes of Tailscale, for the phones, which can use one but not list them. Nothing can be
/// changed from here. Empty if this server can't see Tailscale, as inside Docker.
pub async fn vpn() -> JsonResult {
    let vpn = crate::vpn::state().await.unwrap_or_else(|e| {
        tracing::warn!("{e:#}");
        Default::default()
    });
    Ok(Json(json!(vpn)))
}

pub async fn system(State(app): State<AppState>) -> JsonResult {
    let counts: Value = sqlx::query(
        "SELECT (SELECT count(*) FROM titles WHERE category = 'movies') AS movies,
                (SELECT count(*) FROM titles WHERE category = 'shows') AS shows,
                (SELECT count(*) FROM titles WHERE category = 'documentaries') AS documentaries,
                (SELECT count(*) FROM tracks) AS tracks,
                (SELECT count(*) FROM photos WHERE still_id IS NULL) AS photos,
                (SELECT COALESCE(sum(size), 0) FROM files) AS bytes",
    )
    .try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    Ok(Json(json!({
        "version": env!("CARGO_PKG_VERSION"),
        "tmdb": app.tmdb().key.is_some(),
        "music_metadata": app.cfg.music_metadata,
        "ffmpeg": app.ffmpeg_ok,
        "auth_enabled": app.auth_enabled(),
        "remote_url": remote_url(&app.cfg),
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
            format!(
                "SELECT {} FROM titles t WHERE {filter} ORDER BY t.added_at DESC, t.id DESC LIMIT 20",
                titles::CARD
            )
        };
        let progress = format!(
            "SELECT p.updated_at, p.position_ms, {PLAYABLE}
             FROM playback_progress p JOIN files f ON f.id = p.file_id
             JOIN title_files tf ON tf.id = (SELECT min(id) FROM title_files WHERE file_id = f.id)
             JOIN titles t ON t.id = tf.title_id LEFT JOIN episodes e ON e.id = tf.episode_id
             WHERE NOT p.watched AND p.position_ms > 0
             ORDER BY p.updated_at DESC, f.id LIMIT 20"
        );
        // The episode after the last watched one of each show.
        let next_up = format!(
            "WITH seen AS (
                SELECT e.title_id, e.season, e.number, p.updated_at, row_number() OVER (
                    PARTITION BY e.title_id ORDER BY p.updated_at DESC, e.season DESC, e.number DESC) AS n
                FROM playback_progress p JOIN title_files tf ON tf.file_id = p.file_id
                JOIN episodes e ON e.id = tf.episode_id WHERE p.watched)
             SELECT last.updated_at, 0 AS position_ms, {PLAYABLE}
             FROM seen last JOIN titles t ON t.id = last.title_id
             JOIN title_files tf ON tf.id = (
                SELECT x.id FROM episodes n JOIN title_files x ON x.episode_id = n.id
                WHERE n.title_id = last.title_id AND (n.season, n.number) > (last.season, last.number)
                ORDER BY n.season, n.number, x.id LIMIT 1)
             JOIN episodes e ON e.id = tf.episode_id JOIN files f ON f.id = tf.file_id
             LEFT JOIN playback_progress p ON p.file_id = f.id
             WHERE last.n = 1 AND COALESCE(p.position_ms, 0) = 0 AND NOT COALESCE(p.watched, false)
             ORDER BY last.updated_at DESC LIMIT 20"
        );
        let (sql_movies, sql_shows, sql_docs) = (
            cards("t.category = 'movies'"),
            cards("t.category = 'shows'"),
            cards("t.category = 'documentaries'"),
        );
        let sql_albums = format!(
            "SELECT {} ORDER BY a.added_at DESC, a.id DESC LIMIT 20",
            super::music::ALBUM
        );
        // Without what has already been watched.
        let sql_watchlist = format!(
            "SELECT {} FROM titles t WHERE t.watchlist_at IS NOT NULL AND watched < total
             ORDER BY t.watchlist_at DESC, t.id DESC LIMIT 20",
            titles::CARD
        );
        // A selection for the top of the page that changes every day.
        let sql_featured = format!(
            "SELECT t.id, t.kind, t.title, t.year, t.rating, t.runtime, t.genres AS \"genres:json\", t.overview,
                    t.poster, t.backdrop, {} AS total, {} AS file_id
             FROM titles t
             WHERE t.backdrop IS NOT NULL AND t.overview <> '' AND {} < total
             ORDER BY t.rating >= 6.5 DESC, {} LIMIT 6",
            titles::TOTAL,
            titles::FIRST_FILE,
            titles::WATCHED,
            daily!("t.id")
        );
        let sql_photos = format!(
            "SELECT {} WHERE p.still_id IS NULL AND p.sort_at >= '0002-01-01' ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 24",
            super::photos::ITEM
        );
        let all = |sql: String| async move {
            sqlx::query(&sql).try_map(db::object).fetch_all(db).await
        };
        let (progress, next, movies, shows, docs, albums, photos, featured, watchlist) = tokio::try_join!(
            all(progress),
            all(next_up),
            all(sql_movies),
            all(sql_shows),
            all(sql_docs),
            all(sql_albums),
            all(sql_photos),
            all(sql_featured),
            all(sql_watchlist),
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
    let db = &app.db;
    let music = |table: &'static search::Table, select: &'static str, id: &'static str, limit| {
        let q = &q;
        async move { search::rows(db, select, id, &search::find(db, table, q, limit).await?).await }
    };
    let cards = format!("{} FROM titles t", titles::CARD);
    let titles = async {
        let ids = search::find(db, &search::TITLES, &q, 30).await?;
        search::rows(db, &cards, "t.id", &ids).await
    };
    let (titles, artists, albums, tracks, photos) = tokio::try_join!(
        titles,
        music(&search::ARTISTS, super::music::ARTIST, "r.id", 12),
        music(&search::ALBUMS, super::music::ALBUM, "a.id", 18),
        music(&search::TRACKS, super::music::TRACK, "t.file_id", 30),
        photos(db, &q),
    )?;
    Ok(Json(
        json!({ "titles": titles, "artists": artists, "albums": albums, "tracks": tracks, "photos": photos }),
    ))
}

/// Photos by file or folder name, ignoring the part above the library's own folder.
async fn photos(db: &Db, q: &str) -> sqlx::Result<Vec<Value>> {
    let escaped = q
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_");
    // The index has every three letters, so it can't find less than that.
    let (matches, text, second) = if q.chars().count() >= 3 {
        (
            r"p.file_id IN (SELECT rowid FROM photo_paths WHERE photo_paths MATCH $1
                UNION ALL SELECT id FROM files WHERE edits IS NOT NULL
                AND ((edits ->> 'title') LIKE $2 ESCAPE '\' OR (edits ->> 'description') LIKE $2 ESCAPE '\'))",
            search::quoted(q),
            Some(format!("%{escaped}%")),
        )
    } else {
        // Few with these letters are found in the index of the paths. When there are many, the first
        // ones of the timeline appear soon.
        let few: Option<String> = sqlx::query_scalar(
            r"SELECT CASE WHEN count(*) <= 1000 THEN json_group_array(id) END
              FROM (SELECT id FROM files WHERE path LIKE '%' || $1 || '%' ESCAPE '\' LIMIT 1001)",
        )
        .bind(&escaped)
        .fetch_one(db)
        .await?;
        let matches = r"EXISTS (SELECT 1 FROM library_folders l WHERE l.library_id = f.library_id
              AND f.path >= l.path || '/' AND f.path < l.path || '0'
              AND substr(f.path, length(l.path) + 2) LIKE '%' || $1 || '%' ESCAPE '\')";
        (matches, escaped, few)
    };
    let among = if second.is_some() && q.chars().count() < 3 {
        "AND p.file_id IN (SELECT value FROM json_each($2))"
    } else {
        ""
    };
    let sql = format!(
        "SELECT {} WHERE p.still_id IS NULL AND {matches} {among} ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 30",
        super::photos::ITEM
    );
    let mut query = sqlx::query(&sql).bind(text);
    if let Some(second) = second {
        query = query.bind(second);
    }
    query.try_map(db::object).fetch_all(db).await
}
