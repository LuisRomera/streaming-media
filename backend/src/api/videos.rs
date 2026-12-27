//! Movies and episodes that are stored more than once, and those that weren't recognised.
use super::{trash, JsonResult, Query};
use crate::{
    db,
    error::{ApiResult, AppError},
    events::Event,
    scanner,
    state::AppState,
};
use axum::{extract::State, Json};
use regex::Regex;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::LazyLock,
};

#[derive(Deserialize)]
pub struct Of {
    category: Option<String>,
}

/// A video, with what tells whether it is the same as another one.
#[derive(Debug, Clone, Default, Deserialize)]
struct Video {
    id: i64,
    path: String,
    size: i64,
    duration: i64,
    title: i64,
    kind: String,
    category: String,
    match_key: String,
    tmdb_id: Option<i64>,
    /// "1x3,1x4" in shows.
    episodes: Option<String>,
    /// The first season it is of.
    season: Option<i64>,
}

/// Discs or halves of the same film aren't copies.
static PART: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)\b(?:cd|dis[ck]|disco|dvd|part|parte|pt)[ ._-]*(\d{1,2}|[ivx]{1,4})\b")
        .expect("valid static regex")
});

fn part(path: &str) -> String {
    let name = Path::new(path).file_stem().unwrap_or_default();
    PART.captures(&name.to_string_lossy())
        .map(|c| c[1].trim_start_matches('0').to_lowercase())
        .unwrap_or_default()
}

/// Puts together the videos of the same film or episodes, and the files that are the same.
fn sets(mut videos: Vec<Video>, category: Option<&str>) -> Vec<Vec<Video>> {
    // A file that belongs to two libraries is still one file.
    videos.sort_by_key(|v| (category.is_some_and(|c| c != v.category), v.id));
    let mut seen = HashSet::new();
    videos.retain(|v| seen.insert(v.path.clone()));

    // One that wasn't recognised has the name of another one that was.
    let mut known: HashMap<(&str, &str), Option<i64>> = HashMap::new();
    for v in &videos {
        if let Some(id) = v.tmdb_id {
            known
                .entry((&v.kind, &v.match_key))
                .and_modify(|k| *k = k.filter(|k| *k == id))
                .or_insert(Some(id));
        }
    }
    let identity = |v: &Video| {
        let episodes = v.episodes.as_deref().unwrap_or_default();
        let own = known.get(&(v.kind.as_str(), v.match_key.as_str()));
        let title = match v.tmdb_id.or(own.copied().flatten()) {
            // Specials without a number get one in each library, so they can't be compared.
            _ if v.season == Some(0) => format!("title {}", v.title),
            Some(id) => format!("tmdb {id}"),
            None if v.match_key.starts_with('|') => format!("title {}", v.title),
            None => format!("name {}", v.match_key),
        };
        format!("{} {title} {episodes} {}", v.kind, part(&v.path))
    };
    let mut same: HashMap<String, Vec<usize>> = HashMap::new();
    for (i, v) in videos.iter().enumerate() {
        same.entry(identity(v)).or_default().push(i);
        if v.size > 0 && v.duration > 0 {
            same.entry(format!("file {} {}", v.size, v.duration))
                .or_default()
                .push(i);
        }
    }
    let mut parent: Vec<usize> = (0..videos.len()).collect();
    fn root(parent: &mut [usize], mut i: usize) -> usize {
        while parent[i] != i {
            parent[i] = parent[parent[i]];
            i = parent[i];
        }
        i
    }
    for list in same.values().filter(|l| l.len() > 1) {
        // A trailer or a sample has the name of its film, but isn't a copy of it.
        let longest = list.iter().map(|&i| videos[i].duration).max().unwrap_or(0);
        let whole: Vec<usize> = list
            .iter()
            .copied()
            .filter(|&i| videos[i].duration == 0 || videos[i].duration * 10 >= longest * 7)
            .collect();
        for w in whole.windows(2) {
            let (a, b) = (root(&mut parent, w[0]), root(&mut parent, w[1]));
            parent[a.max(b)] = a.min(b);
        }
    }
    let mut groups: HashMap<usize, Vec<Video>> = HashMap::new();
    for (i, v) in videos.into_iter().enumerate() {
        groups.entry(root(&mut parent, i)).or_default().push(v);
    }
    let mut groups: Vec<Vec<Video>> = groups
        .into_values()
        .filter(|g| g.len() > 1 && category.is_none_or(|c| g.iter().any(|v| v.category == c)))
        .collect();
    groups.sort_by_cached_key(|g| (!identical(g), -spare(g), g[0].id));
    groups
}

