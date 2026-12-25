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

/// A decoded image and the turns it still needs. Turning twelve megapixels takes longer than
/// anything else done with them, so only the reduced versions are turned.
pub struct Picture {
    img: DynamicImage,
    /// Written by the camera.
    orientation: Orientation,
    /// Chosen by the user, clockwise.
    degrees: i16,
}

impl From<DynamicImage> for Picture {
    fn from(img: DynamicImage) -> Self {
        Self {
            img,
            orientation: Orientation::NoTransforms,
            degrees: 0,
        }
    }
}

impl Picture {
    /// Turned clockwise by a multiple of 90 degrees.
    pub fn rotated(mut self, degrees: i16) -> Self {
        self.degrees = degrees;
        self
    }
    fn upright(&self, mut img: DynamicImage) -> DynamicImage {
        img.apply_orientation(self.orientation);
        match self.degrees {
            90 => img.rotate90(),
            180 => img.rotate180(),
            270 => img.rotate270(),
            _ => img,
        }
    }
    /// Width and height once turned.
    fn dimensions(&self) -> (u32, u32) {
        let (w, h) = (self.img.width(), self.img.height());
        let sideways = matches!(
            self.orientation,
            Orientation::Rotate90
                | Orientation::Rotate270
                | Orientation::Rotate90FlipH
                | Orientation::Rotate270FlipH
        );
        if sideways != (self.degrees % 180 != 0) {
            (h, w)
        } else {
            (w, h)
        }
    }
    fn into_upright(mut self) -> DynamicImage {
        let img = std::mem::take(&mut self.img);
        self.upright(img)
    }
}

pub fn load(path: &Path, ffmpeg: &str) -> Result<Picture> {
    let ext = path
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "heic" | "heif" => load_heif(path).or_else(|_| via_ffmpeg(path, ffmpeg)),
        "avif" | "jxl" => via_ffmpeg(path, ffmpeg),
        e if raw::is_raw(e) && raw::is_container(path) => Ok(raw::load(path)?.into()),
        _ => decode(ImageReader::open(path)?.with_guessed_format()?),
    }
}

pub fn load_bytes(bytes: &[u8]) -> Result<Picture> {
    decode(ImageReader::new(Cursor::new(bytes)).with_guessed_format()?)
}

fn decode<R: std::io::BufRead + std::io::Seek>(reader: ImageReader<R>) -> Result<Picture> {
    let mut decoder = reader.into_decoder()?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    Ok(Picture {
        img: DynamicImage::from_decoder(decoder)?,
        orientation,
        degrees: 0,
    })
}

/// Uses libheif's command line converter, which handles tiled iPhone images.
fn load_heif(path: &Path) -> Result<Picture> {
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
            .and_then(|b| Ok(image::load_from_memory(&b)?.into()))
    } else {
        Err(anyhow!("heif-convert failed"))
    };
    let _ = std::fs::remove_file(&out);
    img
}

fn via_ffmpeg(path: &Path, ffmpeg: &str) -> Result<Picture> {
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
    let mut config = webp::WebPConfig::new().map_err(|()| anyhow!("libwebp"))?;
    config.quality = quality;
    // The default of 4 takes twice as long and only saves some 5% of the size.
    config.method = 2;
    Ok(encoder
        .encode_advanced(&config)
        .map_err(|e| anyhow!("libwebp: {e:?}"))?
        .to_vec())
}

/// The same picture for devices that can't read WebP. What is transparent becomes black.
pub fn to_jpeg(data: &[u8]) -> Result<Vec<u8>> {
    let img = image::load_from_memory(data)?;
    let rgb = if img.color().has_alpha() {
        let mut flat = image::RgbImage::new(img.width(), img.height());
        for (to, from) in flat.pixels_mut().zip(img.into_rgba8().pixels()) {
            let alpha = u16::from(from[3]);
            for i in 0..3 {
                to[i] = (u16::from(from[i]) * alpha / 255) as u8;
            }
        }
        flat
    } else {
        img.into_rgb8()
    };
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 80).encode_image(&rgb)?;
    Ok(out)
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
    mut picture: Picture,
    data_dir: &Path,
    file_id: i64,
    sizes: &[Size],
) -> Result<Generated> {
    let (width, height) = picture.dimensions();
    let mut current = normalise(std::mem::take(&mut picture.img));
    let (stored_width, stored_height) = (current.width(), current.height());
    for size in [Size::Large, Size::Medium, Size::Small] {
        if !sizes.contains(&size) {
            continue;
        }
        let (w, h) = size.target(stored_width, stored_height);
        let (w, h) = (w.min(current.width()), h.min(current.height()));
        let resized = resize(&current, w, h)?;
        write_atomic(
            &thumb_path(data_dir, file_id, size),
            &encode_webp(&picture.upright(resized.clone()), size.quality())?,
        )?;
        // Panoramas: the small size can be larger than the medium one.
        if size != Size::Medium || w.min(h) >= 280 {
            current = resized;
        }
    }
    let scale = 16.0 / stored_width.max(stored_height).max(1) as f64;
    let tiny = resize(
        &current,
        ((stored_width as f64 * scale).round() as u32).max(1),
        ((stored_height as f64 * scale).round() as u32).max(1),
    )?;
    let placeholder = base64::engine::general_purpose::STANDARD
        .encode(encode_webp(&picture.upright(tiny), 30.0)?);
    Ok(Generated {
        width,
        height,
        placeholder,
    })
}

