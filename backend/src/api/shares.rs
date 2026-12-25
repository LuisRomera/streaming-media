//! Links that show a photo album to people without an account, until they expire.
//!
//! Whoever has the link only reaches the pictures of that album: thumbnails, which carry no
//! metadata, and the video files.
use super::{ok, photos, JsonResult};
use crate::{
    db,
    error::{ApiResult, AppError},
    media_processing::images::Size,
    now, scanner,
    state::AppState,
    streaming,
};
use axum::{
    extract::{Path, Request, State},
    response::Response,
    Json,
};
use chrono::{DateTime, TimeDelta, Utc};
use rand::RngCore;
use serde::Deserialize;
use serde_json::{json, Value};

/// Short, so that nothing is kept long after the link stops working.
const CACHE: &str = "private, max-age=3600";

const SHARE: &str = "SELECT id, token, album_id, created_at, expires_at FROM shares";

pub async fn list(State(app): State<AppState>, Path(album): Path<i64>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query(&format!(
        "{SHARE} WHERE album_id = $1 AND expires_at > {} ORDER BY expires_at DESC, id DESC",
        now!()
    ))
    .bind(album)
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(rows)))
}

#[derive(Deserialize)]
pub struct NewShare {
    days: i32,
}

pub async fn create(
    State(app): State<AppState>,
    Path(album): Path<i64>,
    Json(b): Json<NewShare>,
) -> JsonResult {
    if !(1..=365).contains(&b.days) {
        return Err(AppError::bad("A link lasts between 1 and 365 days"));
    }
    let exists: bool =
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM photo_albums WHERE id = $1)")
            .bind(album)
            .fetch_one(&app.db)
            .await?;
    if !exists {
        return Err(AppError::NotFound);
    }
    sqlx::query(concat!("DELETE FROM shares WHERE expires_at <= ", now!()))
        .execute(&app.db)
        .await?;
    let mut raw = [0u8; 24];
    rand::rngs::OsRng.fill_bytes(&mut raw);
    let id: i64 = sqlx::query_scalar(
        "INSERT INTO shares (token, album_id, expires_at) VALUES ($1, $2, $3) RETURNING id",
    )
    .bind(hex::encode(raw))
    .bind(album)
    .bind(db::utc(Utc::now() + TimeDelta::days(b.days.into())))
    .fetch_one(&app.db)
    .await?;
    let row: Value = sqlx::query(&format!("{SHARE} WHERE id = $1"))
        .bind(id)
        .try_map(db::object)
        .fetch_one(&app.db)
        .await?;
    Ok(Json(row))
}

pub async fn remove(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    sqlx::query("DELETE FROM shares WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?;
    Ok(ok())
}

// Without an account ---------------------------------------------------------

pub async fn open(State(app): State<AppState>, Path(token): Path<String>) -> JsonResult {
    let (album, name, expires): (i64, String, DateTime<Utc>) = sqlx::query_as(concat!(
        "SELECT a.id, a.name, s.expires_at FROM shares s JOIN photo_albums a ON a.id = s.album_id
         WHERE s.token = $1 AND s.expires_at > ",
        now!()
    ))
    .bind(&token)
    .fetch_one(&app.db)
    .await?;
    let mut items: Vec<Value> = sqlx::query(&format!(
        "SELECT {} JOIN photo_album_items i ON i.file_id = p.file_id
         WHERE i.album_id = $1 ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 20000",
        photos::ITEM
    ))
    .bind(album)
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    for item in items.iter_mut().filter_map(Value::as_object_mut) {
        item.remove("f");
        item.remove("l");
    }
    Ok(Json(
        json!({ "name": name, "expires_at": expires, "items": items }),
    ))
}

/// Only files that are in the album right now.
async fn check(app: &AppState, token: &str, file: i64) -> ApiResult<()> {
    let allowed: bool = sqlx::query_scalar(concat!(
        "SELECT EXISTS (SELECT 1 FROM shares s JOIN photo_album_items i ON i.album_id = s.album_id
         WHERE s.token = $1 AND s.expires_at > ",
        now!(),
        " AND i.file_id = $2)"
    ))
    .bind(token)
    .bind(file)
    .fetch_one(&app.db)
    .await?;
    if allowed {
        Ok(())
    } else {
        Err(AppError::NotFound)
    }
}

pub async fn thumb(
    State(app): State<AppState>,
    Path((token, id, size)): Path<(String, i64, String)>,
    req: Request,
) -> ApiResult<Response> {
    let size = Size::parse(&size).ok_or(AppError::NotFound)?;
    check(&app, &token, id).await?;
    let path = scanner::thumbnail(&app, id, size).await?;
    streaming::serve(&path, req, CACHE).await
}

pub async fn video(
    State(app): State<AppState>,
    Path((token, id)): Path<(String, i64)>,
    req: Request,
) -> ApiResult<Response> {
    check(&app, &token, id).await?;
    let is_video: bool = sqlx::query_scalar("SELECT is_video FROM photos WHERE file_id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    // The original of a photo tells where and when it was taken.
    if !is_video {
        return Err(AppError::NotFound);
    }
    let path = super::media_path(&app, id).await?;
    streaming::serve(&path, req, CACHE).await
}
