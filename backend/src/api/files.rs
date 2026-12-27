//! File manager: browsing, operations, chunked uploads and downloads.
use super::{ok, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    events::Event,
    file_manager::{self as fm, UPLOAD_PREFIX},
    scanner,
    state::AppState,
    streaming, trash,
};
use axum::{
    body::Body,
    extract::{Path, Request, State},
    http::{header, HeaderValue},
    response::{IntoResponse, Response},
    Json,
};
use bytes::Bytes;
use futures::StreamExt;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    io::{self, Write},
    path::{Path as FsPath, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, LazyLock, Mutex, PoisonError,
    },
    time::{Duration, Instant},
};
use tokio::io::{AsyncSeekExt, AsyncWriteExt};
use uuid::Uuid;

/// Cancellation flags of running copy/move/delete operations.
static OPS: LazyLock<Mutex<HashMap<Uuid, Arc<AtomicBool>>>> = LazyLock::new(Default::default);

/// Block counts are 32 bits wide on macOS and 64 on Linux.
#[allow(clippy::unnecessary_cast)]
pub fn space(p: &FsPath) -> Option<(u64, u64)> {
    let s = nix::sys::statvfs::statvfs(p).ok()?;
    let unit = s.fragment_size() as u64;
    Some((s.blocks_available() as u64 * unit, s.blocks() as u64 * unit))
}

pub fn can_write(p: &FsPath) -> bool {
    nix::unistd::access(p, nix::unistd::AccessFlags::W_OK).is_ok()
}

pub async fn roots(State(app): State<AppState>) -> JsonResult {
    let roots: Vec<Value> = app
        .roots
        .list()
        .iter()
        .map(|p| {
            let space = space(p);
            json!({
                "path": p,
                "name": p.file_name().map_or_else(|| p.to_string_lossy(), |n| n.to_string_lossy()),
                "free": space.map(|s| s.0),
                "total": space.map(|s| s.1),
                "writable": can_write(p),
            })
        })
        .collect();
    Ok(Json(json!(roots)))
}

#[derive(Deserialize)]
pub struct PathQuery {
    path: String,
}

pub async fn list(State(app): State<AppState>, Query(q): Query<PathQuery>) -> JsonResult {
    let out = tokio::task::spawn_blocking(move || -> ApiResult<Value> {
        let dir = app.roots.existing_dir(&q.path)?;
        let parent = (!app.roots.is_root(&dir)).then(|| dir.parent().map(FsPath::to_path_buf));
        Ok(
            json!({ "path": dir, "parent": parent.flatten(), "writable": can_write(&dir),
                    "entries": fm::list_dir(&dir)? }),
        )
    })
    .await??;
    Ok(Json(out))
}

/// Updates the index in the background after a change made through the app.
pub fn reindex(app: &AppState, paths: Vec<PathBuf>) {
    let app = app.clone();
    tokio::spawn(async move {
        if let Err(e) = scanner::refresh_paths(&app, paths).await {
            tracing::error!("indexing after a file operation failed: {e:#}");
        }
    });
}

#[derive(Deserialize)]
pub struct Mkdir {
    dir: String,
    name: String,
}

pub async fn mkdir(State(app): State<AppState>, Json(b): Json<Mkdir>) -> JsonResult {
    let path = tokio::task::spawn_blocking(move || -> ApiResult<PathBuf> {
        let path = app.roots.child(&b.dir, b.name.trim())?;
        std::fs::create_dir(&path)?;
        Ok(path)
    })
    .await??;
    Ok(Json(json!({ "path": path })))
}

#[derive(Deserialize)]
pub struct Rename {
    path: String,
    name: String,
}

pub async fn rename(State(app): State<AppState>, Json(b): Json<Rename>) -> JsonResult {
    let to = rename_entry(&app, b.path, b.name).await?;
    reindex(&app, vec![to.clone()]);
    Ok(Json(json!({ "path": to })))
}

