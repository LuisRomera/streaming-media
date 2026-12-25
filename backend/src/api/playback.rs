//! Streaming, thumbnails, subtitles, HLS sessions and progress.
use super::{media_path, ok, subtitles as downloads, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    media_processing::{
        ffmpeg::Stream,
        images::{self, Size},
    },
    metadata::{artwork as store, opensubtitles},
    now, scanner,
    state::AppState,
    streaming::{self, hls, subtitles as subs},
};
use axum::{
    extract::{Path, Request, State},
    http::header,
    response::{IntoResponse, Response},
    Json,
};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

const PRIVATE_DAY: &str = "private, max-age=86400";
const IMMUTABLE: &str = "private, max-age=31536000, immutable";

fn video_codec(s: &Stream) -> String {
    let level = s.level.unwrap_or(40).clamp(0, 255);
    let ten = s.pix_fmt.as_deref().is_some_and(|p| p.contains("10"));
    match s.codec.as_str() {
        "h264" => {
            let profile = match s.profile.as_deref().unwrap_or_default() {
                p if p.contains("Baseline") => "42E0",
                "Main" => "4D40",
                "High 10" => "6E00",
                p if p.starts_with("High 4") => "F400",
                _ => "6400",
            };
            format!("avc1.{profile}{level:02X}")
        }
        "hevc" if ten => format!("hvc1.2.4.L{level}.B0"),
        "hevc" => format!("hvc1.1.6.L{level}.B0"),
        "vp9" if ten => "vp09.02.40.10".into(),
        "vp9" => "vp09.00.40.08".into(),
        "vp8" => "vp8".into(),
        "av1" if ten => "av01.0.12M.10".into(),
        "av1" => "av01.0.12M.08".into(),
        other => format!("unsupported.{other}"),
    }
}

fn audio_codec(s: &Stream) -> String {
    match s.codec.as_str() {
        "aac" => "mp4a.40.2".into(),
        "ac3" => "ac-3".into(),
        "eac3" => "ec-3".into(),
        c @ ("mp3" | "opus" | "vorbis" | "flac") => c.into(),
        other => format!("unsupported.{other}"),
    }
}

