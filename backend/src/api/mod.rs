//! HTTP API and static frontend.
mod auth;
mod duplicates;
mod files;
mod home;
mod libraries;
mod metadata;
mod music;
mod photos;
mod playback;
mod plays;
mod radios;
pub use radios::logos as radio_logos;
mod settings;
mod shares;
mod subtitles;
mod titles;
mod trash;
mod uploads;
mod videos;

pub use auth::{load_password, ticket, Password};

use crate::{
    error::{ApiResult, AppError},
    state::AppState,
};
use axum::{
    extract::{DefaultBodyLimit, FromRequestParts, Request, State},
    http::{header, request::Parts, HeaderValue, Method, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{delete, get, patch, post, put},
    Json, Router,
};
use serde::de::DeserializeOwned;
use serde_json::{json, Value};
use std::{future::Future, path::PathBuf, sync::Arc};
use tower::ServiceExt;
use tower_http::{
    compression::{
        predicate::{DefaultPredicate, NotForContentType, Predicate},
        CompressionLayer,
    },
    services::{ServeDir, ServeFile},
};

/// `Query` with JSON errors.
pub struct Query<T>(pub T);
impl<T: DeserializeOwned, S: Send + Sync> FromRequestParts<S> for Query<T> {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, s: &S) -> Result<Self, AppError> {
        axum::extract::Query::from_request_parts(parts, s)
            .await
            .map(|q| Self(q.0))
            .map_err(|e| AppError::bad(e.body_text()))
    }
}

pub type JsonResult = ApiResult<Json<Value>>;

pub fn ok() -> Json<Value> {
    Json(json!({ "ok": true }))
}

/// Serves a value from the hot cache, computing it on a miss.
pub async fn hot<F>(app: &AppState, key: String, compute: F) -> JsonResult
where
    F: Future<Output = ApiResult<Value>>,
{
    if let Some(v) = app.hot.get(&key).await {
        return Ok(Json((*v).clone()));
    }
    let v = compute.await?;
    app.hot.insert(key, Arc::new(v.clone())).await;
    Ok(Json(v))
}

