//! Database file, migrations and shared queries.
use anyhow::{Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use chrono::{DateTime, NaiveDateTime, SecondsFormat, SubsecRound, Utc};
use futures::{future::BoxFuture, stream::BoxStream};
use serde::{de::DeserializeOwned, Serialize};
use serde_json::{Map, Value};
use sqlx::{
    pool::PoolConnection,
    sqlite::{
        SqliteConnectOptions, SqliteJournalMode, SqlitePool, SqlitePoolOptions, SqliteQueryResult,
        SqliteRow, SqliteStatement, SqliteSynchronous, SqliteTypeInfo,
    },
    types::Json,
    Column, Connection, Describe, Either, Execute, Executor, Row, Sqlite, SqliteConnection,
    Transaction, TypeInfo, ValueRef,
};
use std::{path::Path, time::Duration};

pub static MIGRATOR: sqlx::migrate::Migrator = sqlx::migrate!("./migrations");

/// Name of the database inside `DATA_DIR`.
pub const FILE: &str = "media.db";

/// The current moment in SQL, or one some time away: `now!("-30 days")`. See the conventions in
/// `migrations/0001_init.sql`.
#[macro_export]
macro_rules! now {
    () => {
        "strftime('%Y-%m-%dT%H:%M:%f+00:00', 'now')"
    };
    ($away:literal) => {
        concat!("strftime('%Y-%m-%dT%H:%M:%f+00:00', 'now', '", $away, "')")
    };
}

/// Order in SQL that is another one every day.
#[macro_export]
macro_rules! daily {
    ($id:literal) => {
        concat!(
            "(",
            $id,
            " * 7919 + 104729) * (unixepoch('now') / 86400 % 9973 + 17) % 1000003"
        )
    };
}

/// SQLite writes one thing at a time, so there is a single connection for that, where changes wait
/// for their turn in order. Reading has its own ones and never waits for it.
///
/// Queries can be run on it as on a pool: it sends each one to the right side. While a transaction
/// is open nothing else can be written, so the code in between must only use the transaction.
#[derive(Debug, Clone)]
pub struct Db {
    read: SqlitePool,
    write: SqlitePool,
}

impl Db {
    /// Opens the file, creating it if it doesn't exist, and applies the pending migrations.
    pub async fn open(file: &Path, max_connections: u32) -> Result<Self> {
        let options = SqliteConnectOptions::new()
            .filename(file)
            .create_if_missing(true)
            .journal_mode(SqliteJournalMode::Wal)
            // With the journal above a power cut can lose the last changes, but not damage the file.
            .synchronous(SqliteSynchronous::Normal)
            .foreign_keys(true)
            .busy_timeout(Duration::from_secs(30))
            // In KiB, for each connection. The system also keeps the file in memory while there is room.
            .pragma("cache_size", "-4000")
            .pragma("temp_store", "memory");
        let pool = |max: u32| {
            SqlitePoolOptions::new()
                .max_connections(max)
                .acquire_timeout(Duration::from_secs(60))
                .max_lifetime(None)
        };
        let write = pool(1)
            .idle_timeout(None)
            .connect_with(options.clone().optimize_on_close(true, 400))
            .await
            .with_context(|| {
                format!("opening {file:?}. Its folder must be on a local disk that can be written")
            })?;
        MIGRATOR
            .run(&write)
            .await
            .context("running database migrations")?;
        let read = pool(max_connections.max(2))
            .connect_with(options.pragma("query_only", "1"))
            .await?;
        Ok(Self { read, write })
    }

    pub async fn begin(&self) -> sqlx::Result<Transaction<'static, Sqlite>> {
        self.write.begin_with("BEGIN IMMEDIATE").await
    }

    /// The connection that writes.
    pub async fn acquire(&self) -> sqlx::Result<PoolConnection<Sqlite>> {
        self.write.acquire().await
    }

    pub async fn close(&self) {
        self.read.close().await;
        self.write.close().await;
    }

    fn side(&self, sql: &str) -> &SqlitePool {
        if reads(sql) {
            &self.read
        } else {
            &self.write
        }
    }
}

/// Whether a query only reads. One that is taken for such by mistake fails, because the
/// connections for reading refuse to write.
fn reads(sql: &str) -> bool {
    let sql = sql.trim_start();
    let first = sql.split_whitespace().next().unwrap_or_default();
    first == "SELECT"
        || first == "WITH"
            && !["INSERT INTO", "UPDATE ", "DELETE FROM"]
                .iter()
                .any(|w| sql.contains(w))
}