/// The same size and length, to the byte and the millisecond.
fn identical(g: &[Video]) -> bool {
    g[0].duration > 0
        && g.iter()
            .all(|v| (v.size, v.duration) == (g[0].size, g[0].duration))
}

/// What would be freed keeping the largest one.
fn spare(g: &[Video]) -> i64 {
    g.iter().map(|v| v.size).sum::<i64>() - g.iter().map(|v| v.size).max().unwrap_or(0)
}

async fn find(app: &AppState, category: Option<&str>) -> ApiResult<Vec<Vec<Video>>> {
    let all: sqlx::types::Json<Vec<Video>> = sqlx::query_scalar(
        "SELECT json_group_array(json_object('id', id, 'path', path, 'size', size, 'duration', duration_ms, 'title', title_id,
            'kind', kind, 'category', category, 'match_key', match_key, 'tmdb_id', tmdb_id, 'episodes', episodes, 'season', season))
         FROM (SELECT f.id, f.path, f.size, f.duration_ms, t.id AS title_id, t.kind, t.category, t.match_key,
                CASE WHEN t.match_state = 'matched' THEN t.tmdb_id END AS tmdb_id,
                group_concat(e.season || 'x' || e.number, ',' ORDER BY e.season, e.number) AS episodes, min(e.season) AS season
            FROM title_files x JOIN files f ON f.id = x.file_id JOIN titles t ON t.id = x.title_id
            LEFT JOIN episodes e ON e.id = x.episode_id GROUP BY f.id)",
    )
    .fetch_one(&app.db)
    .await?;
    let category = category.map(String::from);
    Ok(tokio::task::spawn_blocking(move || sets(all.0, category.as_deref())).await?)
}

/// Groups of videos of the same film or episode. The first of each is the one worth keeping: the
/// one with the most detail that can be read.
pub async fn duplicates(State(app): State<AppState>, Query(q): Query<Of>) -> JsonResult {
    let groups = find(&app, q.category.as_deref()).await?;
    let shown = &groups[..groups.len().min(100)];
    let ids: Vec<i64> = shown.iter().flatten().map(|v| v.id).collect();
    let mut files: HashMap<i64, Value> = sqlx::query(
        "SELECT f.id, f.name, f.path, f.dir, f.size, f.duration_ms, f.scan_error AS error, f.added_at, min(x.quality) AS quality,
            COALESCE((SELECT max(s.value ->> 'height') FROM json_each(f.streams) s WHERE s.value ->> 'kind' = 'video'), 0) AS height,
            (SELECT s.value ->> 'codec' FROM json_each(f.streams) s WHERE s.value ->> 'kind' = 'video' LIMIT 1) AS codec,
            COALESCE(max(p.watched), 0) AS \"watched:bool\", COALESCE(max(p.position_ms), 0) AS position_ms,
            t.id AS title_id, t.title, t.year, t.poster, t.category, t.match_state = 'matched' AS \"matched:bool\",
            min(e.season) AS season, group_concat(e.number, '-' ORDER BY e.number) AS episode, min(e.name) AS episode_name
         FROM files f JOIN title_files x ON x.file_id = f.id JOIN titles t ON t.id = x.title_id
         LEFT JOIN episodes e ON e.id = x.episode_id LEFT JOIN playback_progress p ON p.file_id = f.id
         WHERE f.id IN (SELECT value FROM json_each($1)) GROUP BY f.id",
    )
    .bind(db::list(&ids))
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?
    .into_iter()
    .filter_map(|f| Some((f["id"].as_i64()?, f)))
    .collect();
    let list: Vec<Value> = shown
        .iter()
        .filter_map(|g| {
            let mut own: Vec<Value> = g.iter().filter_map(|v| files.remove(&v.id)).collect();
            own.sort_by_cached_key(|f| {
                let n = |key: &str| f[key].as_i64().unwrap_or(0);
                (
                    !f["error"].is_null(),
                    -n("height"),
                    -n("size"),
                    f["matched"] != json!(true),
                    f["added_at"].as_str().unwrap_or_default().to_string(),
                    n("id"),
                )
            });
            // Deleted while this was being made.
            (own.len() > 1).then(|| json!({ "identical": identical(g), "files": own }))
        })
        .collect();
    Ok(Json(json!({
        "groups": list, "total": groups.len(),
        "copies": groups.iter().map(|g| g.len() - 1).sum::<usize>(),
        "bytes": groups.iter().map(|g| spare(g)).sum::<i64>(),
    })))
}

