//! Radio stations on the internet. Only their address and their picture are kept: each client plays
//! them by itself.
use super::{ok, JsonResult};
use crate::{
    db,
    error::{ApiResult, AppError},
    media_processing::images,
    metadata::artwork,
    state::AppState,
};
use axum::{
    body::Bytes,
    extract::{Path, State},
    Json,
};
use futures::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{path::PathBuf, time::Duration};

#[derive(Deserialize)]
pub struct Station {
    name: String,
    url: String,
    genre: Option<String>,
}

impl Station {
    fn get(&self) -> ApiResult<(&str, &str, Option<&str>)> {
        let (name, url) = (self.name.trim(), self.url.trim());
        if name.is_empty() || name.len() > 100 {
            return Err(AppError::bad("Enter a name"));
        }
        let valid = reqwest::Url::parse(url).is_ok_and(|u| u.scheme() == "https");
        if !valid || url.len() > 1000 {
            return Err(AppError::bad(
                "Enter the address of the stream, starting with https://",
            ));
        }
        let genre = self.genre.as_deref().map(str::trim);
        if genre.is_some_and(|g| g.len() > 100) {
            return Err(AppError::bad("The genre is too long"));
        }
        Ok((name, url, genre.filter(|g| !g.is_empty())))
    }
}

fn repeated(e: sqlx::Error) -> AppError {
    match &e {
        sqlx::Error::Database(d) if d.is_unique_violation() => {
            AppError::Conflict("There is already a station with that address".into())
        }
        _ => e.into(),
    }
}

pub async fn list(State(app): State<AppState>) -> JsonResult {
    let rows: Vec<Value> = sqlx::query(
        "SELECT id, name, url, genre, NULLIF(image, '') AS image FROM radios ORDER BY position, id",
    )
    .try_map(db::object)
    .fetch_all(&app.db)
    .await?;
    Ok(Json(json!(rows)))
}

pub async fn add(State(app): State<AppState>, Json(b): Json<Station>) -> JsonResult {
    let (name, url, genre) = b.get()?;
    let id: i64 = sqlx::query_scalar(
        "INSERT INTO radios (name, url, genre, position)
         VALUES ($1, $2, $3, (SELECT COALESCE(max(position), 0) + 1 FROM radios)) RETURNING id",
    )
    .bind(name)
    .bind(url)
    .bind(genre)
    .fetch_one(&app.db)
    .await
    .map_err(repeated)?;
    if LOGOS.iter().any(|l| l.0 == url) {
        // Doesn't make the answer wait.
        tokio::spawn(async move { find_logos(&app).await });
    }
    Ok(Json(json!({ "id": id })))
}

pub async fn edit(
    State(app): State<AppState>,
    Path(id): Path<i64>,
    Json(b): Json<Station>,
) -> JsonResult {
    let (name, url, genre) = b.get()?;
    let n = sqlx::query("UPDATE radios SET name = $2, url = $3, genre = $4 WHERE id = $1")
        .bind(id)
        .bind(name)
        .bind(url)
        .bind(genre)
        .execute(&app.db)
        .await
        .map_err(repeated)?;
    if n.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    Ok(ok())
}

/// The picture is the body of the request, in any format that photos can have in a browser.
pub async fn image(State(app): State<AppState>, Path(id): Path<i64>, body: Bytes) -> JsonResult {
    let (name, dest) = new_file(&app);
    let to = dest.clone();
    tokio::task::spawn_blocking(move || images::save_logo(&body, SIDE, &to))
        .await?
        .map_err(|_| AppError::bad("The file is not a supported image"))?;
    match set_image(&app, id, &name).await {
        Ok(()) => Ok(Json(json!({ "image": name }))),
        Err(e) => {
            let _ = tokio::fs::remove_file(dest).await;
            Err(e)
        }
    }
}

pub async fn remove_image(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    set_image(&app, id, "").await?;
    Ok(ok())
}

/// Changes the picture of a station and deletes the file of the previous one.
async fn set_image(app: &AppState, id: i64, name: &str) -> ApiResult<()> {
    let mut tx = app.db.begin().await?;
    let old: Option<Option<String>> = sqlx::query_scalar("SELECT image FROM radios WHERE id = $1")
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?;
    let old = old.ok_or(AppError::NotFound)?;
    sqlx::query("UPDATE radios SET image = $2 WHERE id = $1")
        .bind(id)
        .bind(name)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    forget(app, old).await;
    Ok(())
}

