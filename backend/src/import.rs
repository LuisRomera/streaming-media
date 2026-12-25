//! Copies the PostgreSQL database of earlier versions, once, the first time this one starts.
//!
//! PostgreSQL is only read, so it is possible to go back. Everything keeps its id, because the
//! thumbnails and the links that the clients keep depend on them.
use crate::db::{self, FILE, MIGRATOR};
use anyhow::{bail, ensure, Context, Result};
use chrono::{DateTime, NaiveDateTime, Utc};
use futures::TryStreamExt;
use serde_json::Value;
use sqlx::{
    postgres::{PgArguments, PgPoolOptions, PgRow},
    query::Query,
    sqlite::{SqliteArguments, SqliteConnectOptions, SqliteJournalMode},
    Connection, PgConnection, Postgres, Row, Sqlite, SqliteConnection,
};
use std::{path::Path, time::Duration};

/// In the order in which they are copied: the triggers of a photo look at the rules, and at its
/// file and library.
const TABLES: [&str; 27] = [
    "settings",
    "sessions",
    "libraries",
    "library_folders",
    "files",
    "photo_undated_rules",
    "photo_settings",
    "photos",
    "photo_albums",
    "photo_album_items",
    "shares",
    "titles",
    "seasons",
    "episodes",
    "title_files",
    "playback_progress",
    "subtitles",
    "artists",
    "albums",
    "tracks",
    "playlists",
    "playlist_items",
    "plays",
    "uploads",
    "trash",
    "radios",
    "_sqlx_migrations",
];
/// Last migration of the versions that used PostgreSQL.
const LAST: i64 = 10;

/// Creates the database from the one at `url`. It only gets its name once it is complete.
pub async fn run(url: &str, data_dir: &Path) -> Result<()> {
    let unfinished = data_dir.join(format!("{FILE}.importing"));
    for end in ["", "-journal"] {
        let old = data_dir.join(format!("{FILE}.importing{end}"));
        if old.exists() {
            std::fs::remove_file(&old).with_context(|| format!("removing {old:?}"))?;
        }
    }
    tracing::info!("copying the PostgreSQL database; it isn't modified");
    copy(url, &unfinished).await.context(
        "The data couldn't be copied from PostgreSQL, so the server doesn't start and nothing has \
         changed. Check DATABASE_URL and that PostgreSQL is running. To start without the earlier \
         data, leave DATABASE_URL empty",
    )?;
    std::fs::rename(&unfinished, data_dir.join(FILE))?;
    tracing::info!("the data has been copied; PostgreSQL is no longer needed");
    Ok(())
}

