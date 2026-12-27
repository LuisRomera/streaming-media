//! End-to-end tests through the HTTP router.
mod common;
use axum::{body::Body, http::Request};
use common::{enc, ffmpeg, jpeg, server, TMDB_KEY};
use serde_json::{json, Value};
use std::time::Duration;
use streaming_media::{now, scanner};

#[tokio::test]
async fn authentication() {
    let s = server(true).await;
    for uri in [
        "/api/home",
        "/api/fs/roots",
        "/api/files/1/stream",
        "/api/events",
        "/api/downloads/x",
    ] {
        assert_eq!(s.call("GET", uri, Value::Null).await.status, 401, "{uri}");
    }
    assert_eq!(s.get("/api/auth/me").await["authenticated"], false);
    assert_eq!(
        s.call("POST", "/api/auth/login", json!({"password": "nope"}))
            .await
            .status,
        403
    );
    let r = s
        .call(
            "POST",
            "/api/auth/login",
            json!({"password": common::PASSWORD}),
        )
        .await;
    assert_eq!(r.status, 200);
    let cookie = r.headers["set-cookie"]
        .to_str()
        .unwrap()
        .split(';')
        .next()
        .unwrap()
        .to_string();
    let with = |method: &str, uri: &str| {
        Request::builder()
            .method(method)
            .uri(uri)
            .header("cookie", &cookie)
            .body(Body::empty())
            .unwrap()
    };
    assert_eq!(s.send(with("GET", "/api/home")).await.status, 200);
    assert_eq!(s.send(with("POST", "/api/auth/logout")).await.status, 200);
    assert_eq!(s.send(with("GET", "/api/home")).await.status, 401);

    // The desktop application enters with an address that works only once.
    let ticket = streaming_media::api::ticket(&s.app).await.ok().unwrap();
    let r = s.call("GET", &ticket, Value::Null).await;
    assert_eq!(
        (r.status.as_u16(), &r.headers["location"]),
        (303, &"/".parse().unwrap())
    );
    let cookie = r.headers["set-cookie"].to_str().unwrap().to_string();
    let home = Request::get("/api/home").header("cookie", cookie.split(';').next().unwrap());
    assert_eq!(s.send(home.body(Body::empty()).unwrap()).await.status, 200);
    let r = s.call("GET", &ticket, Value::Null).await;
    assert!(r.status == 303 && !r.headers.contains_key("set-cookie"));

    for _ in 0..10 {
        s.call("POST", "/api/auth/login", json!({"password": "nope"}))
            .await;
    }
    let r = s
        .call(
            "POST",
            "/api/auth/login",
            json!({"password": common::PASSWORD}),
        )
        .await;
    assert_eq!(r.status, 429, "brute force is throttled");

    // The frontend itself is public, with client-side routes falling back to it.
    assert_eq!(
        s.call("GET", "/photos/albums", Value::Null).await.body,
        b"<html>app</html>"
    );
    assert_eq!(
        s.call("GET", "/assets/gone.js", Value::Null).await.status,
        404
    );
}

#[tokio::test]
async fn password_change() {
    let s = server(true).await;
    let login = |password: &'static str| {
        let s = &s;
        async move {
            let r = s
                .call("POST", "/api/auth/login", json!({ "password": password }))
                .await;
            let cookie = r.headers.get("set-cookie").map(|c| {
                let c = c.to_str().unwrap();
                c.split(';').next().unwrap().to_string()
            });
            (r.status.as_u16(), cookie.unwrap_or_default())
        }
    };
    let send = |cookie: &str, method: &str, uri: &str, body: Value| {
        s.send(
            Request::builder()
                .method(method)
                .uri(uri)
                .header("cookie", cookie)
                .header("content-type", "application/json")
                .body(Body::from(body.to_string()))
                .unwrap(),
        )
    };
    let uri = "/api/auth/password";
    let change = |current: &str, new: &str| json!({ "current": current, "new": new });
    let (_, mine) = login(common::PASSWORD).await;
    let (_, other) = login(common::PASSWORD).await;
    assert_eq!(
        send(&other, "GET", "/api/home", Value::Null).await.status,
        200
    );

    let new = "contraseña nueva";
    let r = s.call("POST", uri, change(common::PASSWORD, new)).await;
    assert_eq!(r.status, 401, "only when signed in");
    let r = send(&mine, "POST", uri, change("nope", new)).await;
    assert_eq!(r.status, 403);
    let r = send(&mine, "POST", uri, change(common::PASSWORD, "short")).await;
    assert_eq!(r.status, 400);
    assert_eq!(login(common::PASSWORD).await.0, 200, "nothing changed yet");

    let r = send(&mine, "POST", uri, change(common::PASSWORD, new)).await;
    assert_eq!(r.status, 200);
    // This session goes on; the others are closed.
    assert_eq!(
        send(&mine, "GET", "/api/home", Value::Null).await.status,
        200
    );
    assert_eq!(
        send(&other, "GET", "/api/home", Value::Null).await.status,
        401
    );
    assert_eq!(login(common::PASSWORD).await.0, 403);
    assert_eq!(login("contraseña nueva").await.0, 200);

    // It is stored hashed, and wins over the environment after a restart.
    let stored: String =
        sqlx::query_scalar("SELECT value FROM settings WHERE key = 'password_hash'")
            .fetch_one(&s.db)
            .await
            .unwrap();
    assert!(stored.starts_with("$argon2id$"));
    let loaded = streaming_media::api::load_password(&s.app.cfg, &s.db)
        .await
        .unwrap();
    assert!(matches!(loaded, Some(streaming_media::api::Password::Argon2(h)) if h == stored));
}

#[tokio::test]
async fn cross_origin_writes_are_rejected() {
    let s = server(false).await;
    for (origin, status) in [("http://evil.example", 403), ("http://nas:8096", 200)] {
        let req = Request::post("/api/auth/logout")
            .header("host", "nas:8096")
            .header("origin", origin);
        assert_eq!(
            s.send(req.body(Body::empty()).unwrap()).await.status,
            status
        );
    }
}

#[tokio::test]
async fn file_manager_is_confined() {
    let s = server(false).await;
    let m = s.media.to_str().unwrap().to_string();
    std::fs::write(s.media.parent().unwrap().join("secret"), "x").unwrap();
    std::fs::create_dir(s.media.join("d")).unwrap();
    let outside = format!("{m}/../secret");
    for uri in ["/etc", "/", &outside, &format!("{m}/..")] {
        let e = enc(std::path::Path::new(uri));
        assert_eq!(
            s.call("GET", &format!("/api/fs/list?path={e}"), Value::Null)
                .await
                .status,
            403,
            "{uri}"
        );
        assert_eq!(
            s.call("GET", &format!("/api/fs/download?path={e}"), Value::Null)
                .await
                .status,
            403
        );
    }
    for (uri, body) in [
        ("/api/fs/delete", json!({"paths": [outside]})),
        ("/api/fs/delete", json!({"paths": [m]})),
        ("/api/fs/rename", json!({"path": outside, "name": "y"})),
        (
            "/api/fs/mkdir",
            json!({"dir": format!("{m}/.."), "name": "y"}),
        ),
        (
            "/api/fs/transfer",
            json!({"paths": [format!("{m}/d")], "dest": "/tmp", "move": true}),
        ),
        (
            "/api/fs/transfer",
            json!({"paths": ["/etc/hostname"], "dest": m, "move": false}),
        ),
        ("/api/downloads", json!({"paths": ["/etc/hostname"]})),
        (
            "/api/libraries",
            json!({"name": "x", "kind": "photos", "folders": ["/etc"]}),
        ),
    ] {
        assert_eq!(
            s.call("POST", uri, body.clone()).await.status,
            403,
            "{uri} {body}"
        );
    }
    for name in ["../x", "a/b", "..", ""] {
        assert_eq!(
            s.call("POST", "/api/fs/mkdir", json!({"dir": m, "name": name}))
                .await
                .status,
            400
        );
        assert_eq!(
            s.call(
                "POST",
                "/api/fs/rename",
                json!({"path": format!("{m}/d"), "name": name})
            )
            .await
            .status,
            400
        );
        let r = s
            .call(
                "POST",
                "/api/fs/uploads",
                json!({"dir": m, "name": name.replace("a/b", "a//b"), "size": 1}),
            )
            .await;
        assert_eq!(r.status, 400, "{name}");
    }
    assert!(s.media.join("d").is_dir());
}

#[tokio::test]
async fn chunked_upload_range_download_and_operations() {
    let s = server(false).await;
    let m = s.media.to_str().unwrap().to_string();
    let create =
        json!({"dir": m, "name": "new/sub/v.bin", "size": 10, "modified": "2019-03-04T05:06:07Z"});
    let id = s.ok("POST", "/api/fs/uploads", create.clone()).await["id"]
        .as_str()
        .unwrap()
        .to_string();
    let put = |offset: usize, data: &'static str| {
        s.send(
            Request::put(format!("/api/fs/uploads/{id}?offset={offset}"))
                .body(Body::from(data))
                .unwrap(),
        )
    };
    assert_eq!(put(0, "01234").await.json()["done"], false);
    assert_eq!(put(0, "01234").await.status, 409, "wrong offset");
    assert_eq!(s.get(&format!("/api/fs/uploads/{id}")).await["offset"], 5);
    assert!(s
        .get(&format!(
            "/api/fs/list?path={}",
            enc(&s.media.join("new/sub"))
        ))
        .await["entries"]
        .as_array()
        .unwrap()
        .is_empty());
    assert_eq!(put(5, "56789X").await.status, 400, "too much data");
    assert_eq!(put(5, "56789").await.json()["done"], true);
    let file = s.media.join("new/sub/v.bin");
    assert_eq!(std::fs::read(&file).unwrap(), b"0123456789");
    let modified: chrono::DateTime<chrono::Utc> =
        std::fs::metadata(&file).unwrap().modified().unwrap().into();
    assert_eq!(modified.to_rfc3339(), "2019-03-04T05:06:07+00:00");
    assert_eq!(
        s.call("POST", "/api/fs/uploads", create).await.status,
        409,
        "no silent overwrite"
    );

    let get =
        Request::get(format!("/api/fs/download?path={}", enc(&file))).header("range", "bytes=2-4");
    let r = s.send(get.body(Body::empty()).unwrap()).await;
    assert_eq!((r.status.as_u16(), r.body.as_slice()), (206, &b"234"[..]));
    assert_eq!(r.headers["content-range"], "bytes 2-4/10");
    assert!(r.headers["content-disposition"]
        .to_str()
        .unwrap()
        .starts_with("attachment"));

    s.ok(
        "POST",
        "/api/fs/rename",
        json!({"path": file, "name": "w.bin"}),
    )
    .await;
    s.ok(
        "POST",
        "/api/fs/transfer",
        json!({"paths": [format!("{m}/new/sub")], "dest": m, "move": false}),
    )
    .await;
    let copy = s.media.join("sub/w.bin");
    wait(|| copy.exists()).await;
    let url = s
        .ok(
            "POST",
            "/api/downloads",
            json!({"paths": [format!("{m}/new"), format!("{m}/sub")]}),
        )
        .await;
    let r = s
        .call("GET", url["url"].as_str().unwrap(), Value::Null)
        .await;
    assert_eq!(r.status, 200);
    assert!(r.body.starts_with(b"PK") && r.body.windows(9).any(|w| w == b"sub/w.bin"));
    s.ok(
        "POST",
        "/api/fs/delete",
        json!({"paths": [format!("{m}/new")]}),
    )
    .await;
    wait(|| !s.media.join("new").exists()).await;
    assert!(copy.exists());
}

