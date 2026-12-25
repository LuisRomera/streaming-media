//! Turns file and folder names into titles, years, seasons and episodes.
use chrono::Datelike;
use regex::Regex;
use std::{path::Path, sync::LazyLock};
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Parsed {
    pub title: String,
    pub year: Option<i32>,
    pub season: Option<i32>,
    pub episodes: Vec<i32>,
    pub episode_title: Option<String>,
    pub quality: Option<String>,
    pub tmdb_id: Option<i64>,
}

fn re(s: &str) -> Regex {
    // Only called with the literal patterns below, all exercised by the unit tests.
    Regex::new(s).expect("valid static regex")
}

static SXXEYY: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)\bS(\d{1,4})[ ._-]*E(\d{1,4})((?:-?E\d{1,4}|-\d{1,3})*)\b"));
static NXNN: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)\b(\d{1,2})x(\d{2,4})((?:-(?:\d{1,2}x)?\d{2,3})*)\b"));
/// "Cap.503", "Cap.1901", "Cap.101-102": season and two-digit episode in one number.
static CAP_CODE: LazyLock<Regex> = LazyLock::new(|| {
    re(r"(?i)\bcap(?:[ií]tulo)?[ ._]*(\d{1,2})(\d{2})(?:[-_](?:\d{1,2})?(\d{2}))?\b")
});
/// The same code anywhere in a name; only trusted when it agrees with the season folder.
static BARE_CODE: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)(\d{1,2})(?:x\.?)?(\d{2})(?:\D|$)"));
static LEAD_CODE: LazyLock<Regex> = LazyLock::new(|| re(r"^(\d)(\d{2})(?:[ ._-]+|$)"));
static EP_MID: LazyLock<Regex> = LazyLock::new(|| re(r"[ .](\d{1,3})[ ]?-[ ]"));
static LONG_SE: LazyLock<Regex> = LazyLock::new(|| {
    re(
        r"(?i)\b(?:season|temporada|saison|staffel)[ ._-]*(\d{1,2})[ ._,-]*(?:episode|episodio|ep|cap[ií]tulo|folge)[ ._-]*(\d{1,4})\b",
    )
});
static EP_ONLY: LazyLock<Regex> = LazyLock::new(|| {
    re(r"(?i)\b(?:episode|episodio|ep|e|cap[ií]tulo|cap|part|parte)[ ._-]*(\d{1,4})\b")
});
static EP_DASH: LazyLock<Regex> =
    LazyLock::new(|| re(r"[ _]-[ _](\d{1,3})(?:v\d)?(?:[ _.\[(-]|$)"));
static EP_LEAD: LazyLock<Regex> = LazyLock::new(|| re(r"^(\d{1,3})(?:[ ._-]+|$)"));
static SEASON_DIR: LazyLock<Regex> = LazyLock::new(|| {
    re(
        r"(?i)^(?:.*[ ._-])?(?:season|temporada|saison|staffel|series|s)[ ._-]*(\d{1,4})(?:[ ._-].*)?$",
    )
});
static SEASON_DIR_REVERSED: LazyLock<Regex> = LazyLock::new(|| {
    re(
        r"(?i)^(?:.*[ ._-])?(\d{1,2})(?:[ªº]|st|nd|rd|th)?[ ._-]*(?:season|temporada|saison|staffel)$",
    )
});
static SPECIALS_DIR: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)^(specials?|especiales)$"));
static YEAR: LazyLock<Regex> = LazyLock::new(|| re(r"\b(19\d{2}|20\d{2})\b"));
static PAREN_YEAR: LazyLock<Regex> = LazyLock::new(|| re(r"[(\[](19\d{2}|20\d{2})[)\]]"));
static QUALITY: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)\b(2160p|4k|uhd|1440p|1080[pi]|720p|576p|480p)\b"));
static JUNK: LazyLock<Regex> = LazyLock::new(|| {
    re(
        r"(?i)\b(2160p|4k|uhd|1440p|1080[pi]|720p|576p|480p|blu-?ray|b[dr]-?rip|web-?dl|web-?rip|hdtv|hd-?rip|dvd-?rip|dvdscr|remux|[xh][ .]?26[45]|hevc|xvid|divx|hdr10?|10bit|dts|ac3|ddp?5[ .]1|repack|remastered|unrated|director'?s[ ._]cut|extended[ ._](?:cut|edition)|cd[ ._-]?[1-4])\b",
    )
});
static TMDB_TAG: LazyLock<Regex> = LazyLock::new(|| re(r"(?i)[{\[(]tmdb(?:id)?[-=](\d+)[}\])]"));
static ID_TAG: LazyLock<Regex> =
    LazyLock::new(|| re(r"(?i)[{\[(](?:tmdb|tvdb|imdb|edition)(?:id)?[-=][^}\])]*[}\])]"));