/// Changes a name on the disk and in the catalogue; [`reindex`] has to be called afterwards.
pub async fn rename_entry(app: &AppState, path: String, name: String) -> ApiResult<PathBuf> {
    let (from, to) = tokio::task::spawn_blocking({
        let app = app.clone();
        move || -> ApiResult<(PathBuf, PathBuf)> {
            let from = app.roots.entry(&path)?;
            let name = name.trim();
            fm::validate_name(name)?;
            let to = from.with_file_name(name);
            if to != from {
                // Changing only the case is allowed on case-insensitive disks.
                let same_file =
                    matches!((from.canonicalize(), to.canonicalize()), (Ok(a), Ok(b)) if a == b);
                if !same_file {
                    fm::ensure_free(&to)?;
                }
                std::fs::rename(&from, &to)?;
            }
            Ok((from, to))
        }
    })
    .await??;
    moved(app, &from, &to).await?;
    Ok(to)
}

/// Carries the catalogue entries (progress, albums...) over to the new path.
async fn moved(app: &AppState, from: &FsPath, to: &FsPath) -> ApiResult<()> {
    if let (Some(from), Some(to)) = (from.to_str(), to.to_str()) {
        db::move_entries(&app.db, from, to).await?;
        app.paths.invalidate_all();
        app.invalidate();
    }
    Ok(())
}

#[derive(Deserialize)]
pub struct Transfer {
    paths: Vec<String>,
    dest: String,
    #[serde(rename = "move")]
    is_move: bool,
}

/// Copies or moves in the background; progress and result arrive as `file_op` events.
pub async fn transfer(State(app): State<AppState>, Json(b): Json<Transfer>) -> JsonResult {
    let jobs = tokio::task::spawn_blocking({
        let app = app.clone();
        move || -> ApiResult<Vec<(PathBuf, PathBuf)>> {
            let dest = app.roots.existing_dir(&b.dest)?;
            b.paths
                .iter()
                .map(|p| {
                    let src = app.roots.entry(p)?;
                    let target = fm::transfer_target(&src, &dest)?;
                    Ok((src, target))
                })
                .collect()
        }
    })
    .await??;
    if jobs.is_empty() {
        return Err(AppError::bad("Nothing selected"));
    }
    let is_move = b.is_move;
    let id = spawn_op(
        &app,
        if is_move { "move" } else { "copy" },
        jobs,
        move |app, (from, to), cancel, report| {
            if is_move {
                fm::relocate(&from, &to, cancel, report)?;
                tokio::runtime::Handle::current()
                    .block_on(moved(app, &from, &to))
                    .map_err(|e| io::Error::other(e.message()))?;
            } else if let Err(e) = fm::copy(&from, &to, cancel, report) {
                // `to` was checked to be free, so this only removes our partial copy.
                if e.kind() != io::ErrorKind::AlreadyExists {
                    let _ = fm::delete(&to);
                }
                return Err(e);
            }
            Ok(vec![to])
        },
    );
    Ok(Json(json!({ "op": id })))
}

#[derive(Deserialize)]
pub struct Delete {
    paths: Vec<String>,
}

/// Moves to the trash.
pub async fn delete(State(app): State<AppState>, Json(b): Json<Delete>) -> JsonResult {
    let paths = tokio::task::spawn_blocking({
        let app = app.clone();
        move || {
            b.paths
                .iter()
                .map(|p| app.roots.entry(p))
                .collect::<ApiResult<Vec<_>>>()
        }
    })
    .await??;
    if paths.is_empty() {
        return Err(AppError::bad("Nothing selected"));
    }
    let jobs = paths.into_iter().map(|p| (p.clone(), p)).collect();
    let id = spawn_op(&app, "delete", jobs, |app, (path, _), _, _| {
        tokio::runtime::Handle::current().block_on(trash::discard(app, &path))?;
        Ok(vec![path])
    });
    Ok(Json(json!({ "op": id })))
}

type Work = (PathBuf, PathBuf);