/// Everything the player needs. `mime` lets the browser itself decide on direct play.
pub async fn info(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let path = media_path(&app, id).await?;
    type Row = (String, i64, i64, Value, i16, Option<i32>, Option<i32>, bool);
    let (name, size, duration, streams, rotation, intro_start, intro_end, searched): Row =
        sqlx::query_as(concat!(
            "SELECT name, size, duration_ms, streams, rotation, intro_start, intro_end, COALESCE(subtitles_at > ",
            now!("-7 days"),
            ", false) FROM files WHERE id = $1")
        )
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let streams: Vec<Stream> = serde_json::from_value(streams).unwrap_or_default();
    let (position, watched): (i64, bool) =
        sqlx::query_as("SELECT position_ms, watched FROM playback_progress WHERE file_id = $1")
            .bind(id)
            .fetch_optional(&app.db)
            .await?
            .unwrap_or_default();
    let title: Option<Value> = sqlx::query(
        "SELECT t.id, t.title, t.kind, t.year, t.poster, e.season, e.number, e.name AS episode
         FROM title_files tf JOIN titles t ON t.id = tf.title_id LEFT JOIN episodes e ON e.id = tf.episode_id
         WHERE tf.file_id = $1 ORDER BY e.season, e.number LIMIT 1",
    )
    .bind(id)
    .try_map(db::object)
    .fetch_optional(&app.db)
    .await?;
    let mut neighbours = [None::<i64>, None];
    if let Some(t) = title.as_ref().filter(|t| t["season"].is_i64()) {
        for (slot, (cmp, dir)) in neighbours.iter_mut().zip([("<", "DESC"), (">", "ASC")]) {
            *slot = sqlx::query_scalar(&format!(
                "SELECT tf.file_id FROM episodes e JOIN title_files tf ON tf.episode_id = e.id
                 WHERE e.title_id = $1 AND (e.season, e.number) {cmp} ($2, $3) AND tf.file_id <> $4
                 ORDER BY e.season {dir}, e.number {dir}, tf.id LIMIT 1"
            ))
            .bind(t["id"].as_i64())
            .bind(t["season"].as_i64().unwrap_or(0) as i32)
            .bind(t["number"].as_i64().unwrap_or(0) as i32)
            .bind(id)
            .fetch_optional(&app.db)
            .await?;
        }
    }

    let container = match path
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .as_deref()
    {
        Some("mp4" | "m4v" | "mov") => "video/mp4",
        Some("webm") => "video/webm",
        Some("mkv") => "video/x-matroska",
        Some("ogv") => "video/ogg",
        _ => "application/octet-stream",
    };
    let of = |kind: &str| {
        streams
            .iter()
            .filter(|s| s.kind == kind)
            .cloned()
            .collect::<Vec<_>>()
    };
    let (video, audio) = (of("video"), of("audio"));
    let first_audio = audio.iter().find(|a| a.default).or(audio.first());
    let codecs: Vec<String> = video
        .first()
        .map(video_codec)
        .into_iter()
        .chain(first_audio.map(audio_codec))
        .collect();

    let mut subtitles: Vec<Value> = of("subtitle")
        .into_iter()
        .map(|s| {
            let text = subs::is_text(&s.codec);
            json!({ "track": s.index.to_string(), "stream": s.index, "language": s.language, "title": s.title,
                    "codec": s.codec, "burn": !text, "forced": s.forced, "default": s.default })
        })
        .collect();
    let external = tokio::task::spawn_blocking({
        let path = path.clone();
        move || subs::find_external(&path)
    })
    .await?;
    for (i, e) in external.iter().enumerate() {
        subtitles.push(
            json!({ "track": format!("ext-{i}"), "title": e.label, "burn": false,
                               "forced": false, "default": false }),
        );
    }
    subtitles.extend(downloads::tracks(&app, id).await?);
    let conf = app.subtitles();
    let has = |t: &Value| {
        let name = t["language"].as_str().or(t["title"].as_str());
        let code = opensubtitles::short_code(name.unwrap_or_default());
        // Without a name, they are probably the ones the user wants.
        t["forced"] != true
            && (code == "external" || conf.languages.iter().any(|l| l.starts_with(&code)))
    };
    let missing = !subtitles.iter().any(has);
    let intro = intro_start
        .zip(intro_end)
        .map(|(start, end)| json!({ "start_ms": start, "end_ms": end }));
    Ok(Json(json!({
        "intro": intro,
        // `auto`: the player should ask for them by itself.
        "subtitle_search": {
            "available": conf.key.is_some(), "languages": conf.languages,
            "auto": conf.key.is_some() && conf.auto && missing && !searched && title.is_some(),
        },
        "id": id, "name": name, "size": size, "duration_ms": duration, "title": title,
        "mime": format!("{container}; codecs=\"{}\"", codecs.join(", ")),
        "video": video.first(), "audio": audio, "subtitles": subtitles,
        "position_ms": position, "watched": watched, "previous": neighbours[0], "next": neighbours[1],
        "rotation": rotation,
    })))
}

#[derive(Deserialize)]
pub struct Rotation {
    rotation: i16,
}

/// How a photo or video is turned clockwise, in every client. The file isn't modified.
pub async fn rotate(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Rotation>,
) -> JsonResult {
    if ![0, 90, 180, 270].contains(&b.rotation) {
        return Err(AppError::bad("The rotation must be 0, 90, 180 or 270"));
    }
    scanner::rotate(&app, id, b.rotation).await?;
    Ok(ok())
}

#[derive(Deserialize)]
pub struct StreamQuery {
    /// Convert the audio to a format every browser supports.
    #[serde(default)]
    compatible: bool,
}

