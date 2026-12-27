//! Library indexing: full scans, incremental updates and the filesystem watcher.
pub mod parser;
pub mod watcher;

use crate::{
    db::{self, Db, Library},
    error::{ApiResult, AppError},
    events::{Event, JobState},
    media_processing::{audio, edits, exif, ffmpeg, images, raw},
    metadata, now,
    state::AppState,
};
use anyhow::{Context, Result};
use chrono::{DateTime, Local, Utc};
use serde::Deserialize;
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
    time::{Duration, Instant},
};
use tokio::{sync::mpsc, task::JoinSet};
use tokio_util::sync::CancellationToken;
use walkdir::{DirEntry, WalkDir};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaKind {
    Video,
    Audio,
    Photo,
}

impl MediaKind {
    pub fn of(path: &Path) -> Option<Self> {
        let ext = path.extension()?.to_str()?.to_lowercase();
        Some(match ext.as_str() {
            "mp4" | "m4v" | "mkv" | "webm" | "avi" | "mov" | "wmv" | "flv" | "mpg" | "mpeg"
            | "m2ts" | "mts" | "ts" | "3gp" | "ogv" | "vob" | "divx" => Self::Video,
            "mp3" | "flac" | "m4a" | "m4b" | "aac" | "ogg" | "oga" | "opus" | "wav" | "aiff"
            | "aif" | "ape" | "wv" | "mpc" => Self::Audio,
            "jpg" | "jpeg" | "png" | "webp" | "gif" | "heic" | "heif" | "avif" | "tif" | "tiff"
            | "bmp" | "jxl" | "jfif" => Self::Photo,
            e if raw::is_raw(e) => Self::Photo,
            _ => return None,
        })
    }
    fn as_str(self) -> &'static str {
        match self {
            Self::Video => "video",
            Self::Audio => "audio",
            Self::Photo => "photo",
        }
    }
    fn wanted_in(self, library_kind: &str) -> bool {
        match library_kind {
            "music" => self == Self::Audio,
            "photos" => self != Self::Audio,
            _ => self == Self::Video,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    /// Index new and changed files, remove missing ones.
    Scan,
    /// Also refetch metadata / reread tags of everything that wasn't edited by hand.
    Metadata,
    /// Also regenerate thumbnails.
    Thumbnails,
}

/// Which of the files that are already indexed are processed again.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Recheck {
    /// Those that changed on disk or were left unfinished.
    Changed,
    /// Also those that failed: the cause may have been temporary.
    Errors,
    All,
}

struct Job {
    cancel: CancellationToken,
    state: JobState,
}

#[derive(Default)]
pub struct Scanner {
    jobs: Mutex<HashMap<i64, Job>>,
    pub watcher: watcher::Handle,
}

impl Scanner {
    fn jobs(&self) -> MutexGuard<'_, HashMap<i64, Job>> {
        self.jobs.lock().unwrap_or_else(PoisonError::into_inner)
    }
    pub fn active(&self) -> Vec<JobState> {
        self.jobs().values().map(|j| j.state.clone()).collect()
    }
    pub fn cancel(&self, library_id: i64) {
        if let Some(j) = self.jobs().get(&library_id) {
            j.cancel.cancel();
        }
    }
}

/// Publishes job progress, at most a few times per second.
struct Progress {
    app: AppState,
    state: JobState,
    last: Instant,
}

impl Progress {
    fn publish(&mut self) {
        self.last = Instant::now();
        if let Some(j) = self.app.scanner.jobs().get_mut(&self.state.library_id) {
            j.state = self.state.clone();
        }
        self.app.events.send(Event::Job(self.state.clone()));
    }
    fn tick(&mut self) {
        if self.last.elapsed() > Duration::from_millis(250) {
            self.publish();
        }
    }
    fn phase(&mut self, phase: &str, total: u64) {
        self.state.phase = phase.into();
        self.state.total = total;
        self.state.done = 0;
        self.publish();
    }
}

pub fn start(app: &AppState, library: Library, mode: Mode) -> ApiResult<()> {
    let state = JobState {
        library_id: library.id,
        phase: "scanning".into(),
        status: "running".into(),
        done: 0,
        total: 0,
        errors: 0,
        current: String::new(),
        message: None,
    };
    let cancel = CancellationToken::new();
    {
        let mut jobs = app.scanner.jobs();
        if jobs.contains_key(&library.id) {
            return Err(AppError::Conflict(
                "This library is already being scanned".into(),
            ));
        }
        jobs.insert(
            library.id,
            Job {
                cancel: cancel.clone(),
                state: state.clone(),
            },
        );
    }
    let app = app.clone();
    tokio::spawn(async move {
        let mut progress = Progress {
            app: app.clone(),
            state,
            last: Instant::now(),
        };
        progress.publish();
        let id = library.id;
        // A separate task so that a panic can't leave the job registered forever.
        let task = tokio::spawn({
            let (app, cancel) = (app.clone(), cancel.clone());
            async move {
                let result = run(&app, &library, mode, &cancel, &mut progress).await;
                (result, progress.state)
            }
        });
        let fallback = JobState {
            library_id: id,
            phase: "scanning".into(),
            status: "error".into(),
            done: 0,
            total: 0,
            errors: 0,
            current: String::new(),
            message: Some("The scan stopped unexpectedly".into()),
        };
        let state = match task.await {
            Ok((result, mut state)) => {
                state.current.clear();
                match result {
                    Ok(note) => {
                        state.status = if cancel.is_cancelled() {
                            "cancelled"
                        } else {
                            "done"
                        }
                        .into();
                        state.message = note;
                    }
                    Err(e) => {
                        tracing::error!("scan of library {id} failed: {e:#}");
                        state.status = "error".into();
                        state.message = Some("The scan failed; see the server log".into());
                    }
                }
                state
            }
            Err(e) => {
                tracing::error!("scan of library {id} crashed: {e}");
                fallback
            }
        };
        app.scanner.jobs().remove(&id);
        app.invalidate();
        app.events.send(Event::Job(state));
        app.events.send(Event::LibraryChanged { library_id: id });
    });
    Ok(())
}

#[derive(Debug, Clone)]
struct Found {
    path: PathBuf,
    root: PathBuf,
    kind: MediaKind,
    size: i64,
    mtime: DateTime<Utc>,
}

fn visible(e: &DirEntry) -> bool {
    e.depth() == 0 || !e.file_name().to_str().is_some_and(hidden_name)
}