/// Runs `work` for each item on a blocking thread, reporting through the event bus.
fn spawn_op<F>(app: &AppState, op: &'static str, jobs: Vec<Work>, work: F) -> Uuid
where
    F: Fn(&AppState, Work, &AtomicBool, &mut dyn FnMut(u64)) -> io::Result<Vec<PathBuf>>
        + Send
        + 'static,
{
    let id = Uuid::new_v4();
    let cancel = Arc::new(AtomicBool::new(false));
    OPS.lock()
        .unwrap_or_else(PoisonError::into_inner)
        .insert(id, cancel.clone());
    let app = app.clone();
    tokio::task::spawn_blocking(move || {
        let send = |status: &str, name: &str, done: u64, message: Option<String>| {
            app.events.send(Event::FileOp {
                id: id.to_string(),
                op: op.into(),
                status: status.into(),
                name: name.into(),
                done_bytes: done,
                message,
            })
        };
        let mut done = 0u64;
        let mut last = Instant::now();
        let mut changed = Vec::new();
        let mut failure = None;
        let mut name = String::new();
        for job in jobs {
            name = job
                .0
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            send("running", &name, done, None);
            let mut report = |n: u64| {
                done += n;
                if last.elapsed() > Duration::from_millis(300) {
                    last = Instant::now();
                    send("running", &name, done, None);
                }
            };
            match work(&app, job, &cancel, &mut report) {
                Ok(paths) => changed.extend(paths),
                Err(e) => {
                    let msg = if cancel.load(Ordering::Relaxed) {
                        "Cancelled".into()
                    } else {
                        format!("{name}: {e}")
                    };
                    failure = Some(msg);
                    break;
                }
            }
        }
        OPS.lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&id);
        let status = if failure.is_some() { "error" } else { "done" };
        send(status, &name, done, failure);
        if !changed.is_empty() {
            let handle = tokio::runtime::Handle::current();
            if let Err(e) = handle.block_on(scanner::refresh_paths(&app, changed)) {
                tracing::error!("indexing after {op} failed: {e:#}");
            }
        }
    });
    id
}

pub async fn cancel_op(Path(id): Path<Uuid>) -> JsonResult {
    if let Some(c) = OPS.lock().unwrap_or_else(PoisonError::into_inner).get(&id) {
        c.store(true, Ordering::Relaxed);
    }
    Ok(ok())
}

fn attachment(name: &str) -> HeaderValue {
    let encoded = utf8_percent_encode(name, NON_ALPHANUMERIC);
    HeaderValue::from_str(&format!("attachment; filename*=UTF-8''{encoded}"))
        .unwrap_or_else(|_| HeaderValue::from_static("attachment"))
}

pub async fn download(
    State(app): State<AppState>,
    Query(q): Query<PathQuery>,
    req: Request,
) -> ApiResult<Response> {
    let path = app.roots.existing(&q.path)?;
    if !path.is_file() {
        return Err(AppError::bad("Not a file"));
    }
    let mut res = streaming::serve(&path, req, "private, no-cache").await?;
    // Never rendered inline: an uploaded HTML file must not run on this origin.
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    res.headers_mut()
        .insert(header::CONTENT_DISPOSITION, attachment(&name));
    Ok(res)
}

// Zip downloads --------------------------------------------------------------

#[derive(Deserialize)]
pub struct ZipRequest {
    #[serde(default)]
    ids: Vec<i64>,
    #[serde(default)]
    paths: Vec<String>,
}

/// Registers a selection; the browser then downloads it with a plain GET.
pub async fn prepare_zip(State(app): State<AppState>, Json(b): Json<ZipRequest>) -> JsonResult {
    let mut raw: Vec<String> = sqlx::query_scalar(
        "SELECT path FROM files WHERE id IN (SELECT value FROM json_each($1)) ORDER BY path",
    )
    .bind(db::list(&b.ids))
    .fetch_all(&app.db)
    .await?;
    raw.extend(b.paths);
    let paths = tokio::task::spawn_blocking({
        let app = app.clone();
        move || {
            raw.iter()
                .map(|p| app.roots.existing(p))
                .collect::<ApiResult<Vec<_>>>()
        }
    })
    .await??;
    if paths.is_empty() {
        return Err(AppError::bad("Nothing selected"));
    }
    let id = Uuid::new_v4();
    app.downloads.insert(id, Arc::new(paths)).await;
    Ok(Json(json!({ "url": format!("/api/downloads/{id}") })))
}

struct ChannelWriter {
    tx: tokio::sync::mpsc::Sender<io::Result<Bytes>>,
    buf: Vec<u8>,
}
impl ChannelWriter {
    fn push(&mut self) -> io::Result<()> {
        if self.buf.is_empty() {
            return Ok(());
        }
        let data = std::mem::replace(&mut self.buf, Vec::with_capacity(256 * 1024));
        self.tx
            .blocking_send(Ok(data.into()))
            .map_err(|_| io::ErrorKind::BrokenPipe.into())
    }
}
impl Write for ChannelWriter {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        self.buf.extend_from_slice(data);
        if self.buf.len() >= 256 * 1024 {
            self.push()?;
        }
        Ok(data.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        self.push()
    }
}

