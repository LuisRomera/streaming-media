//! Embedded audio tags.
use anyhow::Result;
use lofty::{
    config::{ParseOptions, ParsingMode},
    file::{AudioFile, TaggedFileExt},
    picture::PictureType,
    probe::Probe,
    tag::{Accessor, ItemKey},
};
use std::path::Path;

#[derive(Debug, Default)]
pub struct AudioTags {
    pub title: String,
    pub artist: String,
    pub album_artist: String,
    pub album: String,
    pub track_no: i32,
    pub disc_no: i32,
    pub year: i32,
    pub genre: Option<String>,
    pub duration_ms: i64,
    pub cover: Option<Vec<u8>>,
    /// The album was written by the user, who means the one that they see with that name.
    pub chosen_album: bool,
}

fn tidy(s: &str) -> Option<String> {
    let s = s.replace('\0', " / ").trim().to_string();
    (!s.is_empty()).then_some(s)
}

/// Reads tags, falling back to "Artist/Album/01 - Title.ext" folder conventions.
pub fn read(root: &Path, path: &Path) -> Result<AudioTags> {
    let parse = |options: ParseOptions| {
        Ok::<_, anyhow::Error>(
            Probe::open(path)?
                .options(options)
                .guess_file_type()?
                .read()?,
        )
    };
    // Old rips often contain a malformed field: skip it, and if even that fails go without
    // tags rather than without the track.
    let options = || ParseOptions::new().parsing_mode(ParsingMode::Relaxed);
    let file = parse(options()).or_else(|_| parse(options().read_tags(false).to_owned()))?;
    let mut t = AudioTags {
        duration_ms: file.properties().duration().as_millis() as i64,
        disc_no: 1,
        ..Default::default()
    };
    let (mut title, mut artist, mut album, mut album_artist) = (None, None, None, None);
    if let Some(tag) = file.primary_tag().or_else(|| file.first_tag()) {
        title = tag.title().and_then(|s| tidy(&s));
        artist = tag.artist().and_then(|s| tidy(&s));
        album = tag.album().and_then(|s| tidy(&s));
        album_artist = tag.get_string(&ItemKey::AlbumArtist).and_then(tidy);
        if album_artist.is_none() && tag.get_string(&ItemKey::FlagCompilation) == Some("1") {
            album_artist = Some("Various Artists".into());
        }
        t.genre = tag.genre().and_then(|s| tidy(&s));
        t.track_no = tag.track().unwrap_or(0) as i32;
        t.disc_no = tag.disk().unwrap_or(1).max(1) as i32;
        t.year = tag
            .year()
            .map(|y| y as i32)
            .or_else(|| {
                tag.get_string(&ItemKey::RecordingDate)?
                    .get(..4)?
                    .parse()
                    .ok()
            })
            .filter(|y| (1000..=9999).contains(y))
            .unwrap_or(0);
        t.cover = tag
            .pictures()
            .iter()
            .find(|p| p.pic_type() == PictureType::CoverFront)
            .or_else(|| tag.pictures().first())
            .map(|p| p.data().to_vec());
    }

    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let (number, name) = split_track_number(&stem);
    if t.track_no == 0 {
        t.track_no = number;
    }
    let dirs: Vec<String> = path
        .parent()
        .and_then(|p| p.strip_prefix(root).ok())
        .map(|p| {
            p.components()
                .rev()
                .map(|c| c.as_os_str().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    t.title = title.unwrap_or(name);
    t.artist = artist
        .or_else(|| album_artist.clone())
        .or_else(|| dirs.get(1).or(dirs.first()).cloned())
        .unwrap_or_else(|| "Unknown Artist".into());
    t.album_artist = album_artist.unwrap_or_else(|| t.artist.clone());
    t.album = album
        .or_else(|| dirs.get(1).and(dirs.first()).cloned())
        .unwrap_or_else(|| "Unknown Album".into());
    Ok(t)
}

fn split_track_number(stem: &str) -> (i32, String) {
    let digits = stem.chars().take_while(char::is_ascii_digit).count();
    let rest = &stem[digits..];
    let name = rest.trim_start_matches([' ', '-', '.', '_']);
    if (1..=3).contains(&digits) && name.len() < rest.len() && !name.is_empty() {
        (stem[..digits].parse().unwrap_or(0), name.to_string())
    } else {
        (0, stem.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn malformed_year_keeps_the_other_tags() {
        let frame = |id: &str, text: &str| {
            let mut f = id.as_bytes().to_vec();
            f.extend((text.len() as u32 + 1).to_be_bytes());
            f.extend([0, 0, 0]);
            f.extend(text.as_bytes());
            f
        };
        let frames = [
            frame("TIT2", "Song"),
            frame("TYER", "98"),
            frame("TPE1", "Band"),
        ]
        .concat();
        let mut file = b"ID3\x03\0\0\0\0".to_vec();
        file.extend([(frames.len() >> 7) as u8, (frames.len() & 0x7f) as u8]);
        file.extend(frames);
        // Silent MPEG-1 layer III frames, 128 kbit/s at 44.1 kHz.
        for _ in 0..20 {
            let mut mpeg = vec![0u8; 417];
            mpeg[..4].copy_from_slice(&[0xff, 0xfb, 0x90, 0x00]);
            file.extend(mpeg);
        }
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("03 x.mp3");
        std::fs::write(&path, file).unwrap();
        let t = read(tmp.path(), &path).unwrap();
        assert_eq!((t.title.as_str(), t.artist.as_str()), ("Song", "Band"));
    }

    #[test]
    fn track_numbers() {
        assert_eq!(split_track_number("01 - Intro"), (1, "Intro".into()));
        assert_eq!(split_track_number("12. Outro"), (12, "Outro".into()));
        assert_eq!(
            split_track_number("99 Luftballons"),
            (99, "Luftballons".into())
        );
        assert_eq!(split_track_number("1979"), (0, "1979".into()));
        assert_eq!(split_track_number("Song"), (0, "Song".into()));
    }
}