/// Hidden files, NAS housekeeping ("@Recycle", "@eaDir") and system folders.
fn hidden_name(n: &str) -> bool {
    n.starts_with('.') || n.starts_with('@') || matches!(n, "$RECYCLE.BIN" | "lost+found")
}

fn inspect(library_kind: &str, root: &Path, path: &Path) -> Option<Found> {
    let kind = MediaKind::of(path).filter(|k| k.wanted_in(library_kind))?;
    if !matches!(library_kind, "music" | "photos") && is_extra(root, path) {
        return None;
    }
    if path.to_str().is_none() {
        tracing::warn!("skipping file with a non UTF-8 name: {path:?}");
        return None;
    }
    let meta = std::fs::metadata(path)
        .ok()
        .filter(|m| m.is_file() && m.len() > 0)?;
    Some(Found {
        path: path.to_path_buf(),
        root: root.to_path_buf(),
        kind,
        size: meta.len() as i64,
        mtime: meta.modified().ok()?.into(),
    })
}

/// Trailers, samples and bonus material would otherwise show up as separate movies.
fn is_extra(root: &Path, path: &Path) -> bool {
    let stem = path
        .file_stem()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase();
    let in_folder = path
        .parent()
        .and_then(|p| p.strip_prefix(root).ok())
        .is_some_and(|p| {
            p.components().any(|c| {
                matches!(
                    c.as_os_str().to_string_lossy().to_lowercase().as_str(),
                    "sample"
                        | "samples"
                        | "trailers"
                        | "featurettes"
                        | "extras"
                        | "behind the scenes"
                        | "deleted scenes"
                )
            })
        });
    in_folder
        || stem == "sample"
        || ["-sample", ".sample", "-trailer", ".trailer"]
            .iter()
            .any(|s| stem.ends_with(s))
}

/// Walks `start` sending batches. Returns false if anything could not be read, in which
/// case missing files must not be treated as deleted.
fn walk(kind: &str, root: &Path, start: &Path, tx: &mpsc::Sender<Vec<Found>>) -> bool {
    let mut complete = true;
    let mut batch = Vec::with_capacity(500);
    // Symlinks aren't followed: they may lead outside the media roots or loop.
    for entry in WalkDir::new(start).into_iter().filter_entry(visible) {
        match entry {
            Ok(e) if e.file_type().is_file() => {
                if let Some(f) = inspect(kind, root, e.path()) {
                    batch.push(f);
                }
            }
            Ok(_) => {}
            Err(e) => {
                tracing::warn!("cannot read {:?}: {e}", e.path());
                complete = false;
            }
        }
        if batch.len() >= 500 && tx.blocking_send(std::mem::take(&mut batch)).is_err() {
            return false;
        }
    }
    (batch.is_empty() || tx.blocking_send(batch).is_ok()) && complete
}

/// Folder of a library, provided it still is inside the allowed roots.
pub fn usable_folder(app: &AppState, folder: &str) -> Option<PathBuf> {
    match app.roots.existing_dir(folder) {
        Ok(p) => Some(p),
        Err(e) => {
            tracing::warn!("library folder {folder:?} is unavailable: {}", e.message());
            None
        }
    }
}

async fn run(
    app: &AppState,
    lib: &Library,
    mode: Mode,
    cancel: &CancellationToken,
    progress: &mut Progress,
) -> Result<Option<String>> {
    let generation = Utc::now().timestamp_millis();
    let mut skipped = Vec::new();
    // Photos and music rebuild everything from the files themselves.
    let recheck = match (lib.kind.as_str(), mode) {
        ("music", Mode::Metadata) | ("photos", Mode::Metadata | Mode::Thumbnails) => Recheck::All,
        _ => Recheck::Errors,
    };

    for folder in &lib.folders {
        let Some(root) = usable_folder(app, folder) else {
            skipped.push(folder.clone());
            continue;
        };
        let (tx, mut rx) = mpsc::channel(4);
        let walker = tokio::task::spawn_blocking({
            let (kind, root) = (lib.kind.clone(), root.clone());
            move || walk(&kind, &root, &root, &tx)
        });
        let mut found = 0u64;
        while let Some(batch) = rx.recv().await {
            found += batch.len() as u64;
            progress.state.total += batch.len() as u64;
            index(app, lib, batch, generation, recheck, cancel, progress).await?;
            if cancel.is_cancelled() {
                return Ok(None);
            }
        }
        let complete = walker.await?;
        // An unreadable tree or an empty mount point must not wipe the library.
        let known: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM files WHERE library_id = $1 AND path >= $2 || '/' AND path < $2 || '0'",
        )
        .bind(lib.id)
        .bind(root.to_str())
        .fetch_one(&app.db)
        .await?;
        if !complete || (found == 0 && known > 0) {
            skipped.push(folder.clone());
            continue;
        }
        let gone: Vec<i64> = sqlx::query_scalar(
            "DELETE FROM files WHERE library_id = $1 AND scan_gen < $2 AND path >= $3 || '/' AND path < $3 || '0' RETURNING id",
        )
        .bind(lib.id)
        .bind(generation)
        .bind(root.to_str())
        .fetch_all(&app.db)
        .await?;
        forget_files(app, gone).await;
    }
    db::prune_orphans(&app.db).await?;
    if lib.kind == "photos" {
        db::pair_live_photos(&app.db, lib.id).await?;
    }
    sqlx::query(concat!(
        "UPDATE libraries SET last_scan_at = ",
        now!(),
        " WHERE id = $1"
    ))
    .bind(lib.id)
    .execute(&app.db)
    .await?;
    app.invalidate();
    app.events
        .send(Event::LibraryChanged { library_id: lib.id });

    match lib.kind.as_str() {
        "photos" => {}
        "music" => {
            if mode == Mode::Metadata {
                sqlx::query(
                    "UPDATE albums SET enriched = false WHERE NOT locked AND id IN
                     (SELECT t.album_id FROM tracks t JOIN files f ON f.id = t.file_id WHERE f.library_id = $1)",
                )
                .bind(lib.id)
                .execute(&app.db)
                .await?;
                sqlx::query(
                    "UPDATE artists SET enriched = false WHERE id IN
                     (SELECT t.artist_id FROM tracks t JOIN files f ON f.id = t.file_id WHERE f.library_id = $1)",
                )
                .bind(lib.id)
                .execute(&app.db)
                .await?;
            }
            app.enrich.notify_one();
        }
        _ => {
            app.intros.notify_one();
            if mode == Mode::Thumbnails {
                let ids: Vec<i64> =
                    sqlx::query_scalar("SELECT id FROM files WHERE library_id = $1")
                        .bind(lib.id)
                        .fetch_all(&app.db)
                        .await?;
                regenerate_video_thumbs(app, ids, cancel, progress).await;
            }
            if app.tmdb().key.is_some() {
                enrich_titles(app, lib, mode, cancel, progress).await?;
            }
        }
    }
    Ok((!skipped.is_empty()).then(|| {
        format!(
            "Could not read everything in: {}. Nothing was removed from there.",
            skipped.join(", ")
        )
    }))
}