fn write_zip(paths: &[PathBuf], out: ChannelWriter) -> io::Result<()> {
    // Media doesn't compress, so entries are only stored.
    let options = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Stored)
        .large_file(true);
    let mut zip = zip::ZipWriter::new_stream(out);
    let mut used = HashSet::new();
    for base in paths {
        for e in walkdir::WalkDir::new(base).into_iter().flatten() {
            if !e.file_type().is_file() {
                continue;
            }
            let relative = e
                .path()
                .strip_prefix(base.parent().unwrap_or(base))
                .unwrap_or(e.path())
                .to_string_lossy()
                .into_owned();
            let mut name = relative.clone();
            let mut n = 1;
            while !used.insert(name.clone()) {
                n += 1;
                name = match relative.rsplit_once('.') {
                    Some((stem, ext)) => format!("{stem} ({n}).{ext}"),
                    None => format!("{relative} ({n})"),
                };
            }
            let Ok(mut file) = std::fs::File::open(e.path()) else {
                continue;
            };
            zip.start_file(name, options)?;
            io::copy(&mut file, &mut zip)?;
        }
    }
    zip.finish()?.into_inner().flush()
}

pub async fn zip(State(app): State<AppState>, Path(id): Path<Uuid>) -> ApiResult<Response> {
    let paths = app.downloads.get(&id).await.ok_or(AppError::NotFound)?;
    let (tx, rx) = tokio::sync::mpsc::channel(8);
    tokio::task::spawn_blocking(move || {
        let writer = ChannelWriter {
            tx: tx.clone(),
            buf: Vec::new(),
        };
        if let Err(e) = write_zip(&paths, writer) {
            // Aborts the download instead of leaving a truncated file that looks complete.
            let _ = tx.blocking_send(Err(e));
        }
    });
    let name = format!(
        "download-{}.zip",
        chrono::Local::now().format("%Y%m%d-%H%M%S")
    );
    let mut res =
        Body::from_stream(tokio_stream::wrappers::ReceiverStream::new(rx)).into_response();
    res.headers_mut().insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("application/zip"),
    );
    res.headers_mut()
        .insert(header::CONTENT_DISPOSITION, attachment(&name));
    Ok(res)
}

// Chunked uploads ------------------------------------------------------------

#[derive(Deserialize)]
pub struct UploadCreate {
    dir: String,
    /// File name, or relative path when a folder is uploaded.
    name: String,
    size: i64,
    #[serde(default)]
    overwrite: bool,
    /// Date of the original file, kept in the copy.
    modified: Option<chrono::DateTime<chrono::Utc>>,
}

pub async fn upload_create(State(app): State<AppState>, Json(b): Json<UploadCreate>) -> JsonResult {
    if b.size < 0 {
        return Err(AppError::bad("Invalid size"));
    }
    let id = Uuid::new_v4();
    let (temp, dest) = tokio::task::spawn_blocking({
        let app = app.clone();
        move || -> ApiResult<(String, String)> {
            let dest = app.roots.prepare_nested(&b.dir, &b.name)?;
            if b.overwrite {
                if dest.is_dir() {
                    return Err(AppError::Conflict("A folder with that name exists".into()));
                }
            } else {
                fm::ensure_free(&dest)?;
            }
            // Next to the destination, so finishing is an atomic rename on the same disk.
            let temp = dest.with_file_name(format!("{UPLOAD_PREFIX}{id}"));
            std::fs::File::create_new(&temp)?;
            let text = |p: &FsPath| {
                p.to_str()
                    .map(str::to_string)
                    .ok_or_else(|| AppError::bad("Unsupported name"))
            };
            Ok((text(&temp)?, text(&dest)?))
        }
    })
    .await??;
    sqlx::query(
        "INSERT INTO uploads (id, temp_path, final_path, size, overwrite, modified) VALUES ($1,$2,$3,$4,$5,$6)",
    )
    .bind(id.hyphenated())
    .bind(&temp)
    .bind(&dest)
    .bind(b.size)
    .bind(b.overwrite)
    .bind(b.modified.map(db::utc))
    .execute(&app.db)
    .await?;
    if b.size == 0 {
        finish_upload(&app, id).await?;
        return Ok(Json(json!({ "id": id, "offset": 0, "done": true })));
    }
    Ok(Json(json!({ "id": id, "offset": 0, "done": false })))
}

