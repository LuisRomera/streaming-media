//! Finds capture dates in file names and writes them into files with exiftool.
use crate::os;
use anyhow::{anyhow, Context, Result};
use chrono::{NaiveDate, NaiveDateTime, NaiveTime};
use regex::Regex;
use std::{path::PathBuf, process::Stdio, sync::LazyLock};
use tokio::{io::AsyncWriteExt, process::Command};

static NAMED: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"(?:^|\D)((?:19|20)\d{2})([-_.]?)(\d{2})[-_.]?(\d{2})(?:\D{1,4}(\d{2})[-_.:h]?(\d{2})[-_.:m]?(\d{2})|\D|$)",
    )
    .ok()
});

/// Date (and time, if present) in names such as "IMG_20191005_121614.jpg",
/// "IMG-20190616-WA0149.jpg" or "2019-06-26 18.30.05.jpg".
pub fn from_name(name: &str) -> Option<(NaiveDate, Option<NaiveTime>)> {
    let regex = NAMED.as_ref()?;
    let mut at = 0;
    while let Some(c) = regex.captures_at(name, at) {
        let n = |i: usize| c.get(i)?.as_str().parse::<u32>().ok();
        let date = (|| NaiveDate::from_ymd_opt(n(1)? as i32, n(3)?, n(4)?))();
        if let Some(date) = date.filter(|d| *d <= chrono::Local::now().date_naive()) {
            let time = (|| NaiveTime::from_hms_opt(n(5)?, n(6)?, n(7)?))();
            return Some((date, time));
        }
        at = c.get(1)?.end();
    }
    None
}

/// Writes the capture date of each file. Returns one result per file, in order.
/// exiftool writes a copy and then replaces the file, so a failure leaves it untouched.
pub async fn write(files: &[(PathBuf, NaiveDateTime)]) -> Result<Vec<Result<(), String>>> {
    let mut args = String::new();
    for (i, (path, date)) in files.iter().enumerate() {
        let whole = path.is_absolute();
        let path = os::utf8(path).unwrap_or_default();
        // Arguments are separated by line breaks.
        if whole && !path.contains(['\n', '\r']) {
            let date = date.format("%Y:%m:%d %H:%M:%S");
            args.push_str(&format!(
                "-m\n-P\n-overwrite_original\n-charset\nfilename=utf8\n-api\nQuickTimeUTC=1\n-AllDates={date}\n"
            ));
            let ext = path.rsplit('.').next().unwrap_or_default().to_lowercase();
            if matches!(ext.as_str(), "mov" | "mp4" | "m4v" | "3gp") {
                args.push_str(&format!(
                    "-TrackCreateDate={date}\n-MediaCreateDate={date}\n"
                ));
            }
            args.push_str(&path);
            args.push('\n');
        }
        // -echo3 prints after the file was processed, separating the reports.
        args.push_str(&format!("-echo3\n{{ready{i}}}\n-execute\n"));
    }
    let mut child = Command::from(os::command("exiftool"))
        .args(["-@", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .context("exiftool is not installed on the server")?;
    let mut stdin = child
        .stdin
        .take()
        .ok_or_else(|| anyhow!("exiftool has no input"))?;
    let feed = async move {
        let _ = stdin.write_all(args.as_bytes()).await;
    };
    let ((), out) = tokio::join!(feed, child.wait_with_output());
    let out = out?;
    let stdout = String::from_utf8_lossy(&out.stdout);
    let stderr = String::from_utf8_lossy(&out.stderr);
    let mut rest = &*stdout;
    Ok(files
        .iter()
        .enumerate()
        .map(|(i, (path, _))| {
            let mark = format!("{{ready{i}}}");
            let (report, tail) = rest.split_once(&mark).unwrap_or(("", rest));
            rest = tail;
            if report.contains("1 image files updated") {
                return Ok(());
            }
            let path = os::text(path);
            Err(stderr
                .lines()
                .find_map(|l| l.strip_suffix(path.as_str()))
                .map(|l| l.trim_end_matches([' ', '-']).to_string())
                .unwrap_or_else(|| "The date can't be written to this file".into()))
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        let show = |n: &str| {
            from_name(n).map(|(d, t)| match t {
                Some(t) => format!("{d} {t}"),
                None => d.to_string(),
            })
        };
        for (name, want) in [
            ("IMG-20190616-WA0149.jpg", "2019-06-16"),
            ("IMG_20191005_121614.jpg", "2019-10-05 12:16:14"),
            ("MVIMG_20191005_121614(1).jpg", "2019-10-05 12:16:14"),
            ("2019-06-26 18.30.05.jpg", "2019-06-26 18:30:05"),
            ("Screenshot_2021-03-04-09-08-07.png", "2021-03-04 09:08:07"),
            (
                "WhatsApp Image 2020-02-03 at 10.11.12.jpeg",
                "2020-02-03 10:11:12",
            ),
            ("foto 1998_07_01.jpg", "1998-07-01"),
        ] {
            assert_eq!(show(name).as_deref(), Some(want), "{name}");
        }
        for name in [
            "IMG_4316_166.WEBP",
            "8-1965-80004.jpg",
            "20201345.jpg",
            "120190616.jpg",
            "20990101.jpg",
            "201906161.jpg",
            "",
        ] {
            assert_eq!(show(name), None, "{name}");
        }
    }
}
