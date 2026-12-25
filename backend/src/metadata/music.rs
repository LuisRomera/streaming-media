//! MusicBrainz, Cover Art Archive and Wikipedia enrichment.
//!
//! MusicBrainz allows one request per second, so this runs as a single slow background
//! worker that never blocks scans; the library is fully usable meanwhile.
use super::artwork;
use crate::{
    error::{ApiResult, AppError},
    events::Event,
    scanner::parser::match_key,
    state::AppState,
};
use serde::Serialize;
use serde_json::{json, Value};
use std::time::Duration;
use tokio::{sync::Mutex, time::Instant};

const MB: &str = "https://musicbrainz.org/ws/2";

#[derive(Debug, Clone, Serialize)]
pub struct Candidate {
    pub mbid: String,
    pub title: String,
    pub artist: String,
    pub year: Option<i32>,
    pub kind: Option<String>,
    pub cover_url: String,
}

static LAST_REQUEST: Mutex<Option<Instant>> = Mutex::const_new(None);

async fn get(app: &AppState, url: &str, params: &[(&str, &str)]) -> ApiResult<Value> {
    if !app.cfg.music_metadata {
        return Err(AppError::bad(
            "Online music metadata is disabled (MUSIC_METADATA=false)",
        ));
    }
    let down = |e: reqwest::Error| {
        AppError::Upstream(format!(
            "Music metadata service unavailable: {}",
            e.without_url()
        ))
    };
    for attempt in 0..4u32 {
        if url.starts_with(MB) {
            // Holding the lock while waiting serialises all callers.
            let mut last = LAST_REQUEST.lock().await;
            if let Some(t) = *last {
                tokio::time::sleep_until(t + Duration::from_millis(1100)).await;
            }
            *last = Some(Instant::now());
        }
        let res = app.http.get(url).query(params).send().await.map_err(down)?;
        match res.status().as_u16() {
            200 => return res.json().await.map_err(down),
            400 | 404 => return Err(AppError::NotFound),
            429 | 503 => tokio::time::sleep(Duration::from_secs(2 << attempt)).await,
            s => {
                return Err(AppError::Upstream(format!(
                    "Music metadata service answered with status {s}"
                )))
            }
        }
    }
    Err(AppError::Upstream("Music metadata service is busy".into()))
}

fn lucene(s: &str) -> String {
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
}
fn year(v: &Value) -> Option<i32> {
    v.as_str()?.get(..4)?.parse().ok()
}

fn candidate(g: &Value) -> Option<Candidate> {
    let mbid = g["id"].as_str().filter(|m| valid_mbid(m))?.to_string();
    Some(Candidate {
        title: g["title"].as_str()?.to_string(),
        artist: g["artist-credit"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|a| {
                format!(
                    "{}{}",
                    a["name"].as_str().unwrap_or_default(),
                    a["joinphrase"].as_str().unwrap_or_default()
                )
            })
            .collect(),
        year: year(&g["first-release-date"]),
        kind: g["primary-type"].as_str().map(Into::into),
        cover_url: format!("https://coverartarchive.org/release-group/{mbid}/front-250"),
        mbid,
    })
}

pub fn valid_mbid(s: &str) -> bool {
    uuid::Uuid::parse_str(s).is_ok()
}

