use anyhow::{Context, Result};
use std::net::SocketAddr;
use streaming_media::{
    api, config::Config, db, intros, maintenance, metadata, scanner::watcher, state::App,
};
use tracing_subscriber::EnvFilter;

// Returns memory to the system after large image batches much better than glibc.
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

#[tokio::main]
async fn main() -> Result<()> {
    // Real environment variables win over .env files.
    for file in [".env", "../.env"] {
        let _ = dotenvy::from_filename(file);
    }
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "info,sqlx=warn,tower_http=warn".into()),
        )
        .init();

    let cfg = Config::from_env()?;
    for dir in ["thumbs", "artwork", "subtitles", "cache"] {
        std::fs::create_dir_all(cfg.data_dir.join(dir))
            .with_context(|| format!("DATA_DIR {:?} is not writable", cfg.data_dir))?;
    }
    // Left over from a previous run.
    let _ = std::fs::remove_dir_all(cfg.data_dir.join("cache/hls"));

    let pool = db::connect(&cfg.database_url, cfg.db_max_connections).await?;
    let password = api::load_password(&cfg, &pool).await?;
    let addr = cfg.bind_addr;
    let app = App::new(cfg, pool, password).await?;
    if app.roots.list().is_empty() {
        tracing::warn!("none of the MEDIA_ROOTS folders exists; the file manager will be empty");
    }
    if app.tmdb().key.is_none() {
        tracing::info!("no TMDB key: showing local files without online metadata");
    }

    watcher::spawn(&app);
    tokio::spawn(maintenance::run(app.clone()));
    tokio::spawn(metadata::music::worker(app.clone()));
    tokio::spawn(intros::worker(app.clone()));
    tokio::spawn({
        let app = app.clone();
        async move {
            if let Err(e) = watcher::sync(&app).await {
                tracing::error!("cannot start folder watching: {e:#}");
            }
        }
    });

    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .with_context(|| format!("binding {addr}"))?;
    tracing::info!("listening on http://{addr}");
    let service = api::router(app).into_make_service_with_connect_info::<SocketAddr>();
    // Open streams and SSE connections never finish by themselves, so shut down directly.
    tokio::select! {
        r = axum::serve(listener, service) => r?,
        _ = shutdown() => tracing::info!("shutting down"),
    }
    Ok(())
}

async fn shutdown() {
    use tokio::signal::unix::{signal, SignalKind};
    match signal(SignalKind::terminate()) {
        Ok(mut term) => {
            tokio::select! {
                _ = term.recv() => {}
                _ = tokio::signal::ctrl_c() => {}
            }
        }
        Err(_) => {
            let _ = tokio::signal::ctrl_c().await;
        }
    }
}
