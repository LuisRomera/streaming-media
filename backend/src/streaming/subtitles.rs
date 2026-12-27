//! Subtitle discovery, SRT -> WebVTT conversion and cue shifting.
use crate::media_processing::ffmpeg;
use crate::os;
use anyhow::Result;
use serde::Serialize;
use std::{
    path::{Path, PathBuf},
    time::Duration,
};

#[derive(Debug, Clone, Serialize)]
pub struct External {
    pub path: PathBuf,
    pub label: String,
}

/// Finds "Movie.srt", "Movie.en.srt", "Movie.es.forced.ass"... next to the video.
pub fn find_external(video: &Path) -> Vec<External> {
    let (Some(dir), Some(stem)) = (video.parent(), video.file_stem()) else {
        return vec![];
    };
    let stem = stem.to_string_lossy().to_lowercase();
    let mut out = Vec::new();
    for dir in [
        dir.to_path_buf(),
        dir.join("Subs"),
        dir.join("subs"),
        dir.join("Subtitles"),
    ] {
        for e in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let path = e.path();
            // Symlinks are ignored: they could point outside the media roots.
            if !e.file_type().is_ok_and(|t| t.is_file()) {
                continue;
            }
            let ext = path
                .extension()
                .unwrap_or_default()
                .to_string_lossy()
                .to_lowercase();
            if !matches!(ext.as_str(), "srt" | "vtt" | "ass" | "ssa") {
                continue;
            }
            let name = path
                .file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .to_lowercase();
            if let Some(rest) = name.strip_prefix(&stem) {
                if !rest.is_empty() && !rest.starts_with(['.', '-', '_', ' ']) {
                    continue;
                }
                let label = rest.trim_matches(['.', '-', '_', ' ']).replace('.', " ");
                out.push(External {
                    label: if label.is_empty() {
                        "External".into()
                    } else {
                        label
                    },
                    path,
                });
            }
        }
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

pub fn decode_text(bytes: &[u8]) -> String {
    let (enc, skip) = encoding_rs::Encoding::for_bom(bytes).unwrap_or((encoding_rs::UTF_8, 0));
    let body = &bytes[skip..];
    if enc == encoding_rs::UTF_8 {
        // Old subtitles are commonly in the Windows Western code page.
        std::str::from_utf8(body)
            .map(str::to_string)
            .unwrap_or_else(|_| encoding_rs::WINDOWS_1252.decode(body).0.into_owned())
    } else {
        enc.decode(body).0.into_owned()
    }
}

fn parse_time(s: &str) -> Option<i64> {
    let (hms, ms) = s.trim().split_once([',', '.'])?;
    let ms: i64 = format!("{:0<3}", ms.get(..ms.len().min(3))?).parse().ok()?;
    let mut total = 0;
    for part in hms.split(':') {
        total = total * 60 + part.trim().parse::<i64>().ok()?;
    }
    Some(total * 1000 + ms)
}

fn format_time(ms: i64) -> String {
    let s = ms / 1000;
    format!(
        "{:02}:{:02}:{:02}.{:03}",
        s / 3600,
        s / 60 % 60,
        s % 60,
        ms % 1000
    )
}

fn parse_timing(line: &str) -> Option<(i64, i64, &str)> {
    let (a, b) = line.split_once("-->")?;
    let b = b.trim();
    let (end, settings) = b.split_once(char::is_whitespace).unwrap_or((b, ""));
    Some((parse_time(a)?, parse_time(end)?, settings.trim()))
}

/// Converts SRT or WebVTT to WebVTT with every cue moved `offset_ms` earlier.
/// Cues that end before the offset are dropped.
pub fn to_vtt(text: &str, offset_ms: i64) -> String {
    let mut out = String::from("WEBVTT\n\n");
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    let is_vtt = text.trim_start().starts_with("WEBVTT");
    let lines: Vec<&str> = text.lines().collect();
    let mut i = 0;
    while i < lines.len() {
        let Some((start, end, settings)) = parse_timing(lines[i]) else {
            i += 1;
            continue;
        };
        i += 1;
        let mut body = Vec::new();
        while i < lines.len() && parse_timing(lines[i]).is_none() {
            // A cue ends at a blank line; some SRTs have stray blanks before the text.
            if lines[i].trim().is_empty() {
                if !body.is_empty() {
                    break;
                }
            } else {
                body.push(lines[i].trim_end());
            }
            i += 1;
        }
        // Next cue's number when the blank separator is missing.
        if i < lines.len()
            && parse_timing(lines[i]).is_some()
            && body.len() > 1
            && body
                .last()
                .is_some_and(|l| l.chars().all(|c| c.is_ascii_digit()))
        {
            body.pop();
        }
        if end <= offset_ms || body.is_empty() {
            continue;
        }
        out.push_str(&format!(
            "{} --> {}",
            format_time((start - offset_ms).max(0)),
            format_time(end - offset_ms)
        ));
        if is_vtt && !settings.is_empty() {
            out.push(' ');
            out.push_str(settings);
        }
        out.push('\n');
        for l in body {
            out.push_str(&strip_ass(l));
            out.push('\n');
        }
        out.push('\n');
    }
    out
}

/// Removes "{\an8}"-style override tags that leak into SRT files.
fn strip_ass(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut rest = line;
    while let Some(start) = rest.find("{\\") {
        let Some(len) = rest[start..].find('}') else {
            break;
        };
        out.push_str(&rest[..start]);
        rest = &rest[start + len + 1..];
    }
    out.push_str(rest);
    out
}

/// Text formats ffmpeg can turn into WebVTT; the rest are bitmaps that must be burned in.
pub fn is_text(codec: &str) -> bool {
    matches!(
        codec,
        "subrip"
            | "srt"
            | "ass"
            | "ssa"
            | "webvtt"
            | "mov_text"
            | "text"
            | "subviewer"
            | "microdvd"
    )
}

pub async fn read_external(ffmpeg_bin: &str, path: &Path) -> Result<String> {
    let ext = path
        .extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase();
    if matches!(ext.as_str(), "srt" | "vtt") {
        return Ok(decode_text(&tokio::fs::read(path).await?));
    }
    extract(ffmpeg_bin, path, 0).await
}

/// Extracts stream `index` as WebVTT. Reads the whole container, so callers cache it.
pub async fn extract(ffmpeg_bin: &str, path: &Path, index: i64) -> Result<String> {
    let out = ffmpeg::run(
        tokio::process::Command::from(os::command(ffmpeg_bin))
            .args(["-v", "error", "-nostdin", "-i"])
            .arg(path)
            .args(["-map", &format!("0:{index}"), "-f", "webvtt", "-"]),
        Duration::from_secs(900),
    )
    .await?;
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SRT: &str = "1\r\n00:00:01,500 --> 00:00:03,000\r\n{\\an8}Hello\r\nworld\r\n\r\n2\r\n00:01:00,000 --> 00:01:02,250\r\n<i>Bye</i>\r\n";

    #[test]
    fn srt_to_vtt() {
        assert_eq!(
            to_vtt(SRT, 0),
            "WEBVTT\n\n00:00:01.500 --> 00:00:03.000\nHello\nworld\n\n00:01:00.000 --> 00:01:02.250\n<i>Bye</i>\n\n"
        );
    }

    #[test]
    fn shifts_and_drops_past_cues() {
        let v = to_vtt(SRT, 61_000);
        assert_eq!(v, "WEBVTT\n\n00:00:00.000 --> 00:00:01.250\n<i>Bye</i>\n\n");
        // Short VTT timestamps and cue settings survive.
        let v = to_vtt("WEBVTT\n\n01:05.000 --> 01:06.000 line:10%\nHi\n", 60_000);
        assert!(v.contains("00:00:05.000 --> 00:00:06.000 line:10%\nHi"));
    }

    #[test]
    fn encodings() {
        assert_eq!(decode_text(b"\xef\xbb\xbfhola"), "hola");
        assert_eq!(decode_text(b"ma\xf1ana"), "mañana");
    }

    #[test]
    fn external_files() {
        let d = tempfile::tempdir().unwrap();
        for f in [
            "Film.mkv",
            "Film.srt",
            "Film.es.srt",
            "Film 2.mkv",
            "Film2.srt",
            "Other.srt",
        ] {
            std::fs::write(d.path().join(f), "").unwrap();
        }
        let labels: Vec<_> = find_external(&d.path().join("Film.mkv"))
            .into_iter()
            .map(|e| e.label)
            .collect();
        assert_eq!(labels, ["es", "External"]);
    }
}
