//! The server inside the application.
use anyhow::{anyhow, Context, Result};
use std::{net::SocketAddr, path::PathBuf, sync::mpsc, thread::JoinHandle, time::Duration};
use streaming_media::{api, config::Config, os, server, state::AppState};
use tokio::{runtime, sync::oneshot};

pub struct Running {
    pub addr: SocketAddr,
    app: Option<AppState>,
    runtime: runtime::Handle,
    stop: Option<oneshot::Sender<()>>,
    thread: Option<JoinHandle<()>>,
}

/// Where everything the server needs is.
pub struct Setup {
    pub folders: Vec<PathBuf>,
    pub port: u16,
    pub data: PathBuf,
    pub web: PathBuf,
    /// Folders where ffmpeg may be, the one that comes with the application first.
    pub programs: Vec<PathBuf>,
}

/// Returns when it can be used. It has its own threads, and all its work ends with them.
pub fn start(setup: Setup) -> Result<Running> {
    let mut cfg = Config::from_env()?;
    cfg.database_url = None;
    cfg.bind_addr = SocketAddr::from(([0, 0, 0, 0], setup.port));
    cfg.media_roots = setup.folders;
    cfg.data_dir = setup.data;
    cfg.static_dir = setup.web;
    cfg.auth_disabled = false;
    cfg.auth_password = None;
    cfg.ffmpeg = program("ffmpeg", &setup.programs);
    cfg.ffprobe = program("ffprobe", &setup.programs);

    let runtime = runtime::Builder::new_multi_thread().enable_all().build()?;
    let handle = runtime.handle().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let (tell, told) = mpsc::channel();
    let thread = std::thread::Builder::new()
        .name("server".into())
        .spawn(move || {
            let ready = tell.clone();
            let done = runtime.block_on(server::run(
                cfg,
                move |addr, app| drop(ready.send(Ok((addr, app.clone())))),
                async { drop(stopped.await) },
            ));
            if let Err(e) = done {
                tracing::error!("the server stopped: {e:#}");
                let _ = tell.send(Err(e));
            }
            runtime.shutdown_timeout(Duration::from_secs(5));
        })?;
    let (addr, app) = told
        .recv()
        .map_err(|_| anyhow!("the server stopped; its log says why"))??;
    Ok(Running {
        addr,
        app: Some(app),
        runtime: handle,
        stop: Some(stop),
        thread: Some(thread),
    })
}

/// The one that comes with the application, or the one that is installed.
fn program(name: &str, folders: &[PathBuf]) -> String {
    let end = std::env::consts::EXE_SUFFIX;
    folders
        .iter()
        .flat_map(|d| {
            [
                d.join(format!("streaming-{name}{end}")),
                d.join(format!("{name}{end}")),
            ]
        })
        .find(|p| p.is_file())
        .map_or_else(|| name.into(), |p| p.to_string_lossy().into_owned())
}

impl Running {
    pub fn alive(&self) -> bool {
        self.thread.as_ref().is_some_and(|t| !t.is_finished())
    }

    /// Address for the window of this application, already signed in.
    pub fn entry(&self) -> Result<String> {
        let app = self.app.clone().context("stopped")?;
        let path = self
            .runtime
            .block_on(async move { api::ticket(&app).await })
            .map_err(|e| anyhow!(e.message()))?;
        Ok(format!("http://127.0.0.1:{}{path}", self.addr.port()))
    }

    /// What has to be written in the other devices. Nothing if it was changed in Settings, which
    /// doesn't keep it readable.
    pub fn password(&self) -> Option<String> {
        let app = self.app.as_ref()?;
        if app.password()?.is_chosen() {
            return None;
        }
        let text = std::fs::read_to_string(app.cfg.data_dir.join("password")).ok()?;
        Some(text.trim().to_string())
    }

    /// Whether it can read videos at all.
    pub fn ffmpeg(&self) -> bool {
        self.app.as_ref().is_some_and(|a| a.ffmpeg_ok)
    }

    /// Folders that it can't use, because they were deleted or their disk isn't connected.
    pub fn missing(&self, folders: &[PathBuf]) -> Vec<String> {
        let Some(app) = &self.app else {
            return Vec::new();
        };
        folders
            .iter()
            .filter(|f| {
                os::canonical(f)
                    .map_or(true, |f| !app.roots.list().iter().any(|r| f.starts_with(r)))
            })
            .map(|f| f.to_string_lossy().into_owned())
            .collect()
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        self.app = None;
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// Addresses of this computer for the other devices of the house.
pub fn addresses(port: u16) -> Vec<String> {
    // Nothing is sent: it only asks which of its addresses would be used to go out.
    let ip = std::net::UdpSocket::bind("0.0.0.0:0")
        .and_then(|s| s.connect("192.0.2.1:9").and_then(|()| s.local_addr()))
        .map(|a| a.ip())
        .ok()
        .filter(|ip| !ip.is_loopback() && !ip.is_unspecified());
    let mut all: Vec<_> = ip.into_iter().collect();
    // For the devices that are away from home.
    all.extend(streaming_media::os::tailscale().map(std::net::IpAddr::V4));
    all.dedup();
    all.iter().map(|ip| format!("http://{ip}:{port}")).collect()
}