pub async fn stream(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Query(q): Query<StreamQuery>,
    req: Request,
) -> ApiResult<Response> {
    let path = media_path(&app, id).await?;
    if q.compatible {
        let converted = streaming::compatible_audio(&app, id, &path).await?;
        return streaming::serve(&converted, req, PRIVATE_DAY).await;
    }
    streaming::serve(&path, req, "private, no-cache").await
}

pub async fn song(
    State(app): State<AppState>,
    Path((id, name)): Path<(i64, String)>,
    req: Request,
) -> ApiResult<Response> {
    let path = media_path(&app, id).await?;
    let file = streaming::song(&app, id, &path, &name).await?;
    streaming::serve(&file, req, "private, no-cache").await
}

#[derive(Deserialize)]
pub struct Picture {
    /// `jpeg` for the Apple Watch, which can't read WebP.
    format: Option<String>,
}

impl Picture {
    async fn serve(
        self,
        path: &std::path::Path,
        req: Request,
        cache: &'static str,
    ) -> ApiResult<Response> {
        if self.format.as_deref() != Some("jpeg") {
            return streaming::serve(path, req, cache).await;
        }
        let data = tokio::fs::read(path)
            .await
            .map_err(|_| AppError::NotFound)?;
        let jpeg = tokio::task::spawn_blocking(move || images::to_jpeg(&data))
            .await
            .map_err(anyhow::Error::from)??;
        Ok((
            [
                (header::CONTENT_TYPE, "image/jpeg"),
                (header::CACHE_CONTROL, cache),
            ],
            jpeg,
        )
            .into_response())
    }
}

pub async fn thumb(
    State(app): State<AppState>,
    Path((id, size)): Path<(i64, String)>,
    Query(picture): Query<Picture>,
    req: Request,
) -> ApiResult<Response> {
    let size = Size::parse(&size).ok_or(AppError::NotFound)?;
    let path = scanner::thumbnail(&app, id, size).await?;
    picture.serve(&path, req, PRIVATE_DAY).await
}

pub async fn artwork(
    State(app): State<AppState>,
    Path(name): Path<String>,
    Query(picture): Query<Picture>,
    req: Request,
) -> ApiResult<Response> {
    if !store::valid_name(&name) {
        return Err(AppError::NotFound);
    }
    // Local album covers may be regenerated; every other name is unique to its content.
    let cache = if name.starts_with("album-") {
        PRIVATE_DAY
    } else {
        IMMUTABLE
    };
    picture.serve(&store::path(&app, &name), req, cache).await
}

#[derive(Deserialize)]
pub struct SubtitleQuery {
    /// Seconds to subtract: HLS sessions start their clock at the seek position.
    #[serde(default)]
    offset: f64,
}

pub async fn subtitles(
    State(app): State<AppState>,
    Path((id, track)): Path<(i64, String)>,
    Query(q): Query<SubtitleQuery>,
) -> ApiResult<Response> {
    let path = media_path(&app, id).await?;
    let text = if let Some(n) = downloads::number(&track) {
        sqlx::query_scalar("SELECT content FROM subtitles WHERE id = $1 AND file_id = $2")
            .bind(n)
            .bind(id)
            .fetch_one(&app.db)
            .await?
    } else if let Some(n) = track.strip_prefix("ext-") {
        let n: usize = n.parse().map_err(|_| AppError::NotFound)?;
        let list = tokio::task::spawn_blocking({
            let path = path.clone();
            move || subs::find_external(&path)
        })
        .await?;
        let file = list.get(n).ok_or(AppError::NotFound)?;
        subs::read_external(&app.cfg.ffmpeg, &file.path).await?
    } else {
        let index: i64 = track.parse().map_err(|_| AppError::NotFound)?;
        let mtime = tokio::fs::metadata(&*path)
            .await?
            .modified()
            .map(|t| chrono::DateTime::<chrono::Utc>::from(t).timestamp())
            .unwrap_or(0);
        let cached = app
            .cfg
            .data_dir
            .join(format!("subtitles/{id}-{index}-{mtime}.vtt"));
        let _guard = app.lock(format!("subs-{id}-{index}")).await;
        match tokio::fs::read_to_string(&cached).await {
            Ok(t) => t,
            Err(_) => {
                let t = subs::extract(&app.cfg.ffmpeg, &path, index)
                    .await
                    .map_err(|e| AppError::Upstream(format!("Subtitles can't be read: {e}")))?;
                let data = t.clone();
                tokio::task::spawn_blocking(move || {
                    crate::media_processing::images::write_atomic(&cached, data.as_bytes())
                })
                .await??;
                t
            }
        }
    };
    let offset = if q.offset.is_finite() {
        (q.offset.max(0.0) * 1000.0) as i64
    } else {
        0
    };
    Ok((
        [
            (header::CONTENT_TYPE, "text/vtt; charset=utf-8"),
            (header::CACHE_CONTROL, "private, max-age=3600"),
        ],
        subs::to_vtt(&text, offset),
    )
        .into_response())
}

