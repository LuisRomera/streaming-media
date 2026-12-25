//! Migrations and core queries.
mod common;
use chrono::Utc;
use std::path::Path;
use streaming_media::{
    db::{self, Db},
    media_processing::audio::AudioTags,
    scanner::{link_track, link_video, parser::parse_video},
    search,
};

async fn library(db: &Db, kind: &str, folder: &str) -> i64 {
    let id: i64 =
        sqlx::query_scalar("INSERT INTO libraries (name, kind) VALUES ('x', $1) RETURNING id")
            .bind(kind)
            .fetch_one(db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO library_folders (library_id, path) VALUES ($1, $2)")
        .bind(id)
        .bind(folder)
        .execute(db)
        .await
        .unwrap();
    id
}

async fn file(db: &Db, lib: i64, path: &str, kind: &str) -> i64 {
    let (dir, name) = path.rsplit_once('/').unwrap();
    sqlx::query_scalar(
        "INSERT INTO files (library_id, path, dir, name, kind, size, mtime, scan_status) VALUES ($1,$2,$3,$4,$5,1,'2026-01-01T00:00:00+00:00','ok') RETURNING id")
        .bind(lib).bind(path).bind(dir).bind(name).bind(kind).fetch_one(db).await.unwrap()
}

async fn count(db: &Db, table: &str) -> i64 {
    sqlx::query_scalar(&format!("SELECT count(*) FROM {table}"))
        .fetch_one(db)
        .await
        .unwrap()
}

#[tokio::test]
async fn migrations_are_idempotent_and_create_indexes() {
    let (db, _tmp) = common::database().await;
    let write = &mut *db.acquire().await.unwrap();
    db::MIGRATOR.run(write).await.unwrap();
    let radios = count(&db, "radios").await;
    assert_eq!(radios, 30);
}

/// The queries of the big lists walk an index instead of the whole table.
#[tokio::test]
async fn lists_use_their_indexes() {
    let (db, _tmp) = common::database().await;
    for (index, sql) in [
        ("photos_timeline", "SELECT file_id FROM photos p WHERE p.still_id IS NULL AND p.sort_at >= '2020' ORDER BY p.sort_at DESC, p.file_id DESC LIMIT 9"),
        ("photos_day", "SELECT p.sort_day, count(*) FROM photos p WHERE p.still_id IS NULL GROUP BY p.sort_day ORDER BY p.sort_day DESC"),
        ("photos_month_day", "SELECT file_id FROM photos p WHERE p.still_id IS NULL AND substr(p.sort_day, 6) IN ('12-25')"),
        ("photos_place", "SELECT count(*) FROM photos p WHERE p.still_id IS NULL AND p.latitude BETWEEN 1 AND 2 AND p.longitude >= 1"),
        ("titles_by_title", "SELECT id FROM titles t WHERE t.category = 'movies' AND (t.sort_title, t.id) > ('a', 1) ORDER BY t.sort_title, t.id LIMIT 9"),
        ("tracks_by_title", "SELECT file_id FROM tracks t WHERE (t.sort_title, t.file_id) > ('a', 1) ORDER BY t.sort_title, t.file_id LIMIT 9"),
        ("files_path", "DELETE FROM files WHERE path = '/a' OR path >= '/a/' AND path < '/a0'"),
    ] {
        let plan: Vec<(i64, i64, i64, String)> = sqlx::query_as(&format!("EXPLAIN QUERY PLAN {sql}"))
            .fetch_all(&db)
            .await
            .unwrap();
        let steps: Vec<&str> = plan.iter().map(|p| p.3.as_str()).collect();
        assert!(steps.iter().any(|s| s.contains(index)), "{sql}: {steps:?}");
        assert!(steps.iter().all(|s| !s.contains("TEMP B-TREE")), "{sql}: {steps:?}");
    }
}

#[tokio::test]
async fn videos_are_grouped_and_searchable() {
    let (db, _tmp) = common::database().await;
    let db = &db;
    let movies = library(db, "movies", "/m").await;
    for p in [
        "/m/Amélie (2001).1080p.mkv",
        "/m/Amelie (2001).4K.mkv",
        "/m/Other (2005).mkv",
    ] {
        let id = file(db, movies, p, "video").await;
        let parsed = parse_video(Path::new("/m"), Path::new(p), false);
        link_video(db, movies, "movies", id, Utc::now(), &parsed, None)
            .await
            .unwrap();
    }
    assert_eq!(count(db, "titles").await, 2, "versions share one title");

    let shows = library(db, "shows", "/tv").await;
    for p in [
        "/tv/Dark/S01E01-E02.mkv",
        "/tv/Dark/S01E03.mkv",
        "/tv/Dark/Extra.mkv",
        "/tv/Dark/Extra2.mkv",
    ] {
        let id = file(db, shows, p, "video").await;
        let parsed = parse_video(Path::new("/tv"), Path::new(p), true);
        // Indexing twice must not duplicate anything.
        for _ in 0..2 {
            link_video(db, shows, "shows", id, Utc::now(), &parsed, None)
                .await
                .unwrap();
        }
    }
    let eps: Vec<(i32, i32)> = sqlx::query_as("SELECT season, number FROM episodes ORDER BY 1, 2")
        .fetch_all(db)
        .await
        .unwrap();
    assert_eq!(eps, [(0, 1), (0, 2), (1, 1), (1, 2), (1, 3)]);

    let find = |q: &'static str| async move {
        search::find(db, &search::TITLES, q, 10)
            .await
            .unwrap()
            .len()
    };
    for (q, n) in [
        ("AMEL", 1),
        ("amélie", 1),
        ("ameile", 0),
        ("amelies", 1),
        ("dakr", 0),
        ("", 0),
        ("\"*", 0),
    ] {
        assert_eq!(find(q).await, n, "{q}");
    }
}

