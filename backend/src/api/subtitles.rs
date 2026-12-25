//! Subtitles downloaded from OpenSubtitles.
use super::{ok, JsonResult, Query};
use crate::{db, error::AppError, metadata::opensubtitles, now, state::AppState};
use axum::{
    extract::{Path, State},
    Json,
};
use serde::Deserialize;
use serde_json::{json, Value};

const TRACK: &str = "SELECT 'db-' || id AS track, language, release AS title, false AS \"burn:bool\",
    false AS \"forced:bool\", false AS \"default:bool\", true AS \"downloaded:bool\", hearing_impaired FROM subtitles";

/// Id in the table, from the name of a track.
pub fn number(track: &str) -> Option<i64> {
    track.strip_prefix("db-")?.parse().ok()
}

pub async fn tracks(app: &AppState, file: i64) -> sqlx::Result<Vec<Value>> {
    sqlx::query(&format!("{TRACK} WHERE file_id = $1 ORDER BY id"))
        .bind(file)
        .try_map(db::object)
        .fetch_all(&app.db)
        .await
}

async fn track(app: &AppState, id: i64) -> sqlx::Result<Value> {
    sqlx::query(&format!("{TRACK} WHERE id = $1"))
        .bind(id)
        .try_map(db::object)
        .fetch_one(&app.db)
        .await
}

#[derive(Deserialize)]
pub struct Search {
    language: Option<String>,
}

pub async fn search(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Query(q): Query<Search>,
) -> JsonResult {
    let languages = match q.language {
        Some(l) => vec![l.trim().to_lowercase()],
        None => app.subtitles().languages.clone(),
    };
    Ok(Json(json!(
        opensubtitles::search(&app, id, &languages).await?
    )))
}

#[derive(Deserialize)]
pub struct Choice {
    id: i64,
    language: String,
    #[serde(default)]
    release: String,
    #[serde(default)]
    hearing_impaired: bool,
}

pub async fn download(
    State(app): State<AppState>,
    Path(file): Path<i64>,
    Json(b): Json<Choice>,
) -> JsonResult {
    if b.language.len() > 10 || b.release.len() > 1000 || b.release.contains('\0') {
        return Err(AppError::bad("Invalid subtitles"));
    }
    let _guard = app.lock(format!("subtitles-{file}")).await;
    let id = opensubtitles::download(
        &app,
        file,
        b.id,
        &b.language,
        &b.release,
        b.hearing_impaired,
    )
    .await?;
    Ok(Json(track(&app, id).await?))
}

/// The best ones in the first of the user's languages that has any. Players ask for it when
/// they open a video without subtitles; if there are none, it isn't tried again for a week.
pub async fn auto(State(app): State<AppState>, Path(file): Path<i64>) -> JsonResult {
    let _guard = app.lock(format!("subtitles-{file}")).await;
    // Another player may have just done it.
    if let Some(t) = tracks(&app, file).await?.pop() {
        return Ok(Json(json!({ "track": t })));
    }
    let languages = app.subtitles().languages.clone();
    let found = opensubtitles::search(&app, file, &languages).await?;
    sqlx::query(concat!(
        "UPDATE files SET subtitles_at = ",
        now!(),
        " WHERE id = $1"
    ))
    .bind(file)
    .execute(&app.db)
    .await?;
    let best = languages
        .iter()
        .find_map(|l| found.iter().find(|f| &f.language == l));
    let Some(f) = best else {
        return Ok(Json(json!({ "track": null })));
    };
    let id = opensubtitles::download(
        &app,
        file,
        f.id,
        &f.language,
        &f.release,
        f.hearing_impaired,
    )
    .await?;
    Ok(Json(json!({ "track": track(&app, id).await? })))
}

pub async fn remove(
    State(app): State<AppState>,
    Path((file, track)): Path<(i64, String)>,
) -> JsonResult {
    let id =
        number(&track).ok_or_else(|| AppError::bad("Only downloaded subtitles can be removed"))?;
    let n = sqlx::query("DELETE FROM subtitles WHERE id = $1 AND file_id = $2")
        .bind(id)
        .bind(file)
        .execute(&app.db)
        .await?
        .rows_affected();
    if n == 0 {
        return Err(AppError::NotFound);
    }
    Ok(ok())
}
