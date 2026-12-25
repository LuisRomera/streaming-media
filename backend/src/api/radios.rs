//! Radio stations on the internet. Only their address is kept: each client plays them by itself.
use super::{as_json, ok, JsonResult};
use crate::{
    error::{ApiResult, AppError},
    state::AppState,
};
use axum::{
    extract::{Path, State},
    Json,
};
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
pub struct Station {
    name: String,
    url: String,
    genre: Option<String>,
}

impl Station {
    fn get(&self) -> ApiResult<(&str, &str, Option<&str>)> {
        let (name, url) = (self.name.trim(), self.url.trim());
        if name.is_empty() || name.len() > 100 {
            return Err(AppError::bad("Enter a name"));
        }
        let valid = reqwest::Url::parse(url).is_ok_and(|u| u.scheme() == "https");
        if !valid || url.len() > 1000 {
            return Err(AppError::bad(
                "Enter the address of the stream, starting with https://",
            ));
        }
        let genre = self.genre.as_deref().map(str::trim);
        if genre.is_some_and(|g| g.len() > 100) {
            return Err(AppError::bad("The genre is too long"));
        }
        Ok((name, url, genre.filter(|g| !g.is_empty())))
    }
}

fn repeated(e: sqlx::Error) -> AppError {
    match &e {
        sqlx::Error::Database(d) if d.is_unique_violation() => {
            AppError::Conflict("There is already a station with that address".into())
        }
        _ => e.into(),
    }
}

pub async fn list(State(app): State<AppState>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query_scalar(&as_json(
        "SELECT id, name, url, genre FROM radios ORDER BY position, id",
    ))
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(rows)))
}

pub async fn add(State(app): State<AppState>, Json(b): Json<Station>) -> JsonResult {
    let (name, url, genre) = b.get()?;
    let id: i64 = sqlx::query_scalar(
        "INSERT INTO radios (name, url, genre, position)
         VALUES ($1, $2, $3, (SELECT COALESCE(max(position), 0) + 1 FROM radios)) RETURNING id",
    )
    .bind(name)
    .bind(url)
    .bind(genre)
    .fetch_one(&app.db)
    .await
    .map_err(repeated)?;
    Ok(Json(json!({ "id": id })))
}

pub async fn edit(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Station>,
) -> JsonResult {
    let (name, url, genre) = b.get()?;
    let n = sqlx::query("UPDATE radios SET name = $2, url = $3, genre = $4 WHERE id = $1")
        .bind(id)
        .bind(name)
        .bind(url)
        .bind(genre)
        .execute(&app.db)
        .await
        .map_err(repeated)?;
    if n.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    Ok(ok())
}

pub async fn remove(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    sqlx::query("DELETE FROM radios WHERE id = $1")
        .bind(id)
        .execute(&app.db)
        .await?;
    Ok(ok())
}