pub async fn search_albums(app: &AppState, artist: &str, album: &str) -> ApiResult<Vec<Candidate>> {
    let mut query = format!("releasegroup:{}", lucene(album));
    if !artist.is_empty() && artist != "Various Artists" {
        query.push_str(&format!(" AND artist:{}", lucene(artist)));
    }
    let v = get(
        app,
        &format!("{MB}/release-group"),
        &[("query", &query), ("fmt", "json"), ("limit", "15")],
    )
    .await?;
    Ok(v["release-groups"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(candidate)
        .collect())
}

/// Applies a MusicBrainz release group to an album. With `replace` (Fix Match) title, year
/// and cover are overwritten; otherwise only missing values are filled in.
pub async fn apply_album(
    app: &AppState,
    album_id: i64,
    mbid: &str,
    replace: bool,
) -> ApiResult<()> {
    if !valid_mbid(mbid) {
        return Err(AppError::bad("Invalid MusicBrainz id"));
    }
    let g = get(
        app,
        &format!("{MB}/release-group/{mbid}"),
        &[("fmt", "json"), ("inc", "genres+artist-credits")],
    )
    .await?;
    let has_cover: Option<String> = sqlx::query_scalar("SELECT cover FROM albums WHERE id = $1")
        .bind(album_id)
        .fetch_one(&app.db)
        .await?;
    let cover = if replace || has_cover.is_none() {
        let url = format!("https://coverartarchive.org/release-group/{mbid}/front-500");
        // Many release groups simply have no cover.
        artwork::fetch(app, &url, format!("mb-{mbid}.webp"), 500)
            .await
            .ok()
    } else {
        None
    };
    let genre = g["genres"].as_array().and_then(|l| {
        l.iter().max_by_key(|x| x["count"].as_i64().unwrap_or(0))?["name"]
            .as_str()
            .map(str::to_string)
    });
    sqlx::query(
        "UPDATE albums SET mbid = $2, enriched = true, cover = COALESCE($3, cover),
            title = CASE WHEN $4 THEN COALESCE($5, title) ELSE title END,
            sort_title = CASE WHEN $4 THEN COALESCE($6, sort_title) ELSE sort_title END,
            year = CASE WHEN $4 OR year = 0 THEN COALESCE($7, year) ELSE year END,
            genre = CASE WHEN $4 THEN COALESCE($8, genre) ELSE COALESCE(genre, $8) END
         WHERE id = $1",
    )
    .bind(album_id)
    .bind(mbid)
    .bind(cover)
    .bind(replace)
    .bind(g["title"].as_str())
    .bind(g["title"].as_str().map(crate::scanner::parser::sort_key))
    .bind(year(&g["first-release-date"]))
    .bind(genre)
    .execute(&app.db)
    .await?;
    app.invalidate();
    Ok(())
}

async fn enrich_album(app: &AppState, id: i64, artist: &str, title: &str) -> ApiResult<()> {
    let known: Option<String> = sqlx::query_scalar("SELECT mbid FROM albums WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let mbid = match known {
        Some(m) => Some(m),
        None => search_albums(app, artist, title)
            .await?
            .into_iter()
            .find(|c| match_key(&c.title) == match_key(title))
            .map(|c| c.mbid),
    };
    match mbid {
        Some(m) => apply_album(app, id, &m, false).await,
        None => Ok(()),
    }
}

async fn enrich_artist(app: &AppState, id: i64, name: &str) -> ApiResult<()> {
    if matches!(name, "Various Artists" | "Unknown Artist") {
        return Ok(());
    }
    let known: Option<String> = sqlx::query_scalar("SELECT mbid FROM artists WHERE id = $1")
        .bind(id)
        .fetch_one(&app.db)
        .await?;
    let mbid = match known {
        Some(m) => m,
        None => {
            let query = format!("artist:{}", lucene(name));
            let v = get(
                app,
                &format!("{MB}/artist"),
                &[("query", &query), ("fmt", "json"), ("limit", "5")],
            )
            .await?;
            let hit = v["artists"].as_array().and_then(|l| {
                l.iter().find(|a| {
                    a["name"]
                        .as_str()
                        .is_some_and(|n| match_key(n) == match_key(name))
                })?["id"]
                    .as_str()
                    .map(str::to_string)
            });
            match hit {
                Some(m) if valid_mbid(&m) => m,
                _ => return Ok(()),
            }
        }
    };
    let groups = get(
        app,
        &format!("{MB}/release-group"),
        &[
            ("artist", &mbid),
            ("type", "album|ep"),
            ("fmt", "json"),
            ("limit", "100"),
        ],
    )
    .await?;
    let mut discography: Vec<Value> = groups["release-groups"]
        .as_array()
        .into_iter()
        .flatten()
        // Compilations, live albums... have secondary types.
        .filter(|g| g["secondary-types"].as_array().is_none_or(Vec::is_empty))
        .map(|g| {
            json!({ "mbid": g["id"], "title": g["title"], "type": g["primary-type"],
                    "year": year(&g["first-release-date"]) })
        })
        .collect();
    discography.sort_by_key(|d| d["year"].as_i64().unwrap_or(9999));

    let artist = get(
        app,
        &format!("{MB}/artist/{mbid}"),
        &[("inc", "url-rels"), ("fmt", "json")],
    )
    .await?;
    let (bio, image) = match biography(app, &artist).await {
        Ok(b) => b,
        Err(e) => {
            tracing::debug!("no biography for {name}: {}", e.message());
            (None, None)
        }
    };
    let image = match image {
        Some(url) => artwork::fetch(app, &url, format!("artist-{mbid}.webp"), 600)
            .await
            .ok(),
        None => None,
    };
    sqlx::query(
        "UPDATE artists SET mbid = $2, discography = $3, bio = COALESCE($4, bio),
            image = COALESCE(image, $5) WHERE id = $1",
    )
    .bind(id)
    .bind(&mbid)
    .bind(Value::Array(discography))
    .bind(bio)
    .bind(image)
    .execute(&app.db)
    .await?;
    Ok(())
}

/// MusicBrainz has no biographies but links to Wikidata, which links to Wikipedia.
async fn biography(app: &AppState, artist: &Value) -> ApiResult<(Option<String>, Option<String>)> {
    let entity = artist["relations"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|r| r["type"] == "wikidata")
        .and_then(|r| r["url"]["resource"].as_str()?.rsplit('/').next())
        .filter(|e| e.starts_with('Q') && e[1..].bytes().all(|b| b.is_ascii_digit()))
        .ok_or(AppError::NotFound)?;
    let tmdb = app.tmdb();
    let lang = tmdb
        .language
        .split('-')
        .next()
        .filter(|l| l.len() == 2 && l.bytes().all(|b| b.is_ascii_lowercase()))
        .unwrap_or("en");
    let v = get(
        app,
        "https://www.wikidata.org/w/api.php",
        &[
            ("action", "wbgetentities"),
            ("ids", entity),
            ("props", "sitelinks"),
            ("sitefilter", &format!("{lang}wiki|enwiki")),
            ("format", "json"),
        ],
    )
    .await?;
    let links = &v["entities"][entity]["sitelinks"];
    for l in [lang, "en"] {
        let Some(title) = links[format!("{l}wiki")]["title"].as_str() else {
            continue;
        };
        let title = percent_encoding::utf8_percent_encode(
            &title.replace(' ', "_"),
            percent_encoding::NON_ALPHANUMERIC,
        )
        .to_string();
        let page = get(
            app,
            &format!("https://{l}.wikipedia.org/api/rest_v1/page/summary/{title}"),
            &[],
        )
        .await?;
        let image = page["originalimage"]["source"]
            .as_str()
            .or_else(|| page["thumbnail"]["source"].as_str())
            .map(str::to_string);
        return Ok((page["extract"].as_str().map(str::to_string), image));
    }
    Err(AppError::NotFound)
}

/// Runs forever, processing albums and artists that weren't looked up yet.
pub async fn worker(app: AppState) {
    if !app.cfg.music_metadata {
        return;
    }
    loop {
        if let Err(e) = drain(&app).await {
            tracing::warn!("music metadata paused: {}", e.message());
            tokio::time::sleep(Duration::from_secs(300)).await;
            continue;
        }
        app.enrich.notified().await;
        // Let the scan that woke us finish its first batches.
        tokio::time::sleep(Duration::from_secs(5)).await;
    }
}

async fn drain(app: &AppState) -> ApiResult<()> {
    let mut worked = false;
    loop {
        let album: Option<(i64, String, String)> = sqlx::query_as(
            "SELECT a.id, r.name, a.title FROM albums a JOIN artists r ON r.id = a.artist_id
             WHERE NOT a.enriched ORDER BY a.id LIMIT 1",
        )
        .fetch_optional(&app.db)
        .await?;
        let artist: Option<(i64, String)> =
            sqlx::query_as("SELECT id, name FROM artists WHERE NOT enriched ORDER BY id LIMIT 1")
                .fetch_optional(&app.db)
                .await?;
        let remaining: i64 = sqlx::query_scalar(
            "SELECT (SELECT count(*) FROM albums WHERE NOT enriched) +
                    (SELECT count(*) FROM artists WHERE NOT enriched)",
        )
        .fetch_one(&app.db)
        .await?;
        if album.is_none() && artist.is_none() {
            if worked {
                app.events.send(Event::Enrich {
                    remaining: 0,
                    current: String::new(),
                });
            }
            return Ok(());
        }
        worked = true;
        if let Some((id, artist, title)) = album {
            app.events.send(Event::Enrich {
                remaining,
                current: format!("{artist} – {title}"),
            });
            step(enrich_album(app, id, &artist, &title).await, &title)?;
            sqlx::query("UPDATE albums SET enriched = true WHERE id = $1")
                .bind(id)
                .execute(&app.db)
                .await?;
        }
        if let Some((id, name)) = artist {
            app.events.send(Event::Enrich {
                remaining,
                current: name.clone(),
            });
            step(enrich_artist(app, id, &name).await, &name)?;
            sqlx::query("UPDATE artists SET enriched = true WHERE id = $1")
                .bind(id)
                .execute(&app.db)
                .await?;
        }
        app.invalidate();
    }
}

/// Service outages stop the worker (retried later); anything else only skips the item.
fn step(result: ApiResult<()>, name: &str) -> ApiResult<()> {
    match result {
        Err(e @ AppError::Upstream(_)) => Err(e),
        Err(e) => {
            tracing::debug!("no metadata for {name}: {}", e.message());
            Ok(())
        }
        Ok(()) => Ok(()),
    }
}