async fn wait(done: impl Fn() -> bool) {
    for _ in 0..200 {
        if done() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("timed out");
}

#[tokio::test]
async fn photo_library() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    jpeg(
        &dir.join("2020/a.jpg"),
        640,
        480,
        Some("2020:05:01 10:00:00"),
        1,
    );
    jpeg(
        &dir.join("2020/b.jpg"),
        640,
        480,
        Some("2020:05:01 11:00:00"),
        6,
    );
    jpeg(
        &dir.join("2021/c.jpg"),
        300,
        300,
        Some("2021:01:02 03:04:05"),
        1,
    );
    std::fs::write(dir.join("broken.jpg"), "not an image").unwrap();
    let lib = s.library("photos", "photos").await;

    assert_eq!(
        s.get("/api/photos/buckets").await,
        json!([["2021-01-02", 1], ["2020-05-01", 2]])
    );
    let items = s
        .get("/api/photos/items?from=2020-05-01&to=2020-05-01")
        .await;
    let b = &items[0];
    assert_eq!(
        (b["w"].as_i64(), b["h"].as_i64()),
        (Some(480), Some(640)),
        "auto-rotated"
    );
    assert!(b["p"].as_str().unwrap().len() > 20);
    assert_eq!(items[1]["t"], "2020-05-01T10:00:00");
    assert_eq!(
        s.get(&format!("/api/libraries/{lib}/errors"))
            .await
            .as_array()
            .unwrap()
            .len(),
        1
    );
    let (a, b) = (items[1]["id"].as_i64().unwrap(), b["id"].as_i64().unwrap());

    // Photos of an undated day close the timeline or leave it, without losing their date.
    let day = json!([{"from": "2021-01-02", "to": "2021-01-02"}]);
    let undated = "/api/photos/undated";
    let r = s
        .call("PUT", undated, json!({"hidden": false, "rules": day}))
        .await;
    assert_eq!(r.status, 200);
    let saved = s.get(undated).await;
    assert_eq!(
        (&saved["total"], &saved["rules"][0]["photos"]),
        (&json!(1), &json!(1))
    );
    assert_eq!(
        s.get("/api/photos/buckets").await,
        json!([["2020-05-01", 2], ["0001-01-01", 1]])
    );
    let all = s
        .get("/api/photos/items?from=0001-01-01&to=2020-05-01")
        .await;
    assert_eq!(
        (all.as_array().unwrap().len(), &all[2]["t"]),
        (3, &Value::Null)
    );
    s.call("PUT", undated, json!({"hidden": true, "rules": day}))
        .await;
    assert_eq!(
        s.get("/api/photos/buckets").await,
        json!([["2020-05-01", 2]])
    );
    assert_eq!(s.get("/api/photos/ids").await.as_array().unwrap().len(), 2);
    for filter in [
        "undated=true".to_string(),
        format!("dir={}/2021", dir.display()),
    ] {
        assert_eq!(
            s.get(&format!("/api/photos/buckets?{filter}")).await,
            json!([["0001-01-01", 1]]),
            "{filter}"
        );
    }
    let bad = json!({"hidden": false, "rules": [{"from": "2021-01-02", "to": "2020-01-01"}]});
    assert_eq!(s.call("PUT", undated, bad).await.status, 400);
    // The rules also apply to photos indexed later.
    jpeg(
        &dir.join("2021/d.jpg"),
        300,
        300,
        Some("2021:01:02 09:00:00"),
        1,
    );
    s.scan(lib).await;
    assert_eq!(s.get(undated).await["total"], 2);
    // A corrected date beats the rules and survives a rescan.
    let c = s.get("/api/photos/ids?undated=true").await[1][0].clone();
    let dates = "/api/photos/dates";
    let r = s
        .ok(
            "POST",
            dates,
            json!({"ids": [c], "source": "date", "date": "1999-03-04"}),
        )
        .await;
    assert_eq!((&r["changed"], &r["written"]), (&json!(1), &json!(0)));
    s.ok(
        "POST",
        &format!("/api/libraries/{lib}/scan"),
        json!({"mode": "metadata"}),
    )
    .await;
    s.idle().await;
    let d = s.get(&format!("/api/photos/{c}")).await;
    assert_eq!(d["corrected_at"], "1999-03-04T03:04:05");
    assert_eq!(
        (&d["taken_at"], &d["undated"]),
        (&json!("2021-01-02T03:04:05"), &json!(false))
    );
    assert_eq!(s.get(undated).await["total"], 1);
    // Nothing in the name to take a date from.
    let r = s
        .ok("POST", dates, json!({"ids": [c], "source": "name"}))
        .await;
    assert_eq!((&r["changed"], &r["skipped"]), (&json!(0), &json!(1)));
    s.ok("POST", dates, json!({"ids": [c], "source": "file"}))
        .await;
    assert_eq!(s.get(undated).await["total"], 2);
    assert_eq!(
        s.call("POST", dates, json!({"ids": [c], "source": "date"}))
            .await
            .status,
        400
    );

    // Written into the file itself, leaving the picture alone.
    if std::process::Command::new("exiftool")
        .arg("-ver")
        .output()
        .is_ok()
    {
        let file = dir.join("2021/IMG_20180203_040506 ñ.jpg");
        std::fs::rename(dir.join("2021/d.jpg"), &file).unwrap();
        let before = image::open(&file).unwrap();
        s.scan(lib).await;
        let id = s.get("/api/photos/ids?undated=true").await[0][0].clone();
        let r = s
            .ok(
                "POST",
                dates,
                json!({"ids": [id], "source": "name", "write": true}),
            )
            .await;
        assert_eq!((&r["written"], &r["failed"]), (&json!(1), &json!([])));
        assert_eq!(before, image::open(&file).unwrap());
        s.scan(lib).await;
        let d = s.get(&format!("/api/photos/{id}")).await;
        assert_eq!(d["taken_at"], "2018-02-03T04:05:06");
        std::fs::write(&file, "damaged").unwrap();
        let r = s
            .ok(
                "POST",
                dates,
                json!({"ids": [id], "source": "name", "write": true}),
            )
            .await;
        assert_eq!(r["failed"].as_array().unwrap().len(), 1);
        assert_eq!(std::fs::read(&file).unwrap(), b"damaged");
        std::fs::remove_file(&file).unwrap();
    } else {
        eprintln!("exiftool is missing: not testing writes");
        std::fs::remove_file(dir.join("2021/d.jpg")).unwrap();
    }
    s.scan(lib).await;
    s.call("PUT", undated, json!({"hidden": false, "rules": []}))
        .await;
    assert_eq!(
        s.get("/api/photos/buckets").await,
        json!([["2021-01-02", 1], ["2020-05-01", 2]])
    );
    for size in ["sm", "md", "lg"] {
        let r = s
            .call("GET", &format!("/api/files/{a}/thumb/{size}"), Value::Null)
            .await;
        assert_eq!(
            (r.status.as_u16(), &r.headers["content-type"]),
            (200, &"image/webp".parse().unwrap())
        );
        // For the Apple Watch.
        let uri = format!("/api/files/{a}/thumb/{size}?format=jpeg");
        let jpeg = s.call("GET", &uri, Value::Null).await;
        assert_eq!(jpeg.headers["content-type"], "image/jpeg");
        let read = |b: &[u8]| image::load_from_memory(b).unwrap().into_rgb8();
        assert!(jpeg.body.starts_with(&[0xff, 0xd8]));
        assert_eq!(read(&jpeg.body).dimensions(), read(&r.body).dimensions());
    }

    s.ok(
        "POST",
        "/api/photos/favorite",
        json!({"ids": [a], "favorite": true}),
    )
    .await;
    assert_eq!(
        s.get("/api/photos/ids?favorite=true").await,
        json!([[a, false, 0]])
    );
    let album = s
        .ok(
            "POST",
            "/api/photos/albums",
            json!({"name": "Trip", "ids": [a, b]}),
        )
        .await["id"]
        .clone();
    s.ok(
        "DELETE",
        &format!("/api/photos/albums/{album}/items"),
        json!({"ids": [b]}),
    )
    .await;
    assert_eq!(
        s.get(&format!("/api/photos/buckets?album={album}")).await,
        json!([["2020-05-01", 1]])
    );
    let folders = s
        .get(&format!("/api/photos/folders?path={}", enc(&dir)))
        .await;
    assert_eq!(folders[0]["name"], "2020");
    assert_eq!(folders[0]["count"], 2);
    let q = format!("/api/photos/ids?dir={}", enc(&dir));
    assert_eq!(s.get(&q).await, json!([]));
    assert_eq!(
        s.get(&format!("{q}&recursive=true"))
            .await
            .as_array()
            .unwrap()
            .len(),
        3
    );
    assert_eq!(
        s.get(&format!("/api/photos/{a}")).await["albums"][0]["name"],
        "Trip"
    );

    // Renaming in the app keeps the photo's identity.
    s.ok(
        "POST",
        "/api/fs/rename",
        json!({"path": dir.join("2020"), "name": "May"}),
    )
    .await;
    s.scan(lib).await;
    assert_eq!(
        s.get("/api/photos/ids?favorite=true").await,
        json!([[a, false, 0]])
    );
    // Deleted on disk: gone after a scan. Folder unavailable: nothing is lost.
    std::fs::remove_file(dir.join("2021/c.jpg")).unwrap();
    s.scan(lib).await;
    assert_eq!(s.get("/api/photos/ids").await.as_array().unwrap().len(), 2);
    std::fs::rename(&dir, s.media.join("unmounted")).unwrap();
    s.scan(lib).await;
    std::fs::create_dir(&dir).unwrap();
    s.scan(lib).await;
    assert_eq!(s.get("/api/photos/ids").await.as_array().unwrap().len(), 2);
}

#[tokio::test]
async fn catalogue_pagination_progress_and_editing() {
    let s = server(false).await;
    let dir = s.media.join("films");
    std::fs::create_dir_all(&dir).unwrap();
    // Not real videos: they must be listed anyway.
    for i in 0..25 {
        std::fs::write(
            dir.join(format!("Film {:02} ({}).mkv", i, 1990 + i % 3)),
            "x",
        )
        .unwrap();
    }
    s.library("movies", "films").await;
    for sort in ["title", "added", "year", "rating"] {
        let mut seen = std::collections::HashSet::new();
        let mut cursor = String::new();
        loop {
            let v = s
                .get(&format!(
                    "/api/titles?category=movies&sort={sort}&limit=10{cursor}"
                ))
                .await;
            for i in v["items"].as_array().unwrap() {
                assert!(
                    seen.insert(i["id"].as_i64().unwrap()),
                    "duplicate in {sort}"
                );
            }
            let Some(c) = v["next"].as_str() else { break };
            cursor = format!("&cursor={c}");
        }
        assert_eq!(seen.len(), 25, "{sort}");
    }
    assert_eq!(
        s.call(
            "GET",
            "/api/titles?category=movies&cursor=garbage",
            Value::Null
        )
        .await
        .status,
        400
    );

    let first = s.get("/api/titles?category=movies&limit=1").await["items"][0]["id"]
        .as_i64()
        .unwrap();
    let uri = format!("/api/titles/{first}");
    let file = s.get(&uri).await["files"][0]["id"].as_i64().unwrap();
    s.ok(
        "PUT",
        &format!("/api/files/{file}/progress"),
        json!({"position_ms": 5000, "duration_ms": 100000}),
    )
    .await;
    assert_eq!(s.get("/api/home").await["continue"][0]["file_id"], file);
    s.ok(
        "PUT",
        &format!("/api/files/{file}/progress"),
        json!({"position_ms": 95000, "duration_ms": 100000}),
    )
    .await;
    let home = s.get("/api/home").await;
    assert_eq!(home["continue"], json!([]));
    assert_eq!(s.get(&uri).await["files"][0]["watched"], true);
    assert_eq!(
        s.get("/api/titles?category=movies&unwatched=true").await["total"],
        24
    );

    s.ok(
        "PATCH",
        &uri,
        json!({"title": "Señor Pelícano", "year": 2001, "genres": ["Comedy", ""]}),
    )
    .await;
    let t = s.get(&uri).await;
    assert_eq!(
        (&t["title"], &t["locked"], &t["genres"]),
        (&json!("Señor Pelícano"), &json!(true), &json!(["Comedy"]))
    );
    for q in ["senor", "pelic", "comedy", "pelicno"] {
        assert_eq!(
            s.get(&format!("/api/search?q={q}")).await["titles"][0]["id"],
            first,
            "{q}"
        );
    }
    for q in ["%27%22%5C", "%21%21", "a%20%26%20%7C", "%25"] {
        s.get(&format!("/api/search?q={q}")).await;
    }
    let r = s
        .call("POST", &format!("{uri}/match"), json!({"tmdb_id": 1}))
        .await;
    assert_eq!(r.status, 400, "TMDB not configured");
}