/// Path of an indexed file, re-validated against the media roots.
pub async fn media_path(app: &AppState, id: i64) -> ApiResult<Arc<PathBuf>> {
    if let Some(p) = app.paths.get(&id).await {
        return Ok(p);
    }
    let raw: String = sqlx::query_scalar("SELECT path FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let path = Arc::new(app.roots.existing(&raw)?);
    app.paths.insert(id, path.clone()).await;
    Ok(path)
}

/// Limits page sizes requested by clients.
pub fn page(limit: Option<i64>) -> i64 {
    limit.unwrap_or(60).clamp(1, 500)
}

pub fn router(app: AppState) -> Router {
    let private = Router::new()
        .route("/events", get(home::events))
        .route("/home", get(home::home))
        .route("/search", get(home::search))
        .route("/system", get(home::system))
        .route("/vpn", get(home::vpn))
        .route("/settings", get(settings::get))
        .route("/auth/password", post(auth::change_password))
        .route(
            "/settings/tmdb",
            put(settings::set_tmdb).delete(settings::remove_tmdb_key),
        )
        .route(
            "/settings/subtitles",
            put(settings::set_subtitles).delete(settings::remove_subtitles),
        )
        .merge(metadata::router())
        .merge(videos::router())
        // libraries
        .route("/libraries", get(libraries::list).post(libraries::create))
        .route(
            "/libraries/{id}",
            patch(libraries::update).delete(libraries::remove),
        )
        .route(
            "/libraries/{id}/scan",
            post(libraries::scan).delete(libraries::cancel),
        )
        .route("/libraries/{id}/errors", get(libraries::errors))
        // movies, shows, documentaries
        .route("/titles", get(titles::list))
        .route("/titles/genres", get(titles::genres))
        .route("/titles/{id}", get(titles::detail).patch(titles::edit))
        .route(
            "/titles/{id}/match",
            get(titles::candidates).post(titles::fix_match),
        )
        .route("/titles/{id}/refresh", post(titles::refresh))
        .route("/titles/{id}/watched", post(titles::watched))
        .route("/titles/{id}/watchlist", put(titles::set_watchlist))
        .route("/watchlist", get(titles::watchlist))
        .route("/titles/{id}/poster", put(titles::poster))
        // files
        .route("/files/{id}/playback", get(playback::info))
        .route("/files/{id}/stream", get(playback::stream))
        .route("/files/{id}/song/{name}", get(playback::song))
        .route("/files/{id}/thumb/{size}", get(playback::thumb))
        .route("/files/{id}/subtitles", post(subtitles::download))
        .route("/files/{id}/subtitles/search", get(subtitles::search))
        .route("/files/{id}/subtitles/auto", post(subtitles::auto))
        .route(
            "/files/{id}/subtitles/{track}",
            get(playback::subtitles).delete(subtitles::remove),
        )
        .route("/files/{id}/progress", put(playback::progress))
        .route("/files/{id}/rotation", put(playback::rotate))
        .route("/files/{id}/hls", post(playback::hls_start))
        .route(
            "/hls/{id}",
            post(playback::hls_ping).delete(playback::hls_stop),
        )
        .route("/hls/{id}/{file}", get(playback::hls_file))
        .route("/artwork/{name}", get(playback::artwork))
        // music
        .route("/music/artists", get(music::artists))
        .route("/music/artists/{id}", get(music::artist))
        .route("/music/albums", get(music::albums))
        .route(
            "/music/albums/{id}",
            get(music::album).patch(music::edit_album),
        )
        .route(
            "/music/albums/{id}/match",
            get(music::candidates).post(music::fix_match),
        )
        .route("/music/albums/{id}/cover", put(music::cover))
        .route("/music/tracks", get(music::tracks))
        .route("/music/plays", post(plays::add))
        .route("/music/history", get(plays::history))
        .route("/music/mixes", get(plays::mixes))
        .route("/music/mixes/{id}", get(plays::mix))
        .route("/music/genres", get(music::genres))
        .route("/music/folders", get(music::folders))
        .route(
            "/music/playlists",
            get(music::playlists).post(music::create_playlist),
        )
        .route(
            "/music/playlists/{id}",
            get(music::playlist)
                .patch(music::rename_playlist)
                .delete(music::delete_playlist),
        )
        .route(
            "/music/playlists/{id}/items",
            post(music::add_to_playlist).put(music::set_playlist),
        )
        .route(
            "/music/favorites",
            get(music::favorites).post(music::favorite),
        )
        .route("/music/radios", get(radios::list).post(radios::add))
        .route(
            "/music/radios/{id}",
            put(radios::edit).delete(radios::remove),
        )
        .route(
            "/music/radios/{id}/image",
            put(radios::image).delete(radios::remove_image),
        )
        // photos
        .route("/photos/buckets", get(photos::buckets))
        .route("/photos/items", get(photos::items))
        .route("/photos/ids", get(photos::ids))
        .route("/photos/folders", get(photos::folders))
        .route("/photos/favorite", post(photos::favorite))
        .route(
            "/photos/albums",
            get(photos::albums).post(photos::create_album),
        )
        .route(
            "/photos/albums/{id}",
            patch(photos::rename_album).delete(photos::delete_album),
        )
        .route(
            "/photos/albums/{id}/items",
            post(photos::add_to_album).delete(photos::remove_from_album),
        )
        .route(
            "/photos/undated",
            get(photos::undated).put(photos::set_undated),
        )
        .route(
            "/photos/albums/{id}/shares",
            get(shares::list).post(shares::create),
        )
        .route("/shares/{id}", delete(shares::remove))
        .route("/photos/memories", get(photos::memories))
        .route("/photos/map", get(photos::map))
        .route("/photos/duplicates", get(duplicates::list))
        .route("/photos/duplicates/scan", post(duplicates::scan))
        .route("/photos/duplicates/remove", post(duplicates::remove))
        .route("/photos/writable", get(photos::writable))
        .route("/photos/dates", post(photos::set_dates))
        .route("/photos/{id}", get(photos::detail))
        // file manager
        .route("/fs/roots", get(files::roots))
        .route("/fs/list", get(files::list))
        .route("/fs/mkdir", post(files::mkdir))
        .route("/fs/rename", post(files::rename))
        .route("/fs/transfer", post(files::transfer))
        .route("/fs/delete", post(files::delete))
        .route("/files/delete", post(trash::delete_files))
        .route("/trash", get(trash::list))
        .route("/trash/restore", post(trash::restore))
        .route("/trash/erase", post(trash::erase))
        .route("/fs/ops/{id}", delete(files::cancel_op))
        .route("/fs/download", get(files::download))
        .route("/uploads/places", get(uploads::places))
        .route("/uploads/plan", post(uploads::plan))
        .route("/fs/uploads", post(files::upload_create))
        .route(
            "/fs/uploads/{id}",
            put(files::upload_chunk)
                .get(files::upload_status)
                .delete(files::upload_cancel)
                // Chunks are streamed to disk and bounded by the declared size.
                .layer(DefaultBodyLimit::disable()),
        )
        .route("/downloads", post(files::prepare_zip))
        .route("/downloads/{id}", get(files::zip))
        .route_layer(middleware::from_fn_with_state(app.clone(), auth::require));

    let api = Router::new()
        .route("/health", get(home::health))
        .route("/auth/me", get(auth::me))
        .route("/auth/login", post(auth::login))
        .route("/auth/logout", post(auth::logout))
        .route("/auth/enter/{ticket}", get(auth::enter))
        // Links to an album: the token in the address is the permission.
        .route("/shared/{token}", get(shares::open))
        .route("/shared/{token}/thumb/{id}/{size}", get(shares::thumb))
        .route("/shared/{token}/video/{id}", get(shares::video))
        .merge(private)
        .fallback(|| async { AppError::NotFound })
        .layer(DefaultBodyLimit::max(25 << 20))
        .layer(middleware::from_fn(same_origin));

    // Media is already compressed, and compressing it would break Range requests.
    let compression = CompressionLayer::new().compress_when(
        DefaultPredicate::new()
            .and(NotForContentType::const_new("video/"))
            .and(NotForContentType::const_new("audio/"))
            .and(NotForContentType::const_new("application/zip"))
            .and(NotForContentType::const_new("application/octet-stream")),
    );

    Router::new()
        .nest("/api", api)
        .fallback(frontend)
        .layer(compression)
        .layer(middleware::from_fn(security_headers))
        .with_state(app)
}

/// Rejects state-changing requests sent by other sites.
async fn same_origin(req: Request, next: Next) -> Response {
    let safe = matches!(*req.method(), Method::GET | Method::HEAD | Method::OPTIONS);
    if !safe {
        let header = |n| {
            req.headers()
                .get(n)
                .and_then(|v: &HeaderValue| v.to_str().ok())
        };
        if let (Some(origin), Some(host)) = (header(header::ORIGIN), header(header::HOST)) {
            let origin_host = origin.split_once("://").map_or(origin, |(_, h)| h);
            if origin_host != host {
                return AppError::Forbidden("Cross-origin request rejected".into()).into_response();
            }
        }
    }
    next.run(req).await
}

async fn security_headers(req: Request, next: Next) -> Response {
    let mut res = next.run(req).await;
    let h = res.headers_mut();
    h.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    h.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    h.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("same-origin"),
    );
    // The radio stations play from their own addresses, and anyone can be added.
    h.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(
            "default-src 'self'; img-src 'self' data: blob: https://image.tmdb.org \
             https://coverartarchive.org https://tile.openstreetmap.org https://archive.org https://*.archive.org; \
             media-src 'self' blob: https:; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; \
             object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
        ),
    );
    res
}