static LEAD_GROUP: LazyLock<Regex> = LazyLock::new(|| re(r"^\s*\[[^\]]*\]\s*"));

fn clean(s: &str) -> String {
    // "Mr. Robot" keeps its dot, "Mr.Robot.S01" does not.
    let dotted = !s.trim().contains(' ');
    let s: String = s
        .chars()
        .map(|c| match c {
            '_' => ' ',
            '.' if dotted => ' ',
            c => c,
        })
        .collect();
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .trim_matches(|c: char| " -([{,:".contains(c))
        .to_string()
}

/// Release groups append tags and site names in brackets.
fn episode_title(s: &str) -> String {
    clean(s.split(['[', ']']).next().unwrap_or_default())
}

fn find_year(s: &str) -> Option<(usize, i32)> {
    let max = chrono::Utc::now().year() + 1;
    let pick = |r: &Regex| {
        r.captures_iter(s)
            .filter_map(|c| {
                let year: i32 = c[1].parse().ok()?;
                // A number at the very start is part of the title ("2012", "1917").
                (c.get(0)?.start() > 0 && (1900..=max).contains(&year))
                    .then_some((c.get(0)?.start(), year))
            })
            .last()
    };
    pick(&PAREN_YEAR).or_else(|| pick(&YEAR))
}

fn quality(s: &str) -> Option<String> {
    QUALITY
        .find(s)
        .map(|m| match m.as_str().to_lowercase().as_str() {
            "4k" | "uhd" | "2160p" => "4K".to_string(),
            q => q.to_string(),
        })
}

/// Parses one name (file stem or directory name).
pub fn parse_name(raw: &str) -> Parsed {
    let tmdb_id = TMDB_TAG.captures(raw).and_then(|c| c[1].parse().ok());
    let name = ID_TAG.replace_all(raw, " ");
    let name = LEAD_GROUP.replace(&name, "");
    // Underscores count as letters in regular expressions, hiding word boundaries.
    let name = name.replace('_', " ");
    let name = name.as_str();
    let mut out = Parsed {
        tmdb_id,
        quality: quality(name),
        ..Default::default()
    };

    let mut marker = None;
    if let Some(c) = SXXEYY.captures(name) {
        out.season = c[1].parse().ok();
        out.episodes = expand_episodes(&c[2], &c[3]);
        marker = c.get(0);
    } else if let Some(c) = LONG_SE.captures(name) {
        out.season = c[1].parse().ok();
        out.episodes = c[2].parse().into_iter().collect();
        marker = c.get(0);
    } else if let Some(c) = NXNN.captures(name) {
        out.season = c[1].parse().ok();
        // "1x01-1x02" is the same as "1x01-02".
        let rest: String = c[3]
            .split('-')
            .skip(1)
            .map(|p| format!("-{}", p.rsplit(['x', 'X']).next().unwrap_or(p)))
            .collect();
        out.episodes = expand_episodes(&c[2], &rest);
        marker = c.get(0);
    } else if let Some(c) = CAP_CODE.captures(name) {
        out.season = c[1].parse().ok();
        let rest = c
            .get(3)
            .map_or(String::new(), |m| format!("-{}", m.as_str()));
        out.episodes = expand_episodes(&c[2], &rest);
        marker = c.get(0);
    }

    let head = marker.map_or(name, |m| &name[..m.start()]);
    let year = find_year(head);
    let junk = JUNK.find_iter(head).map(|m| m.start()).find(|&p| p > 0);
    let cut = [year.map(|y| y.0), junk]
        .into_iter()
        .flatten()
        .min()
        .unwrap_or(head.len());
    out.year = year.map(|y| y.1);
    out.title = clean(&head[..cut]);

    if let Some(m) = marker {
        let tail = &name[m.end()..];
        let end = JUNK.find(tail).map_or(tail.len(), |j| j.start());
        let t = episode_title(&tail[..end]);
        out.episode_title = (!t.is_empty()).then_some(t);
    }
    out
}

