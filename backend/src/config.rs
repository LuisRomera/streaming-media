//! Environment-driven configuration.
use anyhow::{bail, Context, Result};
use std::{net::SocketAddr, path::PathBuf, str::FromStr};

#[derive(Debug, Clone)]
pub struct Config {
    /// PostgreSQL database of earlier versions, to copy it the first time.
    pub database_url: Option<String>,
    pub db_max_connections: u32,
    pub bind_addr: SocketAddr,
    /// Address to reach it from outside, which is told to the apps.
    pub remote_url: Option<String>,
    pub media_roots: Vec<PathBuf>,
    pub data_dir: PathBuf,
    pub static_dir: PathBuf,
    pub auth_password: Option<String>,
    pub auth_disabled: bool,
    pub tmdb_api_key: Option<String>,
    pub tmdb_language: String,
    /// Another address for the TMDB API, such as a proxy.
    pub tmdb_api_url: String,
    pub opensubtitles_key: Option<String>,
    pub opensubtitles_username: Option<String>,
    pub opensubtitles_password: Option<String>,
    pub subtitle_languages: String,
    pub opensubtitles_url: String,
    /// Look for the opening of the episodes, to be able to skip it.
    pub detect_intros: bool,
    pub music_metadata: bool,
    pub musicbrainz_contact: Option<String>,
    pub scan_concurrency: usize,
    pub max_transcodes: usize,
    pub transcode_preset: String,
    pub cache_max_bytes: u64,
    pub ffmpeg: String,
    pub ffprobe: String,
}

fn var(name: &str) -> Option<String> {
    std::env::var(name)
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

fn parsed<T: FromStr>(name: &str, default: T) -> Result<T>
where
    T::Err: std::error::Error + Send + Sync + 'static,
{
    match var(name) {
        Some(v) => v
            .parse()
            .with_context(|| format!("invalid value for {name}: {v:?}")),
        None => Ok(default),
    }
}

fn flag(name: &str, default: bool) -> bool {
    var(name).map_or(default, |v| {
        matches!(v.to_lowercase().as_str(), "1" | "true" | "yes" | "on")
    })
}

impl Config {
    pub fn from_env() -> Result<Self> {
        let cores = std::thread::available_parallelism().map_or(2, |n| n.get());
        let media_roots: Vec<PathBuf> = var("MEDIA_ROOTS")
            .unwrap_or_else(|| "/media".into())
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
            .collect();
        if let Some(bad) = media_roots.iter().find(|p| !p.is_absolute()) {
            bail!("MEDIA_ROOTS entries must be absolute paths: {bad:?}");
        }
        let remote_url = var("REMOTE_URL").map(|u| u.trim_end_matches('/').to_string());
        if let Some(bad) = remote_url
            .as_ref()
            .filter(|u| !u.starts_with("http://") && !u.starts_with("https://"))
        {
            bail!("REMOTE_URL must start with http:// or https://: {bad:?}");
        }
        Ok(Self {
            database_url: var("DATABASE_URL"),
            db_max_connections: parsed("DB_MAX_CONNECTIONS", 8)?,
            bind_addr: parsed("BIND_ADDR", SocketAddr::from(([0, 0, 0, 0], 8096)))?,
            remote_url,
            media_roots,
            data_dir: var("DATA_DIR").unwrap_or_else(|| "./data".into()).into(),
            static_dir: var("STATIC_DIR")
                .unwrap_or_else(|| "../frontend/dist".into())
                .into(),
            auth_password: var("AUTH_PASSWORD"),
            auth_disabled: flag("AUTH_DISABLED", false),
            tmdb_api_key: var("TMDB_API_KEY"),
            tmdb_language: var("TMDB_LANGUAGE").unwrap_or_else(|| "en-US".into()),
            tmdb_api_url: var("TMDB_API_URL")
                .unwrap_or_else(|| "https://api.themoviedb.org/3".into()),
            opensubtitles_key: var("OPENSUBTITLES_API_KEY"),
            opensubtitles_username: var("OPENSUBTITLES_USERNAME"),
            opensubtitles_password: var("OPENSUBTITLES_PASSWORD"),
            subtitle_languages: var("SUBTITLE_LANGUAGES").unwrap_or_else(|| "en".into()),
            opensubtitles_url: var("OPENSUBTITLES_API_URL")
                .unwrap_or_else(|| crate::metadata::opensubtitles::DEFAULT_URL.into()),
            detect_intros: flag("DETECT_INTROS", true),
            music_metadata: flag("MUSIC_METADATA", true),
            musicbrainz_contact: var("MUSICBRAINZ_CONTACT"),
            scan_concurrency: parsed("SCAN_CONCURRENCY", (cores / 2).clamp(1, 8))?.max(1),
            max_transcodes: parsed("MAX_TRANSCODES", 3usize)?.max(1),
            transcode_preset: var("TRANSCODE_PRESET").unwrap_or_else(|| "veryfast".into()),
            cache_max_bytes: parsed("CACHE_MAX_GB", 5u64)?.max(1) << 30,
            ffmpeg: var("FFMPEG_PATH").unwrap_or_else(|| "ffmpeg".into()),
            ffprobe: var("FFPROBE_PATH").unwrap_or_else(|| "ffprobe".into()),
        })
    }
}