/// Waits for a server that is still starting.
async fn connect(url: &str) -> Result<sqlx::PgPool> {
    let options = PgPoolOptions::new()
        .max_connections(1)
        .acquire_timeout(Duration::from_secs(10));
    let mut attempt = 0;
    loop {
        match options.clone().connect(url).await {
            Ok(p) => return Ok(p),
            Err(e @ (sqlx::Error::Io(_) | sqlx::Error::PoolTimedOut)) if attempt < 5 => {
                attempt += 1;
                tracing::warn!("PostgreSQL not reachable yet ({e}); retry {attempt}/5");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
            Err(e) => return Err(e).context("connecting to PostgreSQL"),
        }
    }
}

async fn copy(url: &str, file: &Path) -> Result<()> {
    let pool = connect(url).await?;
    let mut from = pool.acquire().await?;
    // One view of the data, whatever happens meanwhile.
    sqlx::query("BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY")
        .execute(&mut *from)
        .await?;
    let version: i64 =
        sqlx::query_scalar("SELECT max(version) FROM _sqlx_migrations WHERE success")
            .fetch_one(&mut *from)
            .await
            .context("it isn't a database of this server")?;
    ensure!(
        version <= LAST,
        "the database is of a version that isn't known ({version})"
    );

    let mut to = SqliteConnection::connect_with(
        &SqliteConnectOptions::new()
            .filename(file)
            .create_if_missing(true)
            // They are all checked at the end.
            .foreign_keys(false)
            .journal_mode(SqliteJournalMode::Delete),
    )
    .await?;
    MIGRATOR.run(&mut to).await?;
    let mut tx = to.begin().await?;
    for table in TABLES {
        if table != "_sqlx_migrations" {
            table_rows(&mut from, &mut tx, table)
                .await
                .with_context(|| format!("copying {table}"))?;
        }
    }
    unknown(&mut from).await?;
    let broken = sqlx::query("PRAGMA foreign_key_check")
        .fetch_all(&mut *tx)
        .await?;
    ensure!(broken.is_empty(), "{} rows are incomplete", broken.len());
    tx.commit().await?;
    let check: String = sqlx::query_scalar("PRAGMA integrity_check")
        .fetch_one(&mut to)
        .await?;
    ensure!(check == "ok", "the copy is damaged: {check}");
    sqlx::query("ANALYZE").execute(&mut to).await?;
    to.close().await?;
    sqlx::query("ROLLBACK").execute(&mut *from).await?;
    Ok(())
}

/// Stops if there is some table that would be left behind.
async fn unknown(from: &mut PgConnection) -> Result<()> {
    let tables: Vec<String> = sqlx::query_scalar(
        "SELECT table_name::text FROM information_schema.tables
         WHERE table_schema = current_schema() AND table_type = 'BASE TABLE'",
    )
    .fetch_all(from)
    .await?;
    if let Some(t) = tables.iter().find(|t| !TABLES.contains(&t.as_str())) {
        // The database may be shared with other programs.
        tracing::warn!("the table {t} isn't of this server and hasn't been copied");
    }
    Ok(())
}

#[derive(Clone, Copy)]
enum Kind {
    Integer,
    Real,
    Boolean,
    Bytes,
    Moment,
    Local,
    /// Text, and what PostgreSQL writes in the same way as this server.
    Text,
}

/// How a column is read from PostgreSQL; `None` for those that are worked out from others.
fn reading(name: &str, kind: &str) -> Option<(Kind, String)> {
    Some(match kind {
        "smallint" | "integer" | "bigint" => (Kind::Integer, format!("{name}::bigint")),
        "real" | "double precision" => (Kind::Real, format!("{name}::double precision")),
        "boolean" => (Kind::Boolean, name.into()),
        "bytea" => (Kind::Bytes, name.into()),
        "timestamp with time zone" => (Kind::Moment, name.into()),
        "timestamp without time zone" => (Kind::Local, name.into()),
        "ARRAY" => (Kind::Text, format!("to_jsonb({name})::text")),
        "text" => (Kind::Text, name.into()),
        "date" => (Kind::Text, format!("to_char({name}, 'YYYY-MM-DD')")),
        "jsonb" | "uuid" => (Kind::Text, format!("{name}::text")),
        _ => return None,
    })
}

type Insert<'q> = Query<'q, Sqlite, SqliteArguments<'q>>;

fn bind<'q>(insert: Insert<'q>, row: &PgRow, i: usize, kind: Kind) -> sqlx::Result<Insert<'q>> {
    Ok(match kind {
        Kind::Integer => insert.bind(row.try_get::<Option<i64>, _>(i)?),
        Kind::Real => insert.bind(row.try_get::<Option<f64>, _>(i)?),
        Kind::Boolean => insert.bind(row.try_get::<Option<bool>, _>(i)?),
        Kind::Bytes => insert.bind(row.try_get::<Option<Vec<u8>>, _>(i)?),
        Kind::Moment => insert.bind(row.try_get::<Option<DateTime<Utc>>, _>(i)?.map(db::utc)),
        Kind::Local => insert.bind(row.try_get::<Option<NaiveDateTime>, _>(i)?.map(db::local)),
        Kind::Text => insert.bind(row.try_get::<Option<String>, _>(i)?),
    })
}

