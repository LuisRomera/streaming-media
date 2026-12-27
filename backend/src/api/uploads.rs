//! Where uploaded files go. The files themselves are sent to `/fs/uploads`; this proposes the
//! folder and the name that the scanner understands, from the name they had and what the user says.
use super::JsonResult;
use crate::{
    error::{ApiResult, AppError},
    file_manager::{file_kind, validate_name},
    scanner::{parser, MediaKind},
    state::AppState,
};
use axum::{extract::State, Json};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::LazyLock,
};

/// The folders of every library, with whether something can be added to them.
pub async fn places(State(app): State<AppState>) -> JsonResult {
    let folders: Vec<(i64, String, String, String)> = sqlx::query_as(
        "SELECT l.id, l.name, l.kind, f.path FROM libraries l JOIN library_folders f ON f.library_id = l.id
         ORDER BY l.name, l.id, f.path",
    )
    .fetch_all(&app.db)
    .await?;
    let out: Vec<Value> = tokio::task::spawn_blocking(move || {
        folders
            .into_iter()
            .map(|(id, library, kind, folder)| {
                let dir = app.roots.existing_dir(&folder).ok();
                json!({
                    "library_id": id, "library": library, "kind": kind,
                    "name": Path::new(&folder).file_name().unwrap_or_default().to_string_lossy(),
                    "writable": dir.as_deref().is_some_and(super::files::can_write),
                    "free": dir.as_deref().and_then(super::files::space).map(|s| s.0),
                    "folder": folder,
                })
            })
            .collect()
    })
    .await?;
    Ok(Json(json!(out)))
}

#[derive(Deserialize)]
pub struct Request {
    library_id: i64,
    folder: String,
    /// Folder inside of it, for photos and music.
    #[serde(default)]
    sub: String,
    files: Vec<Sent>,
}

#[derive(Deserialize)]
struct Sent {
    /// With its folders, if a whole one was chosen.
    name: String,
    #[serde(default)]
    size: u64,
    /// What the user wrote. Without it, what the name says.
    details: Option<Details>,
}

#[derive(Debug, Clone, Default, PartialEq, Deserialize, Serialize)]
struct Details {
    title: String,
    year: Option<i32>,
    season: Option<i32>,
    /// "3", or "3-4" for a file with several.
    episode: Option<String>,
}

#[derive(Debug, Default, Serialize)]
struct Planned {
    name: String,
    media: &'static str,
    /// Below the folder. `None` if it can't be uploaded, and `error` says why.
    path: Option<String>,
    #[serde(flatten)]
    details: Details,
    /// It is an episode, and needs its numbers.
    episodic: bool,
    /// Subtitles of another file of the list: they go wherever it goes.
    follows: Option<usize>,
    /// The same file is already there.
    exists: bool,
    error: Option<String>,
    note: Option<String>,
}

/// A video that the library already has.
#[derive(Debug, Clone, sqlx::FromRow)]
struct Known {
    match_key: String,
    title: String,
    year: i32,
    season: Option<i32>,
    number: Option<i32>,
    path: String,
}

impl Known {
    fn is(&self, d: &Details) -> bool {
        let key = parser::match_key(&d.title);
        let name = self.match_key.rsplit_once('|').map_or("", |k| k.0);
        (key == name || key == parser::match_key(&self.title))
            && d.year.is_none_or(|y| self.year == 0 || y == self.year)
    }
}

/// Says where each file would go. Nothing is written.
pub async fn plan(State(app): State<AppState>, Json(b): Json<Request>) -> JsonResult {
    if b.files.len() > 5000 {
        return Err(AppError::bad("Too many files at once"));
    }
    let kind: String = sqlx::query_scalar(
        "SELECT l.kind FROM libraries l JOIN library_folders f ON f.library_id = l.id WHERE l.id = $1 AND f.path = $2",
    )
    .bind(b.library_id)
    .bind(&b.folder)
    .fetch_optional(&app.db)
    .await?
    .ok_or_else(|| AppError::bad("That folder isn't in the library"))?;
    let known: Vec<Known> = if matches!(kind.as_str(), "photos" | "music") {
        Vec::new()
    } else {
        sqlx::query_as(
            "SELECT t.match_key, t.title, t.year, e.season, e.number, f.path
             FROM titles t JOIN title_files x ON x.title_id = t.id JOIN files f ON f.id = x.file_id
             LEFT JOIN episodes e ON e.id = x.episode_id WHERE t.library_id = $1 ORDER BY f.id",
        )
        .bind(b.library_id)
        .fetch_all(&app.db)
        .await?
    };
    let files = tokio::task::spawn_blocking(move || -> ApiResult<Vec<Planned>> {
        let root = app.roots.existing_dir(&b.folder)?;
        let sub = folders(&b.sub)?;
        Ok(match kind.as_str() {
            "photos" | "music" => loose(&root, &sub, &kind, &b.files),
            _ => videos(&root, &kind, &b.files, &known),
        })
    })
    .await??;
    Ok(Json(json!({ "files": files })))
}

