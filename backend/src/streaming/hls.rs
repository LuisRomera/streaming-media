//! On-demand HLS sessions.
//!
//! A session starts at any position; seeking outside the produced range starts a new one.
//! ffmpeg is suspended while it is far ahead of the viewer and old segments are deleted,
//! so CPU and disk use are bounded regardless of the length of the video.
use crate::{
    error::{ApiResult, AppError},
    media_processing::ffmpeg::{self, Stream},
    state::AppState,
};
use nix::{
    sys::signal::{kill, Signal},
    unistd::Pid,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    process::Stdio,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex, PoisonError,
    },
    time::{Duration, Instant},
};
use tokio::process::Command;
use uuid::Uuid;

const SEGMENT_SECONDS: u32 = 4;
/// Suspend ffmpeg when this many segments ahead of the last one requested.
const AHEAD: u64 = 30;
/// Segments kept behind the last one requested.
const BEHIND: u64 = 30;
const IDLE: Duration = Duration::from_secs(90);

#[derive(Debug, Deserialize)]
pub struct Options {
    #[serde(default)]
    pub start: f64,
    /// ffmpeg stream index of the audio track.
    pub audio: Option<i64>,
    /// Maximum height; `None` keeps the original and copies the video when possible.
    pub height: Option<i64>,
    /// Bitmap subtitle stream to draw on the video.
    pub burn: Option<i64>,
    /// The browser can decode HEVC in fragmented MP4.
    #[serde(default)]
    pub hevc: bool,
    /// Never copy the video (used after a decoding error).
    #[serde(default)]
    pub force_transcode: bool,
    /// Identifies the player: a new session replaces the one it had, so that seeking quickly
    /// doesn't use up the limit of conversions.
    pub player: Option<String>,
    /// Increases with each request of a player, as they may be handled out of order.
    #[serde(default)]
    pub order: u64,
}

#[derive(Debug, Serialize)]
pub struct Started {
    pub id: Uuid,
    pub url: String,
    /// Real start position: copied video can only start on a keyframe.
    pub start: f64,
    pub transcoding: bool,
}

struct Session {
    dir: PathBuf,
    player: Option<String>,
    order: u64,
    ext: &'static str,
    last_access: Mutex<Instant>,
    requested: AtomicU64,
    stop: tokio_util::sync::CancellationToken,
}

#[derive(Default)]
pub struct Hls {
    sessions: Mutex<HashMap<Uuid, Arc<Session>>>,
}