async fn regenerate_video_thumbs(
    app: &AppState,
    ids: Vec<i64>,
    cancel: &CancellationToken,
    progress: &mut Progress,
) {
    progress.phase("thumbnails", ids.len() as u64);
    for chunk in ids.chunks(app.cfg.scan_concurrency) {
        if cancel.is_cancelled() {
            return;
        }
        let jobs = chunk.iter().map(|&id| async move {
            images::remove_thumbs(&app.cfg.data_dir, id);
            thumbnail(app, id, images::Size::Medium).await
        });
        for r in futures::future::join_all(jobs).await {
            progress.state.done += 1;
            progress.state.errors += r.is_err() as u64;
        }
        progress.tick();
    }
}

async fn enrich_titles(
    app: &AppState,
    lib: &Library,
    mode: Mode,
    cancel: &CancellationToken,
    progress: &mut Progress,
) -> Result<()> {
    if mode == Mode::Metadata {
        sqlx::query(
            "UPDATE titles SET match_state = 'pending' WHERE library_id = $1 AND NOT locked",
        )
        .bind(lib.id)
        .execute(&app.db)
        .await?;
    }
    let mut ids: Vec<i64> = sqlx::query_scalar(
        "SELECT id FROM titles WHERE library_id = $1 AND match_state = 'pending' AND NOT locked",
    )
    .bind(lib.id)
    .fetch_all(&app.db)
    .await?;
    // Matched shows that gained episodes since they were last looked up.
    ids.extend(
        sqlx::query_scalar::<_, i64>(
            "SELECT DISTINCT t.id FROM titles t JOIN episodes e ON e.title_id = t.id
             WHERE t.library_id = $1 AND t.match_state = 'matched' AND t.tmdb_id IS NOT NULL AND NOT t.locked
               AND NOT e.looked_up",
        )
        .bind(lib.id)
        .fetch_all(&app.db)
        .await?,
    );
    if ids.is_empty() {
        return Ok(());
    }
    progress.phase("metadata", ids.len() as u64);
    let mut set = JoinSet::new();
    let mut queue = ids.into_iter();
    loop {
        while set.len() < 4 && !cancel.is_cancelled() {
            let Some(id) = queue.next() else { break };
            let app = app.clone();
            set.spawn(async move { metadata::tmdb::identify(&app, id).await });
        }
        let Some(r) = set.join_next().await else {
            break;
        };
        progress.state.done += 1;
        match r {
            Ok(Ok(name)) => progress.state.current = name,
            Ok(Err(e)) => {
                tracing::warn!("metadata lookup failed: {}", e.message());
                progress.state.errors += 1;
            }
            Err(e) => {
                tracing::error!("metadata task crashed: {e}");
                progress.state.errors += 1;
            }
        }
        progress.tick();
    }
    app.invalidate();
    Ok(())
}

/// Indexes the new and changed files of a batch, touching the unchanged ones.
async fn index(
    app: &AppState,
    lib: &Library,
    batch: Vec<Found>,
    generation: i64,
    recheck: Recheck,
    cancel: &CancellationToken,
    progress: &mut Progress,
) -> Result<()> {
    let paths: Vec<&str> = batch.iter().filter_map(|f| f.path.to_str()).collect();
    let known: HashMap<String, (i64, i64, DateTime<Utc>, String)> = sqlx::query_as::<_, (String, i64, i64, DateTime<Utc>, String)>(
        "SELECT path, id, size, mtime, scan_status FROM files WHERE library_id = $1 AND path IN (SELECT value FROM json_each($2))",
    )
    .bind(lib.id)
    .bind(db::list(&paths))
    .fetch_all(&app.db)
    .await?
    .into_iter()
    .map(|(p, id, size, mtime, status)| (p, (id, size, mtime, status)))
    .collect();

    let mut unchanged = Vec::new();
    let mut todo = Vec::new();
    for f in batch {
        match f.path.to_str().and_then(|p| known.get(p)) {
            Some((id, size, mtime, status))
                if recheck != Recheck::All
                    && status != "pending"
                    && (status != "error" || recheck == Recheck::Changed)
                    && *size == f.size
                    && mtime.timestamp_millis() == f.mtime.timestamp_millis() =>
            {
                unchanged.push(*id)
            }
            _ => todo.push(f),
        }
    }
    // A full scan deletes what has an older generation than its own, so an update that began
    // before it must never lower the generation of a file.
    sqlx::query("UPDATE files SET scan_gen = max(scan_gen, $1) WHERE id IN (SELECT value FROM json_each($2))")
        .bind(generation)
        .bind(db::list(&unchanged))
        .execute(&app.db)
        .await?;
    progress.state.done += unchanged.len() as u64;
    progress.tick();

    let mut set: JoinSet<(PathBuf, Result<()>)> = JoinSet::new();
    let mut queue = todo.into_iter();
    loop {
        // Slightly more tasks than CPU permits, so that DB and disk waits overlap.
        while set.len() < app.cfg.scan_concurrency * 2 && !cancel.is_cancelled() {
            let Some(f) = queue.next() else { break };
            let (app, lib) = (app.clone(), lib.clone());
            set.spawn(async move {
                let r = process(&app, &lib, &f, generation).await;
                (f.path, r)
            });
        }
        let Some(r) = set.join_next().await else {
            break;
        };
        progress.state.done += 1;
        match r {
            Ok((path, r)) => {
                if let Some(n) = path.file_name() {
                    progress.state.current = n.to_string_lossy().into_owned();
                }
                if let Err(e) = r {
                    tracing::warn!("cannot index {path:?}: {e:#}");
                    progress.state.errors += 1;
                }
            }
            Err(e) => {
                tracing::error!("indexing task crashed: {e}");
                progress.state.errors += 1;
            }
        }
        progress.tick();
    }
    Ok(())
}