/// "2026/Summer", without anything odd in it.
fn folders(raw: &str) -> ApiResult<PathBuf> {
    let mut out = PathBuf::new();
    for part in raw.split('/').map(str::trim).filter(|p| !p.is_empty()) {
        validate_name(part)?;
        if part.starts_with(['.', '@', '#']) {
            return Err(AppError::bad(format!("“{part}” would be a hidden folder")));
        }
        out.push(part);
    }
    Ok(out)
}

/// Photos and music keep their names. Another file with the same name isn't touched.
fn loose(root: &Path, sub: &Path, kind: &str, files: &[Sent]) -> Vec<Planned> {
    let mut taken = HashSet::new();
    files
        .iter()
        .map(|f| {
            let media = MediaKind::of(Path::new(&f.name));
            let mut out = Planned {
                name: f.name.clone(),
                media: file_kind(Path::new(&f.name)),
                ..Default::default()
            };
            let fits = match media {
                Some(MediaKind::Audio) => kind == "music",
                Some(_) => kind == "photos",
                None => false,
            };
            if !fits {
                out.error = Some(
                    if kind == "music" {
                        "It isn't music"
                    } else {
                        "It isn't a photo or video"
                    }
                    .into(),
                );
                return out;
            }
            let wanted = match folders(&f.name) {
                Ok(p) => sub.join(p),
                Err(_) => {
                    out.error = Some("Its name or folder isn't allowed".into());
                    return out;
                }
            };
            let stem = wanted
                .file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let ext = wanted
                .extension()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let mut path = wanted.clone();
            for n in 2.. {
                let there = std::fs::symlink_metadata(root.join(&path)).ok();
                if there
                    .as_ref()
                    .is_some_and(|m| m.is_file() && m.len() == f.size)
                {
                    out.exists = true;
                    break;
                }
                if there.is_none() && taken.insert(path.clone()) {
                    break;
                }
                path = wanted.with_file_name(format!("{stem} ({n}).{ext}"));
            }
            out.path = Some(path.to_string_lossy().into_owned());
            out
        })
        .collect()
}

/// Language and other marks at the end of the name of some subtitles: "Film.es.forced".
static MARKS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)(?:[._ ](?:[a-z]{2,3}(?:-[a-z]{2,4})?|forced|sdh|cc|default))+$")
        .expect("valid static regex")
});
static DISC: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\bcd[ ._-]?([1-4])\b").expect("valid static regex"));

