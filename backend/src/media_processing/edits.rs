//! Changes that the user makes to the details of a photo or song: over what the file says, and
//! also inside the file.
use super::{audio::AudioTags, exif::Exif};
use crate::os;
use anyhow::{bail, ensure, Context, Result};
use lofty::{
    config::WriteOptions,
    file::{AudioFile, TaggedFileExt},
    probe::Probe,
    tag::{Accessor, ItemKey, Tag},
};
use std::{collections::BTreeMap, path::Path, process::Stdio};
use tokio::process::Command;

/// Field and new value; `None` for those left empty.
pub type Edits = BTreeMap<String, Option<String>>;

pub fn parse(json: Option<&str>) -> Edits {
    json.and_then(|j| serde_json::from_str(j).ok())
        .unwrap_or_default()
}

/// Latitude and longitude, as maps give them: `41.385, 2.173`.
pub fn place(text: &str) -> Option<(f64, f64)> {
    let mut parts = text
        .split([',', ' ', ';'])
        .filter(|p| !p.is_empty())
        .map(|p| p.parse::<f64>().ok());
    let (lat, lon) = (parts.next()??, parts.next()??);
    (parts.next().is_none() && lat.abs() <= 90.0 && lon.abs() <= 180.0).then_some((lat, lon))
}

fn number<T: std::str::FromStr>(value: &Option<String>) -> Option<T> {
    value.as_deref()?.parse().ok()
}

pub fn over_photo(m: &mut Exif, edits: &Edits) {
    for (key, value) in edits {
        match key.as_str() {
            "camera_make" => m.camera_make = value.clone(),
            "camera_model" => m.camera_model = value.clone(),
            "lens" => m.lens = value.clone(),
            "iso" => m.iso = number(value),
            "aperture" => m.aperture = number(value),
            "exposure" => m.exposure = value.clone(),
            "focal_length" => m.focal_length = number(value),
            "location" => {
                let place = value.as_deref().and_then(place);
                (m.latitude, m.longitude) = (place.map(|p| p.0), place.map(|p| p.1));
            }
            _ => {}
        }
    }
}

pub fn over_track(t: &mut AudioTags, edits: &Edits) {
    for (key, value) in edits {
        match (key.as_str(), value) {
            ("title", Some(v)) => t.title = v.clone(),
            ("artist", Some(v)) => t.artist = v.clone(),
            ("album_artist", Some(v)) => t.album_artist = v.clone(),
            ("album", Some(v)) => {
                t.album = v.clone();
                t.chosen_album = true;
            }
            ("track_no", v) => t.track_no = number(v).unwrap_or(0),
            ("disc_no", v) => t.disc_no = number(v).unwrap_or(1),
            ("year", v) => t.year = number(v).unwrap_or(0),
            ("genre", v) => t.genre = v.clone(),
            _ => {}
        }
    }
}

/// Whether the details of this file can be kept inside it.
pub fn is_supported(path: &Path) -> bool {
    let ext = extension(path);
    matches!(
        ext.as_str(),
        "jpg"
            | "jpeg"
            | "jfif"
            | "png"
            | "tif"
            | "tiff"
            | "heic"
            | "heif"
            | "avif"
            | "webp"
            | "gif"
            | "dng"
            | "cr2"
            | "cr3"
            | "nef"
            | "arw"
            | "orf"
            | "rw2"
            | "raf"
            | "pef"
    ) || is_clip(&ext)
        || lofty::file::FileType::from_ext(&ext).is_some()
}

fn extension(path: &Path) -> String {
    path.extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase()
}
fn is_clip(ext: &str) -> bool {
    matches!(ext, "mov" | "mp4" | "m4v" | "3gp")
}

fn photo_args(ext: &str, edits: &Edits) -> Vec<String> {
    let clip = is_clip(ext);
    let mut args = Vec::new();
    for (key, value) in edits {
        let v = value.as_deref().unwrap_or_default();
        let tags: &[&str] = match key.as_str() {
            "title" => &["Title"],
            "description" if clip => &["Description"],
            "description" => &["Description", "ImageDescription"],
            "taken" if clip => &["AllDates", "TrackCreateDate", "MediaCreateDate"],
            "taken" => &["AllDates"],
            "camera_make" => &["Make"],
            "camera_model" => &["Model"],
            "lens" => &["LensModel"],
            "iso" => &["ISO"],
            "aperture" => &["FNumber"],
            "exposure" => &["ExposureTime"],
            "focal_length" => &["FocalLength"],
            "location" if clip => &["GPSCoordinates"],
            "location" => {
                let place = place(v);
                let mut add = |tag: &str, at: Option<f64>, positive: &str, negative: &str| {
                    let side = at.map_or("", |a| if a < 0.0 { negative } else { positive });
                    let size = at.map(|a| a.abs().to_string()).unwrap_or_default();
                    args.push(format!("-EXIF:{tag}={size}"));
                    args.push(format!("-EXIF:{tag}Ref={side}"));
                };
                add("GPSLatitude", place.map(|p| p.0), "N", "S");
                add("GPSLongitude", place.map(|p| p.1), "E", "W");
                continue;
            }
            _ => continue,
        };
        // Written by exiftool as 2026:01:31 20:15:00.
        let v = if key == "taken" {
            v.replace('-', ":").replace('T', " ")
        } else {
            v.to_string()
        };
        args.extend(tags.iter().map(|t| format!("-{t}={v}")));
    }
    args
}