async fn process(app: &AppState, lib: &Library, f: &Found, generation: i64) -> Result<()> {
    let path = f.path.to_str().context("non UTF-8 path")?;
    let dir = f
        .path
        .parent()
        .and_then(Path::to_str)
        .context("no parent")?;
    let name = f
        .path
        .file_name()
        .and_then(|n| n.to_str())
        .context("no name")?;
    // added_at uses the file's own date so that a first scan of an existing collection
    // doesn't present everything as added at the same moment.
    let id: i64 = sqlx::query_scalar(
        concat!("INSERT INTO files (library_id, path, dir, name, kind, size, mtime, scan_gen, added_at)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8, min($7, ", now!(), "))
         ON CONFLICT (library_id, path) DO UPDATE SET size = EXCLUDED.size, mtime = EXCLUDED.mtime,
             scan_gen = max(files.scan_gen, EXCLUDED.scan_gen), scan_status = 'pending', scan_error = NULL
         RETURNING id"),
    )
    .bind(lib.id)
    .bind(path)
    .bind(dir)
    .bind(name)
    .bind(f.kind.as_str())
    .bind(f.size)
    .bind(db::utc(f.mtime))
    .bind(generation)
    .fetch_one(&app.db)
    .await?;
    app.paths.invalidate(&id).await;

    let result = match (lib.kind.as_str(), f.kind) {
        ("photos", MediaKind::Photo) => index_photo(app, lib, id, f).await,
        ("photos", _) => index_clip(app, lib, id, f).await,
        ("music", _) => index_track(app, id, f).await,
        _ => index_video(app, lib, id, f).await,
    };
    let error = result
        .as_ref()
        .err()
        .map(|e| format!("{e:#}").replace('\0', ""));
    sqlx::query("UPDATE files SET scan_status = $2, scan_error = $3 WHERE id = $1")
        .bind(id)
        .bind(if error.is_some() { "error" } else { "ok" })
        .bind(error)
        .execute(&app.db)
        .await?;
    result
}

/// What the user changed in the details of a file.
async fn edits(db: &Db, id: i64) -> sqlx::Result<edits::Edits> {
    let saved: Option<String> = sqlx::query_scalar("SELECT edits FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(db)
        .await?;
    Ok(edits::parse(saved.as_deref()))
}

/// Turn chosen by the user, in degrees.
async fn rotation(db: &Db, id: i64) -> sqlx::Result<i16> {
    sqlx::query_scalar("SELECT rotation FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(db)
        .await
}

/// Changes how a photo or video is turned. The file itself isn't modified.
pub async fn rotate(app: &AppState, id: i64, degrees: i16) -> ApiResult<()> {
    let _guard = app.lock(format!("thumb-{id}")).await;
    let (path, kind, duration, before): (String, String, i64, i16) =
        sqlx::query_as("SELECT path, kind, duration_ms, rotation FROM files WHERE id = $1")
            .bind(id)
            .fetch_one(&app.db)
            .await?;
    if kind == "audio" {
        return Err(AppError::bad("Only photos and videos can be rotated"));
    }
    if before == degrees {
        return Ok(());
    }
    let path = app.roots.existing(&path)?;
    let mut tx = app.db.begin().await?;
    sqlx::query("UPDATE files SET rotation = $2 WHERE id = $1")
        .bind(id)
        .bind(degrees)
        .execute(&mut *tx)
        .await?;
    if (before - degrees) % 180 != 0 {
        sqlx::query("UPDATE photos SET width = height, height = width WHERE file_id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    images::remove_thumbs(&app.cfg.data_dir, id);
    let generated = if kind == "video" {
        video_thumbs(app, id, &path, duration).await
    } else {
        photo_thumbs(app, id, &path, &[images::Size::Small, images::Size::Medium]).await
    };
    match generated {
        Ok(g) => {
            sqlx::query("UPDATE photos SET placeholder = $2 WHERE file_id = $1")
                .bind(id)
                .bind(g.placeholder)
                .execute(&app.db)
                .await?;
        }
        // The turn is saved; a video whose frame can't be extracted has no thumbnail anyway.
        Err(e) => tracing::debug!("thumbnail for file {id}: {e:#}"),
    }
    app.invalidate();
    Ok(())
}

async fn photo_thumbs(
    app: &AppState,
    id: i64,
    path: &Path,
    sizes: &'static [images::Size],
) -> Result<images::Generated> {
    let degrees = rotation(&app.db, id).await?;
    let permit = app.cpu.clone().acquire_owned().await?;
    let (path, data_dir, bin) = (
        path.to_path_buf(),
        app.cfg.data_dir.clone(),
        app.cfg.ffmpeg.clone(),
    );
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        images::generate(
            images::load(&path, &bin)?.rotated(degrees),
            &data_dir,
            id,
            sizes,
        )
    })
    .await?
}

async fn index_photo(app: &AppState, lib: &Library, id: i64, f: &Found) -> Result<()> {
    let _guard = app.lock(format!("thumb-{id}")).await;
    let degrees = rotation(&app.db, id).await?;
    let permit = app.cpu.clone().acquire_owned().await?;
    let (path, data_dir, bin) = (
        f.path.clone(),
        app.cfg.data_dir.clone(),
        app.cfg.ffmpeg.clone(),
    );
    let (mut meta, thumbs) = tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let meta = exif::read(&path);
        let _ = std::fs::remove_file(images::thumb_path(&data_dir, id, images::Size::Large));
        let thumbs = images::load(&path, &bin).and_then(|img| {
            images::generate(
                img.rotated(degrees),
                &data_dir,
                id,
                &[images::Size::Small, images::Size::Medium],
            )
        });
        (meta, thumbs)
    })
    .await?;
    let thumbs = thumbs?;
    edits::over_photo(&mut meta, &edits(&app.db, id).await?);
    let taken = meta
        .taken_at
        .unwrap_or_else(|| f.mtime.with_timezone(&Local).naive_local());
    save_photo(
        &app.db,
        id,
        lib.id,
        taken,
        false,
        (thumbs.width as i32, thumbs.height as i32),
        Some(&thumbs.placeholder),
        &meta,
    )
    .await?;
    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn save_photo(
    db: &Db,
    id: i64,
    library_id: i64,
    taken: chrono::NaiveDateTime,
    is_video: bool,
    (width, height): (i32, i32),
    placeholder: Option<&str>,
    m: &exif::Exif,
) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO photos (file_id, library_id, taken_at, is_video, width, height, placeholder,
            camera_make, camera_model, lens, iso, aperture, exposure, focal_length, latitude, longitude)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16)
         ON CONFLICT (file_id) DO UPDATE SET taken_at = EXCLUDED.taken_at, width = EXCLUDED.width,
            height = EXCLUDED.height, placeholder = EXCLUDED.placeholder, camera_make = EXCLUDED.camera_make,
            camera_model = EXCLUDED.camera_model, lens = EXCLUDED.lens, iso = EXCLUDED.iso,
            aperture = EXCLUDED.aperture, exposure = EXCLUDED.exposure, focal_length = EXCLUDED.focal_length,
            latitude = EXCLUDED.latitude, longitude = EXCLUDED.longitude",
    )
    .bind(id)
    .bind(library_id)
    .bind(db::local(taken))
    .bind(is_video)
    .bind(width)
    .bind(height)
    .bind(placeholder)
    .bind(&m.camera_make)
    .bind(&m.camera_model)
    .bind(&m.lens)
    .bind(m.iso)
    .bind(m.aperture)
    .bind(&m.exposure)
    .bind(m.focal_length)
    .bind(m.latitude)
    .bind(m.longitude)
    .execute(db)
    .await?;
    Ok(())
}

