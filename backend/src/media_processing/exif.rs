//! EXIF extraction.
use chrono::NaiveDateTime;
use exif::{In, Reader, Tag, Value};
use std::{fs::File, io::BufReader, path::Path};

#[derive(Debug, Default, Clone)]
pub struct Exif {
    pub taken_at: Option<NaiveDateTime>,
    pub camera_make: Option<String>,
    pub camera_model: Option<String>,
    pub lens: Option<String>,
    pub iso: Option<i32>,
    pub aperture: Option<f32>,
    pub exposure: Option<String>,
    pub focal_length: Option<f32>,
    pub latitude: Option<f64>,
    pub longitude: Option<f64>,
}

/// Missing or malformed EXIF is normal, so this never fails.
pub fn read(path: &Path) -> Exif {
    let Ok(file) = File::open(path) else {
        return Exif::default();
    };
    let Ok(data) = Reader::new().read_from_container(&mut BufReader::new(file)) else {
        return Exif::default();
    };
    let text = |tag| {
        let Value::Ascii(v) = &data.get_field(tag, In::PRIMARY)?.value else {
            return None;
        };
        let s = String::from_utf8_lossy(v.first()?);
        // PostgreSQL text can't hold NUL.
        let s = s.replace('\0', " ").trim().to_string();
        (!s.is_empty()).then_some(s)
    };
    let number = |tag| match &data.get_field(tag, In::PRIMARY)?.value {
        Value::Rational(v) => v.first().map(|r| r.to_f64()).filter(|f| f.is_finite()),
        v => v.get_uint(0).map(f64::from),
    };
    let gps = |tag, reference, negative: &str| {
        let Value::Rational(v) = &data.get_field(tag, In::PRIMARY)?.value else {
            return None;
        };
        let part = |i: usize| v.get(i).map_or(0.0, |r| r.to_f64());
        let deg = part(0) + part(1) / 60.0 + part(2) / 3600.0;
        let sign = if text(reference).as_deref() == Some(negative) {
            -1.0
        } else {
            1.0
        };
        deg.is_finite().then_some(deg * sign)
    };
    let latitude = gps(Tag::GPSLatitude, Tag::GPSLatitudeRef, "S").filter(|v| v.abs() <= 90.0);
    let longitude = gps(Tag::GPSLongitude, Tag::GPSLongitudeRef, "W").filter(|v| v.abs() <= 180.0);
    // Some cameras write 0,0 when there is no fix.
    let located = matches!((latitude, longitude), (Some(a), Some(b)) if a != 0.0 || b != 0.0);

    Exif {
        taken_at: [Tag::DateTimeOriginal, Tag::DateTimeDigitized, Tag::DateTime]
            .into_iter()
            .find_map(|t| parse_date(&text(t)?)),
        camera_make: text(Tag::Make),
        camera_model: text(Tag::Model),
        lens: text(Tag::LensModel),
        iso: number(Tag::PhotographicSensitivity).map(|v| v as i32),
        aperture: number(Tag::FNumber).map(|v| v as f32),
        exposure: number(Tag::ExposureTime).filter(|v| *v > 0.0).map(|v| {
            if v < 0.5 {
                format!("1/{}", (1.0 / v).round())
            } else {
                format!("{}", (v * 10.0).round() / 10.0)
            }
        }),
        focal_length: number(Tag::FocalLength).map(|v| v as f32),
        latitude: latitude.filter(|_| located),
        longitude: longitude.filter(|_| located),
    }
}

fn parse_date(s: &str) -> Option<NaiveDateTime> {
    let s = s.get(..19)?;
    [
        "%Y:%m:%d %H:%M:%S",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%dT%H:%M:%S",
    ]
    .iter()
    .find_map(|f| NaiveDateTime::parse_from_str(s, f).ok())
    .filter(|d| chrono::Datelike::year(d) >= 1826)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn dates() {
        let d = parse_date("2023:07:14 18:30:05").unwrap();
        assert_eq!(d.to_string(), "2023-07-14 18:30:05");
        assert!(parse_date("0000:00:00 00:00:00").is_none());
        assert!(parse_date("    ").is_none());
    }
}