/// Films get a folder each, and episodes the one of their show and season.
fn videos(root: &Path, kind: &str, files: &[Sent], known: &[Known]) -> Vec<Planned> {
    let stem = |f: &Sent| {
        Path::new(&f.name)
            .with_extension("")
            .to_string_lossy()
            .into_owned()
    };
    let is_subtitle = |f: &Sent| {
        let ext = Path::new(&f.name)
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .to_lowercase();
        matches!(ext.as_str(), "srt" | "vtt" | "ass" | "ssa")
    };
    let is_video = |f: &Sent| matches!(MediaKind::of(Path::new(&f.name)), Some(MediaKind::Video));
    let own: HashMap<String, usize> = files
        .iter()
        .enumerate()
        .filter(|(_, f)| is_video(f))
        .map(|(i, f)| (stem(f), i))
        .collect();

    let mut taken = HashSet::new();
    let mut out: Vec<Planned> = Vec::new();
    for f in files {
        let mut p = Planned {
            name: f.name.clone(),
            media: file_kind(Path::new(&f.name)),
            ..Default::default()
        };
        if !is_video(f) && !is_subtitle(f) {
            p.error = Some("It isn't a video".into());
            out.push(p);
            continue;
        }
        let full = stem(f);
        let marks = if is_subtitle(f) {
            MARKS.find(&full).map_or("", |m| m.as_str())
        } else {
            ""
        };
        let base = &full[..full.len() - marks.len()];
        if is_subtitle(f) {
            p.follows = own.get(&full).or_else(|| own.get(base)).copied();
        }
        let named = root.join(base).with_file_name(format!(
            "{}.mkv",
            Path::new(base)
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
        ));
        let read = parser::parse_video(root, &named, kind == "shows");
        p.details = f.details.clone().unwrap_or_else(|| Details {
            title: read.title.clone(),
            year: read.year,
            season: read
                .season
                .filter(|_| kind != "movies" && !read.episodes.is_empty()),
            episode: Some(join(&read.episodes)).filter(|e| kind != "movies" && !e.is_empty()),
        });
        p.details.title = p.details.title.trim().to_string();
        p.details.episode = p
            .details
            .episode
            .take()
            .map(|e| e.trim().to_string())
            .filter(|e| !e.is_empty());
        p.episodic = kind == "shows"
            || (kind == "documentaries"
                && (p.details.season.is_some() || p.details.episode.is_some()));
        // Worked out below, when it is known where the video goes.
        if p.follows.is_none() {
            match place(root, &p, &read, known, is_subtitle(f)) {
                Ok((path, note)) => {
                    let ext = Path::new(&f.name)
                        .extension()
                        .unwrap_or_default()
                        .to_string_lossy()
                        .to_lowercase();
                    p.path = Some(format!("{path}{}.{ext}", marks.replace([' ', '_'], ".")));
                    p.note = note;
                }
                Err(e) => p.error = Some(e.into()),
            }
        }
        out.push(p);
    }
    for i in 0..out.len() {
        let Some(video) = out[i].follows else {
            continue;
        };
        let full = stem(&files[i]);
        let marks = MARKS.find(&full).map_or("", |m| m.as_str());
        let marks = if own.contains_key(&full) { "" } else { marks };
        let ext = Path::new(&files[i].name)
            .extension()
            .unwrap_or_default()
            .to_string_lossy()
            .to_lowercase();
        let path = out[video].path.as_ref().map(|v| {
            let v = v.rsplit_once('.').map_or(v.as_str(), |v| v.0);
            format!("{v}{}.{ext}", marks.replace([' ', '_'], "."))
        });
        let (details, episodic) = (out[video].details.clone(), out[video].episodic);
        out[i] = Planned {
            error: path.is_none().then(|| "Its video can't be uploaded".into()),
            path,
            details,
            episodic,
            name: std::mem::take(&mut out[i].name),
            media: out[i].media,
            follows: Some(video),
            ..Default::default()
        };
    }
    for (p, f) in out.iter_mut().zip(files) {
        let Some(path) = &p.path else { continue };
        if !taken.insert(path.to_lowercase()) {
            p.path = None;
            p.error = Some("Another file of the list would have the same name".into());
        } else if let Ok(m) = std::fs::symlink_metadata(root.join(path)) {
            if m.len() == f.size {
                p.exists = true;
            } else {
                p.error = Some(format!("Another version is already there: “{path}”"));
                p.path = None;
            }
        }
    }
    out
}

