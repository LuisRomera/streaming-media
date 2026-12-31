# Streaming Media for Windows, Linux and macOS

One application that does either of these things, which it asks the first time:

- **Connect to a server** that is already on another computer, a NAS or Docker.
- **Use this computer as the server**, without Docker: choose the folders and it is ready. The TV,
  the phone and other computers use the address and password that it shows.

It is Rust with [Tauri](https://tauri.app): the window is the web view of the system, and the server
of `../backend` runs inside the same process. ffmpeg comes with it.

[Download it](../README.md#a-with-the-application).

## Use it

- As the server, it keeps working after closing its window. Its icon, in the menu bar or next to the
  clock, opens it again, changes the folders, and quits. If your Linux desktop doesn't show the icon,
  open the application again and its window comes back.
- It also connects [Tailscale](../README.md#with-tailscale), chooses its exit node, and shares a server
  that is in another house with the televisions of this one, which can't have Tailscale.
- **Start with the computer** opens it without any window. A computer that sleeps can't serve.
- The first time, Windows and macOS ask whether other devices may connect to it. Say yes, on private
  networks, or only this computer will see it.
- Then add the folders to a library, in **Libraries**, as with the other servers.
- To put dates and texts in your photos it needs [exiftool](https://exiftool.org), and for some HEIC
  photos of an iPhone, `heif-convert`. They don't come with it: install them if you want that.

| | Data (database, thumbnails, password, log) |
| --- | --- |
| Windows | `%APPDATA%\media.streaming.desktop` |
| macOS | `~/Library/Application Support/media.streaming.desktop` |
| Linux | `~/.local/share/media.streaming.desktop` |

Uninstalling leaves them there. For a backup, quit the application and copy `server`.

### The warnings when installing

The installers aren't signed with a paid certificate, so the systems don't know who made them:

- **Windows**: in the blue window, *More info* > *Run anyway*.
- **macOS**: after the first try, *System Settings > Privacy & Security > Open Anyway*.

## Make the installers

Each system makes its own. The simplest is GitHub: **Actions > Installers > Run workflow** makes and
tests all of them (`.github/workflows/installers.yml`). A tag like `v1.0.0` also publishes the release
with all of them, with the text of `.github/release.md`.

On your computer, with Node 22, Rust and [what Tauri needs](https://tauri.app/start/prerequisites/):

```sh
npm ci --prefix ../frontend && npm ci --prefix ../tv && npm ci
npm run web          # the web page and the TV app, which go inside
npm run programs     # downloads ffmpeg (about 40 MB) and checks it
npm run build        # the result is in target/release/bundle
```

`node scripts/check.mjs PROGRAM` uses a compiled server from beginning to end, with files of its own.
It is how it is checked that Windows behaves as the others.

## How it is made

- `src/server.rs` starts the server in threads of its own, and ends them when the folders change.
- The window of the server can't call anything of the application: only `ui/`, the first screen, is in
  `capabilities/`. It enters without the password through an address that works once
  (`api::ticket` in the server).
- Links to other sites open in the usual browser.
- What changes between systems (paths, permissions, disks, pausing ffmpeg) is in `../backend/src/os.rs`.
