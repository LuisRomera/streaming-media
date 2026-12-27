//! ffprobe / ffmpeg helpers.
use crate::os;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{collections::HashMap, path::Path, process::Stdio, time::Duration};
use tokio::process::Command;

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Stream {
    pub index: i64,
    /// video | audio | subtitle
    pub kind: String,
    pub codec: String,
    pub profile: Option<String>,
    pub level: Option<i64>,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub pix_fmt: Option<String>,
    pub hdr: bool,
    pub channels: Option<i64>,
    pub language: Option<String>,
    pub title: Option<String>,
    pub default: bool,
    pub forced: bool,
}

#[derive(Debug, Clone, Default)]
pub struct Probe {
    pub container: String,
    pub duration_ms: i64,
    pub streams: Vec<Stream>,
    pub creation_time: Option<chrono::DateTime<chrono::Utc>>,
    pub location: Option<(f64, f64)>,
}

impl Probe {
    /// Display size of the main video stream.
    pub fn dimensions(&self) -> (i32, i32) {
        self.streams
            .iter()
            .find(|s| s.kind == "video")
            .map_or((0, 0), |s| {
                (s.width.unwrap_or(0) as i32, s.height.unwrap_or(0) as i32)
            })
    }
}

/// Runs a command, killing it when it exceeds `timeout` or the caller goes away.
pub async fn run(cmd: &mut Command, timeout: Duration) -> Result<std::process::Output> {
    cmd.stdin(Stdio::null()).kill_on_drop(true);
    let out = tokio::time::timeout(timeout, cmd.output())
        .await
        .context("timed out")??;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        bail!("{}", err.lines().last().unwrap_or("command failed").trim());
    }
    Ok(out)
}

pub async fn probe(ffprobe: &str, path: &Path) -> Result<Probe> {
    let out = run(
        Command::from(os::command(ffprobe))
            .args([
                "-v",
                "error",
                "-of",
                "json",
                "-show_format",
                "-show_streams",
            ])
            .arg(path),
        Duration::from_secs(60),
    )
    .await
    .context("ffprobe")?;
    parse_probe(&serde_json::from_slice(&out.stdout)?)
}

#[derive(Deserialize)]
struct RawStream {
    index: i64,
    #[serde(default)]
    codec_type: String,
    #[serde(default)]
    codec_name: String,
    profile: Option<Value>,
    level: Option<i64>,
    width: Option<i64>,
    height: Option<i64>,
    pix_fmt: Option<String>,
    color_transfer: Option<String>,
    channels: Option<i64>,
    #[serde(default)]
    disposition: HashMap<String, i64>,
    #[serde(default)]
    tags: HashMap<String, String>,
    #[serde(default)]
    side_data_list: Vec<Value>,
}

fn parse_probe(v: &Value) -> Result<Probe> {
    let format = &v["format"];
    let tag = |name: &str| {
        format["tags"].as_object()?.iter().find_map(|(k, v)| {
            k.eq_ignore_ascii_case(name)
                .then(|| v.as_str().map(str::to_string))?
        })
    };
    let raw: Vec<RawStream> = Vec::deserialize(&v["streams"])?;
    let streams = raw
        .into_iter()
        .filter(|s| matches!(s.codec_type.as_str(), "video" | "audio" | "subtitle"))
        .filter(|s| s.disposition.get("attached_pic") != Some(&1))
        .map(|s| {
            let rotation = s
                .side_data_list
                .iter()
                .find_map(|d| d["rotation"].as_i64())
                .or_else(|| s.tags.get("rotate")?.parse().ok())
                .unwrap_or(0);
            let (width, height) = if rotation.abs() % 180 == 90 {
                (s.height, s.width)
            } else {
                (s.width, s.height)
            };
            Stream {
                index: s.index,
                kind: s.codec_type,
                codec: s.codec_name,
                profile: s
                    .profile
                    .map(|p| p.as_str().map_or(p.to_string(), Into::into)),
                level: s.level,
                width,
                height,
                pix_fmt: s.pix_fmt,
                hdr: matches!(
                    s.color_transfer.as_deref(),
                    Some("smpte2084" | "arib-std-b67")
                ),
                channels: s.channels,
                language: s.tags.get("language").filter(|l| *l != "und").cloned(),
                title: s.tags.get("title").cloned(),
                default: s.disposition.get("default") == Some(&1),
                forced: s.disposition.get("forced") == Some(&1),
            }
        })
        .collect();
    let seconds: f64 = format["duration"]
        .as_str()
        .and_then(|d| d.parse().ok())
        .unwrap_or(0.0);
    Ok(Probe {
        container: format["format_name"]
            .as_str()
            .unwrap_or_default()
            .to_string(),
        duration_ms: (seconds * 1000.0) as i64,
        streams,
        creation_time: tag("creation_time").and_then(|t| t.parse().ok()),
        location: tag("location")
            .or_else(|| tag("com.apple.quicktime.location.ISO6709"))
            .and_then(|l| parse_iso6709(&l)),
    })
}

