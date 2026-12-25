use anyhow::{bail, Context, Result};
use std::{net::SocketAddr, path::Path, time::Duration};
use streaming_media::{
    api,
    config::Config,
    db::{self, Db},
    import, intros, maintenance, metadata,
    scanner::watcher,
    state::App,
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
            // Docker Compose passes it empty when it isn't set.
            std::env::var("RUST_LOG")
                .ok()
                .filter(|v| !v.trim().is_empty())
                .and_then(|v| EnvFilter::try_new(v).ok())
                .unwrap_or_else(|| "info,sqlx=warn,tower_http=warn".into()),
        )
        .init();

    let cfg = Config::from_env()?;
    let args: Vec<String> = std::env::args().skip(1).collect();
    if !args.is_empty() {
        return command(&cfg, &args).await;
    }
    for dir in ["thumbs", "artwork", "subtitles", "cache"] {
        std::fs::create_dir_all(cfg.data_dir.join(dir))
            .with_context(|| format!("DATA_DIR {:?} is not writable", cfg.data_dir))?;
    }
    // Left over from a previous run.
    let _ = std::fs::remove_dir_all(cfg.data_dir.join("cache/hls"));

    let file = cfg.data_dir.join(db::FILE);
    if let (Some(url), false) = (&cfg.database_url, file.exists()) {
        import::run(url, &cfg.data_dir).await?;
    }
    let db = Db::open(&file, cfg.db_max_connections).await?;
    let password = api::load_password(&cfg, &db).await?;
    let addr = cfg.bind_addr;
    let app = App::new(cfg, db.clone(), password).await?;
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
    tokio::spawn(api::radio_logos(app.clone()));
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
    // Leaves everything in a single file. What is still using it isn't worth the wait.
    let _ = tokio::time::timeout(Duration::from_secs(5), db.close()).await;
    Ok(())
}

/// What can be done from a terminal, also while the server is running.
async fn command(cfg: &Config, args: &[String]) -> Result<()> {
    let file = cfg.data_dir.join(db::FILE);
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args[..] {
        ["backup", to] => {
            db::backup(&file, Path::new(to)).await?;
            println!("Copy written to {to}");
        }
        ["reset-password"] => {
            db::reset_password(&file).await?;
            println!("AUTH_PASSWORD applies again. Restart the server.");
        }
        _ => bail!("Usage: streaming-media [backup FILE | reset-password]"),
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
