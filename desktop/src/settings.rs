//! What was chosen in the first screen.
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use url::Url;

pub const PORT: u16 = 8096;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub mode: Mode,
    /// Address of the other server, kept also while this computer is the server.
    pub address: Option<Url>,
    pub folders: Vec<PathBuf>,
    pub port: Option<u16>,
    /// Let the devices of this network use the other server through this computer.
    pub share: bool,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    /// Not chosen yet.
    #[default]
    None,
    Client,
    Server,
}

impl Settings {
    pub fn port(&self) -> u16 {
        self.port.unwrap_or(PORT)
    }

    pub fn load(file: &Path) -> Self {
        std::fs::read(file)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, file: &Path) -> Result<()> {
        // In two steps, so that a power cut doesn't leave half of it.
        let new = file.with_extension("new");
        std::fs::create_dir_all(file.parent().context("no folder")?)?;
        std::fs::write(&new, serde_json::to_vec_pretty(self)?)?;
        std::fs::rename(&new, file).context("The settings can't be saved")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn are_kept_and_survive_damage() {
        let dir = std::env::temp_dir().join(format!("sm-desktop-{}", std::process::id()));
        let file = dir.join("settings.json");
        assert_eq!(Settings::load(&file), Settings::default());
        let s = Settings {
            mode: Mode::Server,
            folders: vec!["/films".into()],
            address: Url::parse("http://nas:8096/").ok(),
            port: Some(9000),
            share: true,
        };
        s.save(&file).unwrap();
        s.save(&file).unwrap();
        assert_eq!(Settings::load(&file), s);
        std::fs::write(&file, "{").unwrap();
        assert_eq!(Settings::load(&file), Settings::default());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