#[tokio::test]
async fn video_streaming_hls_and_subtitles() {
    let s = server(false).await;
    let dir = s.media.join("tv/Show/Season 1");
    std::fs::create_dir_all(&dir).unwrap();
    let srt = s.media.join("x.srt");
    std::fs::write(
        &srt,
        "1\n00:00:01,000 --> 00:00:02,000\nEmbedded\n\n2\n00:00:15,000 --> 00:00:16,000\nLate\n",
    )
    .unwrap();
    for ep in 1..=2 {
        let out = dir.join(format!("Show S01E0{ep}.mkv"));
        if !ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "testsrc=s=320x240:r=24:d=20",
            "-f",
            "lavfi",
            "-i",
            "sine=d=20",
            "-i",
            srt.to_str().unwrap(),
            "-map",
            "0",
            "-map",
            "1",
            "-map",
            "1",
            "-map",
            "2",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast",
            "-pix_fmt",
            "yuv420p",
            "-g",
            "48",
            "-bf",
            "2",
            "-c:a",
            "aac",
            "-c:s",
            "srt",
            "-metadata:s:a:1",
            "language=spa",
            out.to_str().unwrap(),
        ]) {
            return;
        }
    }
    std::fs::write(
        dir.join("Show S01E01.es.srt"),
        b"1\n00:00:03,000 --> 00:00:04,000\nma\xf1ana\n",
    )
    .unwrap();
    s.library("shows", "tv").await;
    let id = s.get("/api/titles?category=shows").await["items"][0]["id"]
        .as_i64()
        .unwrap();
    let show = s.get(&format!("/api/titles/{id}")).await;
    assert_eq!(show["episodes"].as_array().unwrap().len(), 2);
    let ep1 = show["episodes"][0]["id"].clone();
    let file = show["files"]
        .as_array()
        .unwrap()
        .iter()
        .find(|f| f["episode_id"] == ep1)
        .unwrap()["id"]
        .as_i64()
        .unwrap();

    let info = s.get(&format!("/api/files/{file}/playback")).await;
    assert!((19_000..=21_000).contains(&info["duration_ms"].as_i64().unwrap()));
    assert_eq!(info["audio"].as_array().unwrap().len(), 2);
    assert_eq!(info["audio"][1]["language"], "spa");
    assert!(info["mime"].as_str().unwrap().contains("avc1."), "{info}");
    assert!(info["next"].is_i64() && info["previous"].is_null());
    let subs = info["subtitles"].as_array().unwrap();
    assert_eq!(subs.len(), 2);
    for (sub, text) in subs.iter().zip(["Embedded", "mañana"]) {
        let r = s
            .call(
                "GET",
                &format!(
                    "/api/files/{file}/subtitles/{}",
                    sub["track"].as_str().unwrap()
                ),
                Value::Null,
            )
            .await;
        assert!(String::from_utf8(r.body).unwrap().contains(text));
    }
    assert_eq!(
        s.call("GET", &format!("/api/files/{file}/thumb/md"), Value::Null)
            .await
            .status,
        200
    );

    for (options, transcoding) in [
        (
            json!({"start": 9, "audio": info["audio"][1]["index"]}),
            false,
        ),
        (json!({"start": 9, "height": 144}), true),
    ] {
        let h = s
            .ok("POST", &format!("/api/files/{file}/hls"), options)
            .await;
        assert_eq!(h["transcoding"], transcoding);
        let start = h["start"].as_f64().unwrap();
        // Keyframes every 2 s: a copy starts at 8, a conversion exactly at 9.
        assert!(
            (start - if transcoding { 9.0 } else { 8.0 }).abs() < 0.2,
            "start {start}"
        );
        let url = h["url"].as_str().unwrap();
        let mut text = String::new();
        for _ in 0..100 {
            text = String::from_utf8(s.call("GET", url, Value::Null).await.body).unwrap();
            if text.contains("ENDLIST") {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let total: f64 = text
            .lines()
            .filter_map(|l| {
                l.strip_prefix("#EXTINF:")?
                    .trim_end_matches(',')
                    .parse::<f64>()
                    .ok()
            })
            .sum();
        assert!(
            (total - (20.0 - start)).abs() < 0.6,
            "{total} from {start}: {text}"
        );
        assert!(text.starts_with("#EXTM3U\n#EXT-X-START:TIME-OFFSET=0,"));
        let seg = url.replace("index.m3u8", "seg00000.ts");
        assert_eq!(s.call("GET", &seg, Value::Null).await.body[0], 0x47);
        assert_eq!(
            s.call("GET", &url.replace("index.m3u8", "..%2Fx"), Value::Null)
                .await
                .status,
            404
        );
        s.ok("DELETE", url.trim_end_matches("/index.m3u8"), Value::Null)
            .await;
        assert_eq!(s.call("GET", url, Value::Null).await.status, 404);
    }

    // Seeking quickly starts conversions faster than they can be stopped. Those of one player
    // replace each other instead of using up the limit, which is 2 here.
    let start = |player: &str, order: u64| {
        let body = json!({"height": 144, "player": player, "order": order});
        let (s, uri) = (&s, format!("/api/files/{file}/hls"));
        async move { s.call("POST", &uri, body).await }
    };
    let seeks = futures::future::join_all((1..=5).map(|n| start("a", n))).await;
    let count = |code: u16| seeks.iter().filter(|r| r.status == code).count();
    assert_eq!(seeks[4].status, 200, "the last one wins");
    assert_eq!(count(200) + count(409), 5);
    let first = start("a", 6).await.json()["url"].clone();
    let second = start("a", 7).await.json()["url"].clone();
    assert_eq!(start("a", 6).await.status, 409, "late request");
    for (url, status) in [(&first, 404), (&second, 200)] {
        let r = s.call("GET", url.as_str().unwrap(), Value::Null).await;
        assert_eq!(r.status, status);
    }
    assert_eq!(start("b", 1).await.status, 200);
    assert_eq!(start("c", 1).await.status, 429);
    assert_eq!(start(&"x".repeat(65), 1).await.status, 400);

    s.ok(
        "POST",
        &format!("/api/titles/{id}/watched"),
        json!({"watched": true, "episode_id": ep1}),
    )
    .await;
    let home = s.get("/api/home").await;
    assert_eq!(home["next_up"][0]["number"], 2);
}

#[tokio::test]
async fn music_library() {
    let s = server(false).await;
    let dir = s.media.join("music/Artist/Album");
    std::fs::create_dir_all(&dir).unwrap();
    for (n, ext) in [(1, "mp3"), (2, "flac"), (3, "m4a"), (4, "ogg"), (5, "wav")] {
        let (track, title) = (format!("track={n}"), format!("title=Song {n}"));
        let mut args = vec![
            "-f",
            "lavfi",
            "-i",
            "sine=d=1",
            "-metadata",
            "artist=The Artist",
            "-metadata",
            "album=An Album",
            "-metadata",
            "genre=Rock",
            "-metadata",
            "date=1999",
            "-metadata",
            &track,
            "-metadata",
            &title,
        ];
        if ext == "ogg" {
            // The encoder that every build of ffmpeg has.
            args.extend(["-c:a", "vorbis", "-strict", "-2", "-ac", "2"]);
        }
        let out = dir.join(format!("0{n}.{ext}"));
        args.push(out.to_str().unwrap());
        if !ffmpeg(&args) {
            return;
        }
    }
    image::RgbImage::new(50, 50)
        .save(dir.join("cover.png"))
        .unwrap();
    s.library("music", "music").await;
    let artists = s.get("/api/music/artists").await;
    assert_eq!(artists["items"][0]["name"], "The Artist", "{artists}");
    let albums = s.get("/api/music/albums?sort=added").await;
    let album = s
        .get(&format!("/api/music/albums/{}", albums["items"][0]["id"]))
        .await;
    assert_eq!(
        (&album["year"], &album["genre"]),
        (&json!(1999), &json!("Rock"))
    );
    let tracks: Vec<i64> = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].as_i64().unwrap())
        .collect();
    assert_eq!(tracks.len(), 5, "{album}");
    let cover = format!("/api/artwork/{}", album["cover"].as_str().unwrap());
    assert_eq!(s.call("GET", &cover, Value::Null).await.status, 200);
    assert_eq!(
        s.call("GET", "/api/artwork/..%2F..%2Fpassword", Value::Null)
            .await
            .status,
        404
    );
    let r = s
        .call(
            "GET",
            &format!("/api/files/{}/stream?compatible=true", tracks[1]),
            Value::Null,
        )
        .await;
    assert_eq!(r.headers["content-type"], "audio/mp4");
    // In pieces, for the Apple Watch.
    let song = |name: &'static str| {
        let uri = format!("/api/files/{}/song/{name}", tracks[1]);
        let s = &s;
        async move { s.call("GET", &uri, Value::Null).await }
    };
    let list = song("index.m3u8").await;
    assert_eq!(
        list.headers["content-type"],
        "application/vnd.apple.mpegurl"
    );
    let list = String::from_utf8(list.body.to_vec()).unwrap();
    assert!(
        list.contains("song.m4s") && list.contains("#EXT-X-ENDLIST"),
        "{list}"
    );
    assert_eq!(&song("song.m4s").await.body[4..8], b"ftyp");
    assert_eq!(song("other").await.status, 404);
    assert_eq!(
        s.get("/api/music/genres").await,
        json!([{"name": "Rock", "tracks": 5}])
    );
    assert_eq!(
        s.get("/api/music/tracks?genre=Rock&limit=2").await["items"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    let root = s.get("/api/music/folders").await["folders"][0]["path"]
        .as_str()
        .unwrap()
        .to_string();
    let sub = s
        .get(&format!(
            "/api/music/folders?path={}",
            enc(std::path::Path::new(&root))
        ))
        .await;
    assert_eq!(sub["folders"][0]["name"], "Artist");
    assert_eq!(
        s.get("/api/search?q=song").await["tracks"]
            .as_array()
            .unwrap()
            .len(),
        5
    );
    let artist = s
        .get(&format!("/api/music/artists/{}", album["artist_id"]))
        .await;
    assert_eq!(artist["tracks"].as_array().unwrap().len(), 5);

    let id = s
        .ok("POST", "/api/music/playlists", json!({"name": "Mix"}))
        .await["id"]
        .clone();
    let uri = format!("/api/music/playlists/{id}");
    s.ok(
        "POST",
        &format!("{uri}/items"),
        json!({"tracks": [tracks[2], tracks[0]]}),
    )
    .await;
    s.ok(
        "POST",
        &format!("{uri}/items"),
        json!({"tracks": [tracks[2]]}),
    )
    .await;
    let order = |v: Value| {
        v["tracks"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["id"].as_i64().unwrap())
            .collect::<Vec<_>>()
    };
    assert_eq!(
        order(s.get(&uri).await),
        [tracks[2], tracks[0], tracks[2]],
        "duplicates are allowed"
    );
    s.ok(
        "PUT",
        &format!("{uri}/items"),
        json!({"tracks": [tracks[0], tracks[4]]}),
    )
    .await;
    assert_eq!(order(s.get(&uri).await), [tracks[0], tracks[4]]);
    // The heart: the playlist is made by the first one, and has each song once.
    assert_eq!(s.get("/api/music/favorites").await, json!([]));
    let favorite = |ids: Vec<i64>, on: bool| {
        let body = json!({"tracks": ids, "favorite": on});
        let s = &s;
        async move { s.ok("POST", "/api/music/favorites", body).await }
    };
    favorite(vec![tracks[3], tracks[1], tracks[3], 999_999], true).await;
    favorite(vec![tracks[1], tracks[0]], true).await;
    let expected = json!([tracks[3], tracks[1], tracks[0]]);
    assert_eq!(s.get("/api/music/favorites").await, expected);
    let lists = s.get("/api/music/playlists").await;
    assert_eq!(
        (
            &lists[0]["name"],
            &lists[0]["favorites"],
            &lists[0]["tracks"]
        ),
        (&json!("Favorites"), &json!(true), &json!(3))
    );
    assert_eq!(lists[1]["favorites"], false);
    favorite(vec![tracks[1]], false).await;
    assert_eq!(
        s.get("/api/music/favorites").await,
        json!([tracks[3], tracks[0]])
    );
    // Without it, the next heart makes another.
    let uri = format!("/api/music/playlists/{}", lists[0]["id"]);
    s.ok("DELETE", &uri, Value::Null).await;
    favorite(vec![tracks[2]], true).await;
    assert_eq!(s.get("/api/music/favorites").await, json!([tracks[2]]));
    // What is listened to, sent twice after losing the answer.
    assert_eq!(s.get("/api/music/history").await["recent"], json!([]));
    let plays = json!({"plays": [
        {"id": tracks[1], "at": "2024-05-01T10:00:00Z"}, {"id": tracks[1], "at": "2024-05-02T10:00:00Z"},
        {"id": tracks[1], "at": "2024-05-03T10:00:00Z"}, {"id": tracks[0]}, {"id": 999_999},
    ]});
    assert_eq!(
        s.ok("POST", "/api/music/plays", plays.clone()).await["saved"],
        4
    );
    assert_eq!(s.ok("POST", "/api/music/plays", plays).await["saved"], 1);
    let history = s.get("/api/music/history").await;
    assert_eq!(history["recent"][0]["id"], tracks[0], "{history}");
    assert_eq!(history["top"].as_array().unwrap().len(), 1);
    assert_eq!(history["albums"].as_array().unwrap().len(), 1);
    let mixes = s.get("/api/music/mixes").await;
    let names: Vec<&str> = mixes
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["id"].as_str().unwrap())
        .collect();
    assert_eq!(
        names,
        ["recent", "month", "top", "forgotten", "unplayed", "added"],
        "{mixes}"
    );
    for (id, first, count) in [("top", 1, 2), ("forgotten", 1, 1)] {
        let mix = s.get(&format!("/api/music/mixes/{id}")).await;
        let list = mix["tracks"].as_array().unwrap();
        assert_eq!(
            (list.len(), &list[0]["id"]),
            (count, &json!(tracks[first])),
            "{mix}"
        );
    }
    assert_eq!(
        s.get("/api/music/mixes/unplayed").await["tracks"]
            .as_array()
            .unwrap()
            .len(),
        tracks.len() - 2
    );
    assert_eq!(
        s.call("GET", "/api/music/mixes/x", Value::Null)
            .await
            .status,
        404
    );
}

#[tokio::test]
async fn watcher_picks_up_changes() {
    let s = server(false).await;
    let dir = s.media.join("live");
    let id = s.library("photos", "live").await;
    s.ok(
        "PATCH",
        &format!("/api/libraries/{id}"),
        json!({"watch": true}),
    )
    .await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    jpeg(&dir.join("sub/new.jpg"), 50, 50, None, 1);
    let count = |n: usize| {
        let s = &s;
        async move {
            for _ in 0..100 {
                if s.get("/api/photos/ids").await.as_array().unwrap().len() == n {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            panic!("never reached {n} photos");
        }
    };
    count(1).await;
    std::fs::remove_dir_all(dir.join("sub")).unwrap();
    count(0).await;
}

#[tokio::test]
async fn tmdb_settings() {
    let s = server(true).await;
    let uri = "/api/settings/tmdb";
    let key = json!({ "key": TMDB_KEY });
    for (method, uri) in [("GET", "/api/settings"), ("PUT", uri), ("DELETE", uri)] {
        assert_eq!(s.call(method, uri, key.clone()).await.status, 401);
    }

    let s = server(false).await;
    std::fs::create_dir_all(s.media.join("movies")).unwrap();
    let file = s.media.join("movies/Some Movie (2001).mp4");
    let made = ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "testsrc=d=1:s=64x64",
        file.to_str().unwrap(),
    ]);
    if !made {
        return;
    }
    s.library("movies", "movies").await;
    let title =
        || async { s.get("/api/titles?category=movies").await["items"][0]["title"].clone() };
    assert_eq!(title().await, "Some Movie");
    let tmdb = s.get("/api/settings").await["tmdb"].clone();
    assert_eq!(
        (&tmdb["configured"], &tmdb["hint"]),
        (&json!(false), &Value::Null)
    );

    // Neither malformed keys nor ones TMDB refuses are stored.
    for bad in ["", "nonsense", "ffffffffffffffffffffffffffffffff"] {
        let r = s.call("PUT", uri, json!({ "key": bad })).await;
        assert_eq!(r.status, 400, "{bad}");
    }
    let r = s.call("PUT", uri, json!({ "language": "x&y" })).await;
    assert_eq!(r.status, 400);
    assert_eq!(s.get("/api/system").await["tmdb"], false);

    // A valid key is used at once and never sent back.
    let r = s.call("PUT", uri, key).await;
    assert_eq!((r.status.as_u16(), &r.json()["started"]), (200, &json!(1)));
    s.idle().await;
    assert_eq!(title().await, "Movie en-US");
    let r = s.call("GET", "/api/settings", Value::Null).await;
    assert!(!String::from_utf8_lossy(&r.body).contains(TMDB_KEY));
    let tmdb = &r.json()["tmdb"];
    assert_eq!(
        (&tmdb["saved"], &tmdb["hint"]),
        (&json!(true), &json!("cdef"))
    );

    // With a picture it can be featured on the home page.
    let featured = || async { s.get("/api/home").await["featured"].clone() };
    assert_eq!(featured().await, json!([]));
    sqlx::query("UPDATE titles SET backdrop = 'x.webp'")
        .execute(&s.db)
        .await
        .unwrap();
    s.app.invalidate();
    let f = featured().await;
    assert_eq!(
        (&f[0]["title"], &f[0]["total"]),
        (&json!("Movie en-US"), &json!(1))
    );

    // Another language refetches what was already matched.
    s.ok("PUT", uri, json!({ "language": "es-ES" })).await;
    s.idle().await;
    assert_eq!(title().await, "Movie es-ES");
    let stored = streaming_media::settings::load(&s.app.cfg, &s.db)
        .await
        .unwrap();
    assert_eq!(
        (stored.tmdb.key.as_deref(), stored.tmdb.language.as_str()),
        (Some(TMDB_KEY), "es-ES")
    );

    let r = s.ok("DELETE", uri, Value::Null).await;
    assert_eq!(r["tmdb"]["configured"], false);
    assert_eq!(title().await, "Movie es-ES");
}