async fn save_probe(db: &Db, id: i64, p: &ffmpeg::Probe) -> Result<()> {
    sqlx::query("UPDATE files SET container = $2, duration_ms = $3, streams = $4 WHERE id = $1")
        .bind(id)
        .bind(&p.container)
        .bind(p.duration_ms)
        .bind(serde_json::to_value(&p.streams)?)
        .execute(db)
        .await?;
    Ok(())
}

async fn probe(app: &AppState, path: &Path) -> Result<ffmpeg::Probe> {
    let _permit = app.cpu.acquire().await?;
    ffmpeg::probe(&app.cfg.ffprobe, path).await
}

/// Mobile videos mixed into the photo timeline.
async fn index_clip(app: &AppState, lib: &Library, id: i64, f: &Found) -> Result<()> {
    let p = probe(app, &f.path).await?;
    save_probe(&app.db, id, &p).await?;
    let taken = p
        .creation_time
        // Cameras without a clock write the QuickTime epoch (1904) or 1970.
        .filter(|t| t.timestamp() > 86_400 * 365)
        .unwrap_or(f.mtime)
        .with_timezone(&Local)
        .naive_local();
    let mut meta = exif::Exif {
        latitude: p.location.map(|l| l.0),
        longitude: p.location.map(|l| l.1),
        ..Default::default()
    };
    edits::over_photo(&mut meta, &edits(&app.db, id).await?);
    let _guard = app.lock(format!("thumb-{id}")).await;
    let (width, height) = p.dimensions();
    let dimensions = if rotation(&app.db, id).await? % 180 == 0 {
        (width, height)
    } else {
        (height, width)
    };
    images::remove_thumbs(&app.cfg.data_dir, id);
    // A clip whose frame can't be extracted still belongs in the timeline.
    let g = video_thumbs(app, id, &f.path, p.duration_ms).await;
    let placeholder = g.as_ref().ok().map(|g| g.placeholder.as_str());
    save_photo(
        &app.db,
        id,
        lib.id,
        taken,
        true,
        dimensions,
        placeholder,
        &meta,
    )
    .await?;
    g.map(|_| ())
}

async fn video_thumbs(
    app: &AppState,
    id: i64,
    path: &Path,
    duration_ms: i64,
) -> Result<images::Generated> {
    let degrees = rotation(&app.db, id).await?;
    let permit = app.cpu.clone().acquire_owned().await?;
    // Past the opening logos of a film, early in a short clip.
    let at = if duration_ms > 600_000 {
        duration_ms / 8
    } else {
        (duration_ms / 4).min(1000)
    };
    let jpeg = ffmpeg::frame(&app.cfg.ffmpeg, path, at).await?;
    let data_dir = app.cfg.data_dir.clone();
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        images::generate(
            images::load_bytes(&jpeg)?.rotated(degrees),
            &data_dir,
            id,
            &[
                images::Size::Small,
                images::Size::Medium,
                images::Size::Large,
            ],
        )
    })
    .await?
}

/// Path of a thumbnail, generating it if needed.
pub async fn thumbnail(app: &AppState, id: i64, size: images::Size) -> ApiResult<PathBuf> {
    let dest = images::thumb_path(&app.cfg.data_dir, id, size);
    if tokio::fs::try_exists(&dest).await.unwrap_or(false) {
        return Ok(dest);
    }
    let _guard = app.lock(format!("thumb-{id}")).await;
    if tokio::fs::try_exists(&dest).await.unwrap_or(false) {
        return Ok(dest);
    }
    let (path, kind, duration): (String, String, i64) =
        sqlx::query_as("SELECT path, kind, duration_ms FROM files WHERE id = $1")
            .bind(id)
            .fetch_one(&app.db)
            .await?;
    let path = app.roots.existing(&path)?;
    let result = match kind.as_str() {
        "video" => video_thumbs(app, id, &path, duration).await.map(|_| ()),
        "photo" => {
            let sizes: &[images::Size] = match size {
                images::Size::Small => &[images::Size::Small],
                images::Size::Medium => &[images::Size::Medium],
                images::Size::Large => &[images::Size::Large],
            };
            photo_thumbs(app, id, &path, sizes).await.map(|_| ())
        }
        _ => return Err(AppError::NotFound),
    };
    result.map_err(|e| {
        tracing::debug!("thumbnail for file {id}: {e:#}");
        AppError::NotFound
    })?;
    Ok(dest)
}

async fn index_video(app: &AppState, lib: &Library, id: i64, f: &Found) -> Result<()> {
    // The title is registered even if probing fails, so the file is visible either way.
    let p = parser::parse_video(&f.root, &f.path, lib.kind == "shows");
    let probed = probe(app, &f.path).await;
    let mut quality = p.quality.clone();
    if let Ok(probe) = &probed {
        save_probe(&app.db, id, probe).await?;
        if quality.is_none() {
            quality = quality_label(probe.dimensions());
        }
    }
    images::remove_thumbs(&app.cfg.data_dir, id);
    let title = link_video(
        &app.db,
        lib.id,
        &lib.kind,
        id,
        f.mtime,
        &p,
        quality.as_deref(),
    )
    .await?;
    if let Err(e) = local_artwork(app, title, &f.root, &f.path).await {
        tracing::debug!("local artwork for {:?}: {e:#}", f.path);
    }
    probed.map(|_| ())
}

