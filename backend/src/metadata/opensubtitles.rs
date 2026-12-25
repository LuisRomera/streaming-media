//! Search and download of subtitles from OpenSubtitles.com, with the user's own account.
use crate::{
    api::media_path,
    error::{ApiResult, AppError},
    settings::Subtitles,
    state::AppState,
    streaming::subtitles as subs,
};
use reqwest::{Method, RequestBuilder};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::HashSet,
    fs::File,
    io::{self, Read, Seek, SeekFrom},
    path::Path,
    time::{Duration, Instant},
};

pub const DEFAULT_URL: &str = "https://api.opensubtitles.com/api/v1";
const NOT_CONFIGURED: &str = "OpenSubtitles is not configured. Add your key in Settings.";
const BAD_LOGIN: &str = "OpenSubtitles rejected the user name or the password";

/// A session lasts a day. A rejected one isn't tried again until the settings change.
pub enum Login {
    Open {
        token: String,
        host: String,
        since: Instant,
    },
    Rejected,
}

#[derive(Debug, Serialize)]
pub struct Found {
    pub id: i64,
    pub language: String,
    pub release: String,
    pub downloads: i64,
    pub hearing_impaired: bool,
    pub trusted: bool,
    /// Made for this very file, so it is in time.
    pub exact: bool,
    /// Translated by a machine.
    pub automatic: bool,
    #[serde(skip)]
    alike: usize,
}

fn call(
    app: &AppState,
    conf: &Subtitles,
    method: Method,
    url: String,
) -> ApiResult<RequestBuilder> {
    let key = conf
        .key
        .as_deref()
        .ok_or_else(|| AppError::bad(NOT_CONFIGURED))?;
    Ok(app
        .http
        .request(method, url)
        // They ask for a name with this format; the usual one may have an e-mail address.
        .header(
            "User-Agent",
            concat!("StreamingMedia v", env!("CARGO_PKG_VERSION")),
        )
        .header("Accept", "*/*")
        .header("Api-Key", key))
}

/// The answer, or what the service says about the error.
async fn answer(req: RequestBuilder) -> ApiResult<Result<Value, (u16, String)>> {
    let down = |e: reqwest::Error| {
        AppError::Upstream(format!("OpenSubtitles is unreachable: {}", e.without_url()))
    };
    let mut attempt = 0;
    loop {
        attempt += 1;
        let copy = req
            .try_clone()
            .ok_or_else(|| AppError::bad("Invalid request"))?;
        let res = copy.send().await.map_err(down)?;
        let status = res.status().as_u16();
        if attempt < 3 && (status == 429 || status >= 500) {
            tokio::time::sleep(Duration::from_secs(attempt)).await;
            continue;
        }
        let body = res.bytes().await.map_err(down)?;
        let body: Value = serde_json::from_slice(&body).unwrap_or_default();
        if status == 200 {
            return Ok(Ok(body));
        }
        let message = body["message"].as_str().unwrap_or_default().trim();
        return Ok(Err((status, message.chars().take(300).collect())));
    }
}

fn refused((status, message): (u16, String)) -> AppError {
    match status {
        403 => AppError::Upstream("OpenSubtitles rejected the API key".into()),
        429 => AppError::Upstream("OpenSubtitles is busy. Try again in a while.".into()),
        // The daily limit, among others; it says when there will be more.
        _ if !message.is_empty() => AppError::Upstream(format!("OpenSubtitles: {message}")),
        s => AppError::Upstream(format!("OpenSubtitles answered with status {s}")),
    }
}

async fn log_in(app: &AppState, conf: &Subtitles, user: &str, pass: &str) -> ApiResult<Login> {
    let url = format!("{}/login", app.cfg.opensubtitles_url);
    let req =
        call(app, conf, Method::POST, url)?.json(&json!({ "username": user, "password": pass }));
    match answer(req).await? {
        Ok(v) => Ok(Login::Open {
            token: v["token"].as_str().unwrap_or_default().into(),
            host: v["base_url"].as_str().unwrap_or_default().into(),
            since: Instant::now(),
        }),
        Err((401, _)) => Ok(Login::Rejected),
        Err(e) => Err(refused(e)),
    }
}

