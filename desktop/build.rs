fn main() {
    // Named here so that only the windows in `capabilities/` can call them. The one that shows
    // the server isn't there.
    let commands = &[
        "status",
        "choose_folder",
        "connect",
        "serve",
        "open_library",
        "open_address",
        "get_tailscale",
        "vpn_state",
        "vpn_connect",
        "vpn_exit_node",
        "share",
        "set_autostart",
        "new_password",
    ];
    let attributes = tauri_build::Attributes::new()
        .app_manifest(tauri_build::AppManifest::new().commands(commands));
    if let Err(e) = tauri_build::try_build(attributes) {
        panic!("{e:#}");
    }
}
