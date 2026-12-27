//! Camera RAW files (CR2, NEF, ARW, DNG...). They are TIFF containers holding one or more
//! ready-made JPEG previews; reading the largest is far cheaper than developing the RAW.
use crate::os::read_exact_at;
use anyhow::{anyhow, bail, Result};
use image::{metadata::Orientation, DynamicImage};
use std::{fs::File, path::Path};

const MAX_PREVIEW: u32 = 64 << 20;
const MAX_DIRECTORIES: usize = 32;

const COMPRESSION: u16 = 0x103;
const STRIP_OFFSET: u16 = 0x111;
const ORIENTATION: u16 = 0x112;
const STRIP_LENGTH: u16 = 0x117;
const SUB_IFDS: u16 = 0x14a;
const JPEG_OFFSET: u16 = 0x201;
const JPEG_LENGTH: u16 = 0x202;

pub fn is_raw(ext: &str) -> bool {
    matches!(
        ext,
        "cr2" | "nef" | "nrw" | "arw" | "sr2" | "dng" | "orf" | "rw2" | "pef" | "srw"
    )
}

/// True if the file really is a TIFF container; some tools keep the RAW extension on files
/// they converted to JPEG.
pub fn is_container(path: &Path) -> bool {
    let mut head = [0u8; 2];
    File::open(path).is_ok_and(|f| read_exact_at(&f, &mut head, 0).is_ok())
        && matches!(&head, b"II" | b"MM")
}

struct Tiff {
    file: File,
    little: bool,
}

struct Entry {
    kind: u16,
    count: u32,
    raw: [u8; 4],
}

impl Tiff {
    fn u16(&self, b: &[u8]) -> u16 {
        let b = [b[0], b[1]];
        if self.little {
            u16::from_le_bytes(b)
        } else {
            u16::from_be_bytes(b)
        }
    }
    fn u32(&self, b: &[u8]) -> u32 {
        let b = [b[0], b[1], b[2], b[3]];
        if self.little {
            u32::from_le_bytes(b)
        } else {
            u32::from_be_bytes(b)
        }
    }
    fn read(&self, offset: u32, len: usize) -> Result<Vec<u8>> {
        let mut buf = vec![0; len];
        read_exact_at(&self.file, &mut buf, u64::from(offset))?;
        Ok(buf)
    }
    fn value(&self, e: &Entry) -> u32 {
        // 3 = SHORT, stored in the first half of the field.
        if e.kind == 3 {
            u32::from(self.u16(&e.raw))
        } else {
            self.u32(&e.raw)
        }
    }
    /// Entries of the directory at `offset`, and the offset of the next one.
    fn directory(&self, offset: u32) -> Result<(Vec<(u16, Entry)>, u32)> {
        let count = self.u16(&self.read(offset, 2)?) as usize;
        let data = self.read(offset.saturating_add(2), count * 12 + 4)?;
        let entries = data[..count * 12]
            .as_chunks::<12>()
            .0
            .iter()
            .map(|e| {
                let entry = Entry {
                    kind: self.u16(&e[2..]),
                    count: self.u32(&e[4..]),
                    raw: [e[8], e[9], e[10], e[11]],
                };
                (self.u16(e), entry)
            })
            .collect();
        Ok((entries, self.u32(&data[count * 12..])))
    }
}

