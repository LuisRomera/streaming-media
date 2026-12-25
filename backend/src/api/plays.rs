//! What has been listened to, the same in every client, and the playlists made from it.
use super::{as_json, hot, music::ALBUM, music::TRACK, JsonResult};
use crate::{error::AppError, state::AppState};
use axum::{
    extract::{Path, State},
    Json,
};
use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
pub struct Play {
    id: i64,
    /// When it was, for what was heard without a connection.
    at: Option<DateTime<Utc>>,
}

#[derive(Deserialize)]
pub struct Plays {
    plays: Vec<Play>,
}

pub async fn add(State(app): State<AppState>, Json(b): Json<Plays>) -> JsonResult {
    if b.plays.len() > 1000 {
        return Err(AppError::bad("Too many plays in one request"));
    }
    let now = Utc::now();
    let (ids, dates): (Vec<i64>, Vec<DateTime<Utc>>) = b
        .plays
        .iter()
        .map(|p| (p.id, p.at.unwrap_or(now).min(now)))
        .unzip();
    // Sending the same ones again, after losing the answer, doesn't count them twice.
    let saved = sqlx::query(
        "INSERT INTO plays (file_id, played_at)
         SELECT t.file_id, p.at FROM unnest($1::bigint[], $2::timestamptz[]) AS p(id, at)
         JOIN tracks t ON t.file_id = p.id ON CONFLICT DO NOTHING",
    )
    .bind(ids)
    .bind(dates)
    .execute(&app.db)
    .await?
    .rows_affected();
    app.hot.invalidate("music-history").await;
    app.hot.invalidate("music-mixes").await;
    Ok(Json(json!({ "saved": saved })))
}

struct Mix {
    id: &'static str,
    name: &'static str,
    /// Selects `file_id` and `rank`, the order in the list.
    sql: &'static str,
}

const MIXES: [Mix; 6] = [
    Mix {
        id: "recent",
        name: "Recently Played",
        sql: "SELECT file_id, row_number() OVER (ORDER BY max(played_at) DESC, file_id) AS rank FROM plays GROUP BY file_id",
    },
    Mix {
        id: "month",
        name: "Most Played This Month",
        sql: "SELECT file_id, row_number() OVER (ORDER BY count(*) DESC, max(played_at) DESC, file_id) AS rank
              FROM plays WHERE played_at > now() - interval '30 days' GROUP BY file_id",
    },
    Mix {
        id: "top",
        name: "Most Played",
        sql: "SELECT file_id, row_number() OVER (ORDER BY count(*) DESC, max(played_at) DESC, file_id) AS rank
              FROM plays GROUP BY file_id",
    },
    Mix {
        id: "forgotten",
        name: "Forgotten Favorites",
        sql: "SELECT file_id, row_number() OVER (ORDER BY count(*) DESC, max(played_at), file_id) AS rank
              FROM plays GROUP BY file_id HAVING count(*) >= 3 AND max(played_at) < now() - interval '90 days'",
    },
    // Another selection every day.
    Mix {
        id: "unplayed",
        name: "Never Played",
        sql: "SELECT u.file_id, row_number() OVER (ORDER BY md5(u.file_id::text || current_date::text)) AS rank
              FROM tracks u WHERE EXISTS (SELECT 1 FROM plays)
              AND NOT EXISTS (SELECT 1 FROM plays p WHERE p.file_id = u.file_id)",
    },
    Mix {
        id: "added",
        name: "Recently Added",
        sql: "SELECT u.file_id, row_number() OVER (ORDER BY f.added_at DESC, u.file_id) AS rank
              FROM tracks u JOIN files f ON f.id = u.file_id",
    },
];

async fn tracks(app: &AppState, mix: &Mix, limit: i64) -> sqlx::Result<Vec<Value>> {
    sqlx::query_scalar(&as_json(&format!(
        "SELECT {TRACK} JOIN (SELECT * FROM ({}) m ORDER BY rank LIMIT $1) m ON m.file_id = t.file_id ORDER BY m.rank",
        mix.sql
    )))
    .bind(limit)
    .fetch_all(&app.db)
    .await
}

pub async fn history(State(app): State<AppState>) -> JsonResult {
    hot(&app, "music-history".into(), async {
        let albums = as_json(&format!(
            "SELECT {ALBUM} JOIN (SELECT t.album_id, max(p.played_at) AS at FROM plays p JOIN tracks t ON t.file_id = p.file_id
                GROUP BY t.album_id ORDER BY 2 DESC LIMIT 20) p ON p.album_id = a.id ORDER BY p.at DESC"
        ));
        let (recent, top, albums) = tokio::try_join!(
            tracks(&app, &MIXES[0], 30),
            tracks(&app, &MIXES[1], 30),
            sqlx::query_scalar::<_, Value>(&albums).fetch_all(&app.db),
        )?;
        Ok(json!({ "recent": recent, "top": top, "albums": albums }))
    })
    .await
}

/// Playlists that fill themselves. Empty ones are left out.
pub async fn mixes(State(app): State<AppState>) -> JsonResult {
    hot(&app, "music-mixes".into(), async {
        let mut found = Vec::new();
        for mix in &MIXES {
            let (count, cover): (i64, Option<String>) = sqlx::query_as(&format!(
                "SELECT count(*), (array_agg(a.cover ORDER BY m.rank) FILTER (WHERE a.cover IS NOT NULL))[1]
                 FROM (SELECT * FROM ({}) m ORDER BY rank LIMIT 100) m JOIN tracks t ON t.file_id = m.file_id
                 JOIN albums a ON a.id = t.album_id",
                mix.sql
            ))
            .fetch_one(&app.db)
            .await?;
            if count > 0 {
                found.push(json!({ "id": mix.id, "name": mix.name, "tracks": count, "cover": cover }));
            }
        }
        Ok(json!(found))
    })
    .await
}

pub async fn mix(State(app): State<AppState>, Path(id): Path<String>) -> JsonResult {
    let mix = MIXES
        .iter()
        .find(|m| m.id == id)
        .ok_or(AppError::NotFound)?;
    let tracks = tracks(&app, mix, 100).await?;
    Ok(Json(
        json!({ "id": mix.id, "name": mix.name, "tracks": tracks }),
    ))
}
