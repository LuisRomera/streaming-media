//! Each test gets its own database on the server given by `TEST_DATABASE_URL`, plus
//! temporary media and data folders. Without that variable the tests are skipped.
#![allow(dead_code)]
use axum::{
    body::Body,
    http::{header, Request, StatusCode},
    Router,
};
use serde_json::Value;
use sqlx::{Connection, PgConnection, PgPool};
use std::{path::PathBuf, time::Duration};
use streaming_media::{api, config::Config, db, scanner::watcher, state::App, state::AppState};
use tower::ServiceExt;

pub struct TestDb {
    pub pool: PgPool,
    pub url: String,
    admin: String,
    name: String,
}

pub async fn database() -> Option<TestDb> {
    let Ok(admin) = std::env::var("TEST_DATABASE_URL") else {
        eprintln!("SKIPPED: set TEST_DATABASE_URL to run the PostgreSQL tests");
        return None;
    };
    let name = format!("sm_test_{}", uuid::Uuid::new_v4().simple());
    let mut c = PgConnection::connect(&admin).await.unwrap();
    sqlx::query(&format!("CREATE DATABASE {name}"))
        .execute(&mut c)
        .await
        .unwrap();
    let (base, _) = admin.rsplit_once('/').unwrap();
    let url = format!("{base}/{name}");
    let pool = db::connect(&url, 5).await.unwrap();
    Some(TestDb {
        pool,
        url,
        admin,
        name,
    })
}

impl TestDb {
    pub async fn drop(self) {
        self.pool.close().await;
        let mut c = PgConnection::connect(&self.admin).await.unwrap();
        sqlx::query(&format!("DROP DATABASE {} WITH (FORCE)", self.name))
            .execute(&mut c)
            .await
            .unwrap();
    }
}

pub struct Server {
    pub app: AppState,
    pub router: Router,
    pub media: PathBuf,
    pub db: TestDb,
    _tmp: tempfile::TempDir,
}

pub const PASSWORD: &str = "correct horse";

pub const TMDB_KEY: &str = "0123456789abcdef0123456789abcdef";

/// Stands in for TMDB: knows one key, one movie, whose title is the requested language, and
/// one show with a single season.
async fn fake_tmdb() -> String {
    use axum::{extract::Query, response::IntoResponse, Json};
    use std::collections::HashMap;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let answer = |uri: axum::http::Uri, Query(q): Query<HashMap<String, String>>| async move {
        if q.get("api_key").map(String::as_str) != Some(TMDB_KEY) {
            return StatusCode::UNAUTHORIZED.into_response();
        }
        let movie = serde_json::json!({
            "id": 7, "title": format!("Movie {}", q.get("language").cloned().unwrap_or_default()),
            "original_title": "Some Movie", "release_date": "2001-02-03", "overview": "Plot",
        });
        match uri.path() {
            "/configuration" => Json(serde_json::json!({})).into_response(),
            "/search/movie" => Json(serde_json::json!({ "results": [movie] })).into_response(),
            "/movie/7" => Json(movie).into_response(),
            "/search/tv" => {
                Json(serde_json::json!({ "results": [{ "id": 9, "name": "Some Show" }] }))
                    .into_response()
            }
            "/tv/9" => Json(serde_json::json!({ "id": 9, "name": "Some Show" })).into_response(),
            "/tv/9/season/1" => Json(serde_json::json!({ "name": "Season 1", "episodes": [
                { "episode_number": 1, "name": "One", "overview": "Plot 1" },
                { "episode_number": 2, "name": "Two", "overview": "Plot 2" },
            ]}))
            .into_response(),
            _ => StatusCode::NOT_FOUND.into_response(),
        }
    };
    tokio::spawn(async move {
        axum::serve(listener, Router::new().fallback(answer))
            .await
            .unwrap()
    });
    url
}

pub const SUBTITLES_KEY: &str = "opensubtitles-key";