/// Writes them into a photo or clip. exiftool makes a copy and then replaces the file, so a
/// failure leaves it untouched.
pub async fn write_photo(path: &Path, edits: &Edits) -> Result<()> {
    ensure!(path.is_absolute(), "unsupported path");
    let args = photo_args(&extension(path), edits);
    if args.is_empty() {
        return Ok(());
    }
    let out = Command::from(os::command("exiftool"))
        .args(["-m", "-P", "-overwrite_original", "-api", "QuickTimeUTC=1"])
        .args(["-charset", "filename=utf8"])
        .args(args)
        .arg(path)
        .stdin(Stdio::null())
        .kill_on_drop(true)
        .output()
        .await
        .context("exiftool is not installed on the server")?;
    let report = String::from_utf8_lossy(&out.stdout);
    if report.contains("1 image files updated") || report.contains("1 image files unchanged") {
        return Ok(());
    }
    let error = String::from_utf8_lossy(&out.stderr);
    let line = error
        .lines()
        .next()
        .unwrap_or("this type of file can't be changed");
    let line = line.replace(&*path.to_string_lossy(), "");
    bail!("{}", line.trim_end_matches([' ', '-']))
}

/// Writes them into a song. It is done on a copy that replaces the file when it is right.
pub fn write_track(path: &Path, edits: &Edits) -> Result<()> {
    let copy = path.with_file_name(format!(".{}.{}", uuid::Uuid::new_v4(), extension(path)));
    let done = std::fs::copy(path, &copy)
        .map_err(Into::into)
        .and_then(|_| tag_track(&copy, edits))
        .and_then(|()| Ok(std::fs::rename(&copy, path)?));
    if done.is_err() {
        let _ = std::fs::remove_file(&copy);
    }
    done
}

fn tag_track(path: &Path, edits: &Edits) -> Result<()> {
    let open = || Ok::<_, anyhow::Error>(Probe::open(path)?.guess_file_type()?.read()?);
    let mut file = open()?;
    let duration = file.properties().duration();
    let kind = file.primary_tag_type();
    if file.primary_tag().is_none() {
        let mut tag = file.first_tag().cloned().unwrap_or_else(|| Tag::new(kind));
        tag.re_map(kind);
        file.insert_tag(tag);
    }
    let tag = file
        .primary_tag_mut()
        .context("this type of file can't have details")?;
    for (key, value) in edits {
        let mut text = |item: ItemKey| match value {
            Some(v) => {
                tag.insert_text(item, v.clone());
            }
            None => tag.remove_key(&item),
        };
        match key.as_str() {
            "title" => text(ItemKey::TrackTitle),
            "artist" => text(ItemKey::TrackArtist),
            "album" => text(ItemKey::AlbumTitle),
            "album_artist" => text(ItemKey::AlbumArtist),
            "genre" => text(ItemKey::Genre),
            "track_no" => match number(value).filter(|n| *n > 0) {
                Some(n) => tag.set_track(n),
                None => tag.remove_track(),
            },
            "disc_no" => match number(value).filter(|n| *n > 0) {
                Some(n) => tag.set_disk(n),
                None => tag.remove_disk(),
            },
            "year" => {
                tag.remove_key(&ItemKey::RecordingDate);
                tag.remove_key(&ItemKey::Year);
                if let Some(y) = number(value).filter(|y| *y > 0) {
                    tag.set_year(y);
                }
            }
            _ => {}
        }
    }
    file.save_to_path(path, WriteOptions::default())?;
    let after = open()?.properties().duration();
    ensure!(
        after.abs_diff(duration).as_millis() < 100,
        "the song would be damaged"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn places() {
        assert_eq!(place("41.385, 2.173"), Some((41.385, 2.173)));
        assert_eq!(place("-33.9 18.4"), Some((-33.9, 18.4)));
        for bad in ["", "41", "91, 0", "0, 181", "41,38 2,17", "north, south"] {
            assert_eq!(place(bad), None, "{bad}");
        }
    }

    #[test]
    fn arguments() {
        let edits: Edits = [
            ("description", Some("Two\nlines")),
            ("location", Some("-33.5, 18.25")),
            ("taken", Some("2026-01-31T20:15:00")),
            ("iso", None),
        ]
        .map(|(k, v)| (k.to_string(), v.map(String::from)))
        .into();
        assert_eq!(
            photo_args("jpg", &edits),
            [
                "-Description=Two\nlines",
                "-ImageDescription=Two\nlines",
                "-ISO=",
                "-EXIF:GPSLatitude=33.5",
                "-EXIF:GPSLatitudeRef=S",
                "-EXIF:GPSLongitude=18.25",
                "-EXIF:GPSLongitudeRef=E",
                "-AllDates=2026:01:31 20:15:00",
            ]
        );
        assert!(photo_args("mov", &edits).contains(&"-GPSCoordinates=-33.5, 18.25".to_string()));
    }
}
