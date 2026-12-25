//! Shared application state.
use crate::{
    api::Password,
    config::Config,
    events::Events,
    file_manager::Roots,
    metadata::opensubtitles::Login,
    scanner::Scanner,
    settings::{self, Settings, Subtitles, Tmdb},
    streaming::hls::Hls,
};
use moka::future::Cache;
use serde_json::Value;
use sqlx::PgPool;
use std::{
    sync::{Arc, PoisonError, RwLock},
    time::Duration,
};
use tokio::sync::{Mutex, Notify, OwnedMutexGuard, Semaphore};

pub type AppState = Arc<App>;

pub struct App {
    pub cfg: Config,
    pub db: PgPool,
    pub http: reqwest::Client,
    pub roots: Roots,
    pub events: Events,
    pub scanner: Scanner,
    /// Files compared so far and in total, while looking for duplicates.
    pub hashing: std::sync::Mutex<Option<(usize, usize)>>,
    pub hls: Hls,
    /// Responses of hot, read-only queries. Cleared whenever the data changes.
    pub hot: Cache<String, Arc<Value>>,
    /// Session token hash -> valid.
    pub sessions: Cache<[u8; 32], ()>,
    /// Failed logins per client address.
    pub login_failures: Cache<std::net::IpAddr, u32>,
    /// Pending zip downloads.
    pub downloads: Cache<uuid::Uuid, Arc<Vec<std::path::PathBuf>>>,
    /// File id -> path, saves a query per thumbnail / range request.
    pub paths: Cache<i64, Arc<std::path::PathBuf>>,
    locks: Cache<String, Arc<Mutex<()>>>,
    /// Bounds CPU-heavy work (decoding, probing).
    pub cpu: Arc<Semaphore>,
    /// Wakes the music metadata worker.
    pub enrich: Notify,
    /// Wakes the search for openings.
    pub intros: Notify,
    /// Session in OpenSubtitles.
    pub opensubtitles: Mutex<Option<Login>>,
    /// `None` when authentication is disabled.
    password: Option<RwLock<Arc<Password>>>,
    /// ffmpeg has the filters needed to convert HDR to SDR.
    pub tonemap: bool,
    pub ffmpeg_ok: bool,
    settings: RwLock<Settings>,
}

fn cache<K, V>(capacity: u64, ttl: u64) -> Cache<K, V>
where
    K: std::hash::Hash + Eq + Send + Sync + 'static,
    V: Clone + Send + Sync + 'static,
{
    Cache::builder()
        .max_capacity(capacity)
        .time_to_live(Duration::from_secs(ttl))
        .build()
}

impl App {
    pub async fn new(
        cfg: Config,
        db: PgPool,
        password: Option<Password>,
    ) -> anyhow::Result<AppState> {
        let contact = cfg
            .musicbrainz_contact
            .as_deref()
            .unwrap_or("self-hosted media server");
        let http = reqwest::Client::builder()
            .user_agent(format!(
                "streaming-media/{} ( {contact} )",
                env!("CARGO_PKG_VERSION")
            ))
            .timeout(Duration::from_secs(30))
            .build()?;
        let filters = tokio::process::Command::new(&cfg.ffmpeg)
            .args(["-hide_banner", "-filters"])
            .output()
            .await;
        let ffmpeg_ok = filters.is_ok();
        if !ffmpeg_ok {
            tracing::warn!("ffmpeg not found: video indexing and conversion are unavailable");
        }
        let filters = filters.map(|o| o.stdout).unwrap_or_default();
        let filters = String::from_utf8_lossy(&filters);
        let settings = settings::load(&cfg, &db).await?;
        Ok(Arc::new(App {
            settings: RwLock::new(settings),
            roots: Roots::new(&cfg.media_roots),
            http,
            events: Events::default(),
            scanner: Scanner::default(),
            hashing: Default::default(),
            hls: Hls::default(),
            hot: cache(500, 60),
            sessions: cache(1000, 300),
            login_failures: cache(10_000, 300),
            downloads: cache(100, 300),
            paths: cache(50_000, 600),
            locks: cache(10_000, 1200),
            cpu: Arc::new(Semaphore::new(cfg.scan_concurrency)),
            enrich: Notify::new(),
            intros: Notify::new(),
            opensubtitles: Default::default(),
            password: password.map(|p| RwLock::new(Arc::new(p))),
            tonemap: filters.contains(" zscale ") && filters.contains(" tonemap "),
            ffmpeg_ok,
            cfg,
            db,
        }))
    }

    /// Serialises work on the same item (e.g. two requests for a missing thumbnail).
    pub async fn lock(&self, key: String) -> OwnedMutexGuard<()> {
        self.locks
            .get_with(key, async { Arc::new(Mutex::new(())) })
            .await
            .lock_owned()
            .await
    }

    pub fn auth_enabled(&self) -> bool {
        self.password.is_some()
    }

    pub fn password(&self) -> Option<Arc<Password>> {
        let p = self.password.as_ref()?;
        Some(p.read().unwrap_or_else(PoisonError::into_inner).clone())
    }

    pub fn set_password(&self, new: Password) {
        if let Some(p) = &self.password {
            *p.write().unwrap_or_else(PoisonError::into_inner) = Arc::new(new);
        }
    }

    /// Current TMDB key and language.
    pub fn tmdb(&self) -> Arc<Tmdb> {
        self.settings
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .tmdb
            .clone()
    }

    /// Current account in OpenSubtitles and languages.
    pub fn subtitles(&self) -> Arc<Subtitles> {
        self.settings
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .subtitles
            .clone()
    }

    pub async fn reload_settings(&self) -> sqlx::Result<()> {
        let new = settings::load(&self.cfg, &self.db).await?;
        *self
            .settings
            .write()
            .unwrap_or_else(PoisonError::into_inner) = new;
        Ok(())
    }

    pub fn invalidate(&self) {
        self.hot.invalidate_all();
    }
}
