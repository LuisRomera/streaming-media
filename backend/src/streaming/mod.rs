//! Direct play (HTTP ranges), on-demand HLS and subtitles.
pub mod hls;
pub mod subtitles;

use crate::{
    error::{ApiResult, AppError},
    os,
    state::AppState,
};
use axum::{
    body::Body,
    extract::Request,
    http::{header, HeaderValue},
    response::{IntoResponse, Response},
};
use std::path::{Path, PathBuf};
use tower::ServiceExt;
use tower_http::services::ServeFile;

/// Serves a file with `Range`, `If-Range` and `If-Modified-Since` support.
pub async fn serve(path: &Path, req: Request, cache: &'static str) -> ApiResult<Response> {
    let mime = mime_for(path);
    let service = ServeFile::new_with_mime(path, &mime).with_buf_chunk_size(256 * 1024);
    let res = match service.oneshot(req).await {
        Ok(res) => res,
        Err(never) => match never {},
    };
    if res.status() == axum::http::StatusCode::NOT_FOUND {
        return Err(AppError::NotFound);
    }
    let mut res = res.map(Body::new).into_response();
    res.headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static(cache));
    Ok(res)
}

fn mime_for(path: &Path) -> mime_guess::Mime {
    let ext = path
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    let fixed = match ext.as_str() {
        "m4v" | "mov" | "mp4" => Some("video/mp4"),
        "mkv" => Some("video/x-matroska"),
        "m4a" | "m4b" => Some("audio/mp4"),
        "flac" => Some("audio/flac"),
        "opus" | "ogg" | "oga" => Some("audio/ogg"),
        "m3u8" => Some("application/vnd.apple.mpegurl"),
        "ts" => Some("video/mp2t"),
        "m4s" => Some("video/iso.segment"),
        _ => None,
    };
    fixed
        .and_then(|m| m.parse().ok())
        .unwrap_or_else(|| mime_guess::from_path(path).first_or_octet_stream())
}

/// Converts audio the browser can't decode to AAC once, so the result is seekable.
pub async fn compatible_audio(app: &AppState, id: i64, src: &Path) -> ApiResult<PathBuf> {
    let mtime = std::fs::metadata(src)?
        .modified()
        .map(|t| chrono::DateTime::<chrono::Utc>::from(t).timestamp())
        .unwrap_or(0);
    let dest = app
        .cfg
        .data_dir
        .join("cache/audio")
        .join(format!("{id}-{mtime}.m4a"));
    let _guard = app.lock(format!("audio-{id}")).await;
    if dest.is_file() {
        return Ok(dest);
    }
    if let Some(dir) = dest.parent() {
        tokio::fs::create_dir_all(dir).await?;
    }
    let tmp = dest.with_extension("tmp");
    crate::media_processing::ffmpeg::run(
        tokio::process::Command::from(os::command(&app.cfg.ffmpeg))
            .args(["-v", "error", "-nostdin", "-y", "-i"])
            .arg(src)
            .args(["-map", "0:a:0", "-c:a", "aac", "-b:a", "256k"])
            .args(["-movflags", "+faststart", "-f", "ipod"])
            .arg(&tmp),
        std::time::Duration::from_secs(600),
    )
    .await
    .map_err(|e| AppError::Upstream(format!("Audio conversion failed: {e}")))?;
    tokio::fs::rename(&tmp, &dest).await?;
    Ok(dest)
}

/// A song in short pieces, as the player of the Apple Watch loses the connection with whole files.
/// `name` is the playlist or the file that it points to.
pub async fn song(app: &AppState, id: i64, src: &Path, name: &str) -> ApiResult<PathBuf> {
    const NAMES: [&str; 2] = ["index.m3u8", "song.m4s"];
    if !NAMES.contains(&name) {
        return Err(AppError::NotFound);
    }
    let mtime = std::fs::metadata(src)?
        .modified()
        .map(|t| chrono::DateTime::<chrono::Utc>::from(t).timestamp())
        .unwrap_or(0);
    let dir = app
        .cfg
        .data_dir
        .join("cache/audio")
        .join(format!("{id}-{mtime}"));
    let _guard = app.lock(format!("song-{id}")).await;
    if NAMES.iter().all(|n| dir.join(n).is_file()) {
        return Ok(dir.join(name));
    }
    let tmp = dir.with_extension("tmp");
    let _ = tokio::fs::remove_dir_all(&tmp).await;
    tokio::fs::create_dir_all(&tmp).await?;
    let converted = crate::media_processing::ffmpeg::run(
        tokio::process::Command::from(os::command(&app.cfg.ffmpeg))
            .args(["-v", "error", "-nostdin", "-y", "-i"])
            .arg(src)
            .args(["-map", "0:a:0", "-map_metadata", "-1"])
            .args(["-c:a", "aac", "-ac", "2", "-b:a", "128k"])
            .args(["-f", "hls", "-hls_time", "6", "-hls_playlist_type", "vod"])
            .args(["-hls_segment_type", "fmp4", "-hls_flags", "single_file"])
            .arg("-hls_segment_filename")
            .arg(tmp.join(NAMES[1]))
            .arg(tmp.join(NAMES[0])),
        std::time::Duration::from_secs(600),
    )
    .await;
    if let Err(e) = converted {
        let _ = tokio::fs::remove_dir_all(&tmp).await;
        return Err(AppError::Upstream(format!("Audio conversion failed: {e}")));
    }
    // One of the two may have been removed to free space.
    let _ = tokio::fs::remove_dir_all(&dir).await;
    tokio::fs::rename(&tmp, &dir).await?;
    Ok(dir.join(name))
}