/// The path without its extension, and something the user may want to know.
fn place(
    root: &Path,
    p: &Planned,
    read: &parser::Parsed,
    known: &[Known],
    subtitle: bool,
) -> Result<(String, Option<String>), &'static str> {
    let d = &p.details;
    let title = safe(&d.title);
    if title.is_empty() {
        return Err("Write its title");
    }
    if d.year.is_some_and(|y| !(1870..=2200).contains(&y)) {
        return Err("That year isn't right");
    }
    let inside = |k: &Known| {
        Path::new(&k.path)
            .strip_prefix(root)
            .ok()
            .map(Path::to_path_buf)
    };
    let text = |p: &Path| p.to_string_lossy().into_owned();
    let mut folder = title.clone();
    if let Some(y) = d.year {
        folder += &format!(" ({y})");
    }
    if let Some(id) = read
        .tmdb_id
        .filter(|_| parser::match_key(&read.title) == parser::match_key(&d.title))
    {
        folder += &format!(" {{tmdb-{id}}}");
    }
    let same: Vec<&Known> = known
        .iter()
        .filter(|k| k.season.is_some() == p.episodic && k.is(d))
        .collect();
    if !p.episodic {
        // Subtitles only work next to the video, with its name.
        if let Some(video) = same.iter().find_map(|k| inside(k)) {
            if subtitle {
                return Ok((text(&video.with_extension("")), None));
            }
        }
        let mut name = folder.clone();
        if let Some(q) = &read.quality {
            name += &format!(" - {q}");
        }
        if let Some(c) = DISC.captures(&p.name) {
            name += &format!(" - cd{}", &c[1]);
        }
        let note = same
            .first()
            .map(|k| format!("You already have it: {}", base_name(&k.path)));
        return Ok((format!("{folder}/{name}"), note));
    }
    let (Some(season), Some(numbers)) = (d.season, d.episode.as_deref()) else {
        return Err("Write its season and episode");
    };
    let numbers = episodes(numbers).ok_or("Write the episode as 3, or 3-4 if it has two")?;
    if !(0..=9999).contains(&season) {
        return Err("That season isn't right");
    }
    let there = same
        .iter()
        .find(|k| k.season == Some(season) && k.number == numbers.first().copied());
    if let Some(video) = there.and_then(|k| inside(k)).filter(|_| subtitle) {
        return Ok((text(&video.with_extension("")), None));
    }
    // The folder that the show already has, whatever its name.
    let show = same
        .iter()
        .filter_map(|k| inside(k))
        .find_map(|f| {
            let first = f.components().next()?.as_os_str().to_str()?.to_string();
            (f.components().count() > 1 && parser::season_dir(&first).is_none()).then_some(first)
        })
        .unwrap_or(folder);
    let dir = same
        .iter()
        .filter(|k| k.season == Some(season))
        .filter_map(|k| Some(inside(k)?.parent()?.to_path_buf()))
        .find(|dir| {
            dir.starts_with(&show)
                && (dir == Path::new(&show)
                    || dir
                        .file_name()
                        .and_then(|n| n.to_str())
                        .and_then(parser::season_dir)
                        == Some(season))
        })
        .map(|dir| text(&dir))
        .unwrap_or_else(|| {
            if season == 0 {
                format!("{show}/Specials")
            } else {
                format!("{show}/Season {season:02}")
            }
        });
    let run = numbers.len() > 1 && numbers.windows(2).all(|w| w[1] == w[0] + 1);
    let mut name = format!("{title} - S{season:02}E{:02}", numbers[0]);
    if run {
        name += &format!("-E{:02}", numbers[numbers.len() - 1]);
    } else {
        numbers[1..]
            .iter()
            .for_each(|n| name += &format!("E{n:02}"));
    }
    if let Some(t) = read
        .episode_title
        .as_deref()
        .filter(|_| read.episodes == numbers)
    {
        let t = safe(t);
        if !t.is_empty() {
            name += &format!(" - {t}");
        }
    }
    let note = there.map(|k| format!("You already have it: {}", base_name(&k.path)));
    Ok((format!("{dir}/{name}"), note))
}

