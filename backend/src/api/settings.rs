//! Settings that can be changed while the server runs.
use super::JsonResult;
use crate::{
    error::{ApiResult, AppError},
    metadata::tmdb,
    scanner::{self, Mode},
    settings::{self, Tmdb},
    state::AppState,
};
use axum::{extract::State, Json};
use serde::Deserialize;
use serde_json::{json, Value};

/// The key itself is never sent back, only its last characters.
fn describe(t: &Tmdb) -> Value {
    let hint = t.key.as_ref().map(|k| {
        let n = k.chars().count();
        k.chars().skip(n.saturating_sub(4)).collect::<String>()
    });
    json!({
        "configured": t.key.is_some(),
        "saved": t.key_saved,
        "hint": hint,
        "language": t.language,
    })
}

pub async fn get(State(app): State<AppState>) -> JsonResult {
    Ok(Json(json!({ "tmdb": describe(&app.tmdb()) })))
}

#[derive(Deserialize)]
pub struct Change {
    key: Option<String>,
    language: Option<String>,
}

/// A v3 key (32 hex characters) or a v4 token (a JWT).
fn valid_key(k: &str) -> bool {
    let v3 = k.len() == 32 && k.bytes().all(|b| b.is_ascii_hexdigit());
    let v4 = k.starts_with("eyJ")
        && (50..2000).contains(&k.len())
        && k.bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'));
    v3 || v4
}

/// "es" or "es-ES".
fn valid_language(l: &str) -> bool {
    let (lang, country) = l.split_once('-').unwrap_or((l, "XX"));
    lang.len() == 2
        && country.len() == 2
        && lang.bytes().all(|b| b.is_ascii_lowercase())
        && country.bytes().all(|b| b.is_ascii_uppercase())
}

pub async fn set_tmdb(State(app): State<AppState>, Json(b): Json<Change>) -> JsonResult {
    let old = app.tmdb();
    let key = b.key.as_deref().map(str::trim);
    let language = b.language.as_deref().map(str::trim);
    if key.is_some_and(|k| !valid_key(k)) {
        return Err(AppError::bad(
            "This doesn't look like a TMDB key. Paste the API key or the read access token.",
        ));
    }
    if language.is_some_and(|l| !valid_language(l)) {
        return Err(AppError::bad("Invalid language. Use a code such as es-ES."));
    }
    if let Some(k) = key {
        tmdb::check(&app, k).await?;
    }
    let mut tx = app.db.begin().await?;
    if let Some(k) = key {
        settings::save(&mut tx, settings::TMDB_KEY, k).await?;
    }
    if let Some(l) = language {
        settings::save(&mut tx, settings::TMDB_LANGUAGE, l).await?;
    }
    tx.commit().await?;
    app.reload_settings().await?;

    let new = app.tmdb();
    let (mut started, mut busy) = (0, 0);
    let mode = if new.language != old.language {
        Some(Mode::Metadata)
    } else {
        (new.key != old.key).then_some(Mode::Scan)
    };
    if let Some(mode) = mode.filter(|_| new.key.is_some()) {
        (started, busy) = update_libraries(&app, mode).await?;
    }
    Ok(Json(
        json!({ "tmdb": describe(&new), "started": started, "busy": busy }),
    ))
}

/// Looks up the titles of the video libraries. Returns how many started and how many
/// were already being scanned.
async fn update_libraries(app: &AppState, mode: Mode) -> ApiResult<(u32, u32)> {
    let ids: Vec<i64> =
        sqlx::query_scalar("SELECT id FROM libraries WHERE kind NOT IN ('music', 'photos')")
            .fetch_all(&app.db)
            .await?;
    let (mut started, mut busy) = (0, 0);
    for id in ids {
        let lib = crate::db::library(&app.db, id).await?;
        match scanner::start(app, lib, mode) {
            Ok(()) => started += 1,
            Err(AppError::Conflict(_)) => busy += 1,
            Err(e) => return Err(e),
        }
    }
    Ok((started, busy))
}

/// Forgets the saved key; one set in the environment applies again.
pub async fn remove_tmdb_key(State(app): State<AppState>) -> JsonResult {
    sqlx::query("DELETE FROM settings WHERE key = $1")
        .bind(settings::TMDB_KEY)
        .execute(&app.db)
        .await?;
    app.reload_settings().await?;
    Ok(Json(json!({ "tmdb": describe(&app.tmdb()) })))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_and_languages() {
        assert!(valid_key("0123456789abcdef0123456789abcdef"));
        assert!(valid_key(&format!("eyJ{}.a-b_c", "x".repeat(60))));
        for bad in ["", "abc", "0123456789abcdef0123456789abcdeg", "eyJ short"] {
            assert!(!valid_key(bad), "{bad}");
        }
        assert!(valid_language("es") && valid_language("es-ES"));
        for bad in ["", "es-", "ES-es", "spanish", "es-ES&x=1"] {
            assert!(!valid_language(bad), "{bad}");
        }
    }
}