#[derive(Deserialize)]
pub struct Progress {
    position_ms: i64,
    duration_ms: i64,
}

pub async fn progress(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(p): Json<Progress>,
) -> JsonResult {
    // The last minutes are credits.
    let watched = p.duration_ms > 0 && p.position_ms as f64 >= p.duration_ms as f64 * 0.93;
    sqlx::query(concat!(
        "INSERT INTO playback_progress (file_id, position_ms, watched)
         SELECT id, CASE WHEN $3 THEN 0 ELSE $2 END, $3 FROM files WHERE id = $1
         ON CONFLICT (file_id) DO UPDATE SET position_ms = EXCLUDED.position_ms,
             watched = EXCLUDED.watched, updated_at = ",
        now!()
    ))
    .bind(id)
    .bind(p.position_ms.max(0))
    .bind(watched)
    .execute(&app.db)
    .await?;
    app.hot.invalidate("home").await;
    Ok(Json(json!({ "watched": watched })))
}

pub async fn hls_start(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(o): Json<hls::Options>,
) -> ApiResult<Json<hls::Started>> {
    let path = media_path(&app, id).await?;
    let streams: Value = sqlx::query_scalar("SELECT streams FROM files WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let streams: Vec<Stream> = serde_json::from_value(streams).unwrap_or_default();
    Ok(Json(app.hls.start(&app, &path, &streams, o).await?))
}

pub async fn hls_ping(State(app): State<AppState>, Path(id): Path<Uuid>) -> JsonResult {
    app.hls.ping(id)?;
    Ok(ok())
}

pub async fn hls_stop(State(app): State<AppState>, Path(id): Path<Uuid>) -> JsonResult {
    app.hls.stop(id);
    Ok(ok())
}

pub async fn hls_file(
    State(app): State<AppState>,
    Path((id, file)): Path<(Uuid, String)>,
    req: Request,
) -> ApiResult<Response> {
    let path = app.hls.file(id, &file)?;
    if file == "index.m3u8" {
        let list = tokio::fs::read_to_string(&path)
            .await
            .map_err(|_| AppError::NotFound)?;
        // Players take a list that is still growing for a live broadcast, and start at its end.
        let list = list.replacen(
            "#EXTM3U",
            "#EXTM3U\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES",
            1,
        );
        return Ok((
            [
                (header::CONTENT_TYPE, "application/vnd.apple.mpegurl"),
                (header::CACHE_CONTROL, "no-store"),
            ],
            list,
        )
            .into_response());
    }
    streaming::serve(&path, req, "no-store").await
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn codec_strings() {
        let mut s = Stream {
            codec: "h264".into(),
            profile: Some("High".into()),
            level: Some(41),
            ..Default::default()
        };
        assert_eq!(video_codec(&s), "avc1.640029");
        s.codec = "hevc".into();
        s.pix_fmt = Some("yuv420p10le".into());
        s.level = Some(153);
        assert_eq!(video_codec(&s), "hvc1.2.4.L153.B0");
        s.codec = "mpeg2video".into();
        assert!(video_codec(&s).starts_with("unsupported"));
    }
}