/// Fails with a message for the user when the key or the account aren't valid.
pub async fn check(app: &AppState, conf: &Subtitles) -> ApiResult<()> {
    let bad = |e: AppError| match e {
        AppError::Upstream(m) if m.contains("rejected") => AppError::bad(m),
        e => e,
    };
    if let (Some(user), Some(pass)) = (&conf.username, &conf.password) {
        if let Login::Rejected = log_in(app, conf, user, pass).await.map_err(bad)? {
            return Err(AppError::bad(BAD_LOGIN));
        }
        return Ok(());
    }
    let url = format!("{}/infos/formats", app.cfg.opensubtitles_url);
    match answer(call(app, conf, Method::GET, url)?).await? {
        Ok(_) => Ok(()),
        Err(e) => Err(bad(refused(e))),
    }
}

/// Address of the API and token of the user's session, if there is an account.
async fn session(app: &AppState, conf: &Subtitles) -> ApiResult<(String, Option<String>)> {
    let base = app.cfg.opensubtitles_url.clone();
    let (Some(user), Some(pass)) = (&conf.username, &conf.password) else {
        return Ok((base, None));
    };
    let mut login = app.opensubtitles.lock().await;
    let expired = match &*login {
        Some(Login::Open { since, .. }) => since.elapsed() > Duration::from_secs(23 * 3600),
        Some(Login::Rejected) => return Err(AppError::Upstream(BAD_LOGIN.into())),
        None => true,
    };
    if expired {
        *login = Some(log_in(app, conf, user, pass).await?);
    }
    match &*login {
        Some(Login::Open { token, host, .. }) => {
            // Accounts that pay use another server.
            let vip = base == DEFAULT_URL && host == "vip-api.opensubtitles.com";
            let base = if vip {
                format!("https://{host}/api/v1")
            } else {
                base
            };
            Ok((base, Some(token.clone())))
        }
        _ => Err(AppError::Upstream(BAD_LOGIN.into())),
    }
}

/// Identifies the file by its content: its size plus the first and last 64 KB, as numbers.
fn movie_hash(path: &Path) -> io::Result<Option<String>> {
    const PART: u64 = 65536;
    let mut file = File::open(path)?;
    let size = file.metadata()?.len();
    if size <= 2 * PART || size >= 9_000_000_000 {
        return Ok(None);
    }
    let mut hash = size;
    let mut part = vec![0; PART as usize];
    for at in [0, size - PART] {
        file.seek(SeekFrom::Start(at))?;
        file.read_exact(&mut part)?;
        for b in part.as_chunks::<8>().0 {
            hash = hash.wrapping_add(u64::from_le_bytes(*b));
        }
    }
    Ok(Some(format!("{hash:016x}")))
}

/// Words of a release name: the version of the film and who made it.
fn words(name: &str) -> HashSet<String> {
    name.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_string)
        .collect()
}