#[derive(Deserialize)]
pub struct Choice {
    keep: i64,
    remove: Vec<i64>,
}

/// Moves the other versions to the trash. What was watched passes to the one that stays.
pub async fn remove(State(app): State<AppState>, Json(b): Json<Choice>) -> JsonResult {
    // Two requests at once could each delete the file the other one keeps.
    let _guard = app.lock("duplicates".into()).await;
    let groups = find(&app, None).await?;
    let group = groups
        .iter()
        .find(|g| g.iter().any(|v| v.id == b.keep))
        .ok_or_else(|| AppError::Conflict("It no longer has other versions".into()))?;
    if b.remove.contains(&b.keep) || !b.remove.iter().all(|id| group.iter().any(|v| v.id == *id)) {
        return Err(AppError::Conflict(
            "They are no longer versions of the same video".into(),
        ));
    }
    let (raw, error): (String, Option<String>) =
        sqlx::query_as("SELECT path, scan_error FROM files WHERE id = $1")
            .bind(b.keep)
            .fetch_one(&app.db)
            .await?;
    let gone =
        || AppError::Conflict("The video to keep can't be read, so nothing was deleted".into());
    let kept = app.roots.existing(&raw).map_err(|_| gone())?;
    let size = tokio::fs::metadata(&kept).await.map_or(0, |m| m.len());
    if size == 0 || error.is_some() {
        return Err(gone());
    }
    let (mut removed, mut failed, mut paths) = (0, Vec::new(), Vec::<PathBuf>::new());
    for v in group.iter().filter(|v| b.remove.contains(&v.id)) {
        // The same file reached through two folders isn't a copy.
        let result = if app.roots.existing(&v.path).is_ok_and(|p| p == kept) {
            Err(AppError::Conflict(
                "It is the same file as the one to keep".into(),
            ))
        } else {
            trash::discard(&app, &v.path, &mut paths).await
        };
        match result {
            Ok(()) => {
                removed += 1;
                inherit(&app, b.keep, v.id).await?;
            }
            Err(e) => failed.push(json!({ "id": v.id, "error": e.message() })),
        }
    }
    if !paths.is_empty() {
        scanner::refresh_paths(&app, paths).await?;
        app.invalidate();
    }
    Ok(Json(json!({ "removed": removed, "failed": failed })))
}

async fn inherit(app: &AppState, keep: i64, from: i64) -> ApiResult<()> {
    let mut tx = app.db.begin().await?;
    sqlx::query(
        "INSERT INTO playback_progress (file_id, position_ms, watched, updated_at)
         SELECT $1, position_ms, watched, updated_at FROM playback_progress WHERE file_id = $2
         ON CONFLICT (file_id) DO UPDATE SET watched = playback_progress.watched OR EXCLUDED.watched",
    )
    .bind(keep)
    .bind(from)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "UPDATE titles SET watchlist_at = COALESCE(watchlist_at,
            (SELECT max(t.watchlist_at) FROM title_files x JOIN titles t ON t.id = x.title_id WHERE x.file_id = $2))
         WHERE id IN (SELECT title_id FROM title_files WHERE file_id = $1)",
    )
    .bind(keep)
    .bind(from)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(())
}