#[tokio::test]
async fn new_episodes_get_metadata() {
    let s = server(false).await;
    let dir = s.media.join("tv/Some Show");
    std::fs::create_dir_all(&dir).unwrap();
    // Not real videos, but they are listed all the same.
    let add = |name: &str| std::fs::write(dir.join(name), "x").unwrap();
    s.ok("PUT", "/api/settings/tmdb", json!({ "key": TMDB_KEY }))
        .await;
    add("Some Show S01E01.mkv");
    let lib = s.library("shows", "tv").await;
    let id = s.get("/api/titles?category=shows").await["items"][0]["id"].clone();
    let plots = || async {
        let show = s.get(&format!("/api/titles/{id}")).await;
        let list = show["episodes"].as_array().unwrap().clone();
        list.into_iter()
            .map(|mut e| e["overview"].take())
            .collect::<Vec<_>>()
    };
    assert_eq!(plots().await, [json!("Plot 1")]);

    // Another episode of a season that is already known.
    add("Some Show S01E02.mkv");
    s.scan(lib).await;
    assert_eq!(plots().await, [json!("Plot 1"), json!("Plot 2")]);
    // A season TMDB doesn't have.
    add("Some Show S02E01.mkv");
    s.scan(lib).await;
    assert_eq!(
        plots().await,
        [json!("Plot 1"), json!("Plot 2"), Value::Null]
    );
    let pending: i64 = sqlx::query_scalar("SELECT count(*) FROM episodes WHERE NOT looked_up")
        .fetch_one(&s.db)
        .await
        .unwrap();
    assert_eq!(pending, 0, "unknown seasons aren't requested in every scan");
}

#[tokio::test]
async fn full_scans_retry_failed_files() {
    let s = server(false).await;
    let path = s.media.join("photos/a.jpg");
    jpeg(&path, 50, 50, None, 1);
    let lib = s.library("photos", "photos").await;
    let status = || async {
        sqlx::query_scalar::<_, String>("SELECT scan_status FROM files")
            .fetch_one(&s.db)
            .await
            .unwrap()
    };
    assert_eq!(status().await, "ok");
    // As left by a passing failure: the file itself doesn't change afterwards.
    sqlx::query("UPDATE files SET scan_status = 'error', scan_error = 'timed out'")
        .execute(&s.db)
        .await
        .unwrap();
    scanner::refresh_paths(&s.app, vec![path]).await.unwrap();
    assert_eq!(status().await, "error");
    s.scan(lib).await;
    assert_eq!(status().await, "ok");
}

/// A full scan deletes the files whose generation is older than its own, so an update that
/// began before it must not take them back.
#[tokio::test]
async fn updates_keep_the_generation_of_a_newer_scan() {
    let s = server(false).await;
    let path = s.media.join("photos/a.jpg");
    jpeg(&path, 50, 50, None, 1);
    s.library("photos", "photos").await;
    let newer = i64::MAX;
    sqlx::query("UPDATE files SET scan_gen = $1")
        .bind(newer)
        .execute(&s.db)
        .await
        .unwrap();
    // First unchanged, then with new content.
    for size in [None, Some(80)] {
        if let Some(size) = size {
            jpeg(&path, size, size, None, 1);
        }
        scanner::refresh_paths(&s.app, vec![path.clone()])
            .await
            .unwrap();
        let generation: i64 = sqlx::query_scalar("SELECT scan_gen FROM files")
            .fetch_one(&s.db)
            .await
            .unwrap();
        assert_eq!(generation, newer, "{size:?}");
    }
}

#[tokio::test]
async fn rotation_is_saved() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    std::fs::create_dir_all(&dir).unwrap();
    let photo = dir.join("a.png");
    let paint = |w: u32, h: u32| {
        image::RgbImage::from_fn(w, h, |x, _| {
            image::Rgb(if x < w / 2 { [250, 0, 0] } else { [0, 0, 250] })
        })
        .save(&photo)
        .unwrap()
    };
    paint(640, 320);
    let clip = dir.join("b.mp4");
    let has_clip = ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "testsrc=duration=1:size=320x240:rate=10",
        "-pix_fmt",
        "yuv420p",
        clip.to_str().unwrap(),
    ]);
    let lib = s.library("photos", "photos").await;
    let original = std::fs::read(&photo).unwrap();

    let item = |name: &'static str| {
        let s = &s;
        async move {
            let id: i64 = sqlx::query_scalar("SELECT id FROM files WHERE name = $1")
                .bind(name)
                .fetch_one(&s.db)
                .await
                .unwrap();
            let items = s
                .get("/api/photos/items?from=1900-01-01&to=2900-01-01")
                .await;
            let item = items.as_array().unwrap().iter().find(|i| i["id"] == id);
            (id, item.unwrap().clone())
        }
    };
    let thumb = |id: i64, size: &'static str| {
        let s = &s;
        async move {
            let uri = format!("/api/files/{id}/thumb/{size}");
            let r = s.call("GET", &uri, Value::Null).await;
            assert_eq!(r.status, 200, "{uri}");
            image::load_from_memory(&r.body).unwrap().into_rgb8()
        }
    };
    let (id, before) = item("a.png").await;
    assert_eq!((&before["w"], &before["r"]), (&json!(640), &json!(0)));
    let uri = format!("/api/files/{id}/rotation");
    thumb(id, "lg").await;

    s.ok("PUT", &uri, json!({"rotation": 90})).await;
    let (_, turned) = item("a.png").await;
    assert_eq!(turned["r"], 90);
    assert_eq!((&turned["w"], &turned["h"]), (&json!(320), &json!(640)));
    assert_ne!(turned["p"], before["p"]);
    for size in ["sm", "md", "lg"] {
        let t = thumb(id, size).await;
        assert!(t.height() > t.width(), "{size}");
        // Clockwise: what was on the left is now at the top.
        let (top, bottom) = (t.get_pixel(20, 5), t.get_pixel(20, t.height() - 5));
        assert!(top[0] > 200 && bottom[2] > 200, "{size} {top:?} {bottom:?}");
    }
    assert_eq!(std::fs::read(&photo).unwrap(), original);
    let detail = s.get(&format!("/api/photos/{id}")).await;
    assert_eq!(
        (&detail["rotation"], &detail["width"]),
        (&json!(90), &json!(320))
    );
    let ids = s.get("/api/photos/ids").await;
    assert!(ids.as_array().unwrap().contains(&json!([id, false, 90])));

    // It is kept when the file changes and is indexed again.
    paint(800, 200);
    s.scan(lib).await;
    let (_, again) = item("a.png").await;
    assert_eq!(
        (&again["w"], &again["h"], &again["r"]),
        (&json!(200), &json!(800), &json!(90))
    );
    s.ok("PUT", &uri, json!({"rotation": 270})).await;
    assert_eq!(item("a.png").await.1["w"], 200);
    assert!(thumb(id, "sm").await.get_pixel(20, 5)[2] > 200);
    s.ok("PUT", &uri, json!({"rotation": 0})).await;
    assert_eq!(item("a.png").await.1["w"], 800);

    for bad in [json!({"rotation": 45}), json!({"rotation": 360})] {
        assert_eq!(s.call("PUT", &uri, bad).await.status, 400);
    }
    let missing = s
        .call("PUT", "/api/files/999999/rotation", json!({"rotation": 90}))
        .await;
    assert_eq!(missing.status, 404);

    if has_clip {
        let (id, _) = item("b.mp4").await;
        let uri = format!("/api/files/{id}/rotation");
        s.ok("PUT", &uri, json!({"rotation": 270})).await;
        let (_, clip) = item("b.mp4").await;
        assert_eq!((&clip["w"], &clip["h"]), (&json!(240), &json!(320)));
        let t = thumb(id, "md").await;
        assert!(t.height() > t.width());
        let info = s.get(&format!("/api/files/{id}/playback")).await;
        assert_eq!(info["rotation"], 270);
    }
}

#[tokio::test]
async fn memories_and_map() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    for (name, taken) in [
        ("a", "2020:12:25 10:00:00"),
        ("b", "2020:12:25 12:00:00"),
        ("c", "2015:12:25 09:00:00"),
        ("today", "2026:12:25 09:00:00"),
        ("other", "2020:12:24 09:00:00"),
        ("leap", "2016:02:29 09:00:00"),
    ] {
        jpeg(&dir.join(format!("{name}.jpg")), 40, 30, Some(taken), 1);
    }
    s.library("photos", "photos").await;
    let years = s.get("/api/photos/memories?date=2026-12-25").await;
    let years = years.as_array().unwrap();
    assert_eq!(years.len(), 2);
    assert_eq!(
        (&years[0]["year"], &years[0]["count"]),
        (&json!(2020), &json!(2))
    );
    assert_eq!(years[0]["items"].as_array().unwrap().len(), 2);
    assert_eq!(years[1]["year"], 2015);
    let grid = s.get("/api/photos/buckets?memories=2026-12-25").await;
    assert_eq!(grid, json!([["2020-12-25", 2], ["2015-12-25", 1]]));
    let leap = |d: &'static str| s.get(d);
    assert_eq!(
        leap("/api/photos/memories?date=2027-02-28").await[0]["year"],
        2016
    );
    assert_eq!(
        leap("/api/photos/memories?date=2028-02-28").await,
        json!([])
    );

    // Two in Madrid, one in Fiji on each side of the date line.
    for (name, lat, lon) in [
        ("a", 40.4168, -3.7038),
        ("b", 40.4169, -3.7039),
        ("c", -17.0, 179.9),
        ("other", -17.0, -179.9),
    ] {
        sqlx::query(
            "UPDATE photos AS p SET latitude = $2, longitude = $3 FROM files f WHERE f.id = p.file_id AND f.name = $1",
        )
        .bind(format!("{name}.jpg"))
        .bind(lat)
        .bind(lon)
        .execute(&s.db)
        .await
        .unwrap();
    }
    let map = s.get("/api/photos/map?area=-90,-180,90,180&zoom=3.5").await;
    assert_eq!(map["total"], 4);
    let groups = map["groups"].as_array().unwrap();
    assert_eq!(groups.len(), 3);
    assert_eq!(groups[0]["count"], 2);
    // The photos of a group are exactly the ones inside its area.
    let inside = format!(
        "/api/photos/buckets?area={}",
        groups[0]["area"].as_str().unwrap()
    );
    assert_eq!(s.get(&inside).await, json!([["2020-12-25", 2]]));
    let near = s.get("/api/photos/map?area=40,-4,41,-3&zoom=20").await;
    assert_eq!(near["groups"].as_array().unwrap().len(), 2);
    let fiji = s.get("/api/photos/map?area=-20,170,-10,-170&zoom=8").await;
    assert_eq!(fiji["groups"].as_array().unwrap().len(), 2);
    for bad in ["1,2,3", "a,b,c,d", "NaN,0,1,1"] {
        let r = s
            .call(
                "GET",
                &format!("/api/photos/map?area={bad}&zoom=1"),
                Value::Null,
            )
            .await;
        assert_eq!(r.status, 400, "{bad}");
    }
}

#[tokio::test]
async fn duplicates_keep_one_copy() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    let photo = dir.join("a.jpg");
    jpeg(&photo, 60, 40, Some("2020:01:02 10:00:00"), 1);
    std::fs::create_dir_all(dir.join("phone")).unwrap();
    std::fs::copy(&photo, dir.join("phone/copy.jpg")).unwrap();
    std::fs::copy(&photo, dir.join("phone/again.jpg")).unwrap();
    // Same size, other content.
    let mut other = std::fs::read(&photo).unwrap();
    let last = other.len() - 3;
    other[last] ^= 1;
    std::fs::write(dir.join("different.jpg"), other).unwrap();
    s.library("photos", "photos").await;
    // The same files in a second library aren't copies.
    s.library("photos", "photos/phone").await;

    let find = || async {
        s.ok("POST", "/api/photos/duplicates/scan", Value::Null)
            .await;
        for _ in 0..100 {
            let v = s.get("/api/photos/duplicates").await;
            if v["running"].is_null() {
                return v;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        panic!("still comparing");
    };
    let found = find().await;
    assert_eq!(
        (&found["total"], &found["copies"]),
        (&json!(1), &json!(2)),
        "{found}"
    );
    let id = |name: &'static str| {
        let pool = s.db.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT min(id) FROM files WHERE name = $1")
                .bind(name)
                .fetch_one(&pool)
                .await
                .unwrap()
        }
    };
    let (a, copy, again, different) = (
        id("a.jpg").await,
        id("copy.jpg").await,
        id("again.jpg").await,
        id("different.jpg").await,
    );
    s.ok(
        "POST",
        "/api/photos/favorite",
        json!({"ids": [copy], "favorite": true}),
    )
    .await;
    let album = s
        .ok(
            "POST",
            "/api/photos/albums",
            json!({"name": "x", "ids": [again]}),
        )
        .await;
    assert_eq!(find().await["groups"][0]["files"][0]["id"], copy);

    // Neither a different photo nor the file itself can go.
    let r = s
        .ok(
            "POST",
            "/api/photos/duplicates/remove",
            json!({"groups": [{"keep": a, "remove": [different, a]}]}),
        )
        .await;
    assert_eq!(r["removed"], 0);
    assert_eq!(r["failed"].as_array().unwrap().len(), 2);
    assert!(photo.exists() && dir.join("different.jpg").exists());

    let r = s
        .ok(
            "POST",
            "/api/photos/duplicates/remove",
            json!({"groups": [{"keep": a, "remove": [copy, again]}]}),
        )
        .await;
    assert_eq!(r, json!({"removed": 2, "failed": []}));
    assert!(photo.exists() && !dir.join("phone/copy.jpg").exists());
    assert_eq!(
        s.get("/api/trash").await["items"].as_array().unwrap().len(),
        2
    );
    assert_eq!(find().await["total"], 0);
    let kept = s.get(&format!("/api/photos/{a}")).await;
    assert_eq!(kept["favorite"], true);
    assert_eq!(kept["albums"][0]["id"], album["id"]);

    // A file that changes is compared again.
    std::fs::write(dir.join("different.jpg"), std::fs::read(&photo).unwrap()).unwrap();
    scanner::refresh_paths(&s.app, vec![dir.join("different.jpg")])
        .await
        .unwrap();
    assert_eq!(find().await["copies"], 1);
}

