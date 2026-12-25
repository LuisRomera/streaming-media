//! Settings that can be changed while the server runs.
use super::JsonResult;
use crate::{
    error::{ApiResult, AppError},
    metadata::{opensubtitles, tmdb},
    scanner::{self, Mode},
    settings::{self, Subtitles, Tmdb},
    state::AppState,
};
use axum::{extract::State, Json};
use serde::Deserialize;
use serde_json::{json, Value};
use sqlx::SqliteConnection;

/// Last characters of a key, to recognise it.
fn hint(key: &Option<String>) -> Option<String> {
    let k = key.as_ref()?;
    let n = k.chars().count();
    Some(k.chars().skip(n.saturating_sub(4)).collect())
}

/// The key itself is never sent back.
fn describe(t: &Tmdb) -> Value {
    json!({
        "configured": t.key.is_some(),
        "saved": t.key_saved,
        "hint": hint(&t.key),
        "language": t.language,
    })
}

pub async fn get(State(app): State<AppState>) -> JsonResult {
    Ok(Json(
        json!({ "tmdb": describe(&app.tmdb()), "subtitles": describe_subtitles(&app.subtitles()) }),
    ))
}

fn describe_subtitles(s: &Subtitles) -> Value {
    json!({
        "configured": s.key.is_some(),
        "saved": s.key_saved,
        "hint": hint(&s.key),
        "username": s.username.as_ref().filter(|_| s.password.is_some()),
        "languages": s.languages,
        "auto": s.auto,
    })
}

#[derive(Deserialize)]
pub struct SubtitleChange {
    key: Option<String>,
    /// Empty to stop using an account.
    username: Option<String>,
    password: Option<String>,
    languages: Option<Vec<String>>,
    auto: Option<bool>,
}

pub async fn set_subtitles(
    State(app): State<AppState>,
    Json(b): Json<SubtitleChange>,
) -> JsonResult {
    let mut new = Subtitles::clone(&app.subtitles());
    let mut changes: Vec<(&str, String)> = Vec::new();
    if let Some(k) = b.key.as_deref().map(str::trim) {
        if !(8..=200).contains(&k.len()) || !k.bytes().all(|c| c.is_ascii_graphic()) {
            return Err(AppError::bad("This doesn't look like an OpenSubtitles key"));
        }
        new.key = Some(k.into());
        changes.push((settings::SUBTITLES_KEY, k.into()));
    }
    if let Some(user) = b.username.as_deref().map(str::trim) {
        let password = b.password.unwrap_or_default();
        if user.is_empty() {
            (new.username, new.password) = (None, None);
        } else if password.is_empty() || user.contains('\0') || password.contains('\0') {
            return Err(AppError::bad("Enter the user name and the password"));
        } else {
            (new.username, new.password) = (Some(user.into()), Some(password.clone()));
            changes.push((settings::SUBTITLES_USER, user.into()));
            changes.push((settings::SUBTITLES_PASSWORD, password));
        }
    }
    if let Some(languages) = b.languages {
        let languages: Vec<String> = languages.iter().map(|l| l.trim().to_lowercase()).collect();
        if languages.is_empty()
            || languages.len() > 10
            || !languages.iter().all(|l| valid_subtitle_language(l))
        {
            return Err(AppError::bad(
                "Invalid language. Use codes such as en or pt-br.",
            ));
        }
        changes.push((settings::SUBTITLES_LANGUAGES, languages.join(",")));
    }
    if let Some(auto) = b.auto {
        changes.push((settings::SUBTITLES_AUTO, auto.to_string()));
    }
    let account = b.key.is_some() || b.username.is_some();
    if account && new.key.is_some() {
        opensubtitles::check(&app, &new).await?;
    }
    let mut tx = app.db.begin().await?;
    if b.username.is_some() {
        forget(
            &mut tx,
            &[settings::SUBTITLES_USER, settings::SUBTITLES_PASSWORD],
        )
        .await?;
    }
    for (key, value) in changes {
        settings::save(&mut tx, key, &value).await?;
    }
    tx.commit().await?;
    app.reload_settings().await?;
    *app.opensubtitles.lock().await = None;
    // Videos without subtitles may have them in the new language.
    sqlx::query("UPDATE files SET subtitles_at = NULL WHERE subtitles_at IS NOT NULL")
        .execute(&app.db)
        .await?;
    Ok(Json(
        json!({ "subtitles": describe_subtitles(&app.subtitles()) }),
    ))
}

/// Forgets the key and the account saved from here.
pub async fn remove_subtitles(State(app): State<AppState>) -> JsonResult {
    let keys = [
        settings::SUBTITLES_KEY,
        settings::SUBTITLES_USER,
        settings::SUBTITLES_PASSWORD,
    ];
    forget(&mut *app.db.acquire().await?, &keys).await?;
    app.reload_settings().await?;
    *app.opensubtitles.lock().await = None;
    Ok(Json(
        json!({ "subtitles": describe_subtitles(&app.subtitles()) }),
    ))
}

async fn forget(db: &mut SqliteConnection, keys: &[&str]) -> sqlx::Result<()> {
    sqlx::query("DELETE FROM settings WHERE key IN (SELECT value FROM json_each($1))")
        .bind(crate::db::list(keys))
        .execute(db)
        .await?;
    Ok(())
}

/// "en" or "pt-br", as OpenSubtitles writes them.
fn valid_subtitle_language(l: &str) -> bool {
    let (lang, country) = l.split_once('-').unwrap_or((l, "xx"));
    lang.len() == 2
        && country.len() == 2
        && (lang.to_owned() + country)
            .bytes()
            .all(|b| b.is_ascii_lowercase())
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