impl<'p> Executor<'p> for &'_ Db {
    type Database = Sqlite;

    fn fetch_many<'e, 'q: 'e, E>(
        self,
        query: E,
    ) -> BoxStream<'e, sqlx::Result<Either<SqliteQueryResult, SqliteRow>>>
    where
        'p: 'e,
        E: 'q + Execute<'q, Sqlite>,
    {
        self.side(query.sql()).fetch_many(query)
    }

    fn fetch_optional<'e, 'q: 'e, E>(
        self,
        query: E,
    ) -> BoxFuture<'e, sqlx::Result<Option<SqliteRow>>>
    where
        'p: 'e,
        E: 'q + Execute<'q, Sqlite>,
    {
        self.side(query.sql()).fetch_optional(query)
    }

    fn prepare_with<'e, 'q: 'e>(
        self,
        sql: &'q str,
        parameters: &'e [SqliteTypeInfo],
    ) -> BoxFuture<'e, sqlx::Result<SqliteStatement<'q>>>
    where
        'p: 'e,
    {
        self.side(sql).prepare_with(sql, parameters)
    }

    fn describe<'e, 'q: 'e>(self, sql: &'q str) -> BoxFuture<'e, sqlx::Result<Describe<Sqlite>>>
    where
        'p: 'e,
    {
        self.side(sql).describe(sql)
    }
}

/// A moment, as it is stored. Dates from Rust must go through here or [`local`], which leave
/// out what is smaller than a microsecond.
pub fn utc(t: DateTime<Utc>) -> String {
    t.trunc_subsecs(6)
        .to_rfc3339_opts(SecondsFormat::AutoSi, false)
}

/// A date without time zone, as it is stored.
pub fn local(t: NaiveDateTime) -> String {
    t.trunc_subsecs(6)
        .format("%Y-%m-%dT%H:%M:%S%.f")
        .to_string()
}

/// A row as a JSON object, for `.try_map(db::object)`. The columns of the tables declare what
/// they are; calculated ones that aren't a number or a text say it after their name, as in
/// `"done:bool"` or `"list:json"`.
pub fn object(row: SqliteRow) -> sqlx::Result<Value> {
    let mut out = Map::new();
    for column in row.columns() {
        let (name, kind) = column
            .name()
            .split_once(':')
            .unwrap_or((column.name(), column.type_info().name()));
        out.insert(name.into(), value(&row, column.ordinal(), kind)?);
    }
    Ok(Value::Object(out))
}

/// A row with a single column that holds JSON.
pub fn json(row: SqliteRow) -> sqlx::Result<Value> {
    value(&row, 0, "json")
}

/// Writes a copy of the database to a new file. It can be done while the server works.
pub async fn backup(file: &Path, to: &Path) -> Result<()> {
    anyhow::ensure!(file.exists(), "there is no database at {file:?}");
    anyhow::ensure!(!to.exists(), "{to:?} already exists");
    let mut db = existing(file).await?;
    let copied = sqlx::query("VACUUM INTO $1")
        .bind(to.to_str().context("unsupported name")?)
        .execute(&mut db)
        .await;
    if copied.is_err() {
        let _ = std::fs::remove_file(to);
    }
    copied.with_context(|| format!("writing {to:?}"))?;
    Ok(())
}

/// Forgets the password chosen in the web page, and closes every session.
pub async fn reset_password(file: &Path) -> Result<()> {
    anyhow::ensure!(file.exists(), "there is no database at {file:?}");
    let mut db = existing(file).await?;
    sqlx::query("DELETE FROM settings WHERE key = $1")
        .bind(crate::settings::PASSWORD)
        .execute(&mut db)
        .await?;
    sqlx::query("DELETE FROM sessions").execute(&mut db).await?;
    Ok(())
}

async fn existing(file: &Path) -> sqlx::Result<SqliteConnection> {
    let options = SqliteConnectOptions::new()
        .filename(file)
        .busy_timeout(Duration::from_secs(30));
    SqliteConnection::connect_with(&options).await
}

fn value(row: &SqliteRow, i: usize, kind: &str) -> sqlx::Result<Value> {
    let raw = row.try_get_raw(i)?;
    if raw.is_null() {
        return Ok(Value::Null);
    }
    let stored = raw.type_info().into_owned();
    Ok(match (kind, stored.name()) {
        ("bool" | "BOOLEAN", _) => (row.try_get_unchecked::<i64, _>(i)? != 0).into(),
        ("json", _) => serde_json::from_str(row.try_get_unchecked(i)?)
            .map_err(|e| sqlx::Error::Decode(e.into()))?,
        (_, "INTEGER") => row.try_get_unchecked::<i64, _>(i)?.into(),
        (_, "REAL") => real(row.try_get_unchecked(i)?).into(),
        _ => row.try_get_unchecked::<String, _>(i)?.into(),
    })
}

