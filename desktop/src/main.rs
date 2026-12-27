//! Streaming Media for Windows, Linux and macOS: shows a server, or is the server.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod address;
mod bridge;
mod server;
mod settings;

use anyhow::{anyhow, bail, Context, Result};
use serde::Serialize;
use settings::{Mode, Settings};
use std::{
    path::PathBuf,
    sync::{Mutex, MutexGuard, PoisonError},
};
use streaming_media::{
    os,
    vpn::{self, Vpn},
};
use tauri::{
    menu::{Menu, MenuItem, PredefinedMenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    webview::{DownloadEvent, NewWindowResponse},
    AppHandle, Manager, RunEvent, WebviewUrl, WebviewWindowBuilder,
};
use tauri_plugin_autostart::ManagerExt;
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;
use url::Url;

// Returns memory to the system after large image batches much better than the usual one.
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

/// How it is opened with the computer: it serves without showing any window.
const BACKGROUND: &str = "--background";

struct State {
    settings: Mutex<Settings>,
    server: Mutex<Option<server::Running>>,
    bridge: Mutex<Option<bridge::Bridge>>,
    /// Why the first screen is shown instead of the server.
    problem: Mutex<Option<String>>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Errors reach the screen as text.
type Answer<T> = Result<T, String>;
fn text(e: anyhow::Error) -> String {
    format!("{e:#}")
}

fn main() {
    find_programs();
    let app = tauri::Builder::default()
        // First of all: a second copy only shows the window of the one that is open.
        .plugin(tauri_plugin_single_instance::init(|app, _, _| show(app)))
        .plugin(tauri_plugin_autostart::init(
            tauri_plugin_autostart::MacosLauncher::LaunchAgent,
            Some(vec![BACKGROUND]),
        ))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .invoke_handler(tauri::generate_handler![
            status,
            choose_folder,
            connect,
            serve,
            open_library,
            open_address,
            get_tailscale,
            vpn_state,
            vpn_connect,
            vpn_exit_node,
            share,
            set_autostart,
            new_password
        ])
        .setup(|app| {
            let handle = app.handle();
            write_log(handle);
            app.manage(State {
                settings: Mutex::new(Settings::load(&settings_file(handle)?)),
                server: Mutex::default(),
                bridge: Mutex::default(),
                problem: Mutex::default(),
            });
            if let Err(e) = tray(handle) {
                // Some Linux desktops have none. Opening the application again shows its window.
                tracing::warn!("no icon in the tray: {e}");
            }
            let hidden = std::env::args().any(|a| a == BACKGROUND);
            let handle = handle.clone();
            // The server may take a while, and meanwhile the window has to answer.
            std::thread::spawn(move || begin(&handle, hidden));
            Ok(())
        })
        .build(tauri::generate_context!());
    let app = match app {
        Ok(app) => app,
        Err(e) => {
            eprintln!("Streaming Media can't start: {e}");
            std::process::exit(1);
        }
    };
    app.run(|app, event| match event {
        // Without windows it goes on serving. `code` is there when "Quit" was chosen.
        RunEvent::ExitRequested {
            code: None, api, ..
        } if lock(&app.state::<State>().server).is_some()
            || lock(&app.state::<State>().bridge).is_some() =>
        {
            api.prevent_exit()
        }
        RunEvent::Exit => drop(lock(&app.state::<State>().server).take()),
        #[cfg(target_os = "macos")]
        RunEvent::Reopen {
            has_visible_windows: false,
            ..
        } => show(app),
        _ => {}
    });
}

/// Applications opened from the desktop of a Mac don't know the programs of Homebrew.
fn find_programs() {
    if !cfg!(target_os = "macos") {
        return;
    }
    let known = std::env::var_os("PATH").unwrap_or_default();
    let more = ["/opt/homebrew/bin", "/usr/local/bin"].map(PathBuf::from);
    if let Ok(all) = std::env::join_paths(std::env::split_paths(&known).chain(more)) {
        std::env::set_var("PATH", all);
    }
}

fn settings_file(app: &AppHandle) -> Result<PathBuf> {
    Ok(app.path().app_config_dir()?.join("settings.json"))
}

/// Of this time only: `server.log`, next to the data.
fn write_log(app: &AppHandle) {
    let file = app.path().app_data_dir().ok().and_then(|dir| {
        std::fs::create_dir_all(&dir).ok()?;
        // It may contain the password.
        os::private(
            std::fs::OpenOptions::new()
                .create(true)
                .write(true)
                .truncate(true),
        )
        .open(dir.join("server.log"))
        .ok()
    });
    if let Some(file) = file {
        tracing_subscriber::fmt()
            .with_env_filter("info,sqlx=warn,tower_http=warn,tao=error,wry=error")
            .with_ansi(false)
            .with_writer(Mutex::new(file))
            .init();
    }
}

fn begin(app: &AppHandle, hidden: bool) {
    let state = app.state::<State>();
    let settings = lock(&state.settings).clone();
    if settings.mode == Mode::Server {
        if let Err(e) = start_server(app, &settings) {
            return fail(app, e);
        }
        if hidden {
            return;
        }
    }
    if settings.mode == Mode::Client && settings.share {
        // The network may not be ready yet, but listening doesn't need it.
        match start_bridge(app, &settings) {
            Ok(()) if hidden => return,
            Ok(()) => {}
            Err(e) => tracing::error!("cannot share: {e:#}"),
        }
    }
    show(app);
}

/// Shows the server, or the first screen if there is none.
fn show(app: &AppHandle) {
    let app = app.clone();
    std::thread::spawn(move || {
        if let Some(w) = app.get_webview_window("main") {
            let _ = w.unminimize();
            let _ = w.show();
            let _ = w.set_focus();
        } else if let Err(e) = open(&app) {
            fail(&app, e);
        }
    });
}

fn fail(app: &AppHandle, e: anyhow::Error) {
    tracing::error!("{e:#}");
    *lock(&app.state::<State>().problem) = Some(text(e));
    if let Err(e) = show_setup(app) {
        tracing::error!("cannot open a window: {e:#}");
    }
}

fn show_setup(app: &AppHandle) -> Result<()> {
    if let Some(w) = app.get_webview_window("setup") {
        // To read again what has changed.
        w.eval("location.reload()")?;
        w.unminimize()?;
        w.show()?;
        return Ok(w.set_focus()?);
    }
    WebviewWindowBuilder::new(app, "setup", WebviewUrl::default())
        .title("Streaming Media")
        .inner_size(760.0, 760.0)
        .min_inner_size(480.0, 480.0)
        .center()
        .build()?;
    Ok(())
}

/// Never from the main thread: the window is made there, and this waits for it.
fn open(app: &AppHandle) -> Result<()> {
    let state = app.state::<State>();
    let settings = lock(&state.settings).clone();
    let url = match settings.mode {
        Mode::None => return show_setup(app),
        Mode::Client => {
            let url = settings
                .address
                .context("Write the address of the server")?;
            tauri::async_runtime::block_on(address::check(&url))?;
            url
        }
        Mode::Server => {
            let running = lock(&state.server);
            let running = running.as_ref().filter(|r| r.alive());
            Url::parse(&running.context("The server isn't running")?.entry()?)?
        }
    };
    show_server(app, url)
}

/// The page of the server, in a window that can't use anything of this computer.
fn show_server(app: &AppHandle, url: Url) -> Result<()> {
    if let Some(w) = app.get_webview_window("main") {
        w.destroy()?;
    }
    let origin = url.origin();
    let (outside, blank) = (app.clone(), app.clone());
    WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url))
        .title("Streaming Media")
        .inner_size(1320.0, 860.0)
        .min_inner_size(400.0, 400.0)
        .center()
        .on_navigation(move |to| {
            let same = to.origin() == origin || matches!(to.scheme(), "about" | "blob" | "data");
            if !same {
                browse(&outside, to);
            }
            same
        })
        .on_new_window(move |to, _| {
            browse(&blank, &to);
            NewWindowResponse::Deny
        })
        .on_download(|w, event| {
            if let DownloadEvent::Requested { destination, .. } = event {
                if let Ok(dir) = w.app_handle().path().download_dir() {
                    let name = destination.file_name().map(PathBuf::from);
                    *destination = free_name(dir.join(name.unwrap_or_else(|| "download".into())));
                }
            }
            true
        })
        .build()?;
    if let Some(w) = app.get_webview_window("setup") {
        w.close()?;
    }
    Ok(())
}