/// Subtitles for a video in the given languages, the most suitable first.
pub async fn search(app: &AppState, id: i64, languages: &[String]) -> ApiResult<Vec<Found>> {
    let conf = app.subtitles();
    let path = media_path(app, id).await?;
    type Row = (String, i32, Option<i64>, String, Option<i32>, Option<i32>);
    let title: Option<Row> = sqlx::query_as(
        "SELECT t.title, t.year, t.tmdb_id, t.kind, e.season, e.number FROM title_files x JOIN titles t ON t.id = x.title_id
         LEFT JOIN episodes e ON e.id = x.episode_id WHERE x.file_id = $1 ORDER BY e.season, e.number LIMIT 1",
    )
    .bind(id)
    .fetch_optional(&app.db)
    .await?;
    let name = path
        .file_stem()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    let mut languages = languages.to_vec();
    languages.sort();
    languages.dedup();
    let mut params = vec![("languages", languages.join(","))];
    if let Some(hash) = tokio::task::spawn_blocking({
        let path = path.clone();
        move || movie_hash(&path)
    })
    .await??
    {
        params.push(("moviehash", hash));
    }
    match title {
        Some((title, year, tmdb, kind, season, number)) => {
            let show = kind == "show";
            match tmdb {
                Some(t) if show => params.push(("parent_tmdb_id", t.to_string())),
                Some(t) => params.push(("tmdb_id", t.to_string())),
                None => {
                    params.push(("query", title.to_lowercase()));
                    if year > 0 && !show {
                        params.push(("year", year.to_string()));
                    }
                }
            }
            if let (true, Some(s), Some(n)) = (show, season, number) {
                params.push(("episode_number", n.to_string()));
                params.push(("season_number", s.to_string()));
            }
        }
        None => params.push(("query", name.to_lowercase())),
    }
    // In order and in lower case, the service answers without a redirection.
    params.sort();
    let (base, token) = session(app, &conf).await?;
    let mut req = call(app, &conf, Method::GET, format!("{base}/subtitles"))?.query(&params);
    if let Some(t) = token {
        req = req.bearer_auth(t);
    }
    let v = answer(req).await?.map_err(refused)?;
    let own = words(&name);
    let mut found: Vec<Found> = v["data"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|s| parse(&s["attributes"], &own))
        .collect();
    found.sort_by_key(|f| {
        std::cmp::Reverse((
            f.exact,
            !f.automatic,
            f.alike,
            !f.hearing_impaired,
            f.trusted,
            f.downloads,
        ))
    });
    Ok(found)
}

fn parse(a: &Value, own: &HashSet<String>) -> Option<Found> {
    // Those split in several files don't match a single video.
    let [file] = &a["files"].as_array()?[..] else {
        return None;
    };
    let release = a["release"]
        .as_str()
        .filter(|r| !r.is_empty())
        .or_else(|| file["file_name"].as_str())
        .unwrap_or_default();
    let is = |k: &str| a[k] == true;
    Some(Found {
        id: file["file_id"].as_i64()?,
        language: a["language"].as_str()?.to_lowercase(),
        release: release.chars().take(200).collect(),
        downloads: a["download_count"].as_i64().unwrap_or(0),
        hearing_impaired: is("hearing_impaired"),
        trusted: is("from_trusted"),
        exact: is("moviehash_match"),
        automatic: is("ai_translated") || is("machine_translated"),
        alike: words(release).intersection(own).count(),
    })
}

/// Downloads one of the results and keeps it with the video. Returns its id.
pub async fn download(
    app: &AppState,
    file: i64,
    id: i64,
    language: &str,
    release: &str,
    hearing_impaired: bool,
) -> ApiResult<i64> {
    let saved: Option<i64> =
        sqlx::query_scalar("SELECT id FROM subtitles WHERE file_id = $1 AND source_id = $2")
            .bind(file)
            .bind(id)
            .fetch_optional(&app.db)
            .await?;
    if let Some(saved) = saved {
        return Ok(saved);
    }
    let conf = app.subtitles();
    let (base, token) = session(app, &conf).await?;
    let mut req =
        call(app, &conf, Method::POST, format!("{base}/download"))?.json(&json!({ "file_id": id }));
    if let Some(t) = &token {
        req = req.bearer_auth(t);
    }
    let v = match answer(req).await? {
        Ok(v) => v,
        Err((status, message)) => {
            if message.eq_ignore_ascii_case("invalid token") {
                *app.opensubtitles.lock().await = None;
            }
            return Err(refused((status, message)));
        }
    };
    let link = v["link"].as_str().unwrap_or_default();
    if !link.starts_with("https://") && !link.starts_with(&app.cfg.opensubtitles_url) {
        return Err(AppError::Upstream(
            "OpenSubtitles didn't give the subtitles".into(),
        ));
    }
    let down = |e: reqwest::Error| {
        AppError::Upstream(format!(
            "The subtitles can't be downloaded: {}",
            e.without_url()
        ))
    };
    let mut res = app
        .http
        .get(link)
        .send()
        .await
        .and_then(|r| r.error_for_status())
        .map_err(down)?;
    let mut data = Vec::new();
    while let Some(chunk) = res.chunk().await.map_err(down)? {
        data.extend_from_slice(&chunk);
        if data.len() > 5 << 20 {
            return Err(AppError::Upstream("The subtitles are too large".into()));
        }
    }
    let text = subs::to_vtt(&subs::decode_text(&data), 0).replace('\0', "");
    if !text.contains("-->") {
        return Err(AppError::Upstream(
            "The downloaded file has no subtitles".into(),
        ));
    }
    Ok(sqlx::query_scalar(
        "INSERT INTO subtitles (file_id, source_id, language, release, hearing_impaired, content) VALUES ($1,$2,$3,$4,$5,$6)
         ON CONFLICT (file_id, source_id) DO UPDATE SET content = EXCLUDED.content RETURNING id",
    )
    .bind(file)
    .bind(id)
    .bind(language)
    .bind(release)
    .bind(hearing_impaired)
    .bind(text)
    .fetch_one(&app.db)
    .await?)
}