#[tokio::test]
async fn concurrent_tracks_share_artist_and_album() {
    let (db, _tmp) = common::database().await;
    let lib = library(&db, "music", "/a").await;
    let mut tasks = Vec::new();
    for i in 0..40 {
        let db = db.clone();
        tasks.push(tokio::spawn(async move {
            let id = file(&db, lib, &format!("/a/{i}.mp3"), "audio").await;
            let artist = if i % 2 == 0 { "Björk" } else { "Bjork" };
            let tags = AudioTags {
                title: format!("Song {i}"),
                artist: artist.into(),
                album_artist: artist.into(),
                album: "Debut".into(),
                track_no: i,
                disc_no: 1,
                year: 1993,
                ..Default::default()
            };
            link_track(&db, id, Utc::now(), &tags).await.unwrap()
        }));
    }
    let mut albums = std::collections::HashSet::new();
    for t in tasks {
        albums.insert(t.await.unwrap());
    }
    assert_eq!(albums.len(), 1);
    assert_eq!(count(&db, "artists").await, 1);
}

#[tokio::test]
async fn moving_keeps_ids_and_pruning_removes_orphans() {
    let (db, _tmp) = common::database().await;
    let db = &db;
    let lib = library(db, "movies", "/m").await;
    let id = file(db, lib, "/m/a_b/Film (2000).mkv", "video").await;
    let other = file(db, lib, "/m/aXb/Else (2000).mkv", "video").await;
    for (id, p) in [
        (id, "/m/a_b/Film (2000).mkv"),
        (other, "/m/aXb/Else (2000).mkv"),
    ] {
        let parsed = parse_video(Path::new("/m"), Path::new(p), false);
        link_video(db, lib, "movies", id, Utc::now(), &parsed, None)
            .await
            .unwrap();
    }
    let path = |id: i64| {
        sqlx::query_as::<_, (String, String, String)>(
            "SELECT path, dir, name FROM files WHERE id = $1",
        )
        .bind(id)
        .fetch_one(db)
    };
    db::move_entries(db, "/m/a_b", "/m/new").await.unwrap();
    assert_eq!(
        path(id).await.unwrap(),
        (
            "/m/new/Film (2000).mkv".into(),
            "/m/new".into(),
            "Film (2000).mkv".into()
        )
    );
    assert_eq!(
        path(other).await.unwrap().1,
        "/m/aXb",
        "_ is not a wildcard"
    );
    db::move_entries(db, "/m/new/Film (2000).mkv", "/m/F.mkv")
        .await
        .unwrap();
    assert_eq!(
        path(id).await.unwrap(),
        ("/m/F.mkv".into(), "/m".into(), "F.mkv".into())
    );

    // Outside every library folder the entry goes away, together with its title.
    db::move_entries(db, "/m/F.mkv", "/elsewhere/F.mkv")
        .await
        .unwrap();
    assert!(path(id).await.is_err());
    assert_eq!(count(db, "titles").await, 1);
    // Renaming a library folder follows it.
    db::move_entries(db, "/m", "/films").await.unwrap();
    assert_eq!(path(other).await.unwrap().1, "/films/aXb");
    assert_eq!(db::library(db, lib).await.unwrap().folders, ["/films"]);
    db::remove_path(db, Some(lib), "/films/aXb").await.unwrap();
    db::prune_orphans(db).await.unwrap();
    assert_eq!(count(db, "titles").await, 0);
}

