//! Decoding, resizing and WebP encoding. All functions here are blocking.
use super::raw;
use anyhow::{anyhow, Context, Result};
use base64::Engine;
use fast_image_resize::{images::Image, IntoImageView, ResizeAlg, ResizeOptions, Resizer};
use image::{metadata::Orientation, DynamicImage, ImageDecoder, ImageReader};
use std::{
    io::Cursor,
    path::{Path, PathBuf},
    process::Command,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Size {
    /// Grid cell.
    Small,
    /// Hi-DPI grid cell, posters from video frames, first paint of the viewer.
    Medium,
    /// Fullscreen; generated on demand and kept in a size-capped cache.
    Large,
}

impl Size {
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "sm" => Self::Small,
            "md" => Self::Medium,
            "lg" => Self::Large,
            _ => return None,
        })
    }
    fn name(self) -> &'static str {
        match self {
            Self::Small => "sm",
            Self::Medium => "md",
            Self::Large => "lg",
        }
    }
    fn target(self, w: u32, h: u32) -> (u32, u32) {
        let (w, h) = (w.max(1) as f64, h.max(1) as f64);
        let scale = match self {
            // Grid cells crop to a square, so the short side has to fill them;
            // capped so that panoramas stay small.
            Self::Small => (280.0 / w.min(h)).min(1120.0 / w.max(h)),
            Self::Medium => 800.0 / w.max(h),
            Self::Large => 2048.0 / w.max(h),
        }
        .min(1.0);
        (
            ((w * scale).round() as u32).max(1),
            ((h * scale).round() as u32).max(1),
        )
    }
    fn quality(self) -> f32 {
        match self {
            Self::Small => 72.0,
            Self::Medium => 76.0,
            Self::Large => 82.0,
        }
    }
}

pub fn thumb_path(data_dir: &Path, file_id: i64, size: Size) -> PathBuf {
    let base = match size {
        Size::Large => data_dir.join("cache/previews"),
        _ => data_dir.join("thumbs"),
    };
    base.join(format!("{:02x}", file_id & 0xff))
        .join(format!("{file_id}-{}.webp", size.name()))
}

pub fn remove_thumbs(data_dir: &Path, file_id: i64) {
    for size in [Size::Small, Size::Medium, Size::Large] {
        let _ = std::fs::remove_file(thumb_path(data_dir, file_id, size));
    }
}

/// Decodes an image with its orientation applied.
pub fn load(path: &Path, ffmpeg: &str) -> Result<DynamicImage> {
    let ext = path
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "heic" | "heif" => load_heif(path).or_else(|_| via_ffmpeg(path, ffmpeg)),
        "avif" | "jxl" => via_ffmpeg(path, ffmpeg),
        e if raw::is_raw(e) && raw::is_container(path) => raw::load(path),
        _ => decode(ImageReader::open(path)?.with_guessed_format()?),
    }
}

pub fn load_bytes(bytes: &[u8]) -> Result<DynamicImage> {
    decode(ImageReader::new(Cursor::new(bytes)).with_guessed_format()?)
}

fn decode<R: std::io::BufRead + std::io::Seek>(reader: ImageReader<R>) -> Result<DynamicImage> {
    let mut decoder = reader.into_decoder()?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    let mut img = DynamicImage::from_decoder(decoder)?;
    img.apply_orientation(orientation);
    Ok(img)
}

/// Turns an image clockwise by a multiple of 90 degrees.
pub fn rotate(img: DynamicImage, degrees: i16) -> DynamicImage {
    match degrees {
        90 => img.rotate90(),
        180 => img.rotate180(),
        270 => img.rotate270(),
        _ => img,
    }
}

/// Uses libheif's command line converter, which handles tiled iPhone images.
fn load_heif(path: &Path) -> Result<DynamicImage> {
    let out = std::env::temp_dir().join(format!("{}.jpg", uuid::Uuid::new_v4()));
    let status = Command::new("heif-convert")
        .args(["-q", "92"])
        .arg(path)
        .arg(&out)
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()?;
    let img = if status.success() {
        // heif-convert already applies the rotation, and may keep the EXIF tag:
        // decode without applying it a second time.
        std::fs::read(&out)
            .map_err(Into::into)
            .and_then(|b| Ok(image::load_from_memory(&b)?))
    } else {
        Err(anyhow!("heif-convert failed"))
    };
    let _ = std::fs::remove_file(&out);
    img
}