fn base_name(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

/// "3" or "3-4", as the user writes them.
fn join(numbers: &[i32]) -> String {
    match numbers {
        [first, .., last] if last - first == numbers.len() as i32 - 1 => format!("{first}-{last}"),
        _ => numbers
            .iter()
            .map(i32::to_string)
            .collect::<Vec<_>>()
            .join(","),
    }
}

fn episodes(text: &str) -> Option<Vec<i32>> {
    let mut out: Vec<i32> = Vec::new();
    for part in text.split([',', ' ']).filter(|p| !p.is_empty()) {
        let (a, b) = part.split_once('-').unwrap_or((part, part));
        let (a, b): (i32, i32) = (a.trim().parse().ok()?, b.trim().parse().ok()?);
        if !(0..=9999).contains(&a) || b < a || b - a > 30 {
            return None;
        }
        out.extend((a..=b).filter(|n| !out.contains(n)).collect::<Vec<_>>());
    }
    out.sort_unstable();
    (!out.is_empty()).then_some(out)
}

/// A name that any disk accepts, Windows ones included.
fn safe(name: &str) -> String {
    let mut out = String::new();
    for c in name.replace(": ", " - ").chars() {
        out.push(match c {
            '/' | '\\' | ':' | '|' => '-',
            '*' | '?' | '"' | '<' | '>' => ' ',
            c if c.is_control() => ' ',
            c => c,
        });
    }
    let mut out = out.split_whitespace().collect::<Vec<_>>().join(" ");
    // Room for the year, the numbers and the extension in the 255 bytes of a name.
    while out.len() > 110 {
        out.pop();
    }
    out.trim_start_matches(['.', '@', '#', ' '])
        .trim_end_matches(' ')
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sent(name: &str) -> Sent {
        Sent {
            name: name.into(),
            size: 1,
            details: None,
        }
    }
    fn paths(kind: &str, names: &[&str], known: &[Known]) -> Vec<String> {
        let files: Vec<Sent> = names.iter().map(|n| sent(n)).collect();
        videos(Path::new("/nowhere"), kind, &files, known)
            .into_iter()
            .map(|p| {
                p.path
                    .or(p.error.map(|e| format!("! {e}")))
                    .unwrap_or_default()
            })
            .collect()
    }

    #[test]
    fn names_are_put_in_order() {
        assert_eq!(
            paths(
                "movies",
                &[
                    "Dune.Part.Two.2024.2160p.WEB-DL.x265.mkv",
                    "Dune.Part.Two.2024.2160p.WEB-DL.x265.es.forced.srt",
                    "aurora.mp4",
                    "Old Film (1950) CD1.avi",
                    "Old Film (1950) CD2.avi",
                    "aurora.mkv",
                    "AURORA.mp4",
                    "notes.txt",
                ],
                &[]
            ),
            [
                "Dune Part Two (2024)/Dune Part Two (2024) - 4K.mkv",
                "Dune Part Two (2024)/Dune Part Two (2024) - 4K.es.forced.srt",
                "aurora/aurora.mp4",
                "Old Film (1950)/Old Film (1950) - cd1.avi",
                "Old Film (1950)/Old Film (1950) - cd2.avi",
                "aurora/aurora.mkv",
                "! Another file of the list would have the same name",
                "! It isn't a video",
            ]
        );
        assert_eq!(
            paths(
                "shows",
                &[
                    "The.Show.S02E03.The.Name.720p.mkv",
                    "The.Show.S02E04-E05.mkv",
                    "The Show/Season 1/07.mkv",
                    "The Show/Season 1/07.en.srt",
                    "random clip.mkv"
                ],
                &[]
            ),
            [
                "The Show/Season 02/The Show - S02E03 - The Name.mkv",
                "The Show/Season 02/The Show - S02E04-E05.mkv",
                "The Show/Season 01/The Show - S01E07.mkv",
                "The Show/Season 01/The Show - S01E07.en.srt",
                "! Write its season and episode",
            ]
        );
    }

    #[test]
    fn the_folders_of_a_show_are_kept() {
        let known = |season, number, path: &str| Known {
            match_key: "the show|2010".into(),
            title: "The Show".into(),
            year: 2010,
            season: Some(season),
            number: Some(number),
            path: format!("/nowhere/{path}"),
        };
        let have = [
            known(1, 1, "El show/Temporada 1/1x01.mkv"),
            known(2, 1, "El show/2x01 pack/2x01.mkv"),
        ];
        assert_eq!(
            paths(
                "shows",
                &[
                    "the.show.s01e02.mkv",
                    "the.show.s02e02.mkv",
                    "the.show.s01e01.es.srt"
                ],
                &have
            ),
            [
                "El show/Temporada 1/the show - S01E02.mkv",
                "El show/Season 02/the show - S02E02.mkv",
                "El show/Temporada 1/1x01.es.srt",
            ]
        );
    }

    /// The scanner has to read in the new name just what the user wrote.
    #[test]
    fn the_scanner_understands_them() {
        let root = Path::new("/nowhere");
        for (title, year) in [
            ("1917", Some(2019)),
            ("Dune: Part Two", Some(2024)),
            ("Blade Runner 2049", Some(2017)),
            ("S.W.A.T.", Some(2003)),
            ("Mr. Robot", None),
            ("9-1-1", Some(2018)),
            ("24", None),
            ("¿Qué fue de…?", Some(1999)),
            ("AC/DC: Live", None),
        ] {
            for (kind, season, episode) in [
                ("movies", None, None),
                ("shows", Some(2), Some("3-4")),
                ("shows", Some(0), Some("5")),
            ] {
                let details = Details {
                    title: title.into(),
                    year,
                    season,
                    episode: episode.map(Into::into),
                };
                let file = Sent {
                    name: "x.mkv".into(),
                    size: 1,
                    details: Some(details),
                };
                let p = videos(root, kind, &[file], &[]).remove(0);
                let path = p.path.unwrap_or_else(|| panic!("{title}: {:?}", p.error));
                let read = parser::parse_video(root, &root.join(&path), kind == "shows");
                assert_eq!(
                    parser::match_key(&read.title),
                    parser::match_key(title),
                    "{path}"
                );
                assert_eq!((read.year, read.season), (year, season), "{path}");
                assert_eq!(
                    read.episodes,
                    episode.and_then(episodes).unwrap_or_default(),
                    "{path}"
                );
            }
        }
        assert_eq!(episodes("3, 5"), Some(vec![3, 5]));
        assert_eq!(
            (
                episodes("x"),
                episodes("9-2"),
                join(&[3, 5]),
                join(&[3, 4, 5])
            ),
            (None, None, "3,5".into(), "3-5".into())
        );
    }
}