/// Stands in for OpenSubtitles: one account, with subtitles in Spanish for everything. Those
/// of a file with the right content come last, to check that they are preferred.
async fn fake_opensubtitles() -> String {
    use axum::{extract::Request, response::IntoResponse, Json};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let base = url.clone();
    let answer = move |req: Request| {
        let base = base.clone();
        let headers = req.headers().clone();
        async move {
            let error = |status: StatusCode, m: &str| {
                (status, Json(serde_json::json!({ "message": m }))).into_response()
            };
            let header = |n: &str| {
                headers
                    .get(n)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("")
                    .to_string()
            };
            let path = req.uri().path().to_string();
            if path == "/file.srt" {
                return "1\n00:00:01,000 --> 00:00:02,000\nHola\n".into_response();
            }
            assert!(header("user-agent").starts_with("StreamingMedia v"));
            if header("api-key") != SUBTITLES_KEY {
                return error(StatusCode::FORBIDDEN, "You cannot consume this service");
            }
            let query = req.uri().query().unwrap_or_default().to_string();
            let signed_in = header("authorization") == "Bearer token";
            let body = axum::body::to_bytes(req.into_body(), 10_000).await.unwrap();
            let body: Value = serde_json::from_slice(&body).unwrap_or_default();
            match path.as_str() {
                "/infos/formats" => Json(serde_json::json!({})).into_response(),
                "/login" if body["password"] == "right" => Json(
                    serde_json::json!({ "token": "token", "base_url": "api.opensubtitles.com" }),
                )
                .into_response(),
                "/login" => error(StatusCode::UNAUTHORIZED, "Error, invalid username/password"),
                "/subtitles" if !query.contains("es") => {
                    Json(serde_json::json!({ "data": [] })).into_response()
                }
                "/subtitles" => {
                    assert!(
                        query.contains("&moviehash=") && query.contains("episode_number=1"),
                        "{query}"
                    );
                    let one = |id: i64, exact: bool| {
                        serde_json::json!({ "attributes": {
                            "language": "es", "release": format!("Release {id}"), "download_count": 1000 - id,
                            "moviehash_match": exact, "files": [{ "file_id": id }],
                        }})
                    };
                    Json(serde_json::json!({ "data": [one(1, false), one(2, true)] }))
                        .into_response()
                }
                "/download" if !signed_in => error(
                    StatusCode::NOT_ACCEPTABLE,
                    "You have downloaded your allowed 5 subtitles",
                ),
                "/download" => {
                    Json(serde_json::json!({ "link": format!("{base}/file.srt") })).into_response()
                }
                _ => StatusCode::NOT_FOUND.into_response(),
            }
        }
    };
    tokio::spawn(async move {
        axum::serve(listener, Router::new().fallback(answer))
            .await
            .unwrap()
    });
    url
}

pub async fn server(auth: bool) -> Option<Server> {
    let db = database().await?;
    let tmp = tempfile::tempdir().unwrap();
    let base = tmp.path().canonicalize().unwrap();
    let media = base.join("media");
    for d in [
        "media",
        "data/thumbs",
        "data/artwork",
        "data/subtitles",
        "data/cache",
        "dist",
    ] {
        std::fs::create_dir_all(base.join(d)).unwrap();
    }
    std::fs::write(base.join("dist/index.html"), "<html>app</html>").unwrap();
    let cfg = Config {
        database_url: db.url.clone(),
        db_max_connections: 5,
        bind_addr: "127.0.0.1:0".parse().unwrap(),
        media_roots: vec![media.clone()],
        data_dir: base.join("data"),
        static_dir: base.join("dist"),
        auth_password: Some(PASSWORD.into()),
        auth_disabled: !auth,
        tmdb_api_key: None,
        tmdb_language: "en-US".into(),
        tmdb_api_url: fake_tmdb().await,
        opensubtitles_key: None,
        opensubtitles_username: None,
        opensubtitles_password: None,
        subtitle_languages: "en".into(),
        opensubtitles_url: fake_opensubtitles().await,
        detect_intros: true,
        music_metadata: false,
        musicbrainz_contact: None,
        scan_concurrency: 4,
        max_transcodes: 2,
        transcode_preset: "ultrafast".into(),
        cache_max_bytes: 1 << 30,
        ffmpeg: "ffmpeg".into(),
        ffprobe: "ffprobe".into(),
    };
    let password = api::load_password(&cfg, &db.pool).await.unwrap();
    let app = App::new(cfg, db.pool.clone(), password).await.unwrap();
    watcher::spawn(&app);
    let router = api::router(app.clone());
    Some(Server {
        app,
        router,
        media,
        db,
        _tmp: tmp,
    })
}

pub struct Reply {
    pub status: StatusCode,
    pub headers: axum::http::HeaderMap,
    pub body: Vec<u8>,
}
impl Reply {
    pub fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|_| panic!("not JSON: {}", String::from_utf8_lossy(&self.body)))
    }
}