/// Stores artwork (covers, uploaded posters) as WebP limited to `max` pixels.
pub fn save_artwork(bytes: &[u8], max: u32, dest: &Path) -> Result<()> {
    let img = normalise(load_bytes(bytes)?.into_upright());
    let scale = (max as f64 / img.width().max(img.height()).max(1) as f64).min(1.0);
    let w = ((img.width() as f64 * scale) as u32).max(1);
    let h = ((img.height() as f64 * scale) as u32).max(1);
    write_atomic(dest, &encode_webp(&resize(&img, w, h)?, 82.0)?)
}

/// Stores the picture of a radio station as a square WebP without transparency, at most `max` pixels
/// wide. Logos are shown whole, on a background that suits them, and photos are cropped.
pub fn save_logo(bytes: &[u8], max: u32, dest: &Path) -> Result<()> {
    let img = normalise(load_bytes(bytes)?.into_upright());
    let (w, h) = (img.width().max(1), img.height().max(1));
    let scale = (f64::from(max) / f64::from(w.min(h))).min(1.0);
    let size = |n: u32| ((f64::from(n) * scale).round() as u32).clamp(1, 4 * max);
    let img = resize(&img, size(w), size(h))?.into_rgba8();
    let (w, h) = img.dimensions();

    // What there is in the middle of each side, not right at the edge, which can be blurred. All of
    // it solid is a background of its own, even if the corners are round.
    let (x, y) = (w * 3 / 100, h * 3 / 100);
    let sides = [
        (w / 2, y),
        (w / 2, h - 1 - y),
        (x, h / 2),
        (w - 1 - x, h / 2),
    ]
    .map(|(x, y)| *img.get_pixel(x, y));
    let solid = sides.iter().all(|p| p[3] > 250);
    let even = sides
        .iter()
        .all(|p| (0..3).all(|c| p[c].abs_diff(sides[0][c]) < 24));
    let clear = img.pixels().any(|p| p[3] < 250);
    let back = if solid {
        image::Rgba([sides[0][0], sides[0][1], sides[0][2], 255])
    } else if light(&img) {
        image::Rgba([24, 26, 32, 255])
    } else {
        image::Rgba([255; 4])
    };
    let crop = solid && !even && !clear;
    let side = match (crop, solid) {
        (true, _) => w.min(h),
        (_, true) => w.max(h),
        // Loose letters and drawings don't touch the edge.
        _ => (f64::from(w.max(h)) * 1.2) as u32,
    };
    let mut square = image::RgbaImage::from_pixel(side, side, back);
    let middle = |n: u32| (i64::from(side) - i64::from(n)) / 2;
    image::imageops::overlay(&mut square, &img, middle(w), middle(h));
    let square = DynamicImage::ImageRgb8(DynamicImage::ImageRgba8(square).into_rgb8());
    let side = side.min(max);
    write_atomic(dest, &encode_webp(&resize(&square, side, side)?, 86.0)?)
}

