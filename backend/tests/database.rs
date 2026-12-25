//! Migrations and core queries.
mod common;
use chrono::Utc;
use sqlx::PgPool;
use std::path::Path;
use streaming_media::{
    db,
    media_processing::audio::AudioTags,
    scanner::{link_track, link_video, parser::parse_video},
};

async fn library(db: &PgPool, kind: &str, folder: &str) -> i64 {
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

async fn file(db: &PgPool, lib: i64, path: &str, kind: &str) -> i64 {
    let (dir, name) = path.rsplit_once('/').unwrap();
    sqlx::query_scalar(
        "INSERT INTO files (library_id, path, dir, name, kind, size, mtime, scan_status) VALUES ($1,$2,$3,$4,$5,1,now(),'ok') RETURNING id")
        .bind(lib).bind(path).bind(dir).bind(name).bind(kind).fetch_one(db).await.unwrap()
}

async fn count(db: &PgPool, table: &str) -> i64 {
    sqlx::query_scalar(&format!("SELECT count(*) FROM {table}"))
        .fetch_one(db)
        .await
        .unwrap()
}

#[tokio::test]
async fn migrations_are_idempotent_and_create_indexes() {
    let Some(t) = common::database().await else {
        return;
    };
    db::MIGRATOR.run(&t.pool).await.unwrap();
    let indexes: Vec<String> =
        sqlx::query_scalar("SELECT indexname::text FROM pg_indexes WHERE schemaname = 'public'")
            .fetch_all(&t.pool)
            .await
            .unwrap();
    for i in [
        "photos_timeline",
        "titles_by_title",
        "titles_search",
        "titles_trgm",
        "files_path_prefix",
    ] {
        assert!(indexes.iter().any(|x| x == i), "missing {i}");
    }
    t.drop().await;
}

#[tokio::test]
async fn videos_are_grouped_and_searchable() {
    let Some(t) = common::database().await else {
        return;
    };
    let db = &t.pool;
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

    let hits: Vec<String> =
        sqlx::query_scalar("SELECT title FROM titles WHERE search @@ to_tsquery('simple', $1)")
            .bind(db::prefix_query("AMEL"))
            .fetch_all(db)
            .await
            .unwrap();
    assert_eq!(hits.len(), 1, "accent-insensitive prefix search");
    t.drop().await;
}

#[tokio::test]
async fn concurrent_tracks_share_artist_and_album() {
    let Some(t) = common::database().await else {
        return;
    };
    let lib = library(&t.pool, "music", "/a").await;
    let mut tasks = Vec::new();
    for i in 0..40 {
        let db = t.pool.clone();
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
    assert_eq!(count(&t.pool, "artists").await, 1);
    t.drop().await;
}

#[tokio::test]
async fn moving_keeps_ids_and_pruning_removes_orphans() {
    let Some(t) = common::database().await else {
        return;
    };
    let db = &t.pool;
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
    t.drop().await;
}