async fn table_rows(from: &mut PgConnection, to: &mut SqliteConnection, table: &str) -> Result<()> {
    let old: Vec<(String, String)> = sqlx::query_as(
        "SELECT column_name::text, data_type::text FROM information_schema.columns
         WHERE table_schema = current_schema() AND table_name = $1 AND is_generated = 'NEVER' ORDER BY ordinal_position",
    )
    .bind(table)
    .fetch_all(&mut *from)
    .await?;
    if old.is_empty() {
        // Newer than that database: it stays as it is made.
        return Ok(());
    }
    let new: Vec<String> = sqlx::query_scalar("SELECT name FROM pragma_table_info($1)")
        .bind(table)
        .fetch_all(&mut *to)
        .await?;
    let mut kinds = Vec::new();
    let (mut names, mut reads) = (Vec::new(), Vec::new());
    for (name, kind) in &old {
        match reading(name, kind) {
            Some((kind, read)) if new.contains(name) => {
                kinds.push(kind);
                names.push(name.as_str());
                reads.push(read);
            }
            None if kind == "tsvector" => {}
            _ => bail!("the column {name} ({kind}) isn't known"),
        }
    }
    // Some tables come with rows.
    sqlx::query(&format!("DELETE FROM {table}"))
        .execute(&mut *to)
        .await?;
    let places: Vec<String> = (1..=names.len()).map(|n| format!("${n}")).collect();
    let insert = format!(
        "INSERT INTO {table} ({}) VALUES ({})",
        names.join(", "),
        places.join(", ")
    );
    let select = format!("SELECT {} FROM {table}", reads.join(", "));
    let mut copied = 0i64;
    {
        let rows: Query<'_, Postgres, PgArguments> = sqlx::query(&select);
        let mut rows = rows.fetch(&mut *from);
        while let Some(row) = rows.try_next().await? {
            let mut q = sqlx::query(&insert);
            for (i, kind) in kinds.iter().enumerate() {
                q = if (table, names[i]) == ("trash", "kept") {
                    q.bind(kept(&row.try_get::<String, _>(i)?)?)
                } else {
                    bind(q, &row, i, *kind)?
                };
            }
            q.execute(&mut *to).await?;
            copied += 1;
            if copied % 50_000 == 0 {
                tracing::info!("{table}: {copied} rows");
            }
        }
    }
    let count = format!("SELECT count(*) FROM {table}");
    let there: i64 = sqlx::query_scalar(&count).fetch_one(&mut *from).await?;
    let here: i64 = sqlx::query_scalar(&count).fetch_one(&mut *to).await?;
    ensure!(
        there == here,
        "there are {there} rows and {here} were copied"
    );

    // Ids that were used and deleted aren't used again either.
    let sequence: Option<String> = if new.iter().any(|n| n == "id") {
        sqlx::query_scalar(
            "SELECT pg_get_serial_sequence($1, column_name) FROM information_schema.columns
             WHERE table_schema = current_schema() AND table_name = $1 AND column_name = 'id' AND data_type = 'bigint'",
        )
        .bind(table)
        .fetch_optional(&mut *from)
        .await?
        .flatten()
    } else {
        None
    };
    if let Some(sequence) = sequence {
        let last: i64 = sqlx::query_scalar(&format!(
            "SELECT CASE WHEN is_called THEN last_value ELSE last_value - 1 END FROM {sequence}"
        ))
        .fetch_one(&mut *from)
        .await?;
        sqlx::query("DELETE FROM sqlite_sequence WHERE name = $1")
            .bind(table)
            .execute(&mut *to)
            .await?;
        sqlx::query(&format!(
            "INSERT INTO sqlite_sequence (name, seq) SELECT $1, max($2, COALESCE(max(id), 0)) FROM {table}"
        ))
        .bind(table)
        .bind(last)
        .execute(&mut *to)
        .await?;
    }
    if copied > 0 {
        tracing::info!("{table}: {copied} rows copied");
    }
    Ok(())
}

/// What was kept of the files in the trash, with its dates written as the rest.
fn kept(json: &str) -> Result<String> {
    fn dates(v: &mut Value) {
        match v {
            Value::String(s) => {
                if let Ok(t) = DateTime::parse_from_rfc3339(s) {
                    *s = db::utc(t.into());
                }
            }
            Value::Array(l) => l.iter_mut().for_each(dates),
            Value::Object(o) => o.values_mut().for_each(dates),
            _ => {}
        }
    }
    let mut v: Value = serde_json::from_str(json)?;
    dates(&mut v);
    Ok(v.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn every_table_is_copied() {
        let mut c = SqliteConnection::connect("sqlite::memory:").await.unwrap();
        MIGRATOR.run(&mut c).await.unwrap();
        let mut made: Vec<String> = sqlx::query_scalar(
            "SELECT name FROM pragma_table_list WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
        )
        .fetch_all(&mut c)
        .await
        .unwrap();
        made.sort();
        let mut copied = TABLES.to_vec();
        copied.sort();
        assert_eq!(made, copied);
    }

    #[test]
    fn dates_in_the_trash() {
        let old = r#"[{"path": "", "plays": ["2026-01-31T21:15:00.12+01:00"], "corrected_at": "2026-01-31T20:15:00"}]"#;
        assert_eq!(
            kept(old).unwrap(),
            r#"[{"corrected_at":"2026-01-31T20:15:00","path":"","plays":["2026-01-31T20:15:00.120+00:00"]}]"#
        );
    }
}