/// Whether what can be seen of a picture would be lost on white.
fn light(img: &image::RgbaImage) -> bool {
    let (mut seen, mut light) = (0u64, 0u64);
    for p in img.pixels().filter(|p| p[3] > 128) {
        seen += 1;
        light += u64::from(p.0[..3].iter().all(|c| *c > 215));
    }
    light * 3 > seen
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
        let g = generate(img.into(), tmp.path(), 7, &sizes).unwrap();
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
    fn logos_are_square_and_solid() {
        let tmp = tempfile::tempdir().unwrap();
        let logo = |img: DynamicImage| {
            let (mut png, dest) = (Vec::new(), tmp.path().join("a.webp"));
            img.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
                .unwrap();
            save_logo(&png, 600, &dest).unwrap();
            let img = image::open(dest).unwrap();
            assert!(!img.color().has_alpha());
            img.into_rgb8()
        };
        let near = |p: &image::Rgb<u8>, c: [u8; 3]| (0..3).all(|i| p[i].abs_diff(c[i]) < 12);
        let drawing = |c: [u8; 4]| {
            image::RgbaImage::from_fn(300, 100, |x, y| {
                image::Rgba(if (40..260).contains(&x) && (20..80).contains(&y) {
                    c
                } else {
                    [0; 4]
                })
            })
        };
        // White letters need a dark background, and the rest a white one.
        let white = logo(drawing([255; 4]).into());
        assert_eq!(white.dimensions(), (360, 360));
        assert!(
            near(white.get_pixel(5, 5), [24, 26, 32]) && near(white.get_pixel(180, 180), [255; 3])
        );
        let red = logo(drawing([200, 0, 0, 255]).into());
        assert!(near(red.get_pixel(5, 5), [255; 3]) && near(red.get_pixel(180, 180), [200, 0, 0]));
        // Round corners are filled with the same colour.
        let icon = image::RgbaImage::from_fn(100, 100, |x, y| {
            let corner = x.min(99 - x) + y.min(99 - y) < 12;
            image::Rgba(if corner { [0; 4] } else { [10, 90, 200, 255] })
        });
        let icon = logo(icon.into());
        assert!(icon.dimensions() == (100, 100) && near(icon.get_pixel(0, 0), [10, 90, 200]));
        // A wide logo on its own colour is completed, and a photo is cropped.
        let wide = image::RgbImage::from_pixel(200, 50, image::Rgb([250, 220, 20]));
        assert_eq!(logo(wide.into()).dimensions(), (200, 200));
        let photo =
            image::RgbImage::from_fn(2000, 1000, |x, _| image::Rgb([(x / 8) as u8, 60, 90]));
        assert_eq!(logo(photo.into()).dimensions(), (600, 600));
        assert!(save_logo(b"<svg/>", 600, &tmp.path().join("b.webp")).is_err());
    }

    #[test]
    fn small_alpha_and_grey_images() {
        let tmp = tempfile::tempdir().unwrap();
        for img in [
            DynamicImage::new_rgba8(20, 10),
            DynamicImage::new_luma8(1, 1),
            DynamicImage::new_rgb16(5000, 40),
        ] {
            generate(img.into(), tmp.path(), 1, &[Size::Small, Size::Medium]).unwrap();
        }
    }

    /// Turning after reducing gives the same picture as turning first.
    #[test]
    fn turns_are_applied() {
        let tmp = tempfile::tempdir().unwrap();
        // Red on the left and blue on the right.
        let img = DynamicImage::ImageRgb8(image::RgbImage::from_fn(1200, 800, |x, _| {
            image::Rgb(if x < 600 { [255, 0, 0] } else { [0, 0, 255] })
        }));
        for (orientation, degrees, size, red_on) in [
            (Orientation::NoTransforms, 0, (1200, 800), "left"),
            (Orientation::NoTransforms, 90, (800, 1200), "top"),
            (Orientation::Rotate90, 0, (800, 1200), "top"),
            (Orientation::Rotate90, 270, (1200, 800), "left"),
            (Orientation::Rotate270, 90, (1200, 800), "left"),
            (Orientation::Rotate90, 90, (1200, 800), "right"),
            (Orientation::FlipHorizontal, 0, (1200, 800), "right"),
            (Orientation::Rotate270, 0, (800, 1200), "bottom"),
        ] {
            let mut picture = Picture::from(img.clone()).rotated(degrees);
            picture.orientation = orientation;
            let g = generate(picture, tmp.path(), 1, &[Size::Medium]).unwrap();
            assert_eq!((g.width, g.height), size);
            let out = image::open(thumb_path(tmp.path(), 1, Size::Medium))
                .unwrap()
                .into_rgb8();
            let (w, h) = out.dimensions();
            assert_eq!(w > h, size.0 > size.1);
            let (x, y) = match red_on {
                "left" => (w / 8, h / 2),
                "right" => (w * 7 / 8, h / 2),
                "top" => (w / 2, h / 8),
                _ => (w / 2, h * 7 / 8),
            };
            let p = out.get_pixel(x, y);
            assert!(p[0] > 200 && p[2] < 60, "{orientation:?} {degrees}: {p:?}");
        }
    }
}