/// Serves the compiled single-page application.
async fn frontend(State(app): State<AppState>, req: Request) -> Response {
    let dir = &app.cfg.static_dir;
    let hashed = ["/assets/", "/tv/assets/"]
        .iter()
        .any(|p| req.uri().path().starts_with(p));
    let shared = req.uri().path().starts_with("/s/");
    let service = ServeDir::new(dir)
        // Made when the web application was built.
        .precompressed_br()
        .precompressed_gzip()
        .append_index_html_on_directories(true)
        .fallback(ServeFile::new(dir.join("index.html")));
    match service.oneshot(req).await {
        Ok(res) => {
            let is_html = res
                .headers()
                .get(header::CONTENT_TYPE)
                .is_some_and(|t| t.as_bytes().starts_with(b"text/html"));
            if hashed && is_html {
                // A stale asset name must not be answered (and cached) as HTML.
                return StatusCode::NOT_FOUND.into_response();
            }
            let cache = if hashed {
                "public, max-age=31536000, immutable"
            } else {
                "no-cache"
            };
            let mut res = res.map(axum::body::Body::new).into_response();
            res.headers_mut()
                .insert(header::CACHE_CONTROL, HeaderValue::from_static(cache));
            // A proxy in between must not give the compressed version to those who can't read it.
            res.headers_mut()
                .insert(header::VARY, HeaderValue::from_static("accept-encoding"));
            if shared {
                res.headers_mut()
                    .insert("x-robots-tag", HeaderValue::from_static("noindex"));
            }
            res
        }
        Err(never) => match never {},
    }
}
