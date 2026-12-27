//! The Movie Database client and title matching.
use super::artwork;
use crate::{
    error::{ApiResult, AppError},
    scanner::parser::{match_key, sort_key},
    state::AppState,
};
use futures::{stream, StreamExt};
use serde::Serialize;
use serde_json::{json, Value};
use std::time::Duration;

const IMAGES: &str = "https://image.tmdb.org/t/p";

#[derive(Debug, Clone, Serialize)]
pub struct Candidate {
    pub tmdb_id: i64,
    pub title: String,
    pub original_title: String,
    pub year: Option<i32>,
    pub overview: String,
    pub poster_url: Option<String>,
}

pub const NOT_CONFIGURED: &str = "TMDB is not configured. Add your key in Settings.";
const REJECTED: &str = "TMDB rejected the API key";

/// Fails with a message for the user when TMDB doesn't accept the key.
pub async fn check(app: &AppState, key: &str) -> ApiResult<()> {
    match request(app, key, "/configuration", &[]).await {
        Ok(_) => Ok(()),
        Err(AppError::Upstream(m)) if m == REJECTED => Err(AppError::bad(m)),
        Err(e) => Err(e),
    }
}

async fn get(app: &AppState, path: &str, params: &[(&str, &str)]) -> ApiResult<Value> {
    let tmdb = app.tmdb();
    let key = tmdb
        .key
        .as_deref()
        .ok_or_else(|| AppError::bad(NOT_CONFIGURED))?;
    let mut all = vec![("language", tmdb.language.as_str())];
    all.extend(params);
    request(app, key, path, &all).await
}

async fn request(
    app: &AppState,
    key: &str,
    path: &str,
    params: &[(&str, &str)],
) -> ApiResult<Value> {
    for attempt in 0..4 {
        let mut req = app
            .http
            .get(format!("{}{path}", app.cfg.tmdb_api_url))
            .query(params);
        // v4 tokens are JWTs, v3 keys are 32 hex characters.
        req = if key.starts_with("eyJ") {
            req.bearer_auth(key)
        } else {
            req.query(&[("api_key", key)])
        };
        // without_url: the URL contains the key and must not reach the logs.
        let res = req
            .send()
            .await
            .map_err(|e| AppError::Upstream(format!("TMDB is unreachable: {}", e.without_url())))?;
        match res.status().as_u16() {
            200 => {
                return res.json().await.map_err(|e| {
                    AppError::Upstream(format!("Invalid TMDB response: {}", e.without_url()))
                })
            }
            401 => return Err(AppError::Upstream(REJECTED.into())),
            404 => return Err(AppError::NotFound),
            429 | 500..=599 if attempt < 3 => {
                let wait = res
                    .headers()
                    .get("retry-after")
                    .and_then(|v| v.to_str().ok()?.parse().ok())
                    .unwrap_or(1u64 << attempt);
                tokio::time::sleep(Duration::from_secs(wait.min(30))).await;
            }
            s => return Err(AppError::Upstream(format!("TMDB answered with status {s}"))),
        }
    }
    Err(AppError::Upstream("TMDB is busy".into()))
}

fn text(v: &Value) -> Option<String> {
    v.as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(Into::into)
}
fn date(v: &Value) -> Option<chrono::NaiveDate> {
    v.as_str()?.parse().ok()
}
fn year(v: &Value) -> Option<i32> {
    date(v).map(|d| chrono::Datelike::year(&d))
}

fn endpoint(kind: &str) -> &'static str {
    if kind == "show" {
        "tv"
    } else {
        "movie"
    }
}

fn candidate(v: &Value) -> Option<Candidate> {
    Some(Candidate {
        tmdb_id: v["id"].as_i64()?,
        title: text(&v["title"]).or_else(|| text(&v["name"]))?,
        original_title: text(&v["original_title"])
            .or_else(|| text(&v["original_name"]))
            .unwrap_or_default(),
        year: year(&v["release_date"]).or_else(|| year(&v["first_air_date"])),
        overview: text(&v["overview"]).unwrap_or_default(),
        poster_url: text(&v["poster_path"]).map(|p| format!("{IMAGES}/w185{p}")),
    })
}