/// Uses images stored next to the videos ("Film-poster.jpg", "poster.jpg" in the title's
/// own folder, as written by Kodi, Jellyfin and similar) for titles that have none.
async fn local_artwork(app: &AppState, title: i64, root: &Path, video: &Path) -> Result<()> {
    let _guard = app.lock(format!("artwork-{title}")).await;
    let (poster, backdrop): (Option<String>, Option<String>) =
        sqlx::query_as("SELECT poster, backdrop FROM titles WHERE id = $1")
            .bind(title)
            .fetch_one(&app.db)
            .await?;
    for (column, missing, max, suffixes, names) in [
        (
            "poster",
            poster.is_none(),
            600,
            &["poster"][..],
            &["poster", "folder", "cover", "movie", "show"][..],
        ),
        (
            "backdrop",
            backdrop.is_none(),
            1920,
            &["backdrop", "fanart", "landscape"][..],
            &["backdrop", "fanart", "background", "landscape"][..],
        ),
    ] {
        if !missing {
            continue;
        }
        let (root, video) = (root.to_path_buf(), video.to_path_buf());
        let name = format!("local-{column}-{}.webp", uuid::Uuid::new_v4());
        let dest = crate::metadata::artwork::path(app, &name);
        let found = tokio::task::spawn_blocking(move || {
            let Some(file) = artwork_file(&root, &video, suffixes, names) else {
                return Ok(false);
            };
            images::save_artwork(&std::fs::read(file)?, max, &dest).map(|()| true)
        })
        .await??;
        if found {
            sqlx::query(&format!("UPDATE titles SET {column} = $2 WHERE id = $1"))
                .bind(title)
                .bind(&name)
                .execute(&app.db)
                .await?;
        }
    }
    Ok(())
}

fn artwork_file(root: &Path, video: &Path, suffixes: &[&str], names: &[&str]) -> Option<PathBuf> {
    let image = |base: PathBuf| {
        ["jpg", "jpeg", "png", "webp"].iter().find_map(|ext| {
            let mut p = base.clone().into_os_string();
            p.push(".");
            p.push(ext);
            let p = PathBuf::from(p);
            p.is_file().then_some(p)
        })
    };
    let parent = video.parent()?;
    let stem = video.file_stem()?.to_str()?;
    let beside = suffixes
        .iter()
        .find_map(|s| image(parent.join(format!("{stem}-{s}"))));
    if beside.is_some() {
        return beside;
    }
    // The title's own folder, above any season folder. The library folder is shared by all.
    let own = parent
        .ancestors()
        .take_while(|d| *d != root && d.starts_with(root))
        .find(|d| {
            d.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| parser::season_dir(n).is_none())
        })?;
    names.iter().find_map(|n| image(own.join(n)))
}

fn quality_label((w, h): (i32, i32)) -> Option<String> {
    Some(
        match (w, h) {
            (w, h) if w >= 3200 || h >= 1800 => "4K",
            (w, h) if w >= 1800 || h >= 1000 => "1080p",
            (w, h) if w >= 1200 || h >= 700 => "720p",
            (w, _) if w > 0 => "SD",
            _ => return None,
        }
        .into(),
    )
}