impl Hls {
    fn map(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, Arc<Session>>> {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn get(&self, id: Uuid) -> ApiResult<Arc<Session>> {
        let s = self.map().get(&id).cloned().ok_or(AppError::NotFound)?;
        *s.last_access.lock().unwrap_or_else(PoisonError::into_inner) = Instant::now();
        Ok(s)
    }

    /// Adds a session, replacing the previous one of the same player.
    fn register(&self, id: Uuid, session: &Arc<Session>, max: usize) -> ApiResult<()> {
        let mut map = self.map();
        let same = |s: &Session| s.player.is_some() && s.player == session.player;
        if map.values().any(|s| same(s) && s.order > session.order) {
            return Err(stopped());
        }
        map.retain(|_, s| {
            let replaced = same(s);
            if replaced {
                s.stop.cancel();
            }
            !replaced
        });
        if map.len() >= max {
            return Err(AppError::TooMany(
                "The server is already converting the maximum number of videos".into(),
            ));
        }
        map.insert(id, session.clone());
        Ok(())
    }

    /// Somebody is watching a video that has to be converted.
    pub fn busy(&self) -> bool {
        !self
            .sessions
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_empty()
    }

    pub fn ping(&self, id: Uuid) -> ApiResult<()> {
        self.get(id).map(|_| ())
    }

    pub fn stop(&self, id: Uuid) {
        if let Some(s) = self.map().remove(&id) {
            s.stop.cancel();
        }
    }

    /// Path of a playlist, init section or segment.
    pub fn file(&self, id: Uuid, name: &str) -> ApiResult<PathBuf> {
        let s = self.get(id)?;
        if name != "index.m3u8" && name != "init.mp4" {
            let n = segment_number(name, s.ext).ok_or(AppError::NotFound)?;
            s.requested.store(n, Ordering::Relaxed);
        }
        Ok(s.dir.join(name))
    }

    pub async fn start(
        &self,
        app: &AppState,
        path: &Path,
        streams: &[Stream],
        o: Options,
    ) -> ApiResult<Started> {
        let video = streams
            .iter()
            .find(|s| s.kind == "video")
            .ok_or_else(|| AppError::bad("The file has no video stream"))?;
        let is = |i: i64, kind: &str| streams.iter().any(|s| s.index == i && s.kind == kind);
        if o.audio.is_some_and(|a| !is(a, "audio")) || o.burn.is_some_and(|b| !is(b, "subtitle")) {
            return Err(AppError::bad("Unknown stream"));
        }
        if o.player.as_ref().is_some_and(|p| p.len() > 64) {
            return Err(AppError::bad("Invalid player"));
        }
        let audio = o
            .audio
            .and_then(|i| streams.iter().find(|s| s.index == i))
            .or_else(|| streams.iter().find(|s| s.kind == "audio" && s.default))
            .or_else(|| streams.iter().find(|s| s.kind == "audio"));

        let height = o.height.filter(|h| (144..=4320).contains(h));
        let shrink = height.is_some_and(|h| video.height.unwrap_or(0) > h);
        let h264 = video.codec == "h264"
            && matches!(video.pix_fmt.as_deref(), Some("yuv420p" | "yuvj420p"));
        let hevc = video.codec == "hevc" && o.hevc;
        let copy = (h264 || hevc) && !shrink && o.burn.is_none() && !o.force_transcode;

        let mut start = if o.start.is_finite() {
            o.start.max(0.0)
        } else {
            0.0
        };
        if copy && start > 0.0 {
            start = keyframe_before(&app.cfg.ffprobe, path, start)
                .await
                .unwrap_or(start);
        }

        let id = Uuid::new_v4();
        let dir = app.cfg.data_dir.join("cache/hls").join(id.to_string());
        tokio::fs::create_dir_all(&dir).await?;
        let ext = if copy && hevc { "m4s" } else { "ts" };
        let session = Arc::new(Session {
            dir: dir.clone(),
            player: o.player,
            order: o.order,
            ext,
            last_access: Mutex::new(Instant::now()),
            requested: AtomicU64::new(0),
            stop: Default::default(),
        });
        if let Err(e) = self.register(id, &session, app.cfg.max_transcodes) {
            let _ = tokio::fs::remove_dir_all(&dir).await;
            return Err(e);
        }

        let mut cmd = Command::new(&app.cfg.ffmpeg);
        cmd.args(["-v", "error", "-nostdin", "-y"]);
        if start > 0.0 {
            // When copying, aim slightly after the keyframe: ffmpeg seeks a little early for
            // streams with B-frames and would otherwise land on the previous one.
            let at = if copy { start + 0.2 } else { start };
            if copy {
                cmd.arg("-noaccurate_seek");
            }
            cmd.args(["-ss", &format!("{at:.3}")]);
        }
        cmd.arg("-i").arg(path);

        let mut filters = Vec::new();
        if let Some(h) = height.filter(|_| shrink) {
            filters.push(format!("scale=-2:{}", h / 2 * 2));
        }
        if video.hdr && app.tonemap && !copy {
            filters.push(
                "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv"
                    .into(),
            );
        }
        filters.push("format=yuv420p".into());
        let chain = filters.join(",");
        if copy {
            cmd.args(["-map", &format!("0:{}", video.index), "-c:v", "copy"]);
            if hevc {
                cmd.args(["-tag:v", "hvc1"]);
            }
        } else {
            if let Some(sub) = o.burn {
                let graph = format!("[0:{}][0:{sub}]overlay,{chain}[v]", video.index);
                cmd.args(["-filter_complex", &graph, "-map", "[v]"]);
            } else {
                cmd.args(["-map", &format!("0:{}", video.index), "-vf", &chain]);
            }
            let out_h = height
                .filter(|_| shrink)
                .unwrap_or_else(|| video.height.unwrap_or(1080));
            let maxrate = match out_h {
                ..=480 => 2_000,
                481..=720 => 4_500,
                721..=1080 => 10_000,
                _ => 28_000,
            };
            cmd.args([
                "-c:v",
                "libx264",
                "-preset",
                &app.cfg.transcode_preset,
                "-crf",
                "21",
            ])
            .args([
                "-maxrate",
                &format!("{maxrate}k"),
                "-bufsize",
                &format!("{}k", maxrate * 2),
            ])
            .args([
                "-force_key_frames",
                &format!("expr:gte(t,n_forced*{SEGMENT_SECONDS})"),
            ]);
        }
        if let Some(a) = audio {
            cmd.args(["-map", &format!("0:{}", a.index)]);
            if a.codec == "aac" && copy && a.channels.unwrap_or(2) <= 2 {
                cmd.args(["-c:a", "copy"]);
            } else {
                cmd.args(["-c:a", "aac", "-ac", "2", "-b:a", "192k"]);
            }
        }
        cmd.args(["-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1"])
            .args(["-max_muxing_queue_size", "4096", "-f", "hls"])
            .args(["-hls_time", &SEGMENT_SECONDS.to_string()])
            .args(["-hls_playlist_type", "event", "-hls_list_size", "0"])
            .args(["-hls_flags", "independent_segments+temp_file"]);
        if ext == "m4s" {
            cmd.args([
                "-hls_segment_type",
                "fmp4",
                "-hls_fmp4_init_filename",
                "init.mp4",
            ]);
        }
        cmd.arg("-hls_segment_filename")
            .arg(dir.join(format!("seg%05d.{ext}")))
            .arg(dir.join("index.m3u8"))
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .kill_on_drop(true);

        let child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => {
                self.stop(id);
                let _ = tokio::fs::remove_dir_all(&dir).await;
                return Err(AppError::Upstream(format!(
                    "ffmpeg could not be started: {e}"
                )));
            }
        };
        // If the request is dropped while waiting, the idle timeout cleans up.
        let (failed_tx, mut failed) = tokio::sync::oneshot::channel();
        tokio::spawn(supervise(
            app.clone(),
            id,
            session.clone(),
            child,
            failed_tx,
        ));

        let playlist = dir.join("index.m3u8");
        let deadline = Instant::now() + Duration::from_secs(40);
        let mut first_seen = None;
        loop {
            // Wait for a few segments (or a moment longer) so that playback doesn't stall
            // right after starting.
            let text = tokio::fs::read_to_string(&playlist)
                .await
                .unwrap_or_default();
            let segments = text.matches("#EXTINF").count();
            if segments > 0 {
                let waited = first_seen.get_or_insert_with(Instant::now).elapsed();
                if segments >= 3
                    || text.contains("#EXT-X-ENDLIST")
                    || waited > Duration::from_secs(3)
                {
                    return Ok(Started {
                        id,
                        url: format!("/api/hls/{id}/index.m3u8"),
                        start,
                        transcoding: !copy,
                    });
                }
            }
            if let Ok(message) = failed.try_recv() {
                return Err(AppError::Upstream(format!("Conversion failed: {message}")));
            }
            if session.stop.is_cancelled() {
                return Err(stopped());
            }
            if Instant::now() > deadline {
                self.stop(id);
                return Err(AppError::Upstream(
                    "Conversion took too long to start".into(),
                ));
            }
            tokio::time::sleep(Duration::from_millis(80)).await;
        }
    }
}

fn stopped() -> AppError {
    AppError::Conflict("The conversion was stopped".into())
}

fn segment_number(name: &str, ext: &str) -> Option<u64> {
    let digits = name
        .strip_prefix("seg")?
        .strip_suffix(ext)?
        .strip_suffix('.')?;
    (digits.len() >= 5 && digits.bytes().all(|b| b.is_ascii_digit()))
        .then(|| digits.parse().ok())
        .flatten()
}

async fn supervise(
    app: AppState,
    id: Uuid,
    s: Arc<Session>,
    mut child: tokio::process::Child,
    failed: tokio::sync::oneshot::Sender<String>,
) {
    let mut failed = Some(failed);
    let pid = child.id().map(|p| Pid::from_raw(p as i32));
    let stderr = child.stderr.take();
    // Drained continuously so a chatty ffmpeg can't block on a full pipe.
    let log = tokio::spawn(async move {
        let mut last = String::new();
        if let Some(e) = stderr {
            let mut lines = tokio::io::AsyncBufReadExt::lines(tokio::io::BufReader::new(e));
            while let Ok(Some(l)) = lines.next_line().await {
                last = l;
            }
        }
        last
    });
    let seg = |n: u64| s.dir.join(format!("seg{n:05}.{}", s.ext));
    let (mut produced, mut deleted) = (0u64, 0u64);
    let (mut suspended, mut running) = (false, true);
    let mut log = Some(log);
    let mut tick = tokio::time::interval(Duration::from_millis(700));
    loop {
        tokio::select! {
            _ = s.stop.cancelled() => break,
            _ = tick.tick() => {}
            status = child.wait(), if running => {
                running = false;
                if !status.is_ok_and(|s| s.success()) {
                    let msg = match log.take() {
                        Some(l) => l.await.unwrap_or_default(),
                        None => String::new(),
                    };
                    tracing::warn!("ffmpeg failed for {id}: {msg}");
                    if produced == 0 && !seg(0).exists() {
                        if let Some(tx) = failed.take() {
                            let _ = tx.send(msg);
                        }
                        break;
                    }
                }
            }
        }
        if s.last_access
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .elapsed()
            > IDLE
        {
            break;
        }
        while seg(produced).exists() {
            produced += 1;
        }
        let requested = s.requested.load(Ordering::Relaxed);
        while deleted + BEHIND < requested {
            let _ = tokio::fs::remove_file(seg(deleted)).await;
            deleted += 1;
        }
        if let (true, Some(pid)) = (running, pid) {
            let far = produced > requested + AHEAD;
            if far != suspended {
                let sig = if far {
                    Signal::SIGSTOP
                } else {
                    Signal::SIGCONT
                };
                if kill(pid, sig).is_ok() {
                    suspended = far;
                }
            }
        }
    }
    app.hls.stop(id);
    if running {
        let _ = child.kill().await;
    }
    let _ = tokio::fs::remove_dir_all(&s.dir).await;
}

async fn keyframe_before(ffprobe: &str, path: &Path, start: f64) -> Option<f64> {
    let out = ffmpeg::run(
        Command::new(ffprobe)
            .args([
                "-v",
                "error",
                "-select_streams",
                "v:0",
                "-show_entries",
                "packet=pts_time",
            ])
            .args([
                "-read_intervals",
                &format!("{start:.3}%+#1"),
                "-of",
                "csv=p=0",
            ])
            .arg(path),
        Duration::from_secs(20),
    )
    .await
    .ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let t: f64 = text.lines().next()?.trim_matches([',', ' ']).parse().ok()?;
    (t <= start + 1.0).then_some(t.max(0.0))
}

#[cfg(test)]
mod tests {
    use super::segment_number;
    #[test]
    fn segment_names_are_strict() {
        assert_eq!(segment_number("seg00012.ts", "ts"), Some(12));
        for bad in [
            "seg1.ts",
            "../seg00001.ts",
            "seg00001.m4s",
            "seg00001.ts/..",
            "seg0000a.ts",
        ] {
            assert_eq!(segment_number(bad, "ts"), None, "{bad}");
        }
    }
}