/// SQLite only has long numbers. One that was short, such as an aperture of 1.8, gets its
/// decimals back instead of 1.7999999523162842.
fn real(n: f64) -> f64 {
    let short = n as f32;
    if f64::from(short) == n {
        short.to_string().parse().unwrap_or(n)
    } else {
        n
    }
}

#[derive(Debug, Clone, sqlx::FromRow, Serialize)]
pub struct Library {
    pub id: i64,
    pub name: String,
    pub kind: String,
    pub watch: bool,
    pub last_scan_at: Option<DateTime<Utc>>,
    #[sqlx(json)]
    pub folders: Vec<String>,
}

const LIBRARY_SQL: &str = "SELECT l.id, l.name, l.kind, l.watch, l.last_scan_at,
    (SELECT json_group_array(path ORDER BY path) FROM library_folders f WHERE f.library_id = l.id) AS folders
    FROM libraries l";

pub async fn libraries(db: &Db) -> sqlx::Result<Vec<Library>> {
    sqlx::query_as(&format!("{LIBRARY_SQL} ORDER BY l.name, l.id"))
        .fetch_all(db)
        .await
}

pub async fn library(db: &Db, id: i64) -> sqlx::Result<Library> {
    sqlx::query_as(&format!("{LIBRARY_SQL} WHERE l.id = $1"))
        .bind(id)
        .fetch_one(db)
        .await
}

/// Removes catalogue entries that no longer have any file.
pub async fn prune_orphans(db: &Db) -> sqlx::Result<()> {
    for sql in [
        "DELETE FROM episodes AS e WHERE NOT EXISTS (SELECT 1 FROM title_files f WHERE f.episode_id = e.id)",
        "DELETE FROM titles AS t WHERE NOT EXISTS (SELECT 1 FROM title_files f WHERE f.title_id = t.id)",
        "DELETE FROM seasons AS s WHERE NOT EXISTS (SELECT 1 FROM episodes e WHERE e.title_id = s.title_id AND e.season = s.number)",
        "DELETE FROM albums AS a WHERE NOT EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = a.id)",
        "DELETE FROM artists AS a WHERE NOT EXISTS (SELECT 1 FROM tracks t WHERE t.artist_id = a.id)
            AND NOT EXISTS (SELECT 1 FROM albums b WHERE b.artist_id = a.id)",
    ] {
        sqlx::query(sql).execute(db).await?;
    }
    Ok(())
}

/// Removes the file rows at `path` or below it; returns their ids.
pub async fn remove_path(db: &Db, library_id: Option<i64>, path: &str) -> sqlx::Result<Vec<i64>> {
    sqlx::query_scalar(
        "DELETE FROM files WHERE (path = $1 OR path >= $1 || '/' AND path < $1 || '0')
         AND ($2 IS NULL OR library_id = $2) RETURNING id",
    )
    .bind(path.trim_end_matches('/'))
    .bind(library_id)
    .fetch_all(db)
    .await
}

/// Carries index entries over to a new path after a rename or move made in the app, so
/// that ids (and with them progress, albums, playlists and favourites) survive.
pub async fn move_entries(db: &Db, from: &str, to: &str) -> sqlx::Result<()> {
    if from == to {
        return Ok(());
    }
    let mut tx = db.begin().await?;
    // Stale rows at the destination would collide with the moved ones.
    sqlx::query("DELETE FROM files WHERE path = $1 OR path >= $1 || '/' AND path < $1 || '0'")
        .bind(to)
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "UPDATE library_folders SET path = $2 || substr(path, length($1) + 1)
         WHERE path = $1 OR path >= $1 || '/' AND path < $1 || '0'",
    )
    .bind(from)
    .bind(to)
    .execute(&mut *tx)
    .await?;
    let (dir, name) = to.rsplit_once('/').unwrap_or(("", to));
    // Videos are identified by their name, so they are marked to be parsed again.
    sqlx::query(
        "UPDATE files SET
            path = $2 || substr(path, length($1) + 1),
            dir  = CASE WHEN path = $1 THEN $3 ELSE $2 || substr(dir, length($1) + 1) END,
            name = CASE WHEN path = $1 THEN $4 ELSE name END,
            scan_status = CASE WHEN kind = 'video' THEN 'pending' ELSE scan_status END
         WHERE path = $1 OR path >= $1 || '/' AND path < $1 || '0'",
    )
    .bind(from)
    .bind(to)
    .bind(dir)
    .bind(name)
    .execute(&mut *tx)
    .await?;
    // Moved out of its library: the destination library, if any, indexes it anew.
    sqlx::query(
        "DELETE FROM files AS f WHERE (path = $1 OR path >= $1 || '/' AND path < $1 || '0') AND NOT EXISTS (
            SELECT 1 FROM library_folders l WHERE l.library_id = f.library_id
            AND f.path >= l.path || '/' AND f.path < l.path || '0')",
    )
    .bind(to)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    move_trash(db, from, to).await?;
    prune_orphans(db).await
}