pub async fn search(
    app: &AppState,
    kind: &str,
    query: &str,
    year: Option<i32>,
) -> ApiResult<Vec<Candidate>> {
    let path = format!("/search/{}", endpoint(kind));
    let year = year.map(|y| y.to_string());
    let mut params = vec![("query", query)];
    if let Some(y) = &year {
        params.push((
            if kind == "show" {
                "first_air_date_year"
            } else {
                "year"
            },
            y,
        ));
    }
    let v = get(app, &path, &params).await?;
    Ok(v["results"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(candidate)
        .collect())
}

/// Picks a result only when it is clearly right; a wrong match is worse than none.
pub fn best_match<'a>(
    candidates: &'a [Candidate],
    title: &str,
    year: Option<i32>,
) -> Option<&'a Candidate> {
    let key = match_key(title);
    let year_ok = |c: &Candidate| match (year, c.year) {
        (Some(a), Some(b)) => (a - b).abs() <= 1,
        (Some(_), None) => false,
        _ => true,
    };
    let same = |c: &&Candidate| match_key(&c.title) == key || match_key(&c.original_title) == key;
    candidates
        .iter()
        .filter(same)
        .find(|c| year.is_some() && c.year == year)
        .or_else(|| candidates.iter().filter(same).find(|c| year_ok(c)))
        .or_else(|| {
            // Translated or slightly different titles: trust TMDB's first hit if the year
            // agrees, or, without a year, if one title contains the other.
            let first = candidates.first()?;
            let other = match_key(&first.title);
            let similar = key.len() > 3 && (other.contains(&key) || key.contains(&other));
            (year_ok(first) && (year.is_some() || similar)).then_some(first)
        })
}

/// Matches a title automatically (or refreshes its known match). Returns its name.
pub async fn identify(app: &AppState, title_id: i64) -> ApiResult<String> {
    let (kind, title, year, tmdb_id): (String, String, Option<i32>, Option<i64>) =
        sqlx::query_as("SELECT kind, parsed_title, parsed_year, tmdb_id FROM titles WHERE id = $1")
            .bind(title_id)
            .fetch_one(&app.db)
            .await?;
    let id = match tmdb_id {
        Some(id) => Some(id),
        None => {
            let mut found = search(app, &kind, &title, year).await?;
            if found.is_empty() && year.is_some() {
                found = search(app, &kind, &title, None).await?;
            }
            best_match(&found, &title, year).map(|c| c.tmdb_id)
        }
    };
    let applied = match id {
        Some(id) => apply(app, title_id, id).await.map(|_| true),
        None => Ok(false),
    };
    match applied {
        Ok(true) => {}
        Ok(false) | Err(AppError::NotFound) => {
            sqlx::query("UPDATE titles SET match_state = 'unmatched' WHERE id = $1")
                .bind(title_id)
                .execute(&app.db)
                .await?;
        }
        Err(e) => return Err(e),
    }
    Ok(title)
}

async fn image(app: &AppState, path: Option<String>, size: &str, max: u32) -> Option<String> {
    let path = path?;
    let stem = path.trim_start_matches('/').split('.').next()?.to_string();
    let name = format!("tmdb-{size}-{stem}.webp");
    match artwork::fetch(app, &format!("{IMAGES}/{size}{path}"), name, max).await {
        Ok(n) => Some(n),
        Err(e) => {
            tracing::warn!("artwork {path}: {e:#}");
            None
        }
    }
}

