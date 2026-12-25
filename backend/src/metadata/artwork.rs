//! Local artwork store (`DATA_DIR/artwork`).
use crate::{media_processing::images, state::AppState};
use anyhow::{bail, Result};
use futures::StreamExt;
use std::path::PathBuf;

const MAX_BYTES: usize = 25 << 20;

pub fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('.')
        && name.len() < 200
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c))
}

pub fn path(app: &AppState, name: &str) -> PathBuf {
    app.cfg.data_dir.join("artwork").join(name)
}

/// Downloads an image, stores it as WebP under `name` and returns the name.
/// Already stored images are not downloaded again.
pub async fn fetch(app: &AppState, url: &str, name: String, max: u32) -> Result<String> {
    if !valid_name(&name) {
        bail!("invalid artwork name {name:?}");
    }
    let dest = path(app, &name);
    if tokio::fs::try_exists(&dest).await? {
        return Ok(name);
    }
    let data = download(app, url).await?;
    tokio::task::spawn_blocking(move || images::save_artwork(&data, max, &dest)).await??;
    Ok(name)
}

/// The bytes of an image, if it isn't too large.
pub async fn download(app: &AppState, url: &str) -> Result<Vec<u8>> {
    let res = app
        .http
        .get(url)
        .send()
        .await
        .and_then(|r| r.error_for_status())
        .map_err(|e| e.without_url())?;
    let mut body = res.bytes_stream();
    let mut data = Vec::new();
    while let Some(chunk) = body.next().await {
        data.extend_from_slice(&chunk?);
        if data.len() > MAX_BYTES {
            bail!("artwork is too large");
        }
    }
    Ok(data)
}

#[cfg(test)]
mod tests {
    use super::valid_name;
    #[test]
    fn names() {
        assert!(valid_name("tmdb-w500-aBc.webp"));
        for bad in ["", "..", "../x", "a/b", ".hidden", "a\\b", "a b"] {
            assert!(!valid_name(bad), "{bad:?}");
        }
    }
}