/// Links that leave the server open in the usual browser.
fn browse(app: &AppHandle, url: &Url) {
    if matches!(url.scheme(), "http" | "https") {
        if let Err(e) = app.opener().open_url(url.as_str(), None::<&str>) {
            tracing::warn!("cannot open {url}: {e}");
        }
    }
}

/// `Photos (2).zip` if there is already a `Photos.zip`.
fn free_name(path: PathBuf) -> PathBuf {
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let end = path
        .extension()
        .map(|e| format!(".{}", e.to_string_lossy()))
        .unwrap_or_default();
    std::iter::once(path.clone())
        .chain((2..1000).map(|n| path.with_file_name(format!("{stem} ({n}){end}"))))
        .find(|p| !p.exists())
        .unwrap_or_else(|| path.clone())
}

fn start_bridge(app: &AppHandle, settings: &Settings) -> Result<()> {
    let state = app.state::<State>();
    let mut bridge = lock(&state.bridge);
    // The one before has to leave the port.
    drop(bridge.take());
    let server = settings
        .address
        .as_ref()
        .context("Connect to a server first")?;
    *bridge = Some(bridge::Bridge::start(server, settings.port())?);
    Ok(())
}

fn start_server(app: &AppHandle, settings: &Settings) -> Result<()> {
    let state = app.state::<State>();
    let mut running = lock(&state.server);
    // The one before has to leave the port and the database.
    drop(running.take());
    let resources = app.path().resource_dir()?;
    let mut programs = Vec::new();
    if let Some(dir) = std::env::current_exe()?.parent() {
        programs.push(dir.to_path_buf());
    }
    programs.extend(std::env::split_paths(
        &std::env::var_os("PATH").unwrap_or_default(),
    ));
    *running = Some(
        server::start(server::Setup {
            folders: settings.folders.clone(),
            port: settings.port(),
            data: app.path().app_data_dir()?.join("server"),
            web: resources.join("web"),
            programs,
        })
        .map_err(|e| {
            let taken = e
                .chain()
                .filter_map(|e| e.downcast_ref::<std::io::Error>())
                .any(|e| e.kind() == std::io::ErrorKind::AddrInUse);
            if taken {
                anyhow!(
                    "Another program is using the port {}. Close it, or choose another number.",
                    settings.port()
                )
            } else {
                e.context("The server can't start")
            }
        })?,
    );
    Ok(())
}