/// What was deleted from inside a folder that is now somewhere else.
pub async fn move_trash(db: &Db, from: &str, to: &str) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE trash SET stored = $2 || substr(stored, length($1) + 1)
         WHERE stored >= $1 || '/' AND stored < $1 || '0'",
    )
    .bind(from)
    .bind(to)
    .execute(db)
    .await?;
    Ok(())
}

/// Joins the clips of Live Photos with their photos: the same folder and name, and a few
/// seconds long. Undoes it for those that no longer are together.
pub async fn pair_live_photos(db: &Db, library_id: i64) -> sqlx::Result<()> {
    // `rtrim(name, replace(name, '.', ''))` is the name up to its last point.
    sqlx::query(
        "WITH clips AS (
            SELECT c.file_id, f.dir, lower(rtrim(f.name, replace(f.name, '.', ''))) AS stem,
                f.duration_ms BETWEEN 1 AND 6000 AND lower(substr(f.name, -4)) IN ('.mov', '.mp4') AS short
            FROM photos c JOIN files f ON f.id = c.file_id WHERE c.library_id = $1 AND c.is_video),
         stills AS MATERIALIZED (
            SELECT s.file_id, f.dir, lower(rtrim(f.name, replace(f.name, '.', ''))) AS stem,
                lower(f.name) NOT LIKE '%.heic' AND lower(f.name) NOT LIKE '%.heif'
                AND lower(f.name) NOT LIKE '%.jpg' AND lower(f.name) NOT LIKE '%.jpeg' AS other
            FROM photos s JOIN files f ON f.id = s.file_id WHERE s.library_id = $1 AND NOT s.is_video
            AND EXISTS (SELECT 1 FROM clips)),
         pairs AS (
            SELECT c.file_id, s.file_id AS still, row_number() OVER (PARTITION BY c.file_id ORDER BY s.other, s.file_id) AS n
            FROM clips c JOIN stills s ON s.dir = c.dir AND s.stem = c.stem WHERE c.short)
         UPDATE photos AS p SET still_id = x.still
         FROM (SELECT c.file_id, y.still FROM clips c LEFT JOIN pairs y ON y.file_id = c.file_id AND y.n = 1) x
         WHERE p.file_id = x.file_id AND p.still_id IS NOT x.still",
    )
    .bind(library_id)
    .execute(db)
    .await?;
    Ok(())
}

/// A list for `IN (SELECT value FROM json_each($1))`.
pub fn list<T: Serialize>(items: &[T]) -> Json<&[T]> {
    Json(items)
}

/// Opaque keyset cursors.
pub fn encode_cursor<T: Serialize>(v: &T) -> Option<String> {
    Some(URL_SAFE_NO_PAD.encode(serde_json::to_vec(v).ok()?))
}
pub fn decode_cursor<T: DeserializeOwned>(s: &str) -> Option<T> {
    serde_json::from_slice(&URL_SAFE_NO_PAD.decode(s).ok()?).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queries_go_to_the_right_side() {
        assert!(reads(" SELECT updated_at FROM x"));
        assert!(reads("WITH a AS (SELECT 1) SELECT * FROM a"));
        for sql in [
            "INSERT INTO x VALUES (1) RETURNING id",
            "WITH a AS (SELECT 1) UPDATE x SET y = 1",
            "DELETE FROM x",
            "VACUUM INTO 'y'",
        ] {
            assert!(!reads(sql), "{sql}");
        }
    }

    #[test]
    fn dates_sort_as_text() {
        let at = |s: &str| utc(s.parse().unwrap());
        assert_eq!(at("2026-01-31T21:15:00+01:00"), "2026-01-31T20:15:00+00:00");
        assert_eq!(
            at("2026-01-31T20:15:00.123456789Z"),
            "2026-01-31T20:15:00.123456+00:00"
        );
        assert!(at("2026-01-31T20:15:00Z") < at("2026-01-31T20:15:00.5Z"));
        assert!(at("2026-01-31T20:15:00.5Z") < at("2026-01-31T20:15:00.500001Z"));
        assert_eq!(
            local("2026-01-31T20:15:00".parse().unwrap()),
            "2026-01-31T20:15:00"
        );
    }

    #[test]
    fn short_numbers_keep_their_decimals() {
        assert_eq!(real(f64::from(1.8f32)), 1.8);
        assert_eq!(real(38.123456789), 38.123456789);
        assert_eq!(real(2.0), 2.0);
    }
}