impl Server {
    pub async fn send(&self, req: Request<Body>) -> Reply {
        let mut req = req;
        let addr: std::net::SocketAddr = "127.0.0.1:1234".parse().unwrap();
        req.extensions_mut()
            .insert(axum::extract::ConnectInfo(addr));
        let res = self.router.clone().oneshot(req).await.unwrap();
        let (parts, body) = res.into_parts();
        let body = axum::body::to_bytes(body, usize::MAX)
            .await
            .unwrap()
            .to_vec();
        Reply {
            status: parts.status,
            headers: parts.headers,
            body,
        }
    }
    pub async fn call(&self, method: &str, uri: &str, body: Value) -> Reply {
        let req = Request::builder()
            .method(method)
            .uri(uri)
            .header(header::CONTENT_TYPE, "application/json")
            .body(if body.is_null() {
                Body::empty()
            } else {
                Body::from(body.to_string())
            })
            .unwrap();
        self.send(req).await
    }
    pub async fn get(&self, uri: &str) -> Value {
        let r = self.call("GET", uri, Value::Null).await;
        assert_eq!(r.status, 200, "{uri}: {}", String::from_utf8_lossy(&r.body));
        r.json()
    }
    pub async fn ok(&self, method: &str, uri: &str, body: Value) -> Value {
        let r = self.call(method, uri, body).await;
        assert_eq!(
            r.status,
            200,
            "{method} {uri}: {}",
            String::from_utf8_lossy(&r.body)
        );
        r.json()
    }
    /// Creates a library and waits for its scan.
    pub async fn library(&self, kind: &str, folder: &str) -> i64 {
        let dir = self.media.join(folder);
        std::fs::create_dir_all(&dir).unwrap();
        let v = self
            .ok(
                "POST",
                "/api/libraries",
                serde_json::json!({"name": folder, "kind": kind, "folders": [dir], "watch": false}),
            )
            .await;
        self.idle().await;
        v["id"].as_i64().unwrap()
    }
    pub async fn scan(&self, id: i64) {
        self.ok(
            "POST",
            &format!("/api/libraries/{id}/scan"),
            serde_json::json!({"mode": "scan"}),
        )
        .await;
        self.idle().await;
    }
    pub async fn idle(&self) {
        for _ in 0..600 {
            tokio::time::sleep(Duration::from_millis(50)).await;
            if self.app.scanner.active().is_empty() {
                return;
            }
        }
        panic!("scan did not finish");
    }
}

pub fn enc(p: &std::path::Path) -> String {
    percent_encoding::utf8_percent_encode(p.to_str().unwrap(), percent_encoding::NON_ALPHANUMERIC)
        .to_string()
}

/// JPEG with an EXIF block holding a capture date and orientation.
pub fn jpeg(path: &std::path::Path, w: u32, h: u32, taken: Option<&str>, orientation: u16) {
    let mut out = std::io::Cursor::new(Vec::new());
    image::RgbImage::from_fn(w, h, |x, y| image::Rgb([x as u8, y as u8, 128]))
        .write_to(&mut out, image::ImageFormat::Jpeg)
        .unwrap();
    let mut jpg = out.into_inner();
    if let Some(t) = taken {
        assert_eq!(t.len(), 19);
        // TIFF header, IFD0 {Orientation, ExifIFD}, Exif IFD {DateTimeOriginal}, string.
        let mut tiff: Vec<u8> = b"II*\0\x08\0\0\0".to_vec();
        let entry = |tag: u16, ty: u16, n: u32, v: u32| {
            [
                &tag.to_le_bytes()[..],
                &ty.to_le_bytes(),
                &n.to_le_bytes(),
                &v.to_le_bytes(),
            ]
            .concat()
        };
        tiff.extend(2u16.to_le_bytes());
        tiff.extend(entry(0x0112, 3, 1, orientation as u32));
        tiff.extend(entry(0x8769, 4, 1, 38));
        tiff.extend(0u32.to_le_bytes());
        assert_eq!(tiff.len(), 38);
        tiff.extend(1u16.to_le_bytes());
        tiff.extend(entry(0x9003, 2, 20, 56));
        tiff.extend(0u32.to_le_bytes());
        assert_eq!(tiff.len(), 56);
        tiff.extend(t.as_bytes());
        tiff.push(0);
        let mut app1 = b"\xff\xe1".to_vec();
        app1.extend(((tiff.len() + 8) as u16).to_be_bytes());
        app1.extend(b"Exif\0\0");
        app1.extend(tiff);
        jpg.splice(2..2, app1);
    }
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, jpg).unwrap();
}

/// Runs ffmpeg; returns false when it isn't installed.
pub fn ffmpeg(args: &[&str]) -> bool {
    match std::process::Command::new("ffmpeg")
        .args(["-v", "error", "-y"])
        .args(args)
        .status()
    {
        Ok(s) => {
            assert!(s.success());
            true
        }
        Err(_) => {
            eprintln!("SKIPPED: ffmpeg is not installed");
            false
        }
    }
}