#[tokio::test]
async fn shared_albums() {
    let s = server(true).await;
    let dir = s.media.join("photos");
    jpeg(&dir.join("in.jpg"), 60, 40, None, 1);
    jpeg(&dir.join("out.jpg"), 60, 40, None, 1);
    let login = s
        .call(
            "POST",
            "/api/auth/login",
            json!({"password": common::PASSWORD}),
        )
        .await;
    let cookie = login.headers["set-cookie"].to_str().unwrap().to_string();
    let call = |method: &'static str, uri: String, body: Value| {
        let req = axum::http::Request::builder()
            .method(method)
            .uri(uri)
            .header("cookie", cookie.split(';').next().unwrap())
            .header("content-type", "application/json")
            .body(axum::body::Body::from(if body.is_null() {
                String::new()
            } else {
                body.to_string()
            }))
            .unwrap();
        s.send(req)
    };
    let lib = json!({"name": "p", "kind": "photos", "folders": [dir], "watch": false});
    assert_eq!(call("POST", "/api/libraries".into(), lib).await.status, 200);
    s.idle().await;
    let id = |name: &'static str| {
        let pool = s.db.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT id FROM files WHERE name = $1")
                .bind(name)
                .fetch_one(&pool)
                .await
                .unwrap()
        }
    };
    let (inside, outside) = (id("in.jpg").await, id("out.jpg").await);
    let album = call(
        "POST",
        "/api/photos/albums".into(),
        json!({"name": "Trip", "ids": [inside]}),
    )
    .await
    .json()["id"]
        .clone();
    let shares = format!("/api/photos/albums/{album}/shares");
    // Only who is signed in creates links.
    let anonymous = s.call("POST", &shares, json!({"days": 7})).await;
    assert_eq!(anonymous.status, 401);
    for days in [0, 366] {
        let r = call("POST", shares.clone(), json!({ "days": days })).await;
        assert_eq!(r.status, 400);
    }
    let share = call("POST", shares.clone(), json!({"days": 7}))
        .await
        .json();
    let base = format!("/api/shared/{}", share["token"].as_str().unwrap());
    let seen = s.get(&base).await;
    assert_eq!(seen["name"], "Trip");
    assert_eq!(seen["items"].as_array().unwrap().len(), 1);

    let status = |uri: String| {
        let s = &s;
        async move { s.call("GET", &uri, Value::Null).await.status.as_u16() }
    };
    assert_eq!(status(format!("{base}/thumb/{inside}/md")).await, 200);
    // Nothing else is reachable with the link: other photos, originals, or the rest of the API.
    assert_eq!(status(format!("{base}/thumb/{outside}/md")).await, 404);
    assert_eq!(status(format!("{base}/video/{inside}")).await, 404);
    assert_eq!(status(format!("/api/files/{inside}/stream")).await, 401);
    assert_eq!(status(format!("{base}0")).await, 404);

    sqlx::query(concat!(
        "UPDATE shares SET expires_at = ",
        now!("-1 second")
    ))
    .execute(&s.db)
    .await
    .unwrap();
    assert_eq!(status(base.clone()).await, 404);
    assert_eq!(status(format!("{base}/thumb/{inside}/md")).await, 404);
    assert_eq!(
        call("GET", shares.clone(), Value::Null).await.json(),
        json!([])
    );

    let share = call("POST", shares.clone(), json!({"days": 1}))
        .await
        .json();
    let base = format!("/api/shared/{}", share["token"].as_str().unwrap());
    assert_eq!(status(base.clone()).await, 200);
    call(
        "DELETE",
        format!("/api/shares/{}", share["id"]),
        Value::Null,
    )
    .await;
    assert_eq!(status(base).await, 404);
}