fn via_ffmpeg(path: &Path, ffmpeg: &str) -> Result<DynamicImage> {
    let out = Command::new(ffmpeg)
        .args(["-v", "error", "-nostdin", "-i"])
        .arg(path)
        .args(["-frames:v", "1", "-f", "image2pipe", "-c:v", "png", "-"])
        .output()
        .context("running ffmpeg")?;
    if out.stdout.is_empty() {
        return Err(anyhow!(
            "unsupported image: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        ));
    }
    load_bytes(&out.stdout)
}

fn resize(img: &DynamicImage, w: u32, h: u32) -> Result<DynamicImage> {
    if (img.width(), img.height()) == (w, h) {
        return Ok(img.clone());
    }
    let pixel = img.pixel_type().context("unsupported pixel format")?;
    let mut dst = Image::new(w, h, pixel);
    let options = ResizeOptions::new().resize_alg(ResizeAlg::Convolution(
        fast_image_resize::FilterType::Bilinear,
    ));
    Resizer::new().resize(img, &mut dst, &options)?;
    let buf = dst.into_vec();
    if img.color().has_alpha() {
        image::RgbaImage::from_raw(w, h, buf).map(DynamicImage::ImageRgba8)
    } else {
        image::RgbImage::from_raw(w, h, buf).map(DynamicImage::ImageRgb8)
    }
    .context("resize buffer mismatch")
}

/// 8-bit RGB(A), the only layouts libwebp accepts.
fn normalise(img: DynamicImage) -> DynamicImage {
    match img {
        DynamicImage::ImageRgb8(_) | DynamicImage::ImageRgba8(_) => img,
        i if i.color().has_alpha() => DynamicImage::ImageRgba8(i.into_rgba8()),
        i => DynamicImage::ImageRgb8(i.into_rgb8()),
    }
}

pub fn encode_webp(img: &DynamicImage, quality: f32) -> Result<Vec<u8>> {
    let encoder = match img {
        DynamicImage::ImageRgb8(i) => webp::Encoder::from_rgb(i, i.width(), i.height()),
        DynamicImage::ImageRgba8(i) => webp::Encoder::from_rgba(i, i.width(), i.height()),
        _ => return Err(anyhow!("unexpected pixel layout")),
    };
    Ok(encoder.encode(quality).to_vec())
}

/// Writes through a temporary file so readers never see partial data.
pub fn write_atomic(path: &Path, data: &[u8]) -> Result<()> {
    let dir = path.parent().context("path without parent")?;
    std::fs::create_dir_all(dir)?;
    let tmp = dir.join(format!(".{}.tmp", uuid::Uuid::new_v4()));
    std::fs::write(&tmp, data)?;
    std::fs::rename(&tmp, path)?;
    Ok(())
}

pub struct Generated {
    pub width: u32,
    pub height: u32,
    pub placeholder: String,
}

/// Generates the requested sizes, each from the previous larger one, plus a tiny
/// inline placeholder (base64 WebP, ~100 bytes).
pub fn generate(
    img: DynamicImage,
    data_dir: &Path,
    file_id: i64,
    sizes: &[Size],
) -> Result<Generated> {
    let img = normalise(img);
    let (width, height) = (img.width(), img.height());
    let mut current = img;
    for size in [Size::Large, Size::Medium, Size::Small] {
        if !sizes.contains(&size) {
            continue;
        }
        let (w, h) = size.target(width, height);
        let (w, h) = (w.min(current.width()), h.min(current.height()));
        let resized = resize(&current, w, h)?;
        write_atomic(
            &thumb_path(data_dir, file_id, size),
            &encode_webp(&resized, size.quality())?,
        )?;
        // Panoramas: the small size can be larger than the medium one.
        if size != Size::Medium || w.min(h) >= 280 {
            current = resized;
        }
    }
    let scale = 16.0 / width.max(height).max(1) as f64;
    let tiny = resize(
        &current,
        ((width as f64 * scale).round() as u32).max(1),
        ((height as f64 * scale).round() as u32).max(1),
    )?;
    let placeholder = base64::engine::general_purpose::STANDARD.encode(encode_webp(&tiny, 30.0)?);
    Ok(Generated {
        width,
        height,
        placeholder,
    })
}

/// Stores artwork (covers, uploaded posters) as WebP limited to `max` pixels.
pub fn save_artwork(bytes: &[u8], max: u32, dest: &Path) -> Result<()> {
    let img = normalise(load_bytes(bytes)?);
    let scale = (max as f64 / img.width().max(img.height()).max(1) as f64).min(1.0);
    let w = ((img.width() as f64 * scale) as u32).max(1);
    let h = ((img.height() as f64 * scale) as u32).max(1);
    write_atomic(dest, &encode_webp(&resize(&img, w, h)?, 82.0)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn thumbnails_and_placeholder() {
        let tmp = tempfile::tempdir().unwrap();
        let img = DynamicImage::ImageRgb8(image::RgbImage::from_fn(3000, 2000, |x, y| {
            image::Rgb([(x / 12) as u8, (y / 8) as u8, 90])
        }));
        let sizes = [Size::Small, Size::Medium, Size::Large];
        let g = generate(img, tmp.path(), 7, &sizes).unwrap();
        assert_eq!((g.width, g.height), (3000, 2000));
        assert!(g.placeholder.len() < 600, "{}", g.placeholder.len());
        let dims = |s| {
            image::open(thumb_path(tmp.path(), 7, s))
                .unwrap()
                .into_rgb8()
                .dimensions()
        };
        assert_eq!(dims(Size::Small), (420, 280));
        assert_eq!(dims(Size::Medium).0, 800);
        assert_eq!(dims(Size::Large).0, 2048);
        remove_thumbs(tmp.path(), 7);
        assert!(!thumb_path(tmp.path(), 7, Size::Small).exists());
    }

    #[test]
    fn small_alpha_and_grey_images() {
        let tmp = tempfile::tempdir().unwrap();
        for img in [
            DynamicImage::new_rgba8(20, 10),
            DynamicImage::new_luma8(1, 1),
            DynamicImage::new_rgb16(5000, 40),
        ] {
            generate(img, tmp.path(), 1, &[Size::Small, Size::Medium]).unwrap();
        }
    }
}
