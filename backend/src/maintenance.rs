//! Periodic clean-up of caches, sessions and abandoned uploads.
use crate::{now, state::AppState};
use std::{path::Path, time::Duration};

/// Deletes the least recently modified files until `dir` is below `max` bytes.
fn shrink(dir: &Path, max: u64) {
    let mut files: Vec<_> = walkdir::WalkDir::new(dir)
        .into_iter()
        .flatten()
        .filter(|e| e.file_type().is_file())
        .filter_map(|e| {
            let m = e.metadata().ok()?;
            Some((m.modified().ok()?, m.len(), e.into_path()))
        })
        .collect();
    let mut total: u64 = files.iter().map(|f| f.1).sum();
    files.sort();
    for (_, size, path) in files {
        if total <= max {
            break;
        }
        if std::fs::remove_file(path).is_ok() {
            total -= size;
        }
    }
}

pub async fn run(app: AppState) {
    let mut tick = tokio::time::interval(Duration::from_secs(900));
    loop {
        tick.tick().await;
        let (cache, max) = (app.cfg.data_dir.join("cache"), app.cfg.cache_max_bytes);
        let _ = tokio::task::spawn_blocking(move || {
            shrink(&cache.join("audio"), max / 2);
            shrink(&cache.join("previews"), max / 2);
        })
        .await;
        if let Err(e) = database(&app).await {
            tracing::warn!("maintenance: {e}");
        }
        if let Err(e) = crate::trash::purge(&app).await {
            tracing::warn!("emptying the trash: {e}");
        }
    }
}

async fn database(app: &AppState) -> sqlx::Result<()> {
    sqlx::query(concat!("DELETE FROM sessions WHERE expires_at < ", now!()))
        .execute(&app.db)
        .await?;
    let stale: Vec<String> = sqlx::query_scalar(concat!(
        "DELETE FROM uploads WHERE created_at < ",
        now!("-3 days"),
        " RETURNING temp_path"
    ))
    .fetch_all(&app.db)
    .await?;
    // Keeps the statistics that queries are planned with up to date.
    sqlx::query("PRAGMA optimize").execute(&app.db).await?;
    for path in stale {
        let _ = tokio::fs::remove_file(path).await;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn shrinks_to_limit() {
        let d = tempfile::tempdir().unwrap();
        for i in 0..5 {
            std::fs::write(d.path().join(i.to_string()), [0u8; 100]).unwrap();
        }
        super::shrink(d.path(), 250);
        assert_eq!(std::fs::read_dir(d.path()).unwrap().count(), 2);
    }
}