/// `spa`, `es`, `es-ES` and `Spanish` as `es`, to know whether a video already has a language.
pub fn short_code(name: &str) -> String {
    const NAMES: [(&str, &str); 34] = [
        ("ara", "ar"),
        ("bul", "bg"),
        ("cat", "ca"),
        ("ces", "cs"),
        ("cze", "cs"),
        ("dan", "da"),
        ("deu", "de"),
        ("ger", "de"),
        ("ell", "el"),
        ("gre", "el"),
        ("eng", "en"),
        ("spa", "es"),
        ("eus", "eu"),
        ("baq", "eu"),
        ("fin", "fi"),
        ("fra", "fr"),
        ("fre", "fr"),
        ("glg", "gl"),
        ("heb", "he"),
        ("hin", "hi"),
        ("hun", "hu"),
        ("ita", "it"),
        ("jpn", "ja"),
        ("kor", "ko"),
        ("nld", "nl"),
        ("dut", "nl"),
        ("nor", "no"),
        ("pol", "pl"),
        ("por", "pt"),
        ("ron", "ro"),
        ("rus", "ru"),
        ("swe", "sv"),
        ("tur", "tr"),
        ("zho", "zh"),
    ];
    let name = name.to_lowercase();
    let first = name
        .split(|c: char| !c.is_alphanumeric())
        .next()
        .unwrap_or_default();
    if first.len() == 2 {
        return first.into();
    }
    let long = [
        ("spanish", "es"),
        ("español", "es"),
        ("castellano", "es"),
        ("english", "en"),
        ("french", "fr"),
        ("german", "de"),
        ("italian", "it"),
        ("portuguese", "pt"),
        ("chi", "zh"),
    ];
    NAMES
        .iter()
        .chain(&long)
        .find(|(n, _)| *n == first)
        .map_or(first, |(_, c)| c)
        .into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hash_of_a_file() {
        let d = tempfile::tempdir().unwrap();
        let path = d.path().join("a");
        let mut data = vec![0u8; 200_000];
        std::fs::write(&path, &data).unwrap();
        // Only the size.
        assert_eq!(movie_hash(&path).unwrap().unwrap(), "0000000000030d40");
        data[8] = 1;
        data[199_999] = 1;
        std::fs::write(&path, &data).unwrap();
        assert_eq!(movie_hash(&path).unwrap().unwrap(), "0100000000030d41");
        std::fs::write(&path, [0; 1000]).unwrap();
        assert_eq!(movie_hash(&path).unwrap(), None);
    }

    #[test]
    fn languages() {
        for (name, code) in [
            ("spa", "es"),
            ("ES", "es"),
            ("pt-BR", "pt"),
            ("es forced", "es"),
            ("English", "en"),
            ("xyz", "xyz"),
        ] {
            assert_eq!(short_code(name), code);
        }
    }
}