fn expand_episodes(first: &str, rest: &str) -> Vec<i32> {
    let mut eps: Vec<i32> = first.parse().into_iter().collect();
    let mut dash = false;
    let mut digits = String::new();
    for c in rest.chars().chain(std::iter::once('E')) {
        if c.is_ascii_digit() {
            digits.push(c);
            continue;
        }
        if let Ok(n) = digits.parse::<i32>() {
            let last = eps.last().copied().unwrap_or(n);
            if dash && n > last && n - last <= 30 {
                eps.extend(last + 1..=n);
            } else if !eps.contains(&n) {
                eps.push(n);
            }
            dash = false;
        }
        digits.clear();
        if c == '-' {
            dash = true;
        }
    }
    eps
}

/// Season number if the directory is a season folder ("Season 02", "Specials").
pub fn season_dir(name: &str) -> Option<i32> {
    if SPECIALS_DIR.is_match(name) {
        return Some(0);
    }
    SEASON_DIR
        .captures(name)
        .or_else(|| SEASON_DIR_REVERSED.captures(name))?[1]
        .parse()
        .ok()
}

/// Parses `path`, using parent folders below `root` for missing information.
/// `episodic` forces interpretation as a TV episode.
pub fn parse_video(root: &Path, path: &Path, episodic: bool) -> Parsed {
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    // Directories between root and the file, nearest first.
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

    let mut file = parse_name(&stem);
    let dir_season = dirs.first().and_then(|d| season_dir(d));

    if episodic || !file.episodes.is_empty() || dir_season.is_some() {
        if file.episodes.is_empty() {
            let bare = stem.replace('_', " ");
            let bare = LEAD_GROUP.replace(&bare, "");
            let bare = JUNK.find(&bare).map_or(&*bare, |m| &bare[..m.start()]);
            let code = |r: &Regex, season: Option<i32>| {
                r.captures_iter(bare).find(|c| {
                    let s = c[1].parse::<i32>().ok();
                    s.is_some_and(|s| s > 0 && season.is_none_or(|x| x == s)) && &c[2] != "00"
                })
            };
            let coded = match dir_season {
                Some(s) => code(&BARE_CODE, Some(s)),
                None => code(&LEAD_CODE, None),
            };
            let found = coded.map(|c| (c, 2)).or_else(|| {
                [&*EP_ONLY, &*EP_DASH, &*EP_LEAD, &*EP_MID]
                    .iter()
                    .find_map(|r| r.captures(bare))
                    .map(|c| (c, 1))
            });
            if let Some((c, group)) = found {
                file.episodes = c[group].parse().into_iter().collect();
                if let Some(m) = c.get(0) {
                    if m.start() > 0 {
                        file.title = clean(&bare[..m.start()]);
                    }
                    let t = episode_title(&bare[m.end()..]);
                    file.episode_title = (!t.is_empty()).then_some(t);
                }
                file.season = if group == 2 {
                    c[1].parse().ok()
                } else {
                    dir_season.or(Some(1))
                };
            } else {
                file.season = Some(0);
                file.episode_title = Some(clean(&stem));
            }
        }
        // The show's own folder is more reliable than the file name.
        if let Some(dir) = dirs.iter().find(|d| season_dir(d).is_none()) {
            let d = parse_name(dir);
            if !d.title.is_empty() {
                file.title = d.title;
                file.year = d.year.or(file.year);
                file.tmdb_id = d.tmdb_id.or(file.tmdb_id);
            }
        }
    } else if let Some(d) = dirs.first().map(|d| parse_name(d)) {
        if d.tmdb_id.is_some() {
            file.tmdb_id = d.tmdb_id;
        }
        if file.year.is_none() && d.year.is_some() && !d.title.is_empty() {
            file.title = d.title;
            file.year = d.year;
        }
        file.quality = file.quality.or(d.quality);
    }
    if file.title.is_empty() {
        file.title = stem;
    }
    file
}

