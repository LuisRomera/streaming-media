//! What has been listened to, the same in every client, and the playlists made from it.
use super::{hot, music::ALBUM, music::TRACK, JsonResult};
use crate::{daily, db, error::AppError, now, state::AppState};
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
    let plays: Vec<(i64, String)> = b
        .plays
        .iter()
        .map(|p| (p.id, db::utc(p.at.unwrap_or(now).min(now))))
        .collect();
    // Sending the same ones again, after losing the answer, doesn't count them twice.
    let saved = sqlx::query(
        "INSERT INTO plays (file_id, played_at)
         SELECT t.file_id, p.value ->> 1 FROM json_each($1) p
         JOIN tracks t ON t.file_id = p.value ->> 0 WHERE true ON CONFLICT DO NOTHING",
    )
    .bind(db::list(&plays))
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
    /// Selects `file_id`, in the order of the list. A limit is added at the end.
    sql: &'static str,
}

const MIXES: [Mix; 6] = [
    Mix {
        id: "recent",
        name: "Recently Played",
        sql: "SELECT file_id FROM plays GROUP BY file_id ORDER BY max(played_at) DESC, file_id",
    },
    Mix {
        id: "month",
        name: "Most Played This Month",
        sql: concat!(
            "SELECT file_id FROM plays WHERE played_at > ",
            now!("-30 days"),
            " GROUP BY file_id ORDER BY count(*) DESC, max(played_at) DESC, file_id"
        ),
    },
    Mix {
        id: "top",
        name: "Most Played",
        sql: "SELECT file_id FROM plays GROUP BY file_id ORDER BY count(*) DESC, max(played_at) DESC, file_id",
    },
    Mix {
        id: "forgotten",
        name: "Forgotten Favorites",
        sql: concat!(
            "SELECT file_id FROM plays GROUP BY file_id HAVING count(*) >= 3 AND max(played_at) < ",
            now!("-90 days"),
            " ORDER BY count(*) DESC, max(played_at), file_id"
        ),
    },
    // Another selection every day.
    Mix {
        id: "unplayed",
        name: "Never Played",
        sql: concat!(
            "SELECT u.file_id FROM tracks u WHERE EXISTS (SELECT 1 FROM plays)
             AND NOT EXISTS (SELECT 1 FROM plays p WHERE p.file_id = u.file_id) ORDER BY ",
            daily!("u.file_id")
        ),
    },
    Mix {
        id: "added",
        name: "Recently Added",
        sql: "SELECT u.file_id FROM tracks u JOIN files f ON f.id = u.file_id ORDER BY f.added_at DESC, u.file_id",
    },
];

async fn tracks(app: &AppState, mix: &Mix, limit: i64) -> sqlx::Result<Vec<Value>> {
    sqlx::query(&format!(
        "SELECT {TRACK} JOIN (SELECT file_id, row_number() OVER () AS rank FROM ({} LIMIT $1)) m ON m.file_id = t.file_id ORDER BY m.rank",
        mix.sql
    ))
    .bind(limit).try_map(db::object)
    .fetch_all(&app.db)
    .await
}

pub async fn history(State(app): State<AppState>) -> JsonResult {
    hot(&app, "music-history".into(), async {
        let albums = format!(
            "SELECT {ALBUM} JOIN (SELECT t.album_id, max(p.played_at) AS at FROM plays p JOIN tracks t ON t.file_id = p.file_id
                GROUP BY t.album_id ORDER BY 2 DESC LIMIT 20) p ON p.album_id = a.id ORDER BY p.at DESC"
        );
        let (recent, top, albums) = tokio::try_join!(
            tracks(&app, &MIXES[0], 30),
            tracks(&app, &MIXES[1], 30),
            sqlx::query(&albums).try_map(db::object).fetch_all(&app.db),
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
                "WITH m AS MATERIALIZED (SELECT file_id, row_number() OVER () AS rank FROM ({} LIMIT 100))
                 SELECT (SELECT count(*) FROM m), (SELECT a.cover FROM m JOIN tracks t ON t.file_id = m.file_id
                    JOIN albums a ON a.id = t.album_id WHERE a.cover IS NOT NULL ORDER BY m.rank LIMIT 1)",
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
