//! Address of a server as people write it.
use anyhow::{bail, Context, Result};
use std::time::Duration;
use url::Url;

/// `192.168.1.10` is `http://192.168.1.10:8096`. With a whole address nothing is guessed.
pub fn parse(text: &str) -> Result<Url> {
    let text = text.trim().trim_end_matches('/');
    let whole = text.contains("://");
    let mut url = Url::parse(&if whole {
        text.to_string()
    } else {
        format!("http://{text}")
    })
    .ok()
    .filter(|u| matches!(u.scheme(), "http" | "https") && u.has_host() && u.username().is_empty())
    .context("Write an address like 192.168.1.10:8096")?;
    if !whole && url.port().is_none() && !text.ends_with(":80") {
        let _ = url.set_port(Some(8096));
    }
    url.set_path("/");
    url.set_query(None);
    url.set_fragment(None);
    Ok(url)
}

/// Checks that there is a server there.
pub async fn check(url: &Url) -> Result<()> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(8))
        .build()?;
    let answer = client.get(url.join("api/auth/me")?).send().await;
    let Ok(answer) = answer else {
        bail!("Nothing answers at {url}. Check the address, and that the server is on.");
    };
    let body: serde_json::Value = answer.json().await.unwrap_or_default();
    if body.get("auth_enabled").is_none() {
        bail!("There is something at {url}, but it isn't a Streaming Media server.");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn understands_what_people_write() {
        for (text, url) in [
            ("192.168.1.10", "http://192.168.1.10:8096/"),
            (" nas.local:9000/ ", "http://nas.local:9000/"),
            ("nas:80", "http://nas/"),
            ("http://nas", "http://nas/"),
            (
                "https://media.example.com/photos?a=1#x",
                "https://media.example.com/",
            ),
            ("[fd00::1]", "http://[fd00::1]:8096/"),
        ] {
            assert_eq!(parse(text).unwrap().as_str(), url, "{text}");
        }
        for text in [
            "",
            "ftp://nas",
            "file:///etc/passwd",
            "a b",
            "http://u:p@nas",
        ] {
            assert!(parse(text).is_err(), "{text}");
        }
    }
}