async fn forget(app: &AppState, image: Option<String>) {
    if let Some(name) = image.filter(|n| artwork::valid_name(n)) {
        let _ = tokio::fs::remove_file(artwork::path(app, &name)).await;
    }
}

/// A new name each time, because artwork is cached as immutable.
fn new_file(app: &AppState) -> (String, PathBuf) {
    let name = format!("radio-{}.webp", uuid::Uuid::new_v4());
    let dest = artwork::path(app, &name);
    (name, dest)
}

pub async fn remove(State(app): State<AppState>, Path(id): Path<i64>) -> JsonResult {
    let image: Option<Option<String>> =
        sqlx::query_scalar("DELETE FROM radios WHERE id = $1 RETURNING image")
            .bind(id)
            .fetch_optional(&app.db)
            .await?;
    forget(&app, image.flatten()).await;
    Ok(ok())
}

/// Pixels of each side of a picture.
const SIDE: u32 = 600;

/// Address of the logo of the stations that the server starts with, by the one of their stream.
const LOGOS: &[(&str, &str)] = &[
    // RockFM
    (
        "https://rockfm-cope-rrcast.flumotion.com/cope/rockfm.mp3",
        "https://www.rockfm.fm/estaticos/apple-touch-icon-192x192.png",
    ),
    // LOS40
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40.mp3",
        "https://graph.facebook.com/los40/picture?width=400&height=400",
    ),
    // LOS40 Classic
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_CLASSIC.mp3",
        "https://graph.facebook.com/Los40Classic.Oficial/picture?width=400&height=400",
    ),
    // Cadena 100
    (
        "https://cadena100-streamers-mp3.flumotion.com/cope/cadena100.mp3",
        "https://www.cadena100.es/estaticos/apple-touch-icon-192x192.png",
    ),
    // KISS FM
    (
        "https://bbkissfm.kissfmradio.cires21.com/bbkissfm.mp3",
        "https://graph.facebook.com/kissfmes/picture?width=400&height=400",
    ),
    // Europa FM
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/EFMAAC.aac",
        "https://statics.atresmedia.com/europafm/assets/web/icons/favicon/android-chrome-512x512.png",
    ),
    // Melodía FM
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/MELODIA_FMAAC.aac",
        "https://is1-ssl.mzstatic.com/image/thumb/Purple221/v4/f8/c0/75/f8c075f4-1802-cc5b-28cb-56d0ff3203f2/AppIcon-0-0-1x_U007emarketing-0-8-0-85-220.png/512x512bb.jpg",
    ),
    // Hit FM
    (
        "https://hitfm.kissfmradio.cires21.com/hitfm.mp3",
        "https://www.hitfm.es/wp-content/uploads/2020/01/HITpodcast1500.jpg",
    ),
    // MegaStarFM
    (
        "https://megastar-cope-rrcast.flumotion.com/cope/megastar.mp3",
        "https://www.megastar.fm/estaticos/apple-touch-icon-192x192.png",
    ),
    // Cadena Dial
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/CADENADIAL.mp3",
        "https://www.cadenadial.com/wp-content/uploads/2019/09/Avatar_Dial.png",
    ),
    // Radiolé
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOLE.mp3",
        "https://graph.facebook.com/radiole/picture?width=400&height=400",
    ),
    // Canal Fiesta
    (
        "https://rtva-live-radio.flumotion.com/rtva/cfr.mp3",
        "https://is1-ssl.mzstatic.com/image/thumb/Purple211/v4/79/9a/07/799a07eb-ac1a-4c79-10fa-ec8ef9d77318/AppIcon-0-0-1x_U007emarketing-0-11-0-85-220.png/512x512bb.jpg",
    ),
    // LOS40 Urban
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_URBAN.mp3",
        "https://graph.facebook.com/los40urban/picture?width=400&height=400",
    ),
    // LOS40 Dance
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_DANCE.mp3",
        "https://graph.facebook.com/los40dance/picture?width=400&height=400",
    ),
    // Flaix FM
    (
        "https://stream.flaixfm.cat/icecast",
        "https://flaixfm.cat/icons/icon-512x512.png",
    ),
    // Flaixbac
    (
        "https://stream.flaixbac.cat/icecast",
        "https://flaixbac.cat/icons/icon-512x512.png",
    ),
    // RAC105
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/RAC105.mp3",
        "https://graph.facebook.com/rac105/picture?width=400&height=400",
    ),
    // Café del Mar
    (
        "https://streams.radio.co/se1a320b47/listen",
        "https://images.radio.co/station_logos/se1a320b47.20210412021711.png",
    ),
    // Ibiza Sonica
    (
        "https://ibizasonica.streaming-pro.com:8000/ibizasonica",
        "https://graph.facebook.com/ibizasonicaradio/picture?width=400&height=400",
    ),
    // Radio 3
    (
        "https://dispatcher.rndfnk.com/crtve/rner3/main/mp3/high",
        "https://graph.facebook.com/radio3/picture?width=400&height=400",
    ),
    // Radio Clásica
    (
        "https://dispatcher.rndfnk.com/crtve/rnerc/main/mp3/high",
        "https://graph.facebook.com/RadioClasicaRTVE/picture?width=400&height=400",
    ),
    // RNE
    (
        "https://dispatcher.rndfnk.com/crtve/rne1/mad/mp3/high",
        "https://graph.facebook.com/radionacionalrne/picture?width=400&height=400",
    ),
    // Radio 5
    (
        "https://dispatcher.rndfnk.com/crtve/rne5/mad/mp3/high",
        "https://pbs.twimg.com/profile_images/2116820353640964096/JDGVKMUL_400x400.jpg",
    ),
    // Cadena SER
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/CADENASER.mp3",
        "https://graph.facebook.com/cadenaser/picture?width=400&height=400",
    ),
    // COPE
    (
        "https://net1-cope-rrcast.flumotion.com/cope/net1.mp3",
        "https://www.cope.es/favicon/cope/apple-touch-icon-192x192.png",
    ),
    // Onda Cero
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/OCAAC.aac",
        "https://graph.facebook.com/ondacero/picture?width=400&height=400",
    ),
    // esRadio
    (
        "https://libertaddigital-radio-live1.flumotion.com/libertaddigital/ld-live1-med.aac",
        "https://s.libertaddigital.com/images/512/512/icono-esradio.png",
    ),
    // RAC1
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/RAC_1.mp3",
        "https://www.rac1.cat/apple-touch-icon-152x152.png",
    ),
    // Catalunya Ràdio
    (
        "https://shoutcast.ccma.cat/ccma/catalunyaradioHD.mp3",
        "https://statics.3cat.cat/img/favicons/catradio-favicon-192x192.png",
    ),
    // Radio Marca
    (
        "https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOMARCA_NACIONAL.mp3",
        "https://graph.facebook.com/radiomarca/picture?width=400&height=400",
    ),
];

