//! Settings stored in the database, on top of the ones in the environment.
use crate::config::Config;
use sqlx::{PgConnection, PgPool};
use std::collections::HashMap;

pub const TMDB_KEY: &str = "tmdb_api_key";
/// Argon2 hash of the password chosen in the web page.
pub const PASSWORD: &str = "password_hash";
pub const TMDB_LANGUAGE: &str = "tmdb_language";

pub struct Tmdb {
    pub key: Option<String>,
    /// The key comes from the database, not from the environment.
    pub key_saved: bool,
    pub language: String,
}

pub async fn load(cfg: &Config, db: &PgPool) -> sqlx::Result<Tmdb> {
    let mut saved: HashMap<String, String> = sqlx::query_as("SELECT key, value FROM settings")
        .fetch_all(db)
        .await?
        .into_iter()
        .collect();
    let key = saved.remove(TMDB_KEY);
    Ok(Tmdb {
        key_saved: key.is_some(),
        key: key.or_else(|| cfg.tmdb_api_key.clone()),
        language: saved
            .remove(TMDB_LANGUAGE)
            .unwrap_or_else(|| cfg.tmdb_language.clone()),
    })
}

pub async fn get(db: &PgPool, key: &str) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT value FROM settings WHERE key = $1")
        .bind(key)
        .fetch_optional(db)
        .await
}

pub async fn save(db: &mut PgConnection, key: &str, value: &str) -> sqlx::Result<()> {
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