/// Fetches everything about a TMDB entry and stores it on the title.
pub async fn apply(app: &AppState, title_id: i64, tmdb_id: i64) -> ApiResult<()> {
    let kind: String = sqlx::query_scalar("SELECT kind FROM titles WHERE id = $1")
        .bind(title_id)
        .fetch_one(&app.db)
        .await?;
    let show = kind == "show";
    let extra = if show {
        "aggregate_credits,content_ratings"
    } else {
        "credits,release_dates"
    };
    let d = get(
        app,
        &format!("/{}/{tmdb_id}", endpoint(&kind)),
        &[("append_to_response", extra)],
    )
    .await?;

    let tmdb = app.tmdb();
    let country = tmdb.language.split('-').nth(1).unwrap_or("US");
    let cast_json = if show {
        &d["aggregate_credits"]["cast"]
    } else {
        &d["credits"]["cast"]
    };
    let cast: Vec<Value> = stream::iter(
        cast_json
            .as_array()
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .take(15),
    )
    .map(|c| async move {
        let photo = image(app, text(&c["profile_path"]), "w185", 185).await;
        let role = text(&c["character"]).or_else(|| text(&c["roles"][0]["character"]));
        json!({ "name": c["name"], "role": role, "photo": photo })
    })
    .buffered(5)
    .collect()
    .await;
    let (poster, backdrop) = tokio::join!(
        image(app, text(&d["poster_path"]), "w500", 500),
        image(app, text(&d["backdrop_path"]), "w1280", 1280)
    );
    let title = text(&d["title"])
        .or_else(|| text(&d["name"]))
        .ok_or_else(|| AppError::Upstream("TMDB entry has no title".into()))?;
    let released = date(&d["release_date"]).or_else(|| date(&d["first_air_date"]));
    let genres: Vec<String> = d["genres"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|g| text(&g["name"]))
        .collect();
    let runtime = d["runtime"]
        .as_i64()
        .or_else(|| d["episode_run_time"][0].as_i64())
        .filter(|r| *r > 0);

    let result = sqlx::query(
        "UPDATE titles SET tmdb_id = $2, title = $3, sort_title = $4, original_title = $5, year = $6,
            overview = $7, tagline = $8, runtime = $9, rating = $10, certification = $11, release_date = $12,
            genres = $13, cast_members = $14, poster = COALESCE($15, poster), backdrop = COALESCE($16, backdrop),
            match_state = 'matched', locked = false WHERE id = $1",
    )
    .bind(title_id)
    .bind(tmdb_id)
    .bind(&title)
    .bind(sort_key(&title))
    .bind(text(&d["original_title"]).or_else(|| text(&d["original_name"])))
    .bind(released.map_or(0, |r| chrono::Datelike::year(&r)))
    .bind(text(&d["overview"]))
    .bind(text(&d["tagline"]))
    .bind(runtime.map(|r| r as i32))
    .bind(d["vote_average"].as_f64().unwrap_or(0.0) as f32)
    .bind(certification(&d, country))
    .bind(released)
    .bind(crate::db::list(&genres))
    .bind(Value::Array(cast))
    .bind(poster)
    .bind(backdrop)
    .execute(&app.db)
    .await?;
    if result.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    if show {
        apply_seasons(app, title_id, tmdb_id).await?;
    }
    app.invalidate();
    Ok(())
}

fn certification(d: &Value, country: &str) -> Option<String> {
    let find = |list: &Value, pick: &dyn Fn(&Value) -> Option<String>| {
        let list = list.as_array()?;
        [country, "US"]
            .iter()
            .find_map(|c| list.iter().find(|r| r["iso_3166_1"] == *c).and_then(pick))
    };
    find(&d["content_ratings"]["results"], &|r| text(&r["rating"])).or_else(|| {
        find(&d["release_dates"]["results"], &|r| {
            r["release_dates"]
                .as_array()?
                .iter()
                .find_map(|x| text(&x["certification"]))
        })
    })
}