/// Saves the logos that are missing. Without a connection it tries again later.
pub async fn logos(app: AppState) {
    for wait in [0, 60, 15 * 60] {
        tokio::time::sleep(Duration::from_secs(wait)).await;
        if find_logos(&app).await {
            return;
        }
    }
}

/// Whether there is nothing left to look for.
async fn find_logos(app: &AppState) -> bool {
    let _guard = app.lock("radio-logos".into()).await;
    let rows: Vec<(i64, String)> =
        match sqlx::query_as("SELECT id, url FROM radios WHERE image IS NULL")
            .fetch_all(&app.db)
            .await
        {
            Ok(rows) => rows,
            Err(e) => {
                tracing::warn!("logos of the radio stations: {e}");
                return false;
            }
        };
    let missing: Vec<_> = rows
        .into_iter()
        .filter_map(|(id, url)| Some((id, LOGOS.iter().find(|l| l.0 == url)?.1)))
        .map(|(id, logo)| async move {
            let saved = save_logo(app, id, logo).await;
            if let Err(e) = &saved {
                tracing::warn!("logo of the radio station {id}: {e:#}");
            }
            saved.is_ok()
        })
        .collect();
    // All of them, although one fails.
    let saved: Vec<bool> = futures::stream::iter(missing)
        .buffer_unordered(4)
        .collect()
        .await;
    saved.into_iter().all(|saved| saved)
}

async fn save_logo(app: &AppState, id: i64, url: &str) -> anyhow::Result<()> {
    let data = artwork::download(app, url).await?;
    let (name, dest) = new_file(app);
    let to = dest.clone();
    tokio::task::spawn_blocking(move || images::save_logo(&data, SIDE, &to)).await??;
    // The user may have chosen another one in the meantime.
    let n = sqlx::query("UPDATE radios SET image = $2 WHERE id = $1 AND image IS NULL")
        .bind(id)
        .bind(&name)
        .execute(&app.db)
        .await?
        .rows_affected();
    if n == 0 {
        tokio::fs::remove_file(dest).await?;
    }
    Ok(())
}
