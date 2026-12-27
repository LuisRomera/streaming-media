//! The whole server, from its database to the last connection. It is used by its own program and
//! by the desktop application, which carries it inside.
use crate::{
    api,
    config::Config,
    db::{self, Db},
    import, intros, maintenance, metadata,
    scanner::watcher,
    state::{App, AppState},
};
use anyhow::{Context, Result};
use std::{future::Future, net::SocketAddr, time::Duration};

/// Works until `stop` finishes. `ready` is called with its address when it can be used.
pub async fn run(
    cfg: Config,
    ready: impl FnOnce(SocketAddr, &AppState),
    stop: impl Future<Output = ()>,
) -> Result<()> {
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
    let addr = listener.local_addr()?;
    tracing::info!("listening on http://{addr}");
    ready(addr, &app);
    let service = api::router(app).into_make_service_with_connect_info::<SocketAddr>();
    // Open streams and SSE connections never finish by themselves, so shut down directly.
    tokio::select! {
        r = axum::serve(listener, service) => r?,
        () = stop => tracing::info!("shutting down"),
    }
    // Leaves everything in a single file. What is still using it isn't worth the wait.
    let _ = tokio::time::timeout(Duration::from_secs(5), db.close()).await;
    Ok(())
}