#[tokio::test]
async fn watchlist() {
    let s = server(false).await;
    let dir = s.media.join("movies");
    std::fs::create_dir_all(&dir).unwrap();
    for name in ["One (2001).mp4", "Two (2002).mp4"] {
        std::fs::write(dir.join(name), b"not a video").unwrap();
    }
    s.library("movies", "movies").await;
    let list = s.get("/api/titles?category=movies").await;
    let ids: Vec<i64> = list["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].as_i64().unwrap())
        .collect();
    assert_eq!(ids.len(), 2);
    for id in &ids {
        s.ok(
            "PUT",
            &format!("/api/titles/{id}/watchlist"),
            json!({"listed": true}),
        )
        .await;
    }
    let saved = s.get("/api/watchlist").await;
    assert_eq!(
        (&saved[0]["id"], &saved[1]["id"]),
        (&json!(ids[1]), &json!(ids[0]))
    );
    assert_eq!(
        s.get(&format!("/api/titles/{}", ids[0])).await["watchlist"],
        true
    );
    // Once watched it stays in the list but no longer takes room at home.
    s.ok(
        "POST",
        &format!("/api/titles/{}/watched", ids[0]),
        json!({"watched": true}),
    )
    .await;
    let home = s.get("/api/home").await;
    assert_eq!(home["watchlist"].as_array().unwrap().len(), 1);
    s.ok(
        "PUT",
        &format!("/api/titles/{}/watchlist", ids[1]),
        json!({"listed": false}),
    )
    .await;
    assert_eq!(s.get("/api/watchlist").await.as_array().unwrap().len(), 1);
    let missing = s
        .call("PUT", "/api/titles/9999/watchlist", json!({"listed": true}))
        .await;
    assert_eq!(missing.status, 404);
}

#[tokio::test(flavor = "multi_thread")]
async fn radio_stations() {
    let s = server(false).await;
    let list = s.get("/api/music/radios").await;
    let list = list.as_array().unwrap();
    assert_eq!(list[0]["name"], "RockFM");
    assert!(list
        .iter()
        .all(|r| r["url"].as_str().unwrap().starts_with("https://")));
    let rock = list[0]["id"].as_i64().unwrap();
    let mine = json!({"name": " Mine ", "url": "https://example.com/live.mp3", "genre": " "});
    s.ok("POST", "/api/music/radios", mine.clone()).await;
    let all = s.get("/api/music/radios").await;
    let last = all.as_array().unwrap().last().unwrap().clone();
    assert_eq!(all.as_array().unwrap().len(), list.len() + 1);
    assert_eq!(
        (&last["name"], &last["genre"]),
        (&json!("Mine"), &Value::Null)
    );
    // The same address twice, and those that the clients couldn't play.
    assert_eq!(s.call("POST", "/api/music/radios", mine).await.status, 409);
    for url in ["http://example.com/a", "javascript:alert(1)", "radio", ""] {
        let body = json!({"name": "Bad", "url": url});
        let answer = s.call("POST", "/api/music/radios", body).await;
        assert_eq!(answer.status, 400, "{url}");
    }
    let nameless = json!({"name": " ", "url": "https://example.com/b"});
    let answer = s.call("POST", "/api/music/radios", nameless).await;
    assert_eq!(answer.status, 400);
    let edited = json!({"name": "Rock", "url": "https://example.com/rock", "genre": "Rock"});
    s.ok("PUT", &format!("/api/music/radios/{rock}"), edited.clone())
        .await;
    s.ok(
        "DELETE",
        &format!("/api/music/radios/{}", last["id"]),
        json!({}),
    )
    .await;
    let now = s.get("/api/music/radios").await;
    assert_eq!(now.as_array().unwrap().len(), list.len());
    assert_eq!(
        (&now[0]["name"], &now[0]["url"]),
        (&json!("Rock"), &json!("https://example.com/rock"))
    );
    let missing = s.call("PUT", "/api/music/radios/9999", edited).await;
    assert_eq!(missing.status, 404);
}

#[tokio::test]
async fn radio_images() {
    let s = server(false).await;
    let first = || async { s.get("/api/music/radios").await[0].clone() };
    let (id, before) = (first().await["id"].clone(), first().await);
    assert_eq!(before["image"], Value::Null);
    let photo = s.media.join("logo.jpg");
    jpeg(&photo, 90, 60, None, 1);
    let bytes = std::fs::read(&photo).unwrap();
    let put = |id: Value, bytes: Vec<u8>| {
        let req = Request::put(format!("/api/music/radios/{id}/image"))
            .body(Body::from(bytes))
            .unwrap();
        s.send(req)
    };
    let stored = || std::fs::read_dir(s.app.cfg.data_dir.join("artwork")).map_or(0, |d| d.count());
    assert_eq!(put(id.clone(), bytes.clone()).await.status, 200);
    let image = first().await["image"].as_str().unwrap().to_owned();
    let uri = format!("/api/artwork/{image}");
    assert_eq!(s.call("GET", &uri, Value::Null).await.status, 200);
    // Editing the station keeps it, and another one takes the place of its file.
    let body = json!({"name": "Rock", "url": before["url"], "genre": null});
    s.ok("PUT", &format!("/api/music/radios/{id}"), body).await;
    assert_eq!(first().await["image"], image);
    assert_eq!(put(id.clone(), bytes.clone()).await.status, 200);
    assert_ne!(first().await["image"], image);
    assert_eq!(s.call("GET", &uri, Value::Null).await.status, 404);
    assert_eq!(put(id.clone(), b"not an image".to_vec()).await.status, 400);
    assert_eq!(put(json!(9999), bytes.clone()).await.status, 404);
    assert_eq!(stored(), 1);
    // Removed on purpose isn't the same as never had, for the search of logos.
    s.ok(
        "DELETE",
        &format!("/api/music/radios/{id}/image"),
        json!({}),
    )
    .await;
    assert_eq!((first().await["image"].clone(), stored()), (Value::Null, 0));
    let kept: Option<String> = sqlx::query_scalar("SELECT image FROM radios WHERE id = $1")
        .bind(id.as_i64())
        .fetch_one(&s.db)
        .await
        .unwrap();
    assert_eq!(kept.as_deref(), Some(""));
    assert_eq!(put(id.clone(), bytes).await.status, 200);
    s.ok("DELETE", &format!("/api/music/radios/{id}"), json!({}))
        .await;
    assert_eq!(stored(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn trash_keeps_what_was_deleted() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    let photo = dir.join("trip/a.jpg");
    jpeg(&photo, 60, 40, Some("2020:01:02 10:00:00"), 1);
    jpeg(&dir.join("trip/b.jpg"), 60, 40, None, 1);
    s.library("photos", "photos").await;
    let id = |name: &'static str| {
        let pool = s.db.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT id FROM files WHERE name = $1")
                .bind(name)
                .fetch_optional(&pool)
                .await
                .unwrap()
        }
    };
    let a = id("a.jpg").await.unwrap();
    s.ok(
        "POST",
        "/api/photos/favorite",
        json!({"ids": [a], "favorite": true}),
    )
    .await;
    s.ok(
        "POST",
        "/api/photos/albums",
        json!({"name": "x", "ids": [a]}),
    )
    .await;
    s.ok(
        "PUT",
        &format!("/api/files/{a}/rotation"),
        json!({"rotation": 90}),
    )
    .await;

    let remove = |path: std::path::PathBuf| {
        let s = &s;
        async move {
            s.ok("POST", "/api/fs/delete", json!({"paths": [path]}))
                .await;
            wait(|| !path.exists()).await;
        }
    };
    // First a file, then the folder it was in.
    remove(photo.clone()).await;
    remove(dir.join("trip")).await;
    for _ in 0..100 {
        if id("b.jpg").await.is_none() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!((id("a.jpg").await, id("b.jpg").await), (None, None));
    let trash = s.get("/api/trash").await;
    let items = trash["items"].as_array().unwrap();
    assert_eq!(
        (&items[0]["name"], &items[0]["kind"], &items[0]["files"]),
        (&json!("trip"), &json!("folder"), &json!(1)),
        "{trash}"
    );
    assert_eq!(
        (&items[1]["name"], &items[1]["kind"]),
        (&json!("a.jpg"), &json!("photo"))
    );
    // It isn't in the file manager, nor can it be reached by its path.
    let list = s.get(&format!("/api/fs/list?path={}", enc(&s.media))).await;
    assert_eq!(list["entries"].as_array().unwrap().len(), 1);
    let hidden = s.media.join(".smtrash");
    assert!(hidden.is_dir());
    for (uri, body) in [
        ("/api/fs/delete", json!({"paths": [hidden]})),
        ("/api/fs/rename", json!({"path": hidden, "name": "x"})),
        ("/api/fs/mkdir", json!({"dir": s.media, "name": ".smtrash"})),
    ] {
        assert!(s.call("POST", uri, body).await.status.is_client_error());
    }

    // The folder is made again; something new took the name meanwhile.
    std::fs::create_dir_all(dir.join("trip")).unwrap();
    jpeg(&photo, 10, 10, None, 1);
    let r = s
        .ok(
            "POST",
            "/api/trash/restore",
            json!({"ids": [items[1]["id"]]}),
        )
        .await;
    let back = dir.join("trip/a (2).jpg");
    assert_eq!(r, json!({"restored": [back], "failed": []}));
    for _ in 0..200 {
        let left: i64 = sqlx::query_scalar("SELECT count(*) FROM trash")
            .fetch_one(&s.db)
            .await
            .unwrap();
        if left == 1 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    let a = id("a (2).jpg").await.unwrap();
    let detail = s.get(&format!("/api/photos/{a}")).await;
    assert_eq!(
        (&detail["favorite"], &detail["rotation"], &detail["width"]),
        (&json!(true), &json!(90), &json!(40)),
        "{detail}"
    );
    assert_eq!(detail["albums"][0]["name"], "x");

    // For good: by hand, and after a month.
    let r = s
        .ok("POST", "/api/trash/erase", json!({"ids": [items[1]["id"]]}))
        .await;
    assert_eq!(r["erased"], 0);
    streaming_media::trash::purge(&s.app).await.unwrap();
    assert_eq!(
        s.get("/api/trash").await["items"].as_array().unwrap().len(),
        1
    );
    sqlx::query(concat!("UPDATE trash SET deleted_at = ", now!("-31 days")))
        .execute(&s.db)
        .await
        .unwrap();
    streaming_media::trash::purge(&s.app).await.unwrap();
    assert_eq!(s.get("/api/trash").await["items"], json!([]));
    assert_eq!(std::fs::read_dir(&hidden).unwrap().count(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn downloaded_subtitles() {
    let s = server(false).await;
    let file = s.media.join("shows/Some Show/Some.Show.S01E01.mp4");
    std::fs::create_dir_all(file.parent().unwrap()).unwrap();
    if !ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "testsrc=d=2:s=640x360",
        "-c:v",
        "mjpeg",
        "-q:v",
        "2",
        file.to_str().unwrap(),
    ]) {
        return;
    }
    s.library("shows", "shows").await;
    let id: i64 = sqlx::query_scalar("SELECT id FROM files")
        .fetch_one(&s.db)
        .await
        .unwrap();
    let playback = format!("/api/files/{id}/playback");
    let search = s.get(&playback).await["subtitle_search"].clone();
    assert_eq!(
        (&search["available"], &search["auto"]),
        (&json!(false), &json!(false))
    );
    let find = format!("/api/files/{id}/subtitles/search");
    assert_eq!(s.call("GET", &find, Value::Null).await.status, 400);

    let save = |body: Value| s.call("PUT", "/api/settings/subtitles", body);
    for bad in [
        json!({"key": "not-this-one"}),
        json!({"key": "x"}),
        json!({"key": common::SUBTITLES_KEY, "username": "me", "password": "wrong"}),
        json!({"username": "me"}),
        json!({"languages": ["spanish"]}),
    ] {
        let r = save(bad.clone()).await;
        assert_eq!(r.status, 400, "{bad}");
    }
    let r = save(json!({"key": common::SUBTITLES_KEY, "languages": ["es", "pt-br"]})).await;
    assert_eq!(
        r.json()["subtitles"],
        json!({"configured": true, "saved": true, "hint": "-key", "username": null, "languages": ["es", "pt-br"], "auto": true})
    );
    assert_eq!(s.get(&playback).await["subtitle_search"]["auto"], true);
    let found = s.get(&find).await;
    assert_eq!(
        (&found[0]["id"], &found[0]["exact"]),
        (&json!(2), &json!(true)),
        "{found}"
    );
    // Without an account the daily limit comes soon, and it says so.
    let auto = format!("/api/files/{id}/subtitles/auto");
    let r = s.call("POST", &auto, Value::Null).await;
    assert_eq!(r.status, 502);
    assert!(r.json()["error"].as_str().unwrap().contains("allowed 5"));

    let r = save(json!({"username": "me", "password": "right"})).await;
    assert_eq!(r.json()["subtitles"]["username"], "me");
    assert!(!String::from_utf8_lossy(&r.body).contains("right"));
    let track = s.ok("POST", &auto, Value::Null).await["track"].clone();
    assert_eq!(
        (&track["language"], &track["title"]),
        (&json!("es"), &json!("Release 2"))
    );
    let info = s.get(&playback).await;
    assert_eq!(info["subtitles"][0], track);
    assert_eq!(info["subtitle_search"]["auto"], false);
    let uri = format!(
        "/api/files/{id}/subtitles/{}",
        track["track"].as_str().unwrap()
    );
    let text = s.call("GET", &uri, Value::Null).await;
    assert!(String::from_utf8_lossy(&text.body).contains("Hola"));

    // Another one by hand; the first one goes away.
    let other = s
        .ok(
            "POST",
            &format!("/api/files/{id}/subtitles"),
            json!({"id": 1, "language": "es"}),
        )
        .await;
    assert_ne!(other["track"], track["track"]);
    s.ok("DELETE", &uri, Value::Null).await;
    assert_eq!(s.call("GET", &uri, Value::Null).await.status, 404);
    assert_eq!(
        s.get(&playback).await["subtitles"]
            .as_array()
            .unwrap()
            .len(),
        1
    );

    // Nothing in that language: it isn't asked again.
    s.ok(
        "DELETE",
        &format!(
            "/api/files/{id}/subtitles/{}",
            other["track"].as_str().unwrap()
        ),
        Value::Null,
    )
    .await;
    save(json!({"languages": ["fr"]})).await;
    assert_eq!(s.get(&playback).await["subtitle_search"]["auto"], true);
    assert_eq!(s.ok("POST", &auto, Value::Null).await["track"], Value::Null);
    assert_eq!(s.get(&playback).await["subtitle_search"]["auto"], false);
    let r = s.ok("DELETE", "/api/settings/subtitles", Value::Null).await;
    assert_eq!(r["subtitles"]["configured"], false);
}

#[tokio::test(flavor = "multi_thread")]
async fn openings_are_found() {
    let s = server(false).await;
    let dir = s.media.join("shows/Some Show");
    std::fs::create_dir_all(&dir).unwrap();
    // A melody of 20 seconds inside different sounds, in several formats.
    let tune = "0.4*sin(2*PI*t*(400+100*mod(floor(t*4)*7\\,11)))+0.2*sin(2*PI*t*(700+90*mod(floor(t*3)*5\\,13)))";
    for (n, before, ext) in [(1, 5, "mp4"), (2, 9, "mkv"), (3, 0, "mp4")] {
        let own = |k: i32| {
            format!(
                "aevalsrc=0.4*sin(2*PI*t*(350+70*mod(floor(t*5)*{}\\,17+{n}))):s=44100",
                k + n
            )
        };
        let (a, b) = (own(3), own(8));
        let graph = format!(
            "{a}:d={}[a];aevalsrc={tune}:s=44100:d=20[i];{b}:d=100[b];[a][i][b]concat=n=3:v=0:a=1[o]",
            before + 1
        );
        let out = dir.join(format!("Some Show S01E0{n}.{ext}"));
        if !ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=d=121:s=64x36:r=5",
            "-filter_complex",
            &graph,
            "-map",
            "0:v",
            "-map",
            "[o]",
            "-c:a",
            "aac",
            "-shortest",
            out.to_str().unwrap(),
        ]) {
            return;
        }
    }
    s.library("shows", "shows").await;
    streaming_media::intros::pending(&s.app).await.unwrap();
    for (name, before) in [("1.mp4", 6), ("2.mkv", 10), ("3.mp4", 1)] {
        let id: i64 = sqlx::query_scalar("SELECT id FROM files WHERE name LIKE '%' || $1")
            .bind(name)
            .fetch_one(&s.db)
            .await
            .unwrap();
        let intro = s.get(&format!("/api/files/{id}/playback")).await["intro"].clone();
        for (k, at) in [("start_ms", before), ("end_ms", before + 20)] {
            let found = intro[k].as_i64().unwrap_or(-99_999);
            assert!((found - at * 1000).abs() < 1500, "{name} {intro}");
        }
    }
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread")]
async fn photos_and_titles_can_be_deleted() {
    use std::os::unix::fs::PermissionsExt;
    let s = server(false).await;
    let (dir, movies) = (s.media.join("photos"), s.media.join("movies"));
    for name in ["IMG_1.JPG", "b.jpg", "locked/c.jpg"] {
        jpeg(&dir.join(name), 60, 40, Some("2020:01:02 10:00:00"), 1);
    }
    std::fs::create_dir_all(&movies).unwrap();
    for path in [
        dir.join("IMG_1.MOV"),
        movies.join("Some Film (2001).mp4"),
        movies.join("Other Film (2002).mp4"),
    ] {
        let source = "testsrc=d=2:s=64x36:r=5";
        if !ffmpeg(&["-f", "lavfi", "-i", source, path.to_str().unwrap()]) {
            return;
        }
    }
    s.library("photos", "photos").await;
    s.library("movies", "movies").await;
    let id = |name: &'static str| {
        let pool = s.db.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT id FROM files WHERE name = $1")
                .bind(name)
                .fetch_optional(&pool)
                .await
                .unwrap()
        }
    };
    let (live, other, locked, film) = (
        id("IMG_1.JPG").await.unwrap(),
        id("b.jpg").await.unwrap(),
        id("c.jpg").await.unwrap(),
        id("Some Film (2001).mp4").await.unwrap(),
    );
    let delete = |ids: Value| s.ok("POST", "/api/files/delete", json!({ "ids": ids }));

    // The clip of the Live Photo goes too, and at once. What is already gone isn't an error.
    let r = delete(json!([live, film, 999_999])).await;
    assert_eq!(r, json!({"deleted": [live, film, 999_999], "failed": []}));
    assert!(!dir.join("IMG_1.JPG").exists() && !dir.join("IMG_1.MOV").exists());
    assert!(!movies.join("Some Film (2001).mp4").exists());
    let photos = s
        .get("/api/photos/items?from=2000-01-01&to=2100-01-01")
        .await;
    assert_eq!(photos.as_array().unwrap().len(), 2, "{photos}");
    let titles = s.get("/api/titles?category=movies").await;
    assert_eq!(titles["items"].as_array().unwrap().len(), 1, "{titles}");
    assert_eq!(titles["items"][0]["title"], "Other Film");
    assert_eq!(
        s.get("/api/trash").await["items"].as_array().unwrap().len(),
        3
    );

    // Without permission it stays, and the others go. Root can write anyway.
    let folder = dir.join("locked");
    let mode =
        |mode| std::fs::set_permissions(&folder, std::fs::Permissions::from_mode(mode)).unwrap();
    mode(0o555);
    if !streaming_media::os::can_write(&folder) {
        let r = delete(json!([locked, other])).await;
        assert_eq!(r["deleted"], json!([other]), "{r}");
        assert_eq!(r["failed"][0]["id"], locked);
        let error = r["failed"][0]["error"].as_str().unwrap();
        assert!(error.contains("PHOTOS_MODE=rw"), "{error}");
        assert!(dir.join("locked/c.jpg").exists());
    }
    mode(0o755);
    for ids in [json!([]), json!(vec![1; 1001])] {
        let r = s
            .call("POST", "/api/files/delete", json!({ "ids": ids }))
            .await;
        assert_eq!(r.status, 400);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn live_photos() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    jpeg(
        &dir.join("IMG_1.JPG"),
        60,
        40,
        Some("2020:01:02 10:00:00"),
        1,
    );
    jpeg(
        &dir.join("IMG_2.JPG"),
        60,
        40,
        Some("2020:01:03 10:00:00"),
        1,
    );
    for (name, seconds) in [("IMG_1.mov", "2"), ("IMG_2.MOV", "9"), ("IMG_3.MOV", "2")] {
        let source = format!("testsrc=d={seconds}:s=64x36:r=5");
        if !ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            &source,
            dir.join(name).to_str().unwrap(),
        ]) {
            return;
        }
    }
    s.library("photos", "photos").await;
    let id = |name: &'static str| {
        let pool = s.db.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT id FROM files WHERE name = $1")
                .bind(name)
                .fetch_one(&pool)
                .await
                .unwrap()
        }
    };
    let (still, clip) = (id("IMG_1.JPG").await, id("IMG_1.mov").await);
    let items = || async {
        s.get("/api/photos/items?from=2000-01-01&to=2100-01-01")
            .await
    };
    let all = items().await;
    // The long video and the one without a photo are shown by themselves.
    assert_eq!(all.as_array().unwrap().len(), 4, "{all}");
    let live = all
        .as_array()
        .unwrap()
        .iter()
        .find(|i| i["id"] == still)
        .unwrap();
    assert_eq!(live["l"], clip);
    assert_eq!(s.get(&format!("/api/photos/{still}")).await["motion"], clip);
    assert_eq!(s.get("/api/system").await["counts"]["photos"], 4);

    // Apart from each other, both are shown.
    s.ok(
        "POST",
        "/api/fs/rename",
        json!({"path": dir.join("IMG_1.mov"), "name": "other.mov"}),
    )
    .await;
    for _ in 0..100 {
        if items().await.as_array().unwrap().len() == 5 {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("still together");
}

/// Marks favorites and corrects dates while eight files are indexed at a time: writing has to
/// wait for its turn, not fail.
#[tokio::test]
async fn changes_during_a_scan() {
    let s = server(false).await;
    for i in 0..120 {
        jpeg(&s.media.join(format!("photos/{i}.jpg")), 40, 30, None, 1);
    }
    let lib = s.library("photos", "photos").await;
    let ids: Vec<i64> = sqlx::query_scalar("SELECT file_id FROM photos ORDER BY 1")
        .fetch_all(&s.db)
        .await
        .unwrap();
    assert_eq!(ids.len(), 120);
    s.ok(
        "POST",
        &format!("/api/libraries/{lib}/scan"),
        json!({ "mode": "metadata" }),
    )
    .await;
    let change = |id: i64| {
        let s = &s;
        async move {
            s.ok(
                "POST",
                "/api/photos/favorite",
                json!({ "ids": [id], "favorite": true }),
            )
            .await;
            s.ok(
                "POST",
                "/api/photos/dates",
                json!({ "ids": [id], "source": "date", "date": "2001-02-03" }),
            )
            .await;
            s.get("/api/photos/buckets").await;
        }
    };
    futures::future::join_all(ids.iter().map(|id| change(*id))).await;
    s.idle().await;
    let saved: (i64, i64, i64) = sqlx::query_as(
        "SELECT sum(favorite), sum(sort_day = '2001-02-03'), (SELECT count(*) FROM files WHERE scan_status <> 'ok') FROM photos",
    )
    .fetch_one(&s.db)
    .await
    .unwrap();
    assert_eq!(saved, (120, 120, 0));
}

/// Three letters or more use another index than one or two.
#[tokio::test]
async fn photos_are_found_by_name() {
    let s = server(false).await;
    for name in [
        "Playa/a_1.jpg",
        "Playa/b%2.jpg",
        "Monte/ZQ.jpg",
        "Monte/c.jpg",
    ] {
        jpeg(&s.media.join("photos").join(name), 40, 30, None, 1);
    }
    s.library("photos", "photos").await;
    let found = |q: &'static str| {
        let s = &s;
        async move {
            let r = s.get(&format!("/api/search?q={}", enc(q.as_ref()))).await;
            r["photos"].as_array().unwrap().len()
        }
    };
    for (q, n) in [
        ("playa", 2),
        ("yA/", 2),
        ("zq.JPG", 1),
        ("zq", 1),
        ("mo", 2),
        ("pg", 4),
        // Characters with a meaning of their own, and the folder of the library, which doesn't count.
        ("_1", 1),
        ("%", 1),
        ("b%2", 1),
        ("ph", 0),
        ("photos", 0),
        ("xx", 0),
    ] {
        assert_eq!(found(q).await, n, "{q}");
    }
}