/// "+40.4168-003.7038+650/" -> (40.4168, -3.7038)
fn parse_iso6709(s: &str) -> Option<(f64, f64)> {
    let body = s.trim_end_matches('/');
    let split = body
        .char_indices()
        .skip(1)
        .find(|(_, c)| "+-".contains(*c))?
        .0;
    let (lat, rest) = body.split_at(split);
    let end = rest
        .char_indices()
        .skip(1)
        .find(|(_, c)| "+-".contains(*c))
        .map_or(rest.len(), |(i, _)| i);
    let (lat, lon): (f64, f64) = (lat.parse().ok()?, rest[..end].parse().ok()?);
    (lat.abs() <= 90.0 && lon.abs() <= 180.0).then_some((lat, lon))
}

/// Grabs one frame as JPEG bytes.
pub async fn frame(ffmpeg: &str, path: &Path, at_ms: i64) -> Result<Vec<u8>> {
    let grab = |ms: i64| {
        let mut cmd = Command::from(os::command(ffmpeg));
        cmd.args([
            "-v",
            "error",
            "-nostdin",
            "-ss",
            &format!("{:.3}", ms as f64 / 1000.0),
        ])
        .arg("-i")
        .arg(path)
        .args(["-map", "0:V:0", "-frames:v", "1", "-vf"])
        .arg("scale='min(1280,iw)':-2")
        .args(["-f", "image2pipe", "-c:v", "mjpeg", "-q:v", "3", "-"]);
        cmd
    };
    let timeout = Duration::from_secs(60);
    match run(&mut grab(at_ms), timeout).await {
        Ok(o) if !o.stdout.is_empty() => Ok(o.stdout),
        _ => {
            let o = run(&mut grab(0), timeout).await?;
            if o.stdout.is_empty() {
                bail!("no video frame");
            }
            Ok(o.stdout)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_probe_output() {
        let p = parse_probe(&json!({
            "format": {"format_name": "mov,mp4", "duration": "12.5",
                "tags": {"creation_time": "2023-07-14T10:00:00.000000Z", "location": "+40.4168-003.7038/"}},
            "streams": [
                {"index":0,"codec_type":"video","codec_name":"hevc","width":1920,"height":1080,
                 "color_transfer":"smpte2084","side_data_list":[{"rotation":-90}]},
                {"index":1,"codec_type":"audio","codec_name":"aac","channels":2,
                 "disposition":{"default":1},"tags":{"language":"spa"}},
                {"index":2,"codec_type":"video","codec_name":"mjpeg","disposition":{"attached_pic":1}},
                {"index":3,"codec_type":"data"}
            ]})).unwrap();
        assert_eq!(p.duration_ms, 12500);
        assert_eq!(p.dimensions(), (1080, 1920));
        assert_eq!(p.streams.len(), 2);
        assert!(p.streams[0].hdr);
        assert_eq!(p.streams[1].language.as_deref(), Some("spa"));
        assert_eq!(p.location, Some((40.4168, -3.7038)));
        assert!(p.creation_time.is_some());
    }
}
