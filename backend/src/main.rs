use anyhow::{bail, Result};
use std::path::Path;
use streaming_media::{config::Config, db, server};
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
    server::run(cfg, |_, _| (), shutdown()).await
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

#[cfg(unix)]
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

#[cfg(windows)]
async fn shutdown() {
    let _ = tokio::signal::ctrl_c().await;
}