fn value<'a>(form: &'a Value, key: &str) -> &'a Value {
    let fields = form["fields"].as_array().unwrap();
    &fields.iter().find(|f| f["key"] == key).unwrap()["value"]
}

fn song(path: &std::path::Path, title: &str) -> bool {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let title = format!("title={title}");
    let mut args = vec!["-f", "lavfi", "-i", "sine=d=1"];
    for tag in ["artist=Someone", "album=First", "track=1", &title] {
        args.extend(["-metadata", tag]);
    }
    args.push(path.to_str().unwrap());
    ffmpeg(&args)
}

#[tokio::test]
async fn song_details() {
    let s = server(false).await;
    let dir = s.media.join("music");
    for (name, title) in [("a.mp3", "A"), ("b.flac", "B"), ("c.m4a", "C")] {
        if !song(&dir.join(name), title) {
            return;
        }
    }
    std::fs::write(dir.join("a.lrc"), "[00:00.00]la").unwrap();
    let lib = s.library("music", "music").await;
    let id = |title: &'static str| {
        let db = s.db.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT file_id FROM tracks WHERE title = $1")
                .bind(title)
                .fetch_one(&db)
                .await
                .unwrap()
        }
    };
    let a = id("A").await;
    let uri = format!("/api/metadata/file/{a}");
    let form = s.get(&uri).await;
    assert_eq!(
        (&form["heading"], &form["edited"], &form["can_write"]),
        (&json!("Song"), &json!(false), &json!(true))
    );
    assert_eq!(value(&form, "album"), "First");
    assert_eq!(form["files"][0]["name"], "a");
    assert_eq!(form["files"][0]["ext"], ".mp3");

    // Only in the server: the file is the same, and a scan doesn't undo it.
    let before = std::fs::read(dir.join("a.mp3")).unwrap();
    let form = s
        .ok(
            "PATCH",
            &uri,
            json!({ "changes": { "title": " Ámbar ", "album": "Second", "year": "1987", "genre": "Pop" },
                    "names": { a.to_string(): "Nueva canción" } }),
        )
        .await;
    assert_eq!(
        (&form["edited"], &form["warning"]),
        (&json!(true), &Value::Null)
    );
    assert_eq!(form["files"][0]["name"], "Nueva canción");
    assert_eq!(
        std::fs::read(dir.join("Nueva canción.mp3")).unwrap(),
        before
    );
    assert!(
        dir.join("Nueva canción.lrc").exists(),
        "its lyrics go along"
    );
    assert!(!dir.join("a.mp3").exists());
    for full in [false, true] {
        if full {
            sqlx::query("UPDATE files SET scan_status = 'pending'")
                .execute(&s.db)
                .await
                .unwrap();
        }
        s.scan(lib).await;
        let form = s.get(&uri).await;
        for (key, expected) in [
            ("title", json!("Ámbar")),
            ("artist", json!("Someone")),
            ("album", json!("Second")),
            ("track_no", json!("1")),
            ("year", json!("1987")),
            ("genre", json!("Pop")),
        ] {
            assert_eq!(value(&form, key), &expected, "{key}");
        }
    }
    let albums = s.get("/api/music/albums").await;
    assert_eq!(albums["items"].as_array().unwrap().len(), 2, "{albums}");

    // Bad values change nothing.
    for bad in [
        json!({"year": "soon"}),
        json!({"title": "  "}),
        json!({"path": "x"}),
    ] {
        let r = s.call("PATCH", &uri, json!({ "changes": bad })).await;
        assert_eq!(r.status, 400);
    }
    for (name, status) in [("b/c", 400), ("..", 400), ("", 400)] {
        let r = s
            .call("PATCH", &uri, json!({"names": { a.to_string(): name }}))
            .await;
        assert_eq!(r.status, status, "{name:?}");
    }
    let other = json!({"names": { (a + 1000).to_string(): "x" }});
    assert_eq!(s.call("PATCH", &uri, other).await.status, 404);
    std::fs::write(dir.join("taken.mp3"), "x").unwrap();
    let taken = json!({"changes": {"title": "No"}, "names": { a.to_string(): "taken" }});
    assert_eq!(s.call("PATCH", &uri, taken).await.status, 409);
    assert_eq!(value(&s.get(&uri).await, "title"), "Ámbar");
    std::fs::remove_file(dir.join("taken.mp3")).unwrap();

    // Only the capitals of an artist.
    s.ok("PATCH", &uri, json!({"changes": {"artist": "SOMEONE"}}))
        .await;
    assert_eq!(value(&s.get(&uri).await, "artist"), "SOMEONE");

    // Back to what the file says.
    let form = s.ok("DELETE", &uri, Value::Null).await;
    assert_eq!(form["edited"], false);
    assert_eq!(value(&form, "title"), "A");
    assert_eq!(value(&form, "album"), "First");

    // Inside the file, in each format.
    for title in ["A", "B", "C"] {
        let id = id(title).await;
        let uri = format!("/api/metadata/file/{id}");
        let form = s
            .ok(
                "PATCH",
                &uri,
                json!({ "write": true, "changes": { "title": format!("Inside {title}"), "artist": "Another",
                    "album": "Written", "album_artist": "Another", "track_no": "7", "disc_no": "2", "year": "2005", "genre": null } }),
            )
            .await;
        assert_eq!(form["warning"], Value::Null, "{title}");
        let form = s.ok("DELETE", &uri, Value::Null).await;
        assert_eq!(form["edited"], false);
        for (key, expected) in [
            ("title", json!(format!("Inside {title}"))),
            ("artist", json!("Another")),
            ("album", json!("Written")),
            ("track_no", json!("7")),
            ("disc_no", json!("2")),
            ("year", json!("2005")),
        ] {
            assert_eq!(value(&form, key), &expected, "{title} {key}");
        }
    }
    let left: Vec<_> = std::fs::read_dir(&dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .filter(|n| n.starts_with('.') && n != ".streaming-media-trash")
        .collect();
    assert!(left.is_empty(), "{left:?}");

    // An album given to another artist stays that way.
    let album = s.get("/api/music/albums").await["items"][0]["id"].clone();
    let uri = format!("/api/metadata/album/{album}");
    s.ok(
        "PATCH",
        &uri,
        json!({"changes": {"artist": "Third", "title": "Renamed"}}),
    )
    .await;
    sqlx::query("UPDATE files SET scan_status = 'pending'")
        .execute(&s.db)
        .await
        .unwrap();
    s.scan(lib).await;
    let form = s.get(&uri).await;
    assert_eq!(value(&form, "artist"), "Third");
    assert_eq!(value(&form, "title"), "Renamed");
    let albums = s.get("/api/music/albums").await;
    assert_eq!(albums["items"].as_array().unwrap().len(), 1, "{albums}");
}

#[tokio::test]
async fn photo_details() {
    let s = server(false).await;
    let dir = s.media.join("photos");
    jpeg(&dir.join("a.jpg"), 60, 40, Some("2020:01:02 10:00:00"), 1);
    let lib = s.library("photos", "photos").await;
    let id = s.get("/api/photos/ids").await[0][0].as_i64().unwrap();
    let uri = format!("/api/metadata/file/{id}");
    assert_eq!(value(&s.get(&uri).await, "taken"), "2020-01-02T10:00:00");
    let changes = json!({
        "title": "Playa", "description": "Dos\nlíneas", "taken": "2019-05-06T07:08", "location": "41.385 2.173",
        "camera_model": "Old camera", "iso": "200", "aperture": "2,8", "exposure": "1/60",
    });
    let form = s.ok("PATCH", &uri, json!({ "changes": changes })).await;
    let check = |form: &Value| {
        for (key, expected) in [
            ("title", "Playa"),
            ("description", "Dos\nlíneas"),
            ("taken", "2019-05-06T07:08:00"),
            ("location", "41.385, 2.173"),
            ("camera_model", "Old camera"),
            ("iso", "200"),
            ("aperture", "2.8"),
            ("exposure", "1/60"),
        ] {
            assert_eq!(value(form, key), expected, "{key}");
        }
    };
    check(&form);
    for bad in [
        json!({"location": "91, 0"}),
        json!({"exposure": "fast"}),
        json!({"taken": "2019-13-01T00:00"}),
    ] {
        let r = s.call("PATCH", &uri, json!({ "changes": bad })).await;
        assert_eq!(r.status, 400);
    }
    let reread = || async {
        sqlx::query("UPDATE files SET scan_status = 'pending'")
            .execute(&s.db)
            .await
            .unwrap();
        s.scan(lib).await;
    };
    reread().await;
    check(&s.get(&uri).await);
    let detail = s.get(&format!("/api/photos/{id}")).await;
    assert_eq!(
        (&detail["title"], &detail["latitude"]),
        (&json!("Playa"), &json!(41.385))
    );
    for q in ["playa", "l%C3%ADneas"] {
        let found = s.get(&format!("/api/search?q={q}")).await;
        assert_eq!(found["photos"].as_array().unwrap().len(), 1, "{q}");
    }
    let found = s.get("/api/search?q=pl%25ya").await;
    assert_eq!(found["photos"], json!([]));

    // From the file manager.
    let path = enc(&dir.join("a.jpg"));
    let same = s.get(&format!("/api/metadata?path={path}")).await;
    assert_eq!(same["id"], id);

    // The trash gives them back.
    s.ok(
        "POST",
        "/api/fs/delete",
        json!({ "paths": [dir.join("a.jpg")] }),
    )
    .await;
    wait(|| !dir.join("a.jpg").exists()).await;
    let entry = s.get("/api/trash").await["items"][0]["id"].clone();
    let r = s
        .ok("POST", "/api/trash/restore", json!({ "ids": [entry] }))
        .await;
    assert_eq!(r["failed"], json!([]), "{entry}");
    // It is indexed afterwards.
    for _ in 0..200 {
        let ready: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM files WHERE edits IS NOT NULL AND scan_status <> 'pending')
             AND NOT EXISTS (SELECT 1 FROM trash)",
        )
        .fetch_one(&s.db)
        .await
        .unwrap();
        if ready {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let id = s.get("/api/photos/ids").await[0][0].as_i64().unwrap();
    let uri = format!("/api/metadata/file/{id}");
    check(&s.get(&uri).await);

    let form = s.ok("DELETE", &uri, Value::Null).await;
    assert_eq!(value(&form, "taken"), "2020-01-02T10:00:00");
    assert_eq!(value(&form, "title"), &Value::Null);
    assert_eq!(value(&form, "location"), &Value::Null);

    if std::process::Command::new("exiftool")
        .arg("-ver")
        .output()
        .is_err()
    {
        eprintln!("exiftool is missing: not testing writes");
        return;
    }
    let form = s
        .ok(
            "PATCH",
            &uri,
            json!({ "write": true, "changes": changes, "names": { id.to_string(): "Playa ñ" } }),
        )
        .await;
    assert_eq!(form["warning"], Value::Null);
    let out = std::process::Command::new("exiftool")
        .args(["-s3", "-Title", "-ImageDescription"])
        .arg(dir.join("Playa ñ.jpg"))
        .output()
        .unwrap();
    assert!(
        String::from_utf8_lossy(&out.stdout).starts_with("Playa\nDos"),
        "{out:?}"
    );
    // What the file says now is the same, except for the texts that are only read from here.
    let form = s.ok("DELETE", &uri, Value::Null).await;
    for (key, expected) in [
        ("taken", "2019-05-06T07:08:00"),
        ("location", "41.385, 2.173"),
        ("camera_model", "Old camera"),
        ("iso", "200"),
        ("aperture", "2.8"),
    ] {
        assert_eq!(value(&form, key), expected, "{key}");
    }
    // A damaged file keeps the change in the server, and says why.
    std::fs::write(dir.join("Playa ñ.jpg"), b"damaged").unwrap();
    let form = s
        .ok(
            "PATCH",
            &uri,
            json!({ "write": true, "changes": { "title": "Rota" } }),
        )
        .await;
    assert!(form["warning"].is_string(), "{form}");
    assert_eq!(value(&form, "title"), "Rota");
    assert_eq!(std::fs::read(dir.join("Playa ñ.jpg")).unwrap(), b"damaged");
}