/// Creates or finds the title (and episodes) for a parsed file, links them and returns
/// the title id.
pub async fn link_video(
    db: &Db,
    library_id: i64,
    category: &str,
    file_id: i64,
    added: DateTime<Utc>,
    p: &parser::Parsed,
    quality: Option<&str>,
) -> Result<i64> {
    let is_show = category == "shows" || (category == "documentaries" && p.season.is_some());
    let key = format!(
        "{}|{}",
        parser::match_key(&p.title),
        p.year.map(|y| y.to_string()).unwrap_or_default()
    );
    let mut tx = db.begin().await?;
    if !is_show {
        // A film whose only file got another name is still the same: it keeps its id, its place in
        // the list and what was edited by hand. The rest is looked up again.
        sqlx::query(
            "UPDATE titles AS t SET match_key = $3, parsed_title = $4, parsed_year = $5,
                title = CASE WHEN locked THEN title ELSE $4 END, sort_title = CASE WHEN locked THEN sort_title ELSE $6 END,
                year = CASE WHEN locked THEN year ELSE COALESCE($5, 0) END,
                tmdb_id = CASE WHEN locked THEN tmdb_id ELSE $7 END,
                match_state = CASE WHEN locked THEN match_state ELSE 'pending' END,
                poster = CASE WHEN locked THEN poster END, backdrop = CASE WHEN locked THEN backdrop END,
                overview = CASE WHEN locked THEN overview END, tagline = CASE WHEN locked THEN tagline END
             WHERE library_id = $1 AND kind = 'movie' AND match_key <> $3
               AND id = (SELECT title_id FROM title_files WHERE file_id = $2 AND episode_id IS NULL)
               AND NOT EXISTS (SELECT 1 FROM title_files x WHERE x.title_id = t.id AND x.file_id <> $2)
               AND NOT EXISTS (SELECT 1 FROM titles o WHERE o.library_id = $1 AND o.kind = 'movie' AND o.match_key = $3)",
        )
        .bind(library_id)
        .bind(file_id)
        .bind(&key)
        .bind(&p.title)
        .bind(p.year)
        .bind(parser::sort_key(&p.title))
        .bind(p.tmdb_id)
        .execute(&mut *tx)
        .await?;
    }
    let title_id: i64 = sqlx::query_scalar(concat!(
        "INSERT INTO titles (library_id, category, kind, match_key, parsed_title, parsed_year,
                             title, sort_title, year, tmdb_id, added_at)
         VALUES ($1,$2,$3,$4,$5,$6,$5,$7,COALESCE($6,0),$8,min($9, ",
        now!(),
        "))
         ON CONFLICT (library_id, kind, match_key) DO UPDATE
             SET added_at = max(titles.added_at, EXCLUDED.added_at)
         RETURNING id"
    ))
    .bind(library_id)
    .bind(category)
    .bind(if is_show { "show" } else { "movie" })
    .bind(&key)
    .bind(&p.title)
    .bind(p.year)
    .bind(parser::sort_key(&p.title))
    .bind(p.tmdb_id)
    .bind(db::utc(added))
    .fetch_one(&mut *tx)
    .await?;

    let mut episode_ids: Vec<Option<i64>> = Vec::new();
    if is_show {
        let season = p.season.unwrap_or(0);
        let named = p.episode_title.as_deref().filter(|t| !t.is_empty());
        for number in &p.episodes {
            episode_ids.push(Some(
                sqlx::query_scalar(
                    "INSERT INTO episodes (title_id, season, number, name) VALUES ($1,$2,$3,$4)
                     ON CONFLICT (title_id, season, number) DO UPDATE
                         SET name = COALESCE(episodes.name, EXCLUDED.name) RETURNING id",
                )
                .bind(title_id)
                .bind(season)
                .bind(number)
                .bind(named)
                .fetch_one(&mut *tx)
                .await?,
            ));
        }
        if p.episodes.is_empty() {
            // No recognisable number: keep it as a special identified by its name.
            let name = named.unwrap_or(&p.title);
            let existing: Option<i64> = sqlx::query_scalar(
                // Its name may have been changed by hand.
                "SELECT id FROM episodes e WHERE title_id = $1 AND season = $2 AND (name = $3 OR locked
                    AND EXISTS (SELECT 1 FROM title_files f WHERE f.episode_id = e.id AND f.file_id = $4))
                 ORDER BY locked DESC LIMIT 1",
            )
            .bind(title_id)
            .bind(season)
            .bind(name)
            .bind(file_id)
            .fetch_optional(&mut *tx)
            .await?;
            let id = match existing {
                Some(id) => id,
                None => {
                    sqlx::query_scalar(
                        "INSERT INTO episodes (title_id, season, number, name)
                         SELECT $1, $2, COALESCE(max(number), 0) + 1, $3 FROM episodes
                         WHERE title_id = $1 AND season = $2 RETURNING id",
                    )
                    .bind(title_id)
                    .bind(season)
                    .bind(name)
                    .fetch_one(&mut *tx)
                    .await?
                }
            };
            episode_ids.push(Some(id));
        }
    } else {
        episode_ids.push(None);
    }
    sqlx::query("DELETE FROM title_files WHERE file_id = $1")
        .bind(file_id)
        .execute(&mut *tx)
        .await?;
    for ep in episode_ids {
        sqlx::query(
            "INSERT INTO title_files (file_id, title_id, episode_id, quality) VALUES ($1,$2,$3,$4)
             ON CONFLICT DO NOTHING",
        )
        .bind(file_id)
        .bind(title_id)
        .bind(ep)
        .bind(quality)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(title_id)
}

async fn index_track(app: &AppState, id: i64, f: &Found) -> Result<()> {
    let permit = app.cpu.clone().acquire_owned().await?;
    let (root, path) = (f.root.clone(), f.path.clone());
    let mut tags = tokio::task::spawn_blocking(move || {
        let _permit = permit;
        audio::read(&root, &path)
    })
    .await??;
    let cover = tags.cover.take();
    edits::over_track(&mut tags, &edits(&app.db, id).await?);
    let album_id = link_track(&app.db, id, f.mtime, &tags).await?;

    let name = format!("album-{album_id}.webp");
    let dest = metadata::artwork::path(app, &name);
    let _guard = app.lock(format!("cover-{album_id}")).await;
    let has: Option<String> = sqlx::query_scalar("SELECT cover FROM albums WHERE id = $1")
        .bind(album_id)
        .fetch_one(&app.db)
        .await?;
    if has.is_none() {
        let dir = f.path.parent().map(Path::to_path_buf);
        let saved = tokio::task::spawn_blocking(move || {
            let bytes = cover.or_else(|| folder_cover(&dir?))?;
            images::save_artwork(&bytes, 800, &dest).ok()
        })
        .await?;
        if saved.is_some() {
            sqlx::query("UPDATE albums SET cover = $2 WHERE id = $1")
                .bind(album_id)
                .bind(&name)
                .execute(&app.db)
                .await?;
        }
    }
    Ok(())
}

/// The image with a usual cover name, or the only image in the folder.
fn folder_cover(dir: &Path) -> Option<Vec<u8>> {
    let images: Vec<PathBuf> = std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .map(|e| e.path())
        .filter(|p| {
            let text = |s: Option<&std::ffi::OsStr>| {
                s.and_then(|s| s.to_str())
                    .unwrap_or_default()
                    .to_lowercase()
            };
            !hidden_name(&text(p.file_name()))
                && matches!(
                    text(p.extension()).as_str(),
                    "jpg" | "jpeg" | "jfif" | "png" | "webp"
                )
        })
        .collect();
    let named = images.iter().find(|p| {
        p.file_stem().and_then(|s| s.to_str()).is_some_and(|s| {
            matches!(
                s.to_lowercase().as_str(),
                "cover" | "folder" | "front" | "album" | "albumart"
            )
        })
    });
    let only = (images.len() == 1).then(|| images.first()).flatten();
    std::fs::read(named.or(only)?).ok()
}

pub async fn upsert_artist(tx: &mut sqlx::SqliteConnection, name: &str) -> sqlx::Result<i64> {
    sqlx::query_scalar(
        "INSERT INTO artists (name, name_key, sort_name) VALUES ($1,$2,$3)
         ON CONFLICT (name_key) DO UPDATE SET name_key = EXCLUDED.name_key RETURNING id",
    )
    .bind(name)
    .bind(parser::match_key(name))
    .bind(parser::sort_key(name))
    .fetch_one(tx)
    .await
}

/// Stores a track with its artist and album; returns the album id.
pub async fn link_track(
    db: &Db,
    file_id: i64,
    added: DateTime<Utc>,
    t: &audio::AudioTags,
) -> Result<i64> {
    let mut tx = db.begin().await?;
    let album_artist = upsert_artist(&mut tx, &t.album_artist).await?;
    let artist = if t.artist == t.album_artist {
        album_artist
    } else {
        upsert_artist(&mut tx, &t.artist).await?
    };
    let mut key = parser::match_key(&t.album);
    if t.chosen_album {
        // The name of an album may have been changed, and then it is still found by the first one.
        let shown: Option<String> = sqlx::query_scalar(
            "SELECT match_key FROM albums WHERE artist_id = $1 AND (title = $2 OR match_key = $3)
             ORDER BY title = $2 DESC LIMIT 1",
        )
        .bind(album_artist)
        .bind(&t.album)
        .bind(&key)
        .fetch_optional(&mut *tx)
        .await?;
        key = shown.unwrap_or(key);
    }
    let album_id: i64 = sqlx::query_scalar(concat!(
        "INSERT INTO albums (artist_id, match_key, title, sort_title, year, genre, added_at)
         VALUES ($1,$2,$3,$4,$5,$6,min($7, ",
        now!(),
        "))
         ON CONFLICT (artist_id, match_key) DO UPDATE SET
             year = CASE WHEN albums.year = 0 THEN EXCLUDED.year ELSE albums.year END,
             genre = COALESCE(albums.genre, EXCLUDED.genre)
         RETURNING id"
    ))
    .bind(album_artist)
    .bind(&key)
    .bind(&t.album)
    .bind(parser::sort_key(&t.album))
    .bind(t.year)
    .bind(&t.genre)
    .bind(db::utc(added))
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query(
        "INSERT INTO tracks (file_id, album_id, artist_id, title, sort_title, track_no, disc_no, year, genre)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
         ON CONFLICT (file_id) DO UPDATE SET album_id = EXCLUDED.album_id, artist_id = EXCLUDED.artist_id,
             title = EXCLUDED.title, sort_title = EXCLUDED.sort_title, track_no = EXCLUDED.track_no,
             disc_no = EXCLUDED.disc_no, year = EXCLUDED.year, genre = EXCLUDED.genre",
    )
    .bind(file_id)
    .bind(album_id)
    .bind(artist)
    .bind(&t.title)
    .bind(parser::sort_key(&t.title))
    .bind(t.track_no)
    .bind(t.disc_no)
    .bind(t.year)
    .bind(&t.genre)
    .execute(&mut *tx)
    .await?;
    sqlx::query("UPDATE files SET duration_ms = $2 WHERE id = $1")
        .bind(file_id)
        .bind(t.duration_ms)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(album_id)
}

/// Drops cached data of deleted files.
pub async fn forget_files(app: &AppState, ids: Vec<i64>) {
    for id in &ids {
        app.paths.invalidate(id).await;
    }
    let data_dir = app.cfg.data_dir.clone();
    let _ = tokio::task::spawn_blocking(move || {
        ids.iter()
            .for_each(|id| images::remove_thumbs(&data_dir, *id))
    })
    .await;
}

/// Brings the index up to date for specific paths (watcher, uploads, file manager).
pub async fn refresh_paths(app: &AppState, paths: Vec<PathBuf>) -> Result<()> {
    for lib in db::libraries(&app.db).await? {
        let folders: Vec<PathBuf> = lib
            .folders
            .iter()
            .filter_map(|f| usable_folder(app, f))
            .collect();
        let mut batch = Vec::new();
        let mut touched = false;
        for path in &paths {
            let Some(root) = folders.iter().find(|f| path.starts_with(f)) else {
                continue;
            };
            let hidden = path.strip_prefix(root).is_ok_and(|p| {
                p.components()
                    .any(|c| hidden_name(&c.as_os_str().to_string_lossy()))
            });
            if hidden {
                continue;
            }
            let link = std::fs::symlink_metadata(path);
            match link {
                Ok(m) if m.is_dir() => {
                    let (kind, root, path) = (lib.kind.clone(), root.clone(), path.clone());
                    let (tx, mut rx) = mpsc::channel(4);
                    let walker =
                        tokio::task::spawn_blocking(move || walk(&kind, &root, &path, &tx));
                    while let Some(b) = rx.recv().await {
                        batch.extend(b);
                    }
                    walker.await?;
                }
                Ok(m) if m.is_file() => batch.extend(inspect(&lib.kind, root, path)),
                Ok(_) => {}
                Err(e) if e.kind() == std::io::ErrorKind::NotFound && path != root => {
                    let gone =
                        db::remove_path(&app.db, Some(lib.id), &path.to_string_lossy()).await?;
                    touched |= !gone.is_empty();
                    forget_files(app, gone).await;
                }
                Err(e) => tracing::warn!("cannot read {path:?}: {e}"),
            }
        }
        batch.sort_by(|a, b| a.path.cmp(&b.path));
        batch.dedup_by(|a, b| a.path == b.path);
        if batch.is_empty() && !touched {
            continue;
        }
        let state = JobState {
            library_id: lib.id,
            phase: "updating".into(),
            status: "running".into(),
            done: 0,
            total: batch.len() as u64,
            errors: 0,
            current: String::new(),
            message: None,
        };
        let mut progress = Progress {
            app: app.clone(),
            state,
            last: Instant::now(),
        };
        let cancel = CancellationToken::new();
        let generation = Utc::now().timestamp_millis();
        for chunk in batch.chunks(500) {
            index(
                app,
                &lib,
                chunk.to_vec(),
                generation,
                Recheck::Changed,
                &cancel,
                &mut progress,
            )
            .await?;
        }
        db::prune_orphans(&app.db).await?;
        match lib.kind.as_str() {
            "music" => app.enrich.notify_one(),
            "photos" => db::pair_live_photos(&app.db, lib.id).await?,
            _ => {
                app.intros.notify_one();
                if app.tmdb().key.is_some() {
                    enrich_titles(app, &lib, Mode::Scan, &cancel, &mut progress).await?;
                }
            }
        }
        progress.state.status = "done".into();
        app.invalidate();
        app.events.send(Event::Job(progress.state));
        app.events
            .send(Event::LibraryChanged { library_id: lib.id });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extras_are_skipped() {
        let root = Path::new("/m");
        for (path, extra) in [
            ("/m/Film (2010)/Film (2010).mkv", false),
            ("/m/Film (2010)/Film-trailer.mkv", true),
            ("/m/Film (2010)/Featurettes/Making of.mkv", true),
            ("/m/Film/sample.mkv", true),
            ("/m/The Sample (2015).mkv", false),
        ] {
            assert_eq!(is_extra(root, Path::new(path)), extra, "{path}");
        }
        // A library located in a folder called "extras" is still indexed.
        assert!(!is_extra(
            Path::new("/x/extras"),
            Path::new("/x/extras/a.mkv")
        ));
    }

    #[test]
    fn walk_skips_hidden_and_reports_errors() {
        let d = tempfile::tempdir().unwrap();
        std::fs::create_dir(d.path().join(".trash")).unwrap();
        for f in ["a.jpg", "b.txt", ".c.jpg", ".trash/d.jpg", "e.MP4"] {
            std::fs::write(d.path().join(f), "x").unwrap();
        }
        let (tx, mut rx) = mpsc::channel(8);
        assert!(walk("photos", d.path(), d.path(), &tx));
        drop(tx);
        assert_eq!(rx.blocking_recv().unwrap().len(), 2);
        let (tx, _rx) = mpsc::channel(8);
        assert!(!walk("photos", d.path(), &d.path().join("missing"), &tx));
    }
}