/// Fills in the seasons and episodes that exist locally.
async fn apply_seasons(app: &AppState, title_id: i64, tmdb_id: i64) -> ApiResult<()> {
    let seasons: Vec<i32> =
        sqlx::query_scalar("SELECT DISTINCT season FROM episodes WHERE title_id = $1 ORDER BY 1")
            .bind(title_id)
            .fetch_all(&app.db)
            .await?;
    for number in seasons {
        let local: Vec<i32> =
            sqlx::query_scalar("SELECT number FROM episodes WHERE title_id = $1 AND season = $2")
                .bind(title_id)
                .bind(number)
                .fetch_all(&app.db)
                .await?;
        let s = match get(app, &format!("/tv/{tmdb_id}/season/{number}"), &[]).await {
            Ok(s) => s,
            Err(AppError::NotFound) => {
                looked_up(app, title_id, number, &local).await?;
                continue;
            }
            Err(e) => return Err(e),
        };
        let poster = image(app, text(&s["poster_path"]), "w342", 342).await;
        sqlx::query(
            "INSERT INTO seasons (title_id, number, name, overview, poster) VALUES ($1,$2,$3,$4,$5)
             ON CONFLICT (title_id, number) DO UPDATE SET name = EXCLUDED.name,
                overview = EXCLUDED.overview, poster = COALESCE(EXCLUDED.poster, seasons.poster)",
        )
        .bind(title_id)
        .bind(number)
        .bind(text(&s["name"]))
        .bind(text(&s["overview"]))
        .bind(poster)
        .execute(&app.db)
        .await?;

        let episodes: Vec<Value> = s["episodes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|e| {
                e["episode_number"]
                    .as_i64()
                    .is_some_and(|n| local.contains(&(n as i32)))
            })
            .cloned()
            .collect();
        let updates = stream::iter(episodes).map(|e| async move {
            let still = image(app, text(&e["still_path"]), "w300", 400).await;
            sqlx::query(
                "UPDATE episodes SET name = CASE WHEN locked THEN name ELSE COALESCE($4, name) END,
                    overview = CASE WHEN locked THEN overview ELSE $5 END, still = COALESCE($6, still),
                    air_date = CASE WHEN locked THEN air_date ELSE $7 END, runtime = $8, rating = $9
                 WHERE title_id = $1 AND season = $2 AND number = $3",
            )
            .bind(title_id)
            .bind(number)
            .bind(e["episode_number"].as_i64().unwrap_or(0) as i32)
            .bind(text(&e["name"]))
            .bind(text(&e["overview"]))
            .bind(still)
            .bind(date(&e["air_date"]))
            .bind(e["runtime"].as_i64().map(|r| r as i32))
            .bind(e["vote_average"].as_f64().map(|r| r as f32))
            .execute(&app.db)
            .await
        });
        for r in updates.buffer_unordered(5).collect::<Vec<_>>().await {
            r?;
        }
        looked_up(app, title_id, number, &local).await?;
    }
    Ok(())
}

/// Remembers which episodes were looked up, whether or not TMDB has them.
async fn looked_up(app: &AppState, title_id: i64, season: i32, numbers: &[i32]) -> ApiResult<()> {
    sqlx::query(
        "UPDATE episodes SET looked_up = true
         WHERE title_id = $1 AND season = $2 AND number IN (SELECT value FROM json_each($3))",
    )
    .bind(title_id)
    .bind(season)
    .bind(crate::db::list(numbers))
    .execute(&app.db)
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(id: i64, title: &str, year: i32) -> Candidate {
        Candidate {
            tmdb_id: id,
            title: title.into(),
            original_title: title.into(),
            year: Some(year),
            overview: String::new(),
            poster_url: None,
        }
    }

    #[test]
    fn matching() {
        let list = [
            c(1, "Dune", 2021),
            c(2, "Dune", 1984),
            c(3, "Dune: Part Two", 2024),
        ];
        let id = |t: &str, y| best_match(&list, t, y).map(|c| c.tmdb_id);
        assert_eq!(id("Dune", Some(1984)), Some(2));
        assert_eq!(id("dune", None), Some(1));
        assert_eq!(id("Dune", Some(2020)), Some(1), "off by one year");
        assert_eq!(id("Dune", Some(1950)), None);
        assert_eq!(id("Home video", None), None);
        assert_eq!(best_match(&[], "Dune", None).map(|c| c.tmdb_id), None);
    }
}