/// Titles and episodes that TMDB doesn't know, and files that can't be read. What was edited by
/// hand isn't here: it already says what the user wants.
pub async fn unrecognized(State(app): State<AppState>, Query(q): Query<Of>) -> JsonResult {
    let mut found = sqlx::query(
        "WITH own AS (SELECT * FROM titles WHERE $1 IS NULL OR category = $1),
         unknown AS MATERIALIZED (SELECT * FROM own WHERE match_state = 'unmatched' AND NOT locked),
         -- Everything that is taken from there is missing.
         strange AS MATERIALIZED (SELECT e.*, t.title AS show FROM own t JOIN episodes e ON e.title_id = t.id
            WHERE t.match_state = 'matched' AND t.tmdb_id IS NOT NULL AND NOT t.locked AND NOT e.locked AND e.looked_up
              AND e.overview IS NULL AND e.still IS NULL AND e.air_date IS NULL AND e.runtime IS NULL
              AND EXISTS (SELECT 1 FROM title_files x WHERE x.episode_id = e.id)),
         broken AS MATERIALIZED (SELECT f.id, f.name, f.path, f.scan_error, min(x.title_id) AS title_id FROM own t
            JOIN title_files x ON x.title_id = t.id JOIN files f ON f.id = x.file_id WHERE f.scan_error IS NOT NULL GROUP BY f.id)
         SELECT
            (SELECT json_group_array(json_object('id', u.id, 'title', u.title, 'year', u.year, 'kind', u.kind, 'category', u.category,
                'parsed_title', u.parsed_title, 'parsed_year', u.parsed_year,
                'files', (SELECT count(DISTINCT file_id) FROM title_files WHERE title_id = u.id),
                'file', (SELECT min(file_id) FROM title_files WHERE title_id = u.id),
                'path', (SELECT f.path FROM title_files x JOIN files f ON f.id = x.file_id WHERE x.title_id = u.id ORDER BY f.id LIMIT 1))
                ORDER BY u.sort_title, u.id) FROM (SELECT * FROM unknown ORDER BY sort_title, id LIMIT 500) u) AS \"titles:json\",
            (SELECT count(*) FROM unknown) AS total,
            (SELECT json_group_array(json_object('id', s.id, 'title_id', s.title_id, 'show', s.show, 'season', s.season, 'number', s.number,
                'name', s.name, 'path', (SELECT f.path FROM title_files x JOIN files f ON f.id = x.file_id WHERE x.episode_id = s.id LIMIT 1),
                'file', (SELECT min(file_id) FROM title_files WHERE episode_id = s.id))
                ORDER BY s.show, s.title_id, s.season, s.number)
                FROM (SELECT * FROM strange ORDER BY show, title_id, season, number LIMIT 500) s) AS \"episodes:json\",
            (SELECT count(*) FROM strange) AS episodes_total,
            (SELECT json_group_array(json_object('id', id, 'name', name, 'path', path, 'error', scan_error, 'title_id', title_id) ORDER BY path)
                FROM (SELECT * FROM broken ORDER BY path LIMIT 500)) AS \"unreadable:json\",
            (SELECT count(*) FROM own WHERE match_state = 'pending' AND NOT locked) AS pending",
    )
    .bind(q.category)
    .try_map(db::object)
    .fetch_one(&app.db)
    .await?;
    // Without a key nothing is looked up, so everything would be here.
    found["searchable"] = json!(app.tmdb().key.is_some());
    Ok(Json(found))
}

#[derive(Deserialize)]
pub struct Fine {
    #[serde(default)]
    titles: Vec<i64>,
    #[serde(default)]
    episodes: Vec<i64>,
}