fn tray(app: &AppHandle) -> tauri::Result<()> {
    let item = |id: &str, text: &str| MenuItem::with_id(app, id, text, true, None::<&str>);
    let menu = Menu::with_items(
        app,
        &[
            &item("open", "Open Streaming Media")?,
            &item("setup", "Server and folders…")?,
            &PredefinedMenuItem::separator(app)?,
            &item("quit", "Quit")?,
        ],
    )?;
    let mut icon = TrayIconBuilder::with_id("tray")
        .tooltip("Streaming Media")
        .menu(&menu)
        .show_menu_on_left_click(cfg!(target_os = "macos"))
        .on_menu_event(|app, event| match event.id().as_ref() {
            "open" => show(app),
            "setup" => {
                let app = app.clone();
                std::thread::spawn(move || show_setup(&app));
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(|icon, event| {
            let click = matches!(
                event,
                TrayIconEvent::Click {
                    button: MouseButton::Left,
                    button_state: MouseButtonState::Up,
                    ..
                }
            );
            if click && !cfg!(target_os = "macos") {
                show(icon.app_handle());
            }
        });
    if let Some(image) = app.default_window_icon() {
        icon = icon.icon(image.clone());
    }
    icon.build(app)?;
    Ok(())
}

// What the first screen can ask for ------------------------------------------

#[derive(Serialize)]
struct Status {
    #[serde(flatten)]
    settings: Settings,
    port: u16,
    problem: Option<String>,
    running: bool,
    addresses: Vec<String>,
    /// The ones for the devices of this network, when the server is another.
    shared: Vec<String>,
    password: Option<String>,
    missing: Vec<String>,
    ffmpeg: bool,
    autostart: bool,
    version: String,
}

#[tauri::command(async)]
fn status(app: AppHandle) -> Status {
    let state = app.state::<State>();
    let settings = lock(&state.settings).clone();
    let server = lock(&state.server);
    let server = server.as_ref().filter(|s| s.alive());
    let problem = lock(&state.problem).take();
    let shared = lock(&state.bridge)
        .as_ref()
        .map_or_else(Vec::new, |b| server::addresses(b.port));
    Status {
        port: settings.port(),
        problem,
        running: server.is_some(),
        addresses: server.map_or_else(Vec::new, |s| server::addresses(s.addr.port())),
        shared,
        password: server.and_then(|s| s.password()),
        missing: server.map_or_else(Vec::new, |s| s.missing(&settings.folders)),
        ffmpeg: server.is_none_or(|s| s.ffmpeg()),
        autostart: app.autolaunch().is_enabled().unwrap_or(false),
        version: app.package_info().version.to_string(),
        settings,
    }
}

#[tauri::command(async)]
fn choose_folder(app: AppHandle) -> Option<PathBuf> {
    let mut dialog = app.dialog().file();
    if let Some(w) = app.get_webview_window("setup") {
        dialog = dialog.set_parent(&w);
    }
    dialog.blocking_pick_folder()?.into_path().ok()
}

fn save(app: &AppHandle, change: impl FnOnce(&mut Settings)) -> Result<Settings> {
    let state = app.state::<State>();
    let mut settings = lock(&state.settings);
    let mut new = settings.clone();
    change(&mut new);
    new.save(&settings_file(app)?)?;
    *settings = new.clone();
    Ok(new)
}

#[tauri::command(async)]
fn connect(app: AppHandle, address: String) -> Answer<()> {
    let run = || {
        let url = address::parse(&address)?;
        tauri::async_runtime::block_on(address::check(&url))?;
        save(&app, |s| {
            s.mode = Mode::Client;
            // The same one goes on being shared.
            s.share &= s.address.as_ref() == Some(&url);
            s.address = Some(url);
        })?;
        let shared = lock(&app.state::<State>().settings).share;
        if !shared {
            drop(lock(&app.state::<State>().bridge).take());
        }
        // This computer stops being a server.
        drop(lock(&app.state::<State>().server).take());
        if !shared {
            let _ = app.autolaunch().disable();
        }
        close_server_window(&app)?;
        open(&app)
    };
    run().map_err(text)
}

#[tauri::command(async)]
fn serve(app: AppHandle, folders: Vec<PathBuf>, port: u16) -> Answer<()> {
    let run = || {
        if folders.is_empty() {
            bail!("Choose at least one folder");
        }
        if let Some(bad) = folders.iter().find(|f| !f.is_absolute() || !f.is_dir()) {
            bail!("{} isn't available", bad.display());
        }
        if port < 1024 {
            bail!("The port has to be between 1024 and 65535");
        }
        close_server_window(&app)?;
        drop(lock(&app.state::<State>().bridge).take());
        let wanted = Settings {
            share: false,
            mode: Mode::Server,
            folders,
            port: Some(port),
            ..lock(&app.state::<State>().settings).clone()
        };
        start_server(&app, &wanted)?;
        save(&app, |s| *s = wanted)?;
        Ok(())
    };
    run().map_err(text)
}

/// It would go on showing something that is no longer there.
fn close_server_window(app: &AppHandle) -> Result<()> {
    if let Some(w) = app.get_webview_window("main") {
        w.destroy()?;
    }
    Ok(())
}

#[tauri::command(async)]
fn open_library(app: AppHandle) -> Answer<()> {
    open(&app).map_err(text)
}

/// One of the addresses of this server, in the usual browser.
#[tauri::command(async)]
fn open_address(app: AppHandle) {
    let port = lock(&app.state::<State>().settings).port();
    if let Some(url) = server::addresses(port)
        .first()
        .and_then(|u| Url::parse(u).ok())
    {
        browse(&app, &url);
    }
}

/// Where to download it, to use the library away from home.
#[tauri::command(async)]
fn get_tailscale(app: AppHandle) {
    if let Ok(url) = Url::parse("https://tailscale.com/download") {
        browse(&app, &url);
    }
}

/// Also when the computer starts, since the television can't ask for it.
#[tauri::command(async)]
fn share(app: AppHandle, on: bool) -> Answer<()> {
    let run = || {
        if on {
            let settings = lock(&app.state::<State>().settings).clone();
            start_bridge(&app, &settings)?;
        } else {
            drop(lock(&app.state::<State>().bridge).take());
        }
        save(&app, |s| s.share = on)?;
        let auto = app.autolaunch();
        // There is nothing to disable the first time.
        let done = if on { auto.enable() } else { auto.disable() };
        if let Err(e) = done {
            tracing::warn!("start with the computer: {e}");
        }
        Ok(())
    };
    run().map_err(text)
}

#[tauri::command(async)]
fn vpn_state() -> Answer<Vpn> {
    tauri::async_runtime::block_on(vpn::state()).map_err(text)
}

#[tauri::command(async)]
fn vpn_connect(on: bool) -> Answer<()> {
    tauri::async_runtime::block_on(vpn::connect(on)).map_err(text)
}

#[tauri::command(async)]
fn vpn_exit_node(name: Option<String>) -> Answer<()> {
    tauri::async_runtime::block_on(vpn::use_exit_node(name.as_deref())).map_err(text)
}

#[tauri::command(async)]
fn set_autostart(app: AppHandle, on: bool) -> Answer<()> {
    let auto = app.autolaunch();
    let done = if on { auto.enable() } else { auto.disable() };
    done.map_err(|e| e.to_string())
}

/// For who forgot the one written in Settings. The other devices have to sign in again.
#[tauri::command(async)]
fn new_password(app: AppHandle) -> Answer<()> {
    let run = || {
        let state = app.state::<State>();
        close_server_window(&app)?;
        drop(lock(&state.server).take());
        let data = app.path().app_data_dir()?.join("server");
        tauri::async_runtime::block_on(streaming_media::db::reset_password(
            &data.join(streaming_media::db::FILE),
        ))?;
        // The server makes another one when it is missing.
        std::fs::remove_file(data.join("password")).or_else(|e| match e.kind() {
            std::io::ErrorKind::NotFound => Ok(()),
            _ => Err(e),
        })?;
        let settings = lock(&state.settings).clone();
        start_server(&app, &settings)
    };
    run().map_err(text)
}

#[cfg(test)]
mod tests {
    #[test]
    fn downloads_never_replace_a_file() {
        let dir = std::env::temp_dir().join(format!("sm-names-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("Año.zip");
        assert_eq!(super::free_name(file.clone()), file);
        std::fs::write(&file, "").unwrap();
        assert_eq!(super::free_name(file), dir.join("Año (2).zip"));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