/// Decodes the largest embedded preview, with the camera's orientation applied.
pub fn load(path: &Path) -> Result<DynamicImage> {
    let file = File::open(path)?;
    let mut head = [0u8; 8];
    read_exact_at(&file, &mut head, 0)?;
    let tiff = Tiff {
        file,
        little: &head[..2] == b"II",
    };
    let mut orientation = Orientation::NoTransforms;
    let mut previews: Vec<(u32, u32)> = Vec::new();
    let mut pending = vec![tiff.u32(&head[4..])];
    let mut seen: Vec<u32> = Vec::new();
    while let Some(offset) = pending.pop() {
        if offset < 8 || seen.contains(&offset) || seen.len() >= MAX_DIRECTORIES {
            continue;
        }
        let first = seen.is_empty();
        seen.push(offset);
        // A damaged directory shouldn't hide the previews of the others.
        let Ok((entries, next)) = tiff.directory(offset) else {
            continue;
        };
        let get = |tag| {
            entries
                .iter()
                .find(|(t, _)| *t == tag)
                .map(|(_, e)| tiff.value(e))
        };
        if first {
            orientation = get(ORIENTATION)
                .and_then(|o| Orientation::from_exif(o as u8))
                .unwrap_or(orientation);
        }
        if let (Some(o), Some(l)) = (get(JPEG_OFFSET), get(JPEG_LENGTH)) {
            previews.push((o, l));
        }
        if matches!(get(COMPRESSION), Some(6 | 7)) {
            if let (Some(o), Some(l)) = (get(STRIP_OFFSET), get(STRIP_LENGTH)) {
                previews.push((o, l));
            }
        }
        if let Some((_, e)) = entries.iter().find(|(t, _)| *t == SUB_IFDS) {
            if e.count == 1 {
                pending.push(tiff.value(e));
            } else if let Ok(list) = tiff.read(tiff.u32(&e.raw), e.count.min(16) as usize * 4) {
                pending.extend(list.as_chunks::<4>().0.iter().map(|b| tiff.u32(b)));
            }
        }
        pending.push(next);
    }
    previews.sort_by_key(|p| std::cmp::Reverse(p.1));
    for (offset, len) in previews {
        if len > MAX_PREVIEW {
            continue;
        }
        let Ok(data) = tiff.read(offset, len as usize) else {
            continue;
        };
        // The sensor data itself can be lossless JPEG, which isn't a viewable picture.
        if !baseline_or_progressive(&data) {
            continue;
        }
        if let Ok(mut img) = image::load_from_memory_with_format(&data, image::ImageFormat::Jpeg) {
            img.apply_orientation(orientation);
            return Ok(img);
        }
    }
    if seen.is_empty() {
        bail!("not a RAW file");
    }
    Err(anyhow!("the RAW file has no embedded preview"))
}

/// Looks at the JPEG's frame header.
fn baseline_or_progressive(data: &[u8]) -> bool {
    if !data.starts_with(&[0xff, 0xd8]) {
        return false;
    }
    let mut pos = 2;
    while let Some(&[mark, code, a, b]) = data.get(pos..pos + 4) {
        if mark != 0xff {
            return false;
        }
        match code {
            0xc0..=0xc2 => return true,
            0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf | 0xda | 0xd9 => return false,
            0xff => pos += 1,
            _ => pos += 2 + usize::from(u16::from_be_bytes([a, b])),
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn jpeg(w: u32, h: u32) -> Vec<u8> {
        let mut out = std::io::Cursor::new(Vec::new());
        DynamicImage::new_rgb8(w, h)
            .write_to(&mut out, image::ImageFormat::Jpeg)
            .unwrap();
        out.into_inner()
    }

    /// Little-endian TIFF: IFD0 (orientation, small preview, SubIFD) → SubIFD (large one).
    fn sample() -> Vec<u8> {
        let (small, large) = (jpeg(16, 8), jpeg(64, 32));
        let at_small = 200u32;
        let at_large = at_small + small.len() as u32;
        let entry = |tag: u16, kind: u16, v: u32| {
            let mut e = Vec::new();
            e.extend(tag.to_le_bytes());
            e.extend(kind.to_le_bytes());
            e.extend(1u32.to_le_bytes());
            e.extend(v.to_le_bytes());
            e
        };
        let ifd = |entries: &[Vec<u8>]| {
            let mut d = (entries.len() as u16).to_le_bytes().to_vec();
            d.extend(entries.concat());
            d.extend(0u32.to_le_bytes());
            d
        };
        let mut f = b"II*\0\x08\0\0\0".to_vec();
        f.extend(ifd(&[
            entry(ORIENTATION, 3, 6),
            entry(SUB_IFDS, 4, 100),
            entry(JPEG_OFFSET, 4, at_small),
            entry(JPEG_LENGTH, 4, small.len() as u32),
        ]));
        f.resize(100, 0);
        f.extend(ifd(&[
            entry(JPEG_OFFSET, 4, at_large),
            entry(JPEG_LENGTH, 4, large.len() as u32),
        ]));
        f.resize(200, 0);
        f.extend(small);
        f.extend(large);
        f
    }

    #[test]
    fn largest_preview_with_orientation() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("a.nef");
        std::fs::write(&path, sample()).unwrap();
        assert!(is_container(&path));
        let img = load(&path).unwrap();
        // Orientation 6 is a quarter turn.
        assert_eq!((img.width(), img.height()), (32, 64));
    }

    #[test]
    fn damaged_files_are_errors() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("a.cr2");
        let good = sample();
        for cut in [0, 5, 8, 9, 40, 120, 210, good.len() - 200] {
            std::fs::write(&path, &good[..cut]).unwrap();
            let _ = load(&path);
        }
        // A directory pointing to itself must not loop.
        std::fs::write(&path, b"II*\0\x08\0\0\0\0\0\x08\0\0\0").unwrap();
        assert!(load(&path).is_err());
    }
}