/// Leaves them as they are: they won't be looked up nor listed again.
pub async fn accept(State(app): State<AppState>, Json(b): Json<Fine>) -> JsonResult {
    for (table, ids) in [("titles", &b.titles), ("episodes", &b.episodes)] {
        sqlx::query(&format!(
            "UPDATE {table} SET locked = true WHERE id IN (SELECT value FROM json_each($1))"
        ))
        .bind(db::list(ids))
        .execute(&app.db)
        .await?;
    }
    app.invalidate();
    app.events.send(Event::LibraryChanged { library_id: 0 });
    Ok(Json(json!({ "ok": true })))
}

pub fn router() -> axum::Router<AppState> {
    use axum::routing;
    axum::Router::new()
        .route("/videos/duplicates", routing::get(duplicates))
        .route("/videos/duplicates/remove", routing::post(remove))
        .route("/videos/unrecognized", routing::get(unrecognized))
        .route("/videos/unrecognized/accept", routing::post(accept))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn film(id: i64, path: &str, key: &str, tmdb_id: Option<i64>, minutes: i64) -> Video {
        Video {
            id,
            path: path.into(),
            size: id * 1000,
            duration: minutes * 60_000,
            title: id,
            kind: "movie".into(),
            category: "movies".into(),
            match_key: key.into(),
            tmdb_id,
            ..Default::default()
        }
    }
    fn ids(groups: Vec<Vec<Video>>) -> Vec<Vec<i64>> {
        let mut all: Vec<Vec<i64>> = groups
            .iter()
            .map(|g| g.iter().map(|v| v.id).collect())
            .collect();
        all.iter_mut().for_each(|g| g.sort());
        all.sort();
        all
    }

    #[test]
    fn versions_of_films() {
        let found = sets(
            vec![
                film(1, "/a/Dune (2021).mkv", "dune|2021", Some(7), 155),
                // Recognised with another name.
                film(2, "/b/Duna 4K.mkv", "duna|", Some(7), 156),
                // Not recognised, but it is called the same.
                film(3, "/c/Dune (2021).avi", "dune|2021", None, 150),
                // A trailer, another film, and two halves.
                film(4, "/a/Dune (2021)-trailer.mkv", "dune|2021", Some(7), 2),
                film(5, "/a/Dune (1984).mkv", "dune|1984", Some(8), 137),
                film(6, "/a/Heat cd1.avi", "heat|", None, 80),
                film(7, "/a/Heat cd2.avi", "heat|", None, 85),
                // In two libraries, but only one file.
                film(8, "/a/Dune (1984).mkv", "dune|1984", Some(8), 137),
            ],
            None,
        );
        assert_eq!(ids(found), [[1, 2, 3]]);
    }

    #[test]
    fn same_file_with_another_name() {
        let mut copy = film(2, "/b/xyz.mkv", "xyz|", None, 100);
        copy.size = 1000;
        copy.category = "documentaries".into();
        let all = vec![film(1, "/a/Heat.mkv", "heat|", Some(3), 100), copy];
        assert!(identical(&sets(all.clone(), None)[0]));
        assert_eq!(sets(all.clone(), Some("documentaries")).len(), 1);
        assert_eq!(sets(all, Some("shows")).len(), 0);
    }

    #[test]
    fn versions_of_episodes() {
        let episode = |id: i64, title: i64, episodes: &str, season: i64| Video {
            kind: "show".into(),
            title,
            episodes: Some(episodes.into()),
            season: Some(season),
            ..film(id, &format!("/tv/{id}.mkv"), "show|", None, 40)
        };
        let found = sets(
            vec![
                episode(1, 1, "1x1", 1),
                episode(2, 2, "1x1", 1),
                // Has another episode that would be lost.
                episode(3, 1, "1x1,1x2", 1),
                episode(4, 1, "0x1", 0),
                episode(5, 2, "0x1", 0),
                episode(6, 1, "0x1", 0),
            ],
            None,
        );
        assert_eq!(ids(found), [[1, 2], [4, 6]]);
    }
}