#[tokio::test]
async fn names_are_found_with_other_letters_and_typos() {
    let (db, _tmp) = common::database().await;
    let lib = library(&db, "music", "/a").await;
    for (i, artist) in ["Mø", "Sigur Rós", "Metallica", "Peña Ñu", "Straße"]
        .into_iter()
        .enumerate()
    {
        let id = file(&db, lib, &format!("/a/{i}.mp3"), "audio").await;
        let tags = AudioTags {
            title: format!("Tema {i}"),
            artist: artist.into(),
            album_artist: artist.into(),
            album: "Uno".into(),
            ..Default::default()
        };
        link_track(&db, id, Utc::now(), &tags).await.unwrap();
    }
    for (q, artist) in [
        ("mo", "Mø"),
        ("MØ", "Mø"),
        ("ros sig", "Sigur Rós"),
        ("metalica", "Metallica"),
        ("nu pena", "Peña Ñu"),
        ("ñu", "Peña Ñu"),
        ("strasse", "Straße"),
    ] {
        let ids = search::find(&db, &search::ARTISTS, q, 5).await.unwrap();
        let first: String = sqlx::query_scalar("SELECT name FROM artists WHERE id = $1")
            .bind(ids.first().copied().unwrap_or(0))
            .fetch_optional(&db)
            .await
            .unwrap()
            .unwrap_or_default();
        assert_eq!(first, artist, "{q}");
    }
}

#[tokio::test]
async fn folders_that_only_differ_in_case_are_different() {
    let (db, _tmp) = common::database().await;
    let lib = library(&db, "photos", "/p").await;
    let mut ids = Vec::new();
    for p in [
        "/p/fotos/a.jpg",
        "/p/Fotos/a.jpg",
        "/p/fotos2/a.jpg",
        "/p/fotos",
    ] {
        ids.push(file(&db, lib, p, "photo").await);
    }
    let gone = db::remove_path(&db, Some(lib), "/p/fotos").await.unwrap();
    assert_eq!(gone, [ids[0], ids[3]]);
    db::move_entries(&db, "/p/Fotos", "/p/x").await.unwrap();
    let left: Vec<String> = sqlx::query_scalar("SELECT path FROM files ORDER BY path")
        .fetch_all(&db)
        .await
        .unwrap();
    assert_eq!(left, ["/p/fotos2/a.jpg", "/p/x/a.jpg"]);
}

/// Thumbnails are named after the id, so another photo must not get the one of a deleted photo.
#[tokio::test]
async fn ids_are_not_used_again() {
    let (db, _tmp) = common::database().await;
    let lib = library(&db, "photos", "/p").await;
    let first = file(&db, lib, "/p/a.jpg", "photo").await;
    db::remove_path(&db, None, "/p/a.jpg").await.unwrap();
    assert!(file(&db, lib, "/p/a.jpg", "photo").await > first);
}

#[tokio::test]
async fn reading_connections_refuse_to_write() {
    let (db, _tmp) = common::database().await;
    // Taken for a query that reads.
    let e = sqlx::query("WITH x AS (SELECT 1)\nUPDATE\nradios SET name = 'x'")
        .execute(&db)
        .await
        .unwrap_err();
    assert!(e.to_string().contains("readonly"), "{e}");
}

#[tokio::test]
async fn copies_are_complete_and_the_password_can_be_forgotten() {
    let (db, tmp) = common::database().await;
    let (file, copy) = (tmp.path().join(db::FILE), tmp.path().join("copy.db"));
    library(&db, "photos", "/p").await;
    sqlx::query("INSERT INTO settings VALUES ('password_hash', 'x'), ('tmdb_language', 'es-ES')")
        .execute(&db)
        .await
        .unwrap();
    db::backup(&file, &copy).await.unwrap();
    assert!(
        db::backup(&file, &copy).await.is_err(),
        "nothing is overwritten"
    );
    db::reset_password(&file).await.unwrap();
    assert_eq!(count(&db, "settings").await, 1);
    let copy = Db::open(&copy, 2).await.unwrap();
    assert_eq!(
        (
            count(&copy, "settings").await,
            count(&copy, "libraries").await
        ),
        (2, 1)
    );
}
