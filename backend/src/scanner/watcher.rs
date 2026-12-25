//! Real-time filesystem watching with debouncing.
use crate::{db, state::AppState};
use notify::{RecommendedWatcher, RecursiveMode, Watcher};
use std::{
    collections::HashSet,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex, OnceLock, PoisonError,
    },
    time::Duration,
};
use tokio::sync::mpsc;

/// Wait for this much silence before indexing, so files are complete.
const QUIET: Duration = Duration::from_secs(3);
/// Above this many changed paths a full scan is cheaper.
const MAX_PENDING: usize = 5000;

#[derive(Default)]
pub struct Handle {
    active: Mutex<Option<RecommendedWatcher>>,
    errors: Mutex<Vec<String>>,
    tx: OnceLock<mpsc::Sender<PathBuf>>,
    overflow: Arc<AtomicBool>,
}

impl Handle {
    /// Problems shown in the library panel (e.g. inotify limit reached).
    pub fn errors(&self) -> Vec<String> {
        self.errors
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

/// Starts the debouncing task. Call once at startup.
pub fn spawn(app: &AppState) {
    let (tx, mut rx) = mpsc::channel::<PathBuf>(20_000);
    if app.scanner.watcher.tx.set(tx).is_err() {
        return;
    }
    let app = app.clone();
    tokio::spawn(async move {
        while let Some(first) = rx.recv().await {
            let mut pending = HashSet::from([first]);
            // Keep collecting until quiet, but don't starve under constant writes.
            let deadline = tokio::time::Instant::now() + Duration::from_secs(60);
            while let Ok(Some(p)) = tokio::time::timeout(QUIET, rx.recv()).await {
                pending.insert(p);
                if pending.len() > MAX_PENDING || tokio::time::Instant::now() > deadline {
                    break;
                }
            }
            let overflow = app.scanner.watcher.overflow.swap(false, Ordering::Relaxed);
            if overflow || pending.len() > MAX_PENDING {
                rescan_watched(&app).await;
                while rx.try_recv().is_ok() {}
                continue;
            }
            // Directories cover their children.
            let mut paths: Vec<PathBuf> = pending.into_iter().collect();
            paths.sort();
            paths.dedup_by(|b, a| b.starts_with(&*a) && a.is_dir());
            if let Err(e) = super::refresh_paths(&app, paths).await {
                tracing::error!("incremental update failed: {e:#}");
            }
        }
    });
}

async fn rescan_watched(app: &AppState) {
    match db::libraries(&app.db).await {
        Ok(libs) => {
            for lib in libs.into_iter().filter(|l| l.watch) {
                // Already running is fine.
                let _ = super::start(app, lib, super::Mode::Scan);
            }
        }
        Err(e) => tracing::error!("cannot list libraries: {e}"),
    }
}

/// Rebuilds the watcher from the libraries that have watching enabled.
pub async fn sync(app: &AppState) -> anyhow::Result<()> {
    let folders: Vec<PathBuf> = db::libraries(&app.db)
        .await?
        .into_iter()
        .filter(|l| l.watch)
        .flat_map(|l| l.folders)
        .filter_map(|f| super::usable_folder(app, &f))
        .collect();
    let app = app.clone();
    // Registering inotify watches walks the whole tree, so keep it off the runtime.
    tokio::task::spawn_blocking(move || {
        let handle = &app.scanner.watcher;
        let Some(tx) = handle.tx.get().cloned() else {
            return;
        };
        let overflow = handle.overflow.clone();
        let mut errors = Vec::new();
        let watcher = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
            // The empty path only wakes the task so that it notices the flag.
            let lost_events = || {
                overflow.store(true, Ordering::Relaxed);
                let _ = tx.try_send(PathBuf::new());
            };
            let Ok(event) = res else {
                lost_events();
                return;
            };
            if event.need_rescan() {
                lost_events();
            }
            if event.kind.is_access() {
                return;
            }
            for p in event.paths {
                if tx.try_send(p).is_err() {
                    overflow.store(true, Ordering::Relaxed);
                }
            }
        });
        let watcher = match watcher {
            Ok(mut w) => {
                for f in &folders {
                    if let Err(e) = w.watch(f, RecursiveMode::Recursive) {
                        tracing::warn!("cannot watch {f:?}: {e}");
                        errors.push(match e.kind {
                            notify::ErrorKind::MaxFilesWatch => format!(
                                "{}: too many folders to watch; raise fs.inotify.max_user_watches",
                                f.display()
                            ),
                            _ => format!("{}: {e}", f.display()),
                        });
                    }
                }
                Some(w)
            }
            Err(e) => {
                errors.push(e.to_string());
                None
            }
        };
        *handle.active.lock().unwrap_or_else(PoisonError::into_inner) = watcher;
        *handle.errors.lock().unwrap_or_else(PoisonError::into_inner) = errors;
    })
    .await?;
    Ok(())
}