/// Case-, accent- and punctuation-insensitive key used to group items.
pub fn match_key(s: &str) -> String {
    let key = s
        .nfd()
        .filter(|c| !is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    if key.is_empty() {
        s.trim().to_string()
    } else {
        key
    }
}

/// Like [`match_key`] but ignoring a leading article, for alphabetical listings.
pub fn sort_key(s: &str) -> String {
    let key = match_key(s);
    for article in ["the ", "a ", "an ", "el ", "la ", "los ", "las "] {
        if let Some(rest) = key.strip_prefix(article) {
            return rest.to_string();
        }
    }
    key
}

#[cfg(test)]
mod tests {
    use super::*;

    fn movie(path: &str) -> (String, Option<i32>) {
        let p = parse_video(Path::new("/m"), Path::new(path), false);
        assert!(p.episodes.is_empty(), "{path} parsed as episode");
        (p.title, p.year)
    }
    fn ep(path: &str) -> (String, Option<i32>, Vec<i32>) {
        let p = parse_video(Path::new("/tv"), Path::new(path), true);
        (p.title, p.season, p.episodes)
    }
    fn s(x: &str) -> String {
        x.to_string()
    }

    #[test]
    fn movies() {
        for (path, title, year) in [
            (
                "/m/The.Matrix.1999.1080p.BluRay.x264-GRP.mkv",
                "The Matrix",
                Some(1999),
            ),
            ("/m/Inception (2010).mp4", "Inception", Some(2010)),
            (
                "/m/Blade Runner 2049 (2017) [2160p].mkv",
                "Blade Runner 2049",
                Some(2017),
            ),
            ("/m/Blade.Runner.2049.1080p.mkv", "Blade Runner 2049", None),
            (
                "/m/2001.A.Space.Odyssey.1968.mkv",
                "2001 A Space Odyssey",
                Some(1968),
            ),
            ("/m/1917.mkv", "1917", None),
            ("/m/1917 (2019)/movie.mkv", "1917", Some(2019)),
            ("/m/Mr. Nobody (2009).mkv", "Mr. Nobody", Some(2009)),
            (
                "/m/Amélie (2001) {tmdb-194}/amelie.mkv",
                "Amélie",
                Some(2001),
            ),
            ("/m/home_video.mkv", "home video", None),
            ("/m/Charlotte's Web.mkv", "Charlotte's Web", None),
        ] {
            assert_eq!(movie(path), (s(title), year), "{path}");
        }
    }

    #[test]
    fn quality_and_ids() {
        let p = parse_video(
            Path::new("/m"),
            Path::new("/m/Amélie (2001) {tmdb-194}/amelie.4K.mkv"),
            false,
        );
        assert_eq!(p.tmdb_id, Some(194));
        assert_eq!(p.quality.as_deref(), Some("4K"));
    }

    #[test]
    fn episodes() {
        for (path, title, season, eps) in [
            (
                "/tv/Breaking Bad/Season 1/Breaking.Bad.S01E02.720p.mkv",
                "Breaking Bad",
                1,
                vec![2],
            ),
            (
                "/tv/The.Office.US.S03E04E05.mkv",
                "The Office US",
                3,
                vec![4, 5],
            ),
            ("/tv/Show/Show.S01E01-E03.mkv", "Show", 1, vec![1, 2, 3]),
            ("/tv/Show/Show S01E01-1080p.mkv", "Show", 1, vec![1]),
            ("/tv/Lost/1x07 - The Moth.avi", "Lost", 1, vec![7]),
            (
                "/tv/Doctor Who (2005)/S02/Doctor Who - 05.mkv",
                "Doctor Who",
                2,
                vec![5],
            ),
            (
                "/tv/Cosmos/Season 01/03 - Harmony.mkv",
                "Cosmos",
                1,
                vec![3],
            ),
            ("/tv/[Grp] Naruto - 101 [720p].mkv", "Naruto", 1, vec![101]),
            ("/tv/Dark/Temporada 2/Capitulo 4.mkv", "Dark", 2, vec![4]),
            (
                "/tv/Sherlock/Specials/Unaired Pilot.mkv",
                "Sherlock",
                0,
                vec![],
            ),
            ("/tv/24/Season 1/24.S01E01.mkv", "24", 1, vec![1]),
        ] {
            assert_eq!(ep(path), (s(title), Some(season), eps), "{path}");
        }
    }

    #[test]
    fn episode_titles_and_show_year() {
        let p = parse_video(
            Path::new("/tv"),
            Path::new("/tv/Fargo (2014)/Season 1/Fargo - S01E01 - The Crocodile's Dilemma.mkv"),
            true,
        );
        assert_eq!(p.episode_title.as_deref(), Some("The Crocodile's Dilemma"));
        assert_eq!(p.year, Some(2014));
    }

    #[test]
    fn documentaries_mix_movies_and_series() {
        let root = Path::new("/d");
        let film = parse_video(root, Path::new("/d/Free Solo (2018).mkv"), false);
        assert!(film.episodes.is_empty());
        let series = parse_video(root, Path::new("/d/Planet Earth/S01E01.mkv"), false);
        assert_eq!(
            (series.title.as_str(), series.season),
            ("Planet Earth", Some(1))
        );
    }

    #[test]
    fn spanish_naming() {
        let list = [
            (
                "Futurama/Temporada 3/Futurama_-_3x01_-_Amazonas_Con_Ganas.avi",
                3,
                vec![1],
            ),
            (
                "Futurama/Temporada 5/Futurama_5x01-04_El_Gran_Golpe.avi",
                5,
                vec![1, 2, 3, 4],
            ),
            ("Futurama/216 Antologia del interes I.avi", 2, vec![16]),
            ("Futurama/12. La picadura.avi", 1, vec![12]),
            (
                "Futurama/Temporada 4/Futurama - Temporada 4 [HDTV 720p][Cap.415][AC3 5.1].mkv",
                4,
                vec![15],
            ),
            (
                "Futurama/Temporada 19/Futurama - Temporada 19 [HDTV][Cap.1901][www.x.tw].avi",
                19,
                vec![1],
            ),
            (
                "Futurama/Temporada 1/Futurama Cap.101-102.avi",
                1,
                vec![1, 2],
            ),
            ("Futurama/Temporada 5/DA503.avi", 5, vec![3]),
            (
                "Futurama/Futurama 6 temporada/Futurama - 6x02.avi",
                6,
                vec![2],
            ),
            ("Futurama/3ª temporada/04.avi", 3, vec![4]),
            ("Futurama/Temporada 3/LOrig3x02 [www.x.com].avi", 3, vec![2]),
            ("Futurama/Temporada 7/07x.01 Quien Disparo.avi", 7, vec![1]),
            ("Futurama/Dragon-Ball-1x0028.avi", 1, vec![28]),
            (
                "Futurama/Los_Futurama_01_-_Cuidado_Con_El_Profesor.avi",
                1,
                vec![1],
            ),
            (
                "Futurama/Verano Azul. Capitulo 01. El encuentro.avi",
                1,
                vec![1],
            ),
            (
                "Futurama/Temporada 4/South Park - 406 - Cartman.avi",
                4,
                vec![6],
            ),
        ];
        for (path, season, episodes) in list {
            let path = format!("/tv/{path}");
            assert_eq!(ep(&path), (s("Futurama"), Some(season), episodes), "{path}");
        }
        let root = Path::new("/m");
        let p = parse_video(
            root,
            &root.join("X/Temporada 19/X [HDTV][Cap.1901].avi"),
            true,
        );
        assert_eq!((p.year, p.episode_title), (None, None));
        assert_eq!(
            movie("/m/La proposicion Cd2.avi"),
            (s("La proposicion"), None)
        );
    }

    #[test]
    fn keys() {
        assert_eq!(match_key("Amélie!"), match_key("amelie"));
        assert_eq!(match_key("Sigur Rós"), "sigur ros");
        assert_eq!(match_key("!!!"), "!!!");
        assert_eq!(sort_key("The Matrix"), "matrix");
        assert_eq!(season_dir("Season 02"), Some(2));
        assert_eq!(season_dir("Specials"), Some(0));
        assert_eq!(season_dir("Friends"), None);
        assert_eq!(season_dir("Taboo"), None);
    }
}