#[tokio::test]
async fn video_details() {
    let s = server(false).await;
    let (movies, tv) = (s.media.join("movies"), s.media.join("tv/Some Show"));
    std::fs::create_dir_all(&movies).unwrap();
    std::fs::create_dir_all(&tv).unwrap();
    for name in [
        "Some Movie (2001).mkv",
        "Some Movie (2001).es.srt",
        "Some Movie (2001) extra.srt",
    ] {
        std::fs::write(movies.join(name), "x").unwrap();
    }
    std::fs::write(tv.join("Some Show S01E01.mkv"), "x").unwrap();
    s.ok("PUT", "/api/settings/tmdb", json!({ "key": TMDB_KEY }))
        .await;
    let lib = s.library("movies", "movies").await;
    let shows = s.library("shows", "tv").await;
    let title = s.get("/api/titles?category=movies").await["items"][0]["id"].clone();
    s.ok(
        "PUT",
        &format!("/api/titles/{title}/watchlist"),
        json!({"listed": true}),
    )
    .await;
    let uri = format!("/api/metadata/title/{title}");
    let form = s.get(&uri).await;
    assert_eq!(form["heading"], "Movie");
    let file = form["files"][0]["id"].as_i64().unwrap();
    // The same form from its file.
    let same = s.get(&format!("/api/metadata/file/{file}")).await;
    assert_eq!((&same["what"], &same["id"]), (&json!("title"), &title));

    // A file with a wrong name gets another one: it is the same film, looked up again.
    s.ok(
        "PATCH",
        &uri,
        json!({"names": { file.to_string(): "Other Film (1999)" }}),
    )
    .await;
    s.idle().await;
    s.scan(lib).await;
    let list = s.get("/api/titles?category=movies").await;
    assert_eq!(list["items"].as_array().unwrap().len(), 1, "{list}");
    assert_eq!(list["items"][0]["id"], title);
    assert_eq!(s.get("/api/watchlist").await[0]["id"], title);
    assert!(movies.join("Other Film (1999).es.srt").exists());
    assert!(movies.join("Some Movie (2001) extra.srt").exists());

    // Edited by hand and renamed at once: the texts stay.
    let form = s
        .ok(
            "PATCH",
            &uri,
            json!({ "changes": { "title": "Mi película", "year": "1990", "rating": "8,5", "genres": "Drama, , Terror", "tagline": null },
                    "names": { file.to_string(): "Third Name (2010)" } }),
        )
        .await;
    assert_eq!(value(&form, "genres"), "Drama, Terror");
    s.idle().await;
    s.ok(
        "POST",
        &format!("/api/libraries/{lib}/scan"),
        json!({"mode": "metadata"}),
    )
    .await;
    s.idle().await;
    let list = s.get("/api/titles?category=movies").await;
    assert_eq!(list["items"].as_array().unwrap().len(), 1, "{list}");
    let form = s.get(&uri).await;
    for (key, expected) in [
        ("title", "Mi película"),
        ("year", "1990"),
        ("rating", "8.5"),
    ] {
        assert_eq!(value(&form, key), expected);
    }
    assert_eq!(form["files"][0]["name"], "Third Name (2010)");

    // Episodes.
    let show = s.get("/api/titles?category=shows").await["items"][0]["id"].clone();
    let show = format!("/api/titles/{show}");
    let episode = s.get(&show).await["episodes"][0]["id"].clone();
    let uri = format!("/api/metadata/episode/{episode}");
    let form = s.get(&uri).await;
    assert_eq!(value(&form, "title"), "One");
    let file = form["files"][0]["id"].as_i64().unwrap();
    s.ok(
        "PATCH",
        &uri,
        json!({ "changes": { "title": "Piloto", "date": "2001-02-03" }, "names": { file.to_string(): "Some Show S01E01 Piloto" } }),
    )
    .await;
    s.idle().await;
    s.ok(
        "POST",
        &format!("/api/libraries/{shows}/scan"),
        json!({"mode": "metadata"}),
    )
    .await;
    s.idle().await;
    let form = s.get(&uri).await;
    assert_eq!(value(&form, "title"), "Piloto");
    assert_eq!(value(&form, "date"), "2001-02-03");
    assert_eq!(value(&form, "overview"), "Plot 1");
    assert_eq!(s.get(&show).await["episodes"].as_array().unwrap().len(), 1);
    let r = s.call("DELETE", &uri, Value::Null).await;
    assert_eq!(r.status, 400);
}

#[tokio::test]
async fn repeated_and_unknown_videos() {
    let s = server(false).await;
    let (movies, tv) = (s.media.join("movies"), s.media.join("tv/Nobody Knows"));
    let video = |path: &std::path::Path, size: &str, seconds: &str| {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        let source = format!("testsrc=d={seconds}:s={size}:r=5");
        ffmpeg(&["-f", "lavfi", "-i", &source, path.to_str().unwrap()])
    };
    let good = movies.join("Some Movie (2001) 720p.mkv");
    let small = movies.join("old/Some Movie (2001).mp4");
    if !video(&good, "1280x720", "4")
        || !video(&small, "320x180", "4")
        || !video(&movies.join("Some Movie (2001) trailer.mkv"), "64x36", "1")
        || !video(&tv.join("Nobody Knows S01E07.mkv"), "64x36", "1")
    {
        return;
    }
    std::fs::write(movies.join("Broken (1990).mkv"), "x").unwrap();
    let lib = s.library("movies", "movies").await;
    // Nothing is looked up yet.
    let list = s.get("/api/videos/unrecognized?category=movies").await;
    assert_eq!(
        (&list["searchable"], &list["titles"]),
        (&json!(false), &json!([]))
    );
    assert_eq!(list["unreadable"][0]["name"], "Broken (1990).mkv");

    let found = s.get("/api/videos/duplicates?category=movies").await;
    assert_eq!(
        (&found["total"], &found["copies"]),
        (&json!(1), &json!(1)),
        "{found}"
    );
    let files = &found["groups"][0]["files"];
    assert_eq!(
        (&files[0]["height"], &files[1]["height"]),
        (&json!(720), &json!(180))
    );
    assert_eq!(found["groups"][0]["identical"], false);
    assert_eq!(
        s.get("/api/videos/duplicates?category=shows").await["total"],
        0
    );

    // What was watched in the one that goes isn't lost.
    let (keep, other) = (
        files[0]["id"].as_i64().unwrap(),
        files[1]["id"].as_i64().unwrap(),
    );
    sqlx::query("INSERT INTO playback_progress (file_id, watched) VALUES ($1, true)")
        .bind(other)
        .execute(&s.db)
        .await
        .unwrap();
    let uri = "/api/videos/duplicates/remove";
    let trailer: i64 = sqlx::query_scalar("SELECT id FROM files WHERE name LIKE '%trailer%'")
        .fetch_one(&s.db)
        .await
        .unwrap();
    for wrong in [
        json!({"keep": keep, "remove": [keep]}),
        json!({"keep": keep, "remove": [trailer]}),
        json!({"keep": trailer, "remove": [keep]}),
    ] {
        assert_eq!(s.call("POST", uri, wrong).await.status, 409);
    }
    std::fs::rename(&good, movies.join("away")).unwrap();
    let r = s
        .call("POST", uri, json!({"keep": keep, "remove": [other]}))
        .await;
    assert_eq!(r.status, 409, "the only one left isn't deleted");
    assert!(small.exists());
    std::fs::rename(movies.join("away"), &good).unwrap();
    let r = s
        .ok("POST", uri, json!({"keep": keep, "remove": [other]}))
        .await;
    assert_eq!(r, json!({"removed": 1, "failed": []}));
    assert!(good.exists() && !small.exists());
    let watched: bool =
        sqlx::query_scalar("SELECT watched FROM playback_progress WHERE file_id = $1")
            .bind(keep)
            .fetch_one(&s.db)
            .await
            .unwrap();
    assert!(watched);
    assert_eq!(s.get("/api/videos/duplicates").await["total"], 0);
    assert_eq!(
        s.get("/api/trash").await["items"].as_array().unwrap().len(),
        1
    );

    // An exact copy with a name that says nothing.
    std::fs::copy(&good, movies.join("zzz.mkv")).unwrap();
    s.scan(lib).await;
    let found = s.get("/api/videos/duplicates").await;
    assert_eq!(found["groups"][0]["identical"], true, "{found}");

    // Titles and episodes that TMDB doesn't have. The test one only has season 1, episodes 1 and 2.
    s.ok("PUT", "/api/settings/tmdb", json!({ "key": TMDB_KEY }))
        .await;
    s.library("shows", "tv").await;
    sqlx::query("UPDATE titles SET match_state = 'unmatched' WHERE parsed_title = 'Broken'")
        .execute(&s.db)
        .await
        .unwrap();
    s.app.invalidate();
    let list = s.get("/api/videos/unrecognized").await;
    let titles = list["titles"].as_array().unwrap();
    let broken = titles
        .iter()
        .find(|t| t["parsed_title"] == "Broken")
        .unwrap();
    assert_eq!(
        (&broken["parsed_year"], &broken["files"]),
        (&json!(1990), &json!(1))
    );
    let episodes = list["episodes"].as_array().unwrap().clone();
    let show = titles.iter().any(|t| t["kind"] == "show");
    assert!(show || episodes.len() == 1, "{list}");
    let accepted: Vec<_> = titles.iter().map(|t| t["id"].clone()).collect();
    let fine: Vec<_> = episodes.iter().map(|t| t["id"].clone()).collect();
    s.ok(
        "POST",
        "/api/videos/unrecognized/accept",
        json!({"titles": accepted, "episodes": fine}),
    )
    .await;
    let list = s.get("/api/videos/unrecognized").await;
    assert_eq!(
        (&list["titles"], &list["episodes"]),
        (&json!([]), &json!([]))
    );
}

#[tokio::test]
async fn uploads_find_their_place() {
    let s = server(false).await;
    let movies = s.library("movies", "films").await;
    let photos = s.library("photos", "pics").await;
    let places = s.get("/api/uploads/places").await;
    assert_eq!(places.as_array().unwrap().len(), 2, "{places}");
    assert_eq!(places[0]["kind"], "movies");
    assert_eq!(
        (&places[0]["name"], &places[0]["writable"]),
        (&json!("films"), &json!(true))
    );
    assert!(places[0]["free"].as_u64().unwrap() > 0);
    let films = places[0]["folder"].clone();
    let pics = places[1]["folder"].clone();

    let plan = |body: Value| s.ok("POST", "/api/uploads/plan", body);
    let file = &plan(json!({"library_id": movies, "folder": films, "files": [{"name": "some.movie.2001.1080p.mkv", "size": 5}]}))
        .await["files"][0];
    assert_eq!(
        (&file["title"], &file["year"], &file["episodic"]),
        (&json!("some movie"), &json!(2001), &json!(false))
    );
    assert_eq!(
        file["path"],
        "some movie (2001)/some movie (2001) - 1080p.mkv"
    );
    // What the user writes wins.
    let named = json!({"library_id": movies, "folder": films, "files": [
        {"name": "some.movie.2001.1080p.mkv", "size": 5, "details": {"title": "Another: One", "year": 1999, "season": null, "episode": null}}]});
    let path = plan(named.clone()).await["files"][0]["path"].clone();
    assert_eq!(
        path,
        "Another - One (1999)/Another - One (1999) - 1080p.mkv"
    );

    let up = s
        .ok(
            "POST",
            "/api/fs/uploads",
            json!({"dir": films, "name": path, "size": 5}),
        )
        .await;
    let chunk = Request::put(format!(
        "/api/fs/uploads/{}?offset=0",
        up["id"].as_str().unwrap()
    ))
    .body(Body::from("12345"))
    .unwrap();
    assert_eq!(s.send(chunk).await.json()["done"], true);
    let mut found = Value::Null;
    for _ in 0..100 {
        found = s.get("/api/titles?category=movies").await;
        if found.to_string().contains("Another - One") {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert!(found.to_string().contains("1999"), "{found}");
    let again = plan(named).await;
    assert_eq!(again["files"][0]["exists"], true);
    assert!(again["files"][0]["note"]
        .as_str()
        .unwrap()
        .contains("already"));

    // Photos keep their name, or get a free one if another photo has it.
    std::fs::create_dir_all(s.media.join("pics/2026")).unwrap();
    std::fs::write(s.media.join("pics/2026/a.jpg"), "123").unwrap();
    let r = plan(json!({"library_id": photos, "folder": pics, "sub": " 2026/ ", "files": [
        {"name": "a.jpg", "size": 3}, {"name": "a.jpg", "size": 4}, {"name": "trip/b.MOV", "size": 4}, {"name": "c.mp3", "size": 4}]}))
        .await;
    let got: Vec<_> = r["files"]
        .as_array()
        .unwrap()
        .iter()
        .map(|f| (f["path"].as_str(), f["exists"] == true))
        .collect();
    assert_eq!(
        got,
        [
            (Some("2026/a.jpg"), true),
            (Some("2026/a (2).jpg"), false),
            (Some("2026/trip/b.MOV"), false),
            (None, false)
        ]
    );
    for (folder, sub) in [
        (json!("/etc"), ""),
        (films.clone(), ""),
        (pics.clone(), "../films"),
        (pics.clone(), ".hidden"),
    ] {
        let body = json!({"library_id": photos, "folder": folder, "sub": sub, "files": []});
        assert_eq!(
            s.call("POST", "/api/uploads/plan", body).await.status,
            400,
            "{folder} {sub}"
        );
    }
}
