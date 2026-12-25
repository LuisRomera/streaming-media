//! Settings stored in the database, on top of the ones in the environment.
use crate::{config::Config, db::Db};
use sqlx::SqliteConnection;
use std::{collections::HashMap, sync::Arc};

pub const TMDB_KEY: &str = "tmdb_api_key";
/// Argon2 hash of the password chosen in the web page.
pub const PASSWORD: &str = "password_hash";
pub const TMDB_LANGUAGE: &str = "tmdb_language";

pub const SUBTITLES_KEY: &str = "opensubtitles_api_key";
pub const SUBTITLES_USER: &str = "opensubtitles_username";
pub const SUBTITLES_PASSWORD: &str = "opensubtitles_password";
pub const SUBTITLES_LANGUAGES: &str = "subtitle_languages";
pub const SUBTITLES_AUTO: &str = "subtitles_auto";

pub struct Settings {
    pub tmdb: Arc<Tmdb>,
    pub subtitles: Arc<Subtitles>,
}

#[derive(Clone)]
pub struct Subtitles {
    pub key: Option<String>,
    pub key_saved: bool,
    pub username: Option<String>,
    pub password: Option<String>,
    /// Two-letter codes, the preferred one first.
    pub languages: Vec<String>,
    /// Look for them when a video that has none is opened.
    pub auto: bool,
}

pub struct Tmdb {
    pub key: Option<String>,
    /// The key comes from the database, not from the environment.
    pub key_saved: bool,
    pub language: String,
}

pub async fn load(cfg: &Config, db: &Db) -> sqlx::Result<Settings> {
    let mut saved: HashMap<String, String> = sqlx::query_as("SELECT key, value FROM settings")
        .fetch_all(db)
        .await?
        .into_iter()
        .collect();
    let key = saved.remove(SUBTITLES_KEY);
    let user = saved.remove(SUBTITLES_USER);
    let subtitles = Subtitles {
        key_saved: key.is_some(),
        key: key.or_else(|| cfg.opensubtitles_key.clone()),
        password: match &user {
            Some(_) => saved.remove(SUBTITLES_PASSWORD),
            None => cfg.opensubtitles_password.clone(),
        },
        username: user.or_else(|| cfg.opensubtitles_username.clone()),
        languages: saved
            .remove(SUBTITLES_LANGUAGES)
            .unwrap_or_else(|| cfg.subtitle_languages.clone())
            .split(',')
            .map(|l| l.trim().to_lowercase())
            .filter(|l| !l.is_empty())
            .collect(),
        auto: saved.remove(SUBTITLES_AUTO).as_deref() != Some("false"),
    };
    let key = saved.remove(TMDB_KEY);
    let tmdb = Tmdb {
        key_saved: key.is_some(),
        key: key.or_else(|| cfg.tmdb_api_key.clone()),
        language: saved
            .remove(TMDB_LANGUAGE)
            .unwrap_or_else(|| cfg.tmdb_language.clone()),
    };
    Ok(Settings {
        tmdb: Arc::new(tmdb),
        subtitles: Arc::new(subtitles),
    })
}

pub async fn get(db: &Db, key: &str) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT value FROM settings WHERE key = $1")
        .bind(key)
        .fetch_optional(db)
        .await
}

pub async fn save(db: &mut SqliteConnection, key: &str, value: &str) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO settings (key, value) VALUES ($1, $2)
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value",
    )
    .bind(key)
    .bind(value)
    .execute(db)
    .await?;
    Ok(())
}