async fn upload(app: &AppState, id: Uuid) -> ApiResult<(String, String, i64, bool)> {
    Ok(
        sqlx::query_as("SELECT temp_path, final_path, size, overwrite FROM uploads WHERE id = $1")
            .bind(id.hyphenated())
            .fetch_one(&app.db)
            .await?,
    )
}

pub async fn upload_status(State(app): State<AppState>, Path(id): Path<Uuid>) -> JsonResult {
    let (temp, _, size, _) = upload(&app, id).await?;
    let offset = tokio::fs::metadata(temp).await?.len();
    Ok(Json(json!({ "id": id, "offset": offset, "size": size })))
}

#[derive(Deserialize)]
pub struct Offset {
    offset: u64,
}

pub async fn upload_chunk(
    State(app): State<AppState>,
    Path(id): Path<Uuid>,
    Query(q): Query<Offset>,
    body: Body,
) -> JsonResult {
    let _guard = app.lock(format!("upload-{id}")).await;
    let (temp, _, size, _) = upload(&app, id).await?;
    let mut file = tokio::fs::OpenOptions::new()
        .write(true)
        .open(&temp)
        .await?;
    let current = file.metadata().await?.len();
    if q.offset != current {
        // The client asks for the status and resumes from there.
        return Err(AppError::Conflict(format!("Expected offset {current}")));
    }
    file.seek(io::SeekFrom::Start(current)).await?;
    let mut written = current;
    let mut stream = body.into_data_stream();
    let mut result = Ok(());
    while let Some(chunk) = stream.next().await {
        let Ok(chunk) = chunk else {
            result = Err(AppError::bad("Upload interrupted"));
            break;
        };
        if written + chunk.len() as u64 > size as u64 {
            result = Err(AppError::bad("More data than announced"));
            break;
        }
        file.write_all(&chunk).await?;
        written += chunk.len() as u64;
    }
    file.flush().await?;
    drop(file);
    result?;
    let done = written == size as u64;
    if done {
        finish_upload(&app, id).await?;
    }
    Ok(Json(json!({ "offset": written, "done": done })))
}

async fn finish_upload(app: &AppState, id: Uuid) -> ApiResult<()> {
    let (temp, dest, _, overwrite) = upload(app, id).await?;
    let modified: Option<chrono::DateTime<chrono::Utc>> =
        sqlx::query_scalar("SELECT modified FROM uploads WHERE id = $1")
            .bind(id.hyphenated())
            .fetch_one(&app.db)
            .await?;
    let dest = tokio::task::spawn_blocking({
        let app = app.clone();
        move || -> ApiResult<PathBuf> {
            // Checked again: the folder may have changed during a long upload.
            let dest = PathBuf::from(dest);
            let (Some(dir), Some(name)) = (dest.parent(), dest.file_name()) else {
                return Err(AppError::bad("Invalid destination"));
            };
            let dest = app
                .roots
                .child(&dir.to_string_lossy(), &name.to_string_lossy())?;
            if !overwrite {
                fm::ensure_free(&dest)?;
            }
            if let Some(date) = modified {
                // Some network disks don't allow it; the copy is still good.
                let _ = std::fs::File::options()
                    .write(true)
                    .open(&temp)
                    .and_then(|f| f.set_modified(date.into()));
            }
            std::fs::rename(&temp, &dest)?;
            Ok(dest)
        }
    })
    .await??;
    sqlx::query("DELETE FROM uploads WHERE id = $1")
        .bind(id.hyphenated())
        .execute(&app.db)
        .await?;
    reindex(app, vec![dest]);
    Ok(())
}

pub async fn upload_cancel(State(app): State<AppState>, Path(id): Path<Uuid>) -> JsonResult {
    let _guard = app.lock(format!("upload-{id}")).await;
    let temp: Option<String> =
        sqlx::query_scalar("DELETE FROM uploads WHERE id = $1 RETURNING temp_path")
            .bind(id.hyphenated())
            .fetch_optional(&app.db)
            .await?;
    if let Some(t) = temp {
        let _ = tokio::fs::remove_file(t).await;
    }
    Ok(ok())
}
